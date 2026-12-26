import Foundation

/// Reads Codex's local SQLite metadata. Only named metadata columns are selected:
/// never titles, previews, messages, goal objectives, or item payloads.
enum Codex {
    /// An open turn counts as working only with activity inside this window.
    static let recentWindow: TimeInterval = 600
    private static let clockSkew: TimeInterval = 60

    private struct Turn {
        let id: String?
        let status: String?
        let started: Date?
        let completed: Date?
    }
    private struct Item { let type: String?; let created: Date? }
    private struct Goal { let status: String; let updated: Date }

    static func read(home: URL, now: Date) -> Report {
        let root = home.appendingPathComponent(".codex", isDirectory: true)
        var report = Report(source: .codex)

        var sessions = [Session]()
        var skipped = false
        do {
            (sessions, skipped) = try threads(root.appendingPathComponent("state_5.sqlite"), home: home)
        } catch {
            report.available = false
            report.warnings.append(warning("Codex threads", error))
            return report
        }
        if skipped { report.warnings.append("Some Codex threads had unreadable identifiers and were skipped") }

        var turns: [String: Turn]?
        var items = [String: Item]()
        do {
            let db = try Database(root.appendingPathComponent("thread_history_1.sqlite"))
            let latest = try latestTurns(db)
            turns = latest
            let open = sessions.compactMap { session -> (String, String)? in
                guard let turn = latest[session.id], turn.status == "inProgress", let id = turn.id else { return nil }
                return (session.id, id)
            }
            do { items = try latestItems(db, open) } catch {
                report.warnings.append(warning("Codex live activity", error))
            }
        } catch {
            report.warnings.append(warning("Codex turn history", error))
        }

        var goals = [String: Goal]()
        do { goals = try readGoals(root.appendingPathComponent("goals_1.sqlite")) } catch {
            report.warnings.append(warning("Codex goals", error))
        }

        report.sessions = sessions.map { base in
            let turn = turns?[base.id], item = items[base.id]
            let evidence = [base.updated, turn?.started, turn?.completed, item?.created]
                .compactMap { $0 }.filter { $0.timeIntervalSince(now) <= clockSkew }
            let updated = evidence.max()
            let (status, reason) = turns == nil
                ? (Activity.unknown, "Turn history unavailable")
                : state(turn, item, goals[base.id], updated: updated, now: now)
            return Session(id: base.id, source: .codex, agent: base.agent, task: base.task, project: base.project,
                           model: base.model, status: status, reason: reason, started: base.started, updated: updated,
                           ended: turn?.status == "inProgress" ? nil : turn?.completed,
                           turnStarted: turn?.started, tokens: base.tokens, parent: base.parent)
        }
        report.agents = Set(report.sessions.map(\.agent)).sorted()
        return report
    }

    // MARK: State

    private static func state(_ turn: Turn?, _ item: Item?, _ goal: Goal?, updated: Date?, now: Date) -> (Activity, String) {
        guard let turn else { return (.unknown, "No turns recorded") }
        // A goal state set before the latest turn began is obsolete.
        let goalStatus = goal.flatMap { goal in
            turn.started.map { goal.updated >= $0 } == true ? goal.status : nil
        }
        switch turn.status {
        case "inProgress":
            if let updated, now.timeIntervalSince(updated) < recentWindow {
                return (.working, activity(item?.type))
            }
            if goalStatus == "blocked" { return (.blocked, "Goal marked blocked") }
            return (.stale, "Turn still open with no activity in the last 10 minutes")
        case "failed":
            return (.error, "Latest turn failed")
        case "completed", "interrupted":
            if goalStatus == "blocked" { return (.blocked, "Goal marked blocked") }
            if goalStatus == "complete" { return (.finished, "Goal marked complete") }
            return turn.status == "completed" ? (.finished, "Latest turn completed") : (.idle, "Latest turn interrupted")
        default:
            return (.unknown, "Unrecognized turn state")
        }
    }

    private static func activity(_ type: String?) -> String {
        switch type {
        case "commandExecution": return "Running a command"
        case "fileChange": return "Editing files"
        case "webSearch": return "Searching the web"
        case "mcpToolCall", "dynamicToolCall": return "Using a tool"
        case "collabAgentToolCall", "subAgentActivity": return "Coordinating agents"
        case "contextCompaction": return "Compacting context"
        case "agentMessage": return "Composing a response"
        case "plan": return "Planning"
        case "imageGeneration": return "Generating an image"
        default: return "Turn in progress"
        }
    }

    // MARK: Stores

