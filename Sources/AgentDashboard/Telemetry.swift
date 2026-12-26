import Foundation

enum Source: String, CaseIterable, Sendable {
    case hermes = "OMH · Hermes"
    case codex = "Codex"
}

enum Activity: String, CaseIterable, Sendable {
    case working = "Working", blocked = "Blocked", error = "Error", stale = "Stale"
    case idle = "Idle", finished = "Finished", unknown = "Unknown"
    var attention: Bool { self == .blocked || self == .error || self == .stale }
}

struct Session: Identifiable, Sendable, Equatable {
    let id: String // Unique, prefixed by source and profile. Never a prompt or path.
    let source: Source
    let agent: String
    let task: String? // Short, safe label only
    let project: String?
    let model: String?
    let status: Activity
    let reason: String // fixed, human-readable evidence
    let started: Date?
    let updated: Date?
    let ended: Date?
    var turnStarted: Date? = nil
    var tokens: Int64? = nil // session lifetime, no overlapping cache counts
    var input: Int64? = nil
    var output: Int64? = nil
    var calls: Int64? = nil
    var parent: String? = nil // same namespace as id
}

struct Report: Sendable {
    let source: Source
    var sessions: [Session] = []
    var agents: [String] = [] // includes known profiles without sessions
    var available = true
    var warnings: [String] = [] // no raw errors/paths/content
}

enum Safe {
    private static let sensitive = try? NSRegularExpression(pattern: #"(?i)(?:https?://|/Users/|@|(?:password|secret|api[_ -]?key|token|bearer|auth)\s*[:= ]|sk-|gh[pousr]_|AKIA|[a-z0-9_-]{32,}|[\u202A-\u202E\u2066-\u2069])"#)
    static func label(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.count <= 96,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              let sensitive, sensitive.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil
        else { return nil }
        return value
    }
    static func project(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), path != "/", path != NSHomeDirectory() else { return nil }
        return label((path as NSString).lastPathComponent)
    }
    static func date(_ value: Double?) -> Date? {
        guard let value, value.isFinite, value > 0, value < 32_503_680_000 else { return nil }
        return Date(timeIntervalSince1970: value)
    }
}
