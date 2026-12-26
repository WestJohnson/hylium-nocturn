import Foundation

enum SectionName: String, CaseIterable {
    case overview = "Overview", sessions = "Sessions", attention = "Needs attention", usage = "Token usage"
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .sessions: "rectangle.stack"
        case .attention: "exclamationmark.circle"
        case .usage: "chart.bar.xaxis"
        }
    }
}

struct Filter: Hashable {
    var section: SectionName = .overview
    var source: Source?
    var status: Activity?
    var agent: String?
    var search = ""
    var project: String?
    var recentOnly = false

    var scope: Filter { Filter(source: source, agent: agent, project: project) }
}

struct ProjectCount {
    let name: String
    var working = 0
    var total = 0
}

struct BotRow {
    let name: String
    let number: Int
    let working: Int
}

extension Report {
    var botRows: [BotRow] {
        let counts = sessions.reduce(into: [String: Int]()) { counts, row in
            if row.status == .working { counts[row.agent, default: 0] += 1 }
        }
        let names = Set(agents).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.enumerated().map { index, name in
            BotRow(name: name, number: index + 1, working: counts[name] ?? 0)
        }.sorted { a, b in
            if (a.working > 0) != (b.working > 0) { return a.working > 0 }
            return a.number < b.number
        }
    }
}

struct Usage {
    let total: Int64?
    let known: Int

    init(_ rows: [Session]) {
        let values = rows.compactMap(\.tokens).filter { $0 >= 0 }
        known = values.count
        total = Self.sum(values)
    }
    private static func sum(_ values: [Int64]) -> Int64? {
        guard !values.isEmpty else { return nil }
        var result: Int64 = 0
        for value in values {
            let (next, overflow) = result.addingReportingOverflow(value)
            if overflow { return nil }
            result = next
        }
        return result
    }
    // Only compare the same session in consecutive readings. Never count imported history as a burst.
    static func delta(_ before: [Session], _ after: [Session]) -> Int64? {
        let past = Dictionary(before.map { ($0.id, $0.tokens) }, uniquingKeysWith: { a, _ in a })
        return sum(after.compactMap { row -> Int64? in
            guard let baseline = past[row.id] ?? nil, let current = row.tokens,
                  baseline >= 0, current >= baseline else { return nil }
            return current - baseline
        })
    }
}

struct Snapshot {
    let reports: [Report]
    let at: Date
    let rows: [Session]
    let working: Int
    let attention: Int
    var connected: Bool { reports.contains { $0.available } }
    var partial: Bool { reports.contains { !$0.available || !$0.warnings.isEmpty } }
    init(_ reports: [Report], at: Date) {
        self.reports = reports
        self.at = at
        var seen = Set<String>()
        let all = reports.filter(\.available).flatMap(\.sessions).filter { seen.insert($0.id).inserted }
        rows = all.sorted { lhs, rhs in
            func rank(_ s: Session) -> Int {
                if s.status == .working { return 0 }
                if s.status.attention, let recent = s.updated, at.timeIntervalSince(recent) <= 86400 { return 1 }
                return 2
            }
            if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
            return Self.recent(lhs, rhs)
        }
        working = all.filter { $0.status == .working }.count
        attention = all.filter { $0.status.attention }.count
    }
    private static func recent(_ a: Session, _ b: Session) -> Bool {
        let l = a.updated ?? a.started ?? .distantPast, r = b.updated ?? b.started ?? .distantPast
        return l == r ? a.id < b.id : l > r
    }
    func projects(in filter: Filter) -> [ProjectCount] {
        var counts: [String: ProjectCount] = [:]
        let scope = Filter(section: filter.section, source: filter.source, agent: filter.agent)
        for row in matching(scope) {
            guard let name = row.project else { continue }
            counts[name, default: ProjectCount(name: name)].total += 1
            if row.status == .working { counts[name]?.working += 1 }
        }
        return counts.values.sorted {
            if $0.working != $1.working { return $0.working > $1.working }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    func matching(_ filter: Filter, privateMode: Bool = false) -> [Session] {
        let query = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = rows.filter { row in
            if filter.section == .attention {
                guard row.status.attention else { return false }
                if filter.recentOnly {
                    guard let last = row.updated ?? row.started, (0...86400).contains(at.timeIntervalSince(last)) else { return false }
                }
            }
            if !privateMode, let project = filter.project, row.project != project { return false }
            if let source = filter.source, source != row.source { return false }
            if let agent = filter.agent, agent != row.agent { return false }
            if let status = filter.status, status != row.status { return false }
            if query.isEmpty { return true }
            var fields = [row.source.rawValue, row.status.rawValue, row.model ?? ""]
            if !privateMode { fields += [row.agent, row.task ?? "", row.project ?? "", row.id] }
            return fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return filter.section == .sessions ? result.sorted(by: Self.recent) : result
    }
}

enum Format {
    static func tokens(_ n: Int64?) -> String {
        guard let n else { return "—" }
        return n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }
    static func span(since start: Date?, until end: Date) -> String {
        guard let start, end >= start else { return "—" }
        let s = Int(end.timeIntervalSince(start))
        switch s {
        case 0..<60: return "\(s)s"
        case 60..<3600: return "\(s/60)m \(s%60)s"
        case 3600..<86400: return "\(s/3600)h \(s/60%60)m"
        default: return "\(s/86400)d \(s/3600%24)h"
        }
    }
}
