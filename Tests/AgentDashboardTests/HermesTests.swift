import Foundation
import SQLite3
import XCTest
@testable import AgentDashboard

/// Synthetic stores only. Never touches the real ~/.hermes.
final class HermesTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let schema = """
        CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT, parent_session_id TEXT, model TEXT, started_at REAL,
            ended_at REAL, end_reason TEXT, input_tokens INTEGER, output_tokens INTEGER, api_call_count INTEGER,
            tool_call_count INTEGER, cwd TEXT, git_repo_root TEXT, title TEXT, title_source TEXT, last_activity_at REAL,
            archived INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0);
        CREATE TABLE session_turn_leases (conversation_id TEXT, acquired_at REAL, expires_at REAL);
        """

    override func setUpWithError() throws {
        // The store refuses symlinked paths, and the system temp folder is one.
        let temp = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("hermes-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func folder(_ profile: String?) throws -> URL {
        let path = profile.map { ".hermes/profiles/\($0)" } ?? ".hermes"
        let url = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func store(_ profile: String? = nil, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(try folder(profile).appendingPathComponent("state.db").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private func session(_ id: String, in report: Report, agent: String = "Default") throws -> Session {
        try XCTUnwrap(report.sessions.first { $0.id == "hermes:\(agent):\(id)" }, id)
    }

    func testPrivacy() throws {
        try store(nil, schema + """
            CREATE TABLE messages (content TEXT);
            INSERT INTO messages VALUES ('CANARY message');
            INSERT INTO sessions (id, title, title_source) VALUES
                ('user', 'Fix the build', 'user'), ('llm', 'Review release', 'llm'),
                ('derived', 'CANARY derived', 'derived'), ('unsourced', 'CANARY unsourced', NULL),
                ('unsafe', 'CANARY password: hunter2', 'user'), ('/CANARY/path and prompt', NULL, NULL);
            INSERT INTO sessions (id, title, title_source, hidden) VALUES ('hidden', 'CANARY hidden', 'user', 1);
            INSERT INTO sessions (id, source, title, title_source) VALUES ('child', 'subagent', 'CANARY goal', 'derived');
            INSERT INTO sessions (id, ended_at, end_reason) VALUES ('failed', 1799999000, 'error: CANARY detail');
            INSERT INTO sessions (id, cwd, git_repo_root) VALUES
                ('repo', '/CANARY/repo/sub', '/CANARY/dashboard'), ('home', '\(home.path)', NULL);
            """)
        let report = Hermes.read(home: home, now: now)
        XCTAssertEqual(report.sessions.count, 11)
        XCTAssertEqual(try session("user", in: report).task, "Fix the build")
        XCTAssertEqual(try session("llm", in: report).task, "Review release")
        for id in ["derived", "unsourced", "unsafe", "hidden"] { XCTAssertNil(try session(id, in: report).task, id) }
        XCTAssertEqual(try session("child", in: report).task, "Subagent task")
        XCTAssertEqual(try session("failed", in: report).status, .error)
        XCTAssertEqual(try session("repo", in: report).project, "dashboard")
        XCTAssertNil(try session("home", in: report).project)
        XCTAssertFalse(String(describing: report).contains("CANARY"))
    }

    func testStates() throws {
        let t = Int(now.timeIntervalSince1970)
        try store(nil, schema + """
            INSERT INTO sessions (id, source, ended_at, end_reason, last_activity_at, archived) VALUES
                ('leased', 'cli', NULL, NULL, \(t - 900), 0), ('expired', 'cli', NULL, NULL, \(t - 900), 0),
                ('idle', 'cli', NULL, NULL, \(t - 5), 0), ('archived', 'cli', NULL, NULL, \(t - 5), 1),
                ('failed', 'cli', \(t - 60), 'cron_failed', NULL, 0), ('blocked', 'cli', \(t - 60), 'blocked', NULL, 0),
                ('done', 'cli', \(t - 60), 'user_exit', NULL, 0), ('resumed', 'cli', \(t - 60), 'user_exit', NULL, 0),
                ('recent', 'subagent', NULL, NULL, \(t - 30), 0), ('quiet', 'subagent', NULL, NULL, \(t - 3600), 0);
            INSERT INTO session_turn_leases VALUES
                ('leased', \(t - 500), \(t - 400)), ('leased', \(t - 20), \(t + 60)), ('expired', \(t - 900), \(t - 600)),
                ('done', \(t - 90), \(t + 60)), ('resumed', \(t - 10), \(t + 60));
            """)
        let report = Hermes.read(home: home, now: now)
        XCTAssertEqual(report.sessions.count, 10, "two leases must not duplicate a session")
        let expected: [String: Activity] = [
            "leased": .working, "expired": .stale, "idle": .idle, "archived": .finished, "failed": .error,
            "blocked": .blocked, "done": .finished, "resumed": .working, "recent": .working, "quiet": .idle,
        ]
        for (id, status) in expected { XCTAssertEqual(try session(id, in: report).status, status, id) }
        XCTAssertEqual(try session("leased", in: report).turnStarted, now.addingTimeInterval(-20))
        XCTAssertNil(try session("resumed", in: report).ended)
        let inferred = try session("recent", in: report)
        XCTAssertTrue(inferred.reason.contains("Inferred"))
        XCTAssertNil(inferred.turnStarted)
    }

    func testMissingAndZeroMetrics() throws {
        try store(nil, schema + """
            INSERT INTO sessions (id, input_tokens, output_tokens, api_call_count, tool_call_count) VALUES
                ('absent', NULL, NULL, NULL, 7), ('zero', 0, 0, 0, 0), ('partial', 10, NULL, 1, 0),
                ('full', 10, 5, 2, 9), ('negative', -1, 5, -1, 0), ('huge', 9223372036854775807, 1, 1, 0);
            """)
        let report = Hermes.read(home: home, now: now)
        let absent = try session("absent", in: report)
        XCTAssertNil(absent.tokens); XCTAssertNil(absent.input); XCTAssertNil(absent.calls)
        XCTAssertNil(absent.started); XCTAssertNil(absent.updated)
        XCTAssertEqual(try session("zero", in: report).tokens, 0)
        XCTAssertEqual(try session("zero", in: report).calls, 0)
        XCTAssertNil(try session("partial", in: report).tokens)
        XCTAssertEqual(try session("partial", in: report).input, 10)
        XCTAssertEqual(try session("full", in: report).tokens, 15)
        XCTAssertEqual(try session("full", in: report).calls, 2)
        XCTAssertNil(try session("negative", in: report).input)
        XCTAssertNil(try session("huge", in: report).tokens)
    }

    func testProfilesAndParents() throws {
        let rows = """
            INSERT INTO sessions (id, source, parent_session_id, input_tokens, output_tokens) VALUES
                ('root', 'cli', NULL, 10, 1), ('child', 'subagent', 'root', 20, 2),
                ('orphan', 'subagent', 'gone', 0, 0), ('loop', 'cli', 'loop', 0, 0);
            """
        try store(nil, schema + rows)
        try store("dev", schema + rows)
        _ = try folder("empty")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".hermes/profiles/linked"),
                                                   withDestinationURL: home.appendingPathComponent(".hermes/profiles/dev"))
        let report = Hermes.read(home: home, now: now)
        XCTAssertEqual(report.agents, ["Default", "dev", "empty"])
        XCTAssertEqual(report.sessions.count, 8)
        XCTAssertEqual(Set(report.sessions.map(\.id)).count, 8)
        XCTAssertEqual(try session("child", in: report, agent: "dev").parent, "hermes:dev:root")
        XCTAssertEqual(try session("root", in: report).tokens, 11, "child usage stays on the child")
        XCTAssertNil(try session("orphan", in: report).parent)
        XCTAssertNil(try session("loop", in: report).parent)
        XCTAssertTrue(report.available)
        XCTAssertEqual(report.warnings, [])
    }

    func testOlderSchemaIsUnknownNotIdle() throws {
        try store(nil, "CREATE TABLE sessions (id TEXT, title TEXT); INSERT INTO sessions VALUES ('old', 'CANARY');")
        let report = Hermes.read(home: home, now: now)
        let old = try session("old", in: report)
        XCTAssertEqual(old.status, .unknown)
        XCTAssertNil(old.task)
        XCTAssertNil(old.tokens)
        XCTAssertEqual(report.warnings, ["Default: turn activity is unavailable"])
    }

    func testEmptyStoreDirectoryIsUnavailable() throws {
        _ = try folder(nil)
        XCTAssertFalse(Hermes.read(home: home, now: now).available)
    }

    func testAvailability() throws {
        XCTAssertFalse(Hermes.read(home: home, now: now).available)
        try Data("not a database, CANARY".utf8).write(to: folder(nil).appendingPathComponent("state.db"))
        let broken = Hermes.read(home: home, now: now)
        XCTAssertFalse(broken.available)
        XCTAssertEqual(broken.warnings, ["Default: session store could not be read"])
        try store("dev", schema)
        let partial = Hermes.read(home: home, now: now)
        XCTAssertTrue(partial.available)
        XCTAssertEqual(partial.warnings, broken.warnings)
    }
}
