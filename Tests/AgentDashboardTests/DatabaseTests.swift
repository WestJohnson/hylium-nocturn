import XCTest
import SQLite3
@testable import AgentDashboard

final class DatabaseTests: XCTestCase {
    func testOnlyReadQueriesAndNoNewFiles() throws {
        let fm = FileManager.default
        let temp = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(temp) }
        let directory = URL(fileURLWithPath: String(cString: temp), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE events(n INTEGER); INSERT INTO events VALUES (9);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        let initial = try Data(contentsOf: file)
        let source = try Database(file)
        XCTAssertThrowsError(try source.query("DELETE FROM events") { _ in })
        var observed: Int64?
        try source.query("SELECT n FROM events") { observed = $0.int("n") }
        XCTAssertEqual(observed, 9)
        XCTAssertEqual(try Data(contentsOf: file), initial)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["fixture.db"])
        let alias = directory.appendingPathComponent("link.db")
        try fm.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try Database(alias))
    }
}
