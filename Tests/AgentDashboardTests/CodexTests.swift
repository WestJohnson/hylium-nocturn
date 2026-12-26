import Foundation
import SQLite3
import XCTest
@testable import AgentDashboard

final class CodexTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var t: Int { Int(now.timeIntervalSince1970) }

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        // Database opens with NOFOLLOW, and the default temp dir sits behind the /var symlink.
        let real = try XCTUnwrap(realpath(dir.path, nil))
        defer { free(real) }
        home = URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    // MARK: Fixtures

    private func write(_ file: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(home.appendingPathComponent(".codex/\(file)").path, &db), SQLITE_OK)
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(db)))
            return
        }
    }

    private func state(_ sql: String) throws {
        try write("state_5.sqlite", """
            CREATE TABLE threads(id TEXT PRIMARY KEY, name TEXT, title TEXT, preview TEXT, first_user_message TEXT,
                agent_nickname TEXT, agent_role TEXT, created_at INTEGER, updated_at INTEGER, cwd TEXT, model TEXT,
                tokens_used INTEGER, archived INTEGER DEFAULT 0, attached_thread_parent_id TEXT);
            CREATE TABLE thread_spawn_edges(parent_thread_id TEXT, child_thread_id TEXT, status TEXT);
            \(sql)
            """)
    }

    private func history(_ sql: String, itemIndex: Bool = true) throws {
        try write("thread_history_1.sqlite", """
            CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT,
                started_at INTEGER, completed_at INTEGER);
            CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, item_type TEXT,
                created_at_ms INTEGER, item_json TEXT);
            \(itemIndex ? "CREATE INDEX items ON thread_items(thread_id, turn_id, rollout_ordinal);" : "")
            \(sql)
            """)
    }

    private func goals(_ sql: String = "") throws {
        try write("goals_1.sqlite", """
            CREATE TABLE thread_goals(thread_id TEXT, objective TEXT, status TEXT, updated_at_ms INTEGER);
            \(sql)
            """)
    }

    private func thread(_ id: String, updated: Int) -> String {
        "INSERT INTO threads(id, created_at, updated_at) VALUES('\(id)', \(t - 90_000), \(updated));"
    }

    private func turn(_ id: String, _ ordinal: Int, _ status: String, _ started: Int, _ completed: Int? = nil) -> String {
        "INSERT INTO thread_turns VALUES('\(id)', 'turn\(ordinal)', \(ordinal), '\(status)', \(started), \(completed.map(String.init) ?? "NULL"));"
    }

    private func read() -> (Report, [String: Session]) {
        let report = Codex.read(home: home, now: now)
        return (report, Dictionary(uniqueKeysWithValues: report.sessions.map { ($0.id, $0) }))
    }

    // MARK: Tests

    func testPrivateContentNeverReachesReport() throws {
        try state("""
            INSERT INTO threads(id, name, title, preview, first_user_message, cwd, updated_at) VALUES
                ('unnamed', NULL, 'CANARY title', 'CANARY preview', 'CANARY message', '/work/CANARYless', \(t)),
                ('unsafe', 'password: CANARY', 'CANARY', 'CANARY', 'CANARY', '\(home.path)', \(t)),
                ('named', 'Fix the parser', 'CANARY', 'CANARY', 'CANARY', '/work/compiler', \(t)),
                ('bad id; CANARY', 'x', '', '', '', '/', \(t));
            """)
        try history(turn("unnamed", 1, "inProgress", t - 30)
            + "INSERT INTO thread_items VALUES('unnamed', 'turn1', 1, 'CANARY type', \(t * 1000), '{\"CANARY\":1}');")
        try goals("INSERT INTO thread_goals VALUES('unnamed', 'CANARY objective', 'blocked', \(t * 1000));")

        let (report, sessions) = read()
        XCTAssertNil(sessions["codex:unnamed"]?.task)
        XCTAssertNil(sessions["codex:unsafe"]?.task)
        XCTAssertNil(sessions["codex:unsafe"]?.project)
        XCTAssertEqual(sessions["codex:named"]?.task, "Fix the parser")
        XCTAssertEqual(sessions["codex:named"]?.project, "compiler")
        XCTAssertEqual(report.sessions.count, 3)
        XCTAssertEqual(report.warnings, ["Some Codex threads had unreadable identifiers and were skipped"])
        let dump = String(describing: report).replacingOccurrences(of: "CANARYless", with: "")
        XCTAssertFalse(dump.contains("CANARY"))
    }

    func testLatestTurnDecidesState() throws {
        let old = t - 86_400
        try state(["working", "stale", "failed", "completed", "interrupted", "novel", "none"]
            .map { thread($0, updated: old) }.joined())
        try history([
            turn("working", 1, "failed", old, old + 5), turn("working", 2, "inProgress", t - 599),
            turn("stale", 1, "inProgress", t - 600),
            turn("failed", 1, "completed", old, old + 5), turn("failed", 2, "failed", old + 10, old + 20),
            // Inserted out of order: the ordinal decides, not row order.
            turn("completed", 2, "completed", old + 10, old + 20), turn("completed", 1, "failed", old, old + 5),
            turn("interrupted", 1, "interrupted", old, old + 5),
            turn("novel", 1, "somethingNew", old),
        ].joined())
        try goals()

        let (report, sessions) = read()
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(sessions.mapValues(\.status), [
            "codex:working": .working, "codex:stale": .stale, "codex:failed": .error, "codex:completed": .finished,
            "codex:interrupted": .idle, "codex:novel": .unknown, "codex:none": .unknown,
        ])
        XCTAssertNil(sessions["codex:working"]?.ended)
        XCTAssertEqual(sessions["codex:working"]?.turnStarted, now.addingTimeInterval(-599))
        XCTAssertEqual(sessions["codex:completed"]?.ended, Date(timeIntervalSince1970: Double(old + 20)))
    }

    func testItemsKeepLongTurnsWorkingWithFixedReasons() throws {
        let types = ["commandExecution": "Running a command", "fileChange": "Editing files",
                     "webSearch": "Searching the web", "other": "Turn in progress"]
        try state((types.keys + ["quiet"]).map { thread($0, updated: t - 7200) }.joined())
        try history((types.keys + ["quiet"]).map { turn($0, 1, "inProgress", t - 7200) }.joined()
            + types.keys.map { "INSERT INTO thread_items VALUES('\($0)', 'turn1', 2, '\($0)', \((t - 20) * 1000), '');" }.joined()
            + "INSERT INTO thread_items VALUES('quiet', 'turn1', 2, 'fileChange', \((t - 3600) * 1000), '');"
            + "INSERT INTO thread_items VALUES('quiet', 'turn0', 1, 'fileChange', \(t * 1000), '');")
        try goals()

        let (_, sessions) = read()
        for (type, reason) in types {
            XCTAssertEqual(sessions["codex:\(type)"]?.status, .working)
            XCTAssertEqual(sessions["codex:\(type)"]?.reason, reason)
            XCTAssertNil(sessions["codex:\(type)"]?.task)
            XCTAssertEqual(sessions["codex:\(type)"]?.updated, now.addingTimeInterval(-20))
        }
        XCTAssertEqual(sessions["codex:quiet"]?.status, .stale)
    }

    func testUnindexedItemsAreSkipped() throws {
        try state(thread("a", updated: t - 7200))
        try history(turn("a", 1, "inProgress", t - 7200)
            + "INSERT INTO thread_items VALUES('a', 'turn1', 1, 'fileChange', \(t * 1000), '');", itemIndex: false)
        try goals()
        let (report, sessions) = read()
        XCTAssertEqual(sessions["codex:a"]?.status, .stale)
        XCTAssertEqual(report.warnings, ["Codex live activity could not be read"])
    }

    func testFutureTimestampIsNotRecentActivity() throws {
        try state(thread("a", updated: t + 86_400))
        try history(turn("a", 1, "inProgress", t - 7200))
        try goals()
        let (_, sessions) = read()
        XCTAssertEqual(sessions["codex:a"]?.status, .stale)
        XCTAssertEqual(sessions["codex:a"]?.updated, now.addingTimeInterval(-7200))
    }

    func testOnlyCurrentGoalsAffectState() throws {
        let ids = ["blocked", "obsolete", "complete", "live", "failed", "noturn"]
        try state(ids.map { thread($0, updated: t - 5000) }.joined())
        try history([
            turn("blocked", 1, "completed", t - 5000, t - 4000),
            turn("obsolete", 1, "completed", t - 5000, t - 4000),
            turn("complete", 1, "interrupted", t - 5000, t - 4000),
            turn("live", 1, "inProgress", t - 60),
            turn("failed", 1, "failed", t - 5000, t - 4000),
        ].joined())
        func goal(_ id: String, _ status: String, _ at: Int) -> String {
            "INSERT INTO thread_goals VALUES('\(id)', 'secret', '\(status)', \(at * 1000));"
        }
        try goals([
            goal("blocked", "blocked", t - 4500), goal("obsolete", "blocked", t - 5001),
            goal("complete", "complete", t - 4500), goal("live", "blocked", t - 30),
            goal("failed", "blocked", t - 4500), goal("noturn", "blocked", t - 10),
        ].joined())

        let (_, sessions) = read()
        XCTAssertEqual(sessions.mapValues(\.status), [
            "codex:blocked": .blocked, "codex:obsolete": .finished, "codex:complete": .finished,
            "codex:live": .working, "codex:failed": .error, "codex:noturn": .unknown,
        ])
    }

    func testMetadataParentsAndUnknownVersusZero() throws {
        try state("""
            INSERT INTO threads(id, agent_nickname, agent_role, model, tokens_used, archived, attached_thread_parent_id) VALUES
                ('root', NULL, NULL, 'gpt-5', 0, 0, NULL),
                ('edge', 'Euclid', 'reviewer', NULL, NULL, 0, 'other'),
                ('attached', NULL, 'reviewer', NULL, 42, 0, 'root'),
                ('selfish', NULL, NULL, NULL, -1, 0, 'selfish'),
                ('archived', 'Hidden', NULL, NULL, 9, 1, NULL);
            INSERT INTO thread_spawn_edges VALUES('root', 'edge', 'open');
            """)
        try history("")
        try goals()

        let (report, sessions) = read()
        XCTAssertNil(sessions["codex:archived"])
        XCTAssertEqual(report.agents, ["Codex", "Euclid", "reviewer"])
        XCTAssertEqual(sessions["codex:root"]?.tokens, 0)
        XCTAssertNil(sessions["codex:edge"]?.tokens)
        XCTAssertNil(sessions["codex:selfish"]?.tokens)
        XCTAssertNil(sessions["codex:root"]?.input)
        XCTAssertNil(sessions["codex:root"]?.calls)
        XCTAssertNil(sessions["codex:root"]?.started)
        XCTAssertNil(sessions["codex:root"]?.updated)
        XCTAssertEqual(sessions["codex:root"]?.model, "gpt-5")
        XCTAssertNil(sessions["codex:edge"]?.model)
        XCTAssertNil(sessions["codex:root"]?.parent)
        XCTAssertEqual(sessions["codex:edge"]?.parent, "codex:root")
        XCTAssertEqual(sessions["codex:attached"]?.parent, "codex:root")
        XCTAssertNil(sessions["codex:selfish"]?.parent)
    }

    func testMissingStoresAreReportedNotGuessed() throws {
        var (report, sessions) = read()
        XCTAssertFalse(report.available)
        XCTAssertEqual(report.warnings, ["Codex threads not found"])

        try state(thread("a", updated: t))
        (report, sessions) = read()
        XCTAssertTrue(report.available)
        XCTAssertEqual(sessions["codex:a"]?.status, .unknown)
        XCTAssertEqual(sessions["codex:a"]?.reason, "Turn history unavailable")
        XCTAssertEqual(report.warnings, ["Codex turn history not found", "Codex goals not found"])
    }

    func testOlderThreadSchemaStillReads() throws {
        try write("state_5.sqlite", "CREATE TABLE threads(id TEXT, updated_at INTEGER); INSERT INTO threads VALUES('a', \(t));")
        try history(turn("a", 1, "completed", t - 10, t - 5))
        try goals()
        let (report, sessions) = read()
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(sessions["codex:a"]?.status, .finished)
        XCTAssertNil(sessions["codex:a"]?.tokens)
    }
}