    /// Sessions here carry thread metadata only; `read` fills in the state.
    private static func threads(_ file: URL, home: URL) throws -> ([Session], Bool) {
        let db = try Database(file)
        let columns = try db.columns("threads")
        guard columns.contains("id") else { throw StoreError.invalid }

        var parents = [String: String]()
        if try db.columns("thread_spawn_edges").isSuperset(of: ["parent_thread_id", "child_thread_id"]) {
            try db.query("SELECT parent_thread_id, child_thread_id FROM thread_spawn_edges") {
                if let child = key($0.text("child_thread_id")), let parent = key($0.text("parent_thread_id")) {
                    parents[child] = parent
                }
            }
        }

        let wanted = ["id", "name", "agent_nickname", "agent_role", "created_at", "updated_at", "cwd", "model",
                      "tokens_used", "attached_thread_parent_id"]
        let list = wanted.map { columns.contains($0) ? $0 : "NULL AS \($0)" }.joined(separator: ", ")
        let filter = columns.contains("archived") ? " WHERE COALESCE(archived, 0) = 0" : ""
        var sessions = [Session](), skipped = false
        try db.query("SELECT \(list) FROM threads\(filter) ORDER BY updated_at DESC, id") { row in
            guard let id = key(row.text("id")) else { skipped = true; return }
            let parent = parents[id] ?? key(row.text("attached_thread_parent_id"))
            let cwd = row.text("cwd")
            sessions.append(Session(
                id: id, source: .codex,
                agent: Safe.label(row.text("agent_nickname")) ?? Safe.label(row.text("agent_role")) ?? "Codex",
                task: Safe.label(row.text("name")),
                project: cwd == home.path ? nil : Safe.project(cwd),
                model: Safe.label(row.text("model")), status: .unknown, reason: "",
                started: Safe.date(row.double("created_at")), updated: Safe.date(row.double("updated_at")), ended: nil,
                tokens: row.int("tokens_used").flatMap { $0 >= 0 ? $0 : nil },
                parent: parent == id ? nil : parent))
        }
        return (sessions, skipped)
    }

    private static func latestTurns(_ db: Database) throws -> [String: Turn] {
        var result = [String: Turn]()
        try db.query("""
            SELECT thread_id, turn_id, status, started_at, completed_at FROM (
                SELECT thread_id, turn_id, status, started_at, completed_at, ROW_NUMBER() OVER (
                    PARTITION BY thread_id ORDER BY rollout_ordinal DESC, started_at DESC) AS position
                FROM thread_turns) WHERE position = 1
            """) { row in
            guard let thread = key(row.text("thread_id")) else { return }
            result[thread] = Turn(id: raw(row.text("turn_id")), status: row.text("status"),
                                  started: Safe.date(row.double("started_at")),
                                  completed: Safe.date(row.double("completed_at")))
        }
        return result
    }

    /// Looks up open turns only, and only when SQLite can use an index: the table is large.
    private static func latestItems(_ db: Database, _ open: [(String, String)]) throws -> [String: Item] {
        var result = [String: Item](), checked = false
        for (session, turn) in open {
            // Both identifiers passed `raw`, so they contain no SQL metacharacters.
            let sql = """
                SELECT item_type, created_at_ms FROM thread_items
                WHERE thread_id = '\(session.dropFirst(prefix.count))' AND turn_id = '\(turn)'
                ORDER BY rollout_ordinal DESC LIMIT 1
                """
            if !checked {
                var scans = false
                try db.query("EXPLAIN QUERY PLAN " + sql) { if $0.text("detail")?.hasPrefix("SCAN") == true { scans = true } }
                if scans { throw StoreError.invalid }
                checked = true
            }
            try db.query(sql) {
                result[session] = Item(type: $0.text("item_type"), created: milliseconds($0.double("created_at_ms")))
            }
        }
        return result
    }

    private static func readGoals(_ file: URL) throws -> [String: Goal] {
        var result = [String: Goal]()
        try Database(file).query("SELECT thread_id, status, updated_at_ms FROM thread_goals ORDER BY updated_at_ms") {
            guard let thread = key($0.text("thread_id")), let status = $0.text("status"),
                  let updated = milliseconds($0.double("updated_at_ms")) else { return }
            result[thread] = Goal(status: status, updated: updated)
        }
        return result
    }

    // MARK: Values

    private static let prefix = "codex:"

    private static func raw(_ id: String?) -> String? {
        guard let id, id.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else { return nil }
        return id
    }
    private static func key(_ id: String?) -> String? { raw(id).map { prefix + $0 } }
    private static func milliseconds(_ value: Double?) -> Date? { Safe.date(value.map { $0 / 1000 }) }

    private static func warning(_ store: String, _ error: Error) -> String {
        switch error as? StoreError {
        case .missing: return "\(store) not found"
        case .busy: return "\(store) temporarily busy"
        default: return "\(store) could not be read"
        }
    }
}
