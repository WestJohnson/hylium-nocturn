import XCTest
@testable import AgentDashboard

final class OverviewTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    func record(_ id: String, _ status: Activity, _ tokens: Int64? = nil) -> Session {
        Session(id: id, source: .hermes, agent: "Test Agent", task: "Build chart", project: "Demo", model: "test", status: status, reason: "Test", started: date, updated: date, ended: nil, tokens: tokens)
    }
    func testPriorityAndFilters() {
        let s = Snapshot([Report(source: .hermes, sessions: [record("1", .idle), record("2", .blocked), record("3", .working)])], at: date)
        XCTAssertEqual(s.rows.map(\.id), ["3", "2", "1"])
        XCTAssertEqual(s.matching(Filter(section: .attention)).map(\.id), ["2"])
        XCTAssertEqual(s.matching(Filter(source: .codex)).count, 0)
        XCTAssertEqual(s.matching(Filter(status: .working, search: "chart")).count, 1)
        XCTAssertTrue(s.matching(Filter(search: "chart"), privateMode: true).isEmpty)
    }
    func testHistoricalBlockDoesNotObscureRecentWork() {
        let old = Session(id: "old", source: .codex, agent: "Codex", task: nil, project: nil, model: nil,
                          status: .blocked, reason: "Old goal", started: nil, updated: date.addingTimeInterval(-172800), ended: nil)
        let data = Snapshot([Report(source: .codex, sessions: [old]), Report(source: .hermes, sessions: [record("new", .idle)])], at: date)
        XCTAssertEqual(data.rows.first?.id, "new")
        XCTAssertEqual(data.matching(Filter(section: .attention)).first?.id, "old")
    }
    func testRecentAttentionUsesReadingTimeAndKeepsHistory() {
        let old = Session(id: "old", source: .hermes, agent: "A", task: nil, project: "Old", model: nil,
                          status: .blocked, reason: "Old", started: nil, updated: date.addingTimeInterval(-86401), ended: nil)
        let missing = Session(id: "missing", source: .hermes, agent: "A", task: nil, project: nil, model: nil,
                              status: .stale, reason: "Missing", started: nil, updated: nil, ended: nil)
        let data = Snapshot([Report(source: .hermes, sessions: [old, missing, record("recent", .error), record("ok", .working)])], at: date)
        XCTAssertEqual(data.matching(Filter(section: .attention)).count, 3)
        XCTAssertEqual(data.matching(Filter(section: .attention, recentOnly: true)).map(\.id), ["recent"])
        XCTAssertEqual(data.matching(Filter(section: .attention, status: .blocked, recentOnly: true)).count, 0)
    }
    func testProjectMatchesExactlyAndRanksWorkingFirst() {
        let extra = Session(id: "x", source: .codex, agent: "A", task: nil, project: "A Demo", model: nil,
                            status: .idle, reason: "Idle", started: nil, updated: date, ended: nil)
        let data = Snapshot([Report(source: .hermes, sessions: [record("a", .working), record("b", .idle)]),
                             Report(source: .codex, sessions: [extra])], at: date)
        XCTAssertEqual(data.projects(in: Filter()).map(\.name), ["Demo", "A Demo"])
        XCTAssertEqual(data.projects(in: Filter(source: .codex)).map(\.name), ["A Demo"])
        XCTAssertEqual(data.matching(Filter(project: "Demo")).count, 2)
        XCTAssertEqual(data.matching(Filter(status: .working, project: "Demo")).map(\.id), ["a"])
        XCTAssertEqual(data.matching(Filter(project: "Demo"), privateMode: true).count, 3)
    }
    @MainActor func testWorkShortcutAndPrivacy() {
        let monitor = Monitor()
        monitor.filter = Filter(section: .attention, source: .hermes, status: .blocked, project: "Demo", recentOnly: true)
        monitor.toggleWorking()
        XCTAssertEqual(monitor.filter, Filter(source: .hermes, status: .working, project: "Demo"))
        monitor.toggleWorking()
        XCTAssertNil(monitor.filter.status)
        monitor.togglePrivacy()
        XCTAssertNil(monitor.filter.project)
    }
    func testActiveBotsComeFirstWithoutRenumbering() {
        let report = Report(source: .hermes, sessions: [record("a", .working), record("b", .working)], agents: ["A", "Test Agent", "D"])
        let sorted = report.botRows
        XCTAssertEqual(sorted.map(\.name), ["Test Agent", "A", "D"])
        XCTAssertEqual(sorted.map(\.number), [3, 1, 2])
        XCTAssertEqual(sorted.map(\.working), [2, 0, 0])
    }
    func testUnknownIsNotZero() {
        XCTAssertNil(Usage([record("a", .idle)]).total)
        let usage = Usage([record("a", .idle), record("b", .finished, 0)])
        XCTAssertEqual(usage.total, 0); XCTAssertEqual(usage.known, 1)
        XCTAssertNil(Usage([record("a", .idle, .max), record("b", .idle, 1)]).total)
    }
    func testCountersDoNotBackfillOrSubtract() {
        let a = [record("a", .working, 10), record("b", .idle, 20)]
        let b = [record("a", .working, 14), record("b", .idle, 1), record("c", .working, 99)]
        XCTAssertEqual(Usage.delta(a, b), 4); XCTAssertNil(Usage.delta([], b))
        XCTAssertEqual(Usage.delta(b, b), 0)
    }
    func testLocalProtection() throws {
        for value in ["token=example", "api key:example", "https://example.com", "sk-example", "mail@example.com", "x\u{202e}xyz", "x\ny"] { XCTAssertNil(Safe.label(value)) }
        XCTAssertEqual(Safe.project("/tmp/Example"), "Example")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try Database(path)); XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }
}
