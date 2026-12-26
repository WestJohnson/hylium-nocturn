import CryptoKit
import Foundation

/// Reads session metadata only. Never reads messages, prompts, tool inputs or raw errors.
enum Hermes {
    /// An open subagent without a lease counts as working only this long after its last activity.
    static let recentActivity: TimeInterval = 300

    static func read(home: URL, now: Date) -> Report {
        var report = Report(source: .hermes)
        let root = home.appendingPathComponent(".hermes", isDirectory: true)
        guard isRealDirectory(root) else {
            report.available = false
            report.warnings = ["Hermes data folder not found"]
            return report
        }
        var stores = [(agent: "Default", folder: root)]
        let profiles = root.appendingPathComponent("profiles", isDirectory: true)
        if FileManager.default.fileExists(atPath: profiles.path) {
            if isRealDirectory(profiles), let folders = try? FileManager.default.contentsOfDirectory(
                at: profiles, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                var unnamed = 0
                for folder in folders.filter(isRealDirectory).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    var agent = folder.lastPathComponent
                    if Safe.label(agent) != agent {
                        unnamed += 1
                        agent = "Unnamed profile \(unnamed)"
                    } else if agent.lowercased() == "default" {
                        agent = "Default profile" // keep distinct from the root store
                    }
                    stores.append((agent, folder))
                }
            } else {
                report.warnings.append("Hermes profiles folder could not be read")
            }
        }

        var loaded = 0, failed = 0
        for store in stores {
            report.agents.append(store.agent)
            let file = store.folder.appendingPathComponent("state.db")
            guard FileManager.default.fileExists(atPath: file.path) else { continue } // known, no sessions yet
            do {
                let result = try sessions(in: Database(file), agent: store.agent, home: home, now: now)
                report.sessions += result.sessions
                report.warnings += result.warnings
                loaded += 1
            } catch StoreError.busy {
                failed += 1
                report.warnings.append("\(store.agent): session store is busy")
            } catch {
                failed += 1
                report.warnings.append("\(store.agent): session store could not be read")
            }
        }
        if loaded + failed == 0 { report.warnings.append("No Hermes session stores found") }
        report.available = loaded > 0
        return report
    }

    private struct Lease { let acquired: Date?; let expires: Date }

    private static func sessions(in db: Database, agent: String, home: URL, now: Date) throws
        -> (sessions: [Session], warnings: [String]) {
        let columns = try db.columns("sessions")
        guard columns.contains("id") else { throw StoreError.invalid }
        var warnings = [String]()

        var leases = [String: Lease]()
        let hasLeases = try db.columns("session_turn_leases").isSuperset(of: ["conversation_id", "acquired_at", "expires_at"])
        if hasLeases {
            try db.query("SELECT conversation_id, acquired_at, expires_at FROM session_turn_leases") { row in
                guard let id = row.text("conversation_id"), let expires = Safe.date(row.double("expires_at")) else { return }
                if let known = leases[id], known.expires >= expires { return }
                leases[id] = Lease(acquired: Safe.date(row.double("acquired_at")), expires: expires)
            }
        } else {
            warnings.append("\(agent): turn activity is unavailable")
        }

        // Older schemas may lack optional columns: report those as absent, never as zero.
        let optional = ["source", "parent_session_id", "model", "started_at", "ended_at", "end_reason", "input_tokens",
                        "output_tokens", "api_call_count", "cwd", "git_repo_root", "last_activity_at", "archived", "hidden"]
        // Derived titles can quote the chat, so they are filtered out before leaving SQLite.
        let title = columns.isSuperset(of: ["title", "title_source"])
            ? "CASE WHEN title_source IN ('user','llm') THEN title END AS safe_title" : "NULL AS safe_title"
        let fields = ["id", title] + optional.map { columns.contains($0) ? $0 : "NULL AS \($0)" }

        var result = [Session](), parents = [String?](), known = Set<String>(), skipped = 0
        try db.query("SELECT \(fields.joined(separator: ", ")) FROM sessions") { row in
            guard let id = row.text("id"), !id.isEmpty, known.insert(id).inserted else { skipped += 1; return }
            let subagent = row.text("source") == "subagent"
            let hidden = (row.int("hidden") ?? 0) != 0
            let started = Safe.date(row.double("started_at")), ended = Safe.date(row.double("ended_at"))
            let active = Safe.date(row.double("last_activity_at"))
            let lease = leases[id]
            let state = state(ended: ended, endReason: row.text("end_reason"), lease: lease, hasLeases: hasLeases,
                              active: active, subagent: subagent, archived: (row.int("archived") ?? 0) != 0, now: now)
            let working = state.status == .working
            let input = count(row.int("input_tokens")), output = count(row.int("output_tokens"))
            result.append(Session(
                id: identifier(agent, id), source: .hermes, agent: agent,
                task: (hidden ? nil : Safe.label(row.text("safe_title"))) ?? (subagent ? "Subagent task" : nil),
                project: project(row.text("git_repo_root"), home) ?? project(row.text("cwd"), home),
                model: Safe.label(row.text("model")), status: state.status, reason: state.reason,
                started: started, updated: [started, active, ended, lease?.acquired].compactMap { $0 }.max(),
                ended: working ? nil : ended, turnStarted: working ? lease?.acquired : nil,
                tokens: total(input, output), input: input, output: output, calls: count(row.int("api_call_count"))))
            parents.append(row.text("parent_session_id"))
        }
        for (index, parent) in parents.enumerated() {
            guard let parent, known.contains(parent) else { continue }
            let id = identifier(agent, parent)
            if id != result[index].id { result[index].parent = id }
        }
        if skipped > 0 { warnings.append("\(agent): some sessions could not be read") }
        return (result, warnings)
    }

    private static func state(ended: Date?, endReason: String?, lease: Lease?, hasLeases: Bool, active: Date?,
                              subagent: Bool, archived: Bool, now: Date) -> (status: Activity, reason: String) {
        // A lease left over from before the session ended is not a running turn.
        if let lease, lease.expires > now, ended.map({ end in lease.acquired.map { $0 > end } ?? false }) ?? true {
            return (.working, "Active turn lease")
        }
        let words = Set((endReason ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["failed", "failure", "error", "crash", "crashed", "timeout"]) {
            return (.error, "Session ended with a failure")
        }
        if words.contains("blocked") { return (.blocked, "Session ended blocked") }
        if ended != nil { return (.finished, "Session ended") }
        if archived { return (.finished, "Session archived") }
        if lease != nil { return (.stale, "Turn lease expired without finishing") }
        if subagent, let active, abs(now.timeIntervalSince(active)) <= recentActivity {
            return (.working, "Inferred from recent subagent activity, no lease")
        }
        return hasLeases ? (.idle, "Open, no active turn") : (.unknown, "Open, turn activity unavailable")
    }

    private static func identifier(_ agent: String, _ id: String) -> String {
        let plain = id.range(of: "^[A-Za-z0-9_.:-]{1,128}$", options: .regularExpression) != nil
        let key = plain ? id : "sha256-" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return "hermes:\(agent):\(key)"
    }

    private static func count(_ value: Int64?) -> Int64? { value.flatMap { $0 >= 0 ? $0 : nil } }

    /// Unknown unless both halves are recorded. Each session's own usage only, never its children's.
    private static func total(_ input: Int64?, _ output: Int64?) -> Int64? {
        guard let input, let output else { return nil }
        let sum = input.addingReportingOverflow(output)
        return sum.overflow ? nil : sum.partialValue
    }

    private static func project(_ path: String?, _ home: URL) -> String? {
        guard let path, URL(fileURLWithPath: path).standardizedFileURL.path != home.standardizedFileURL.path else { return nil }
        return Safe.project(path)
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }
}
