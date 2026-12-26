import SwiftUI
import AppKit

@main enum Entry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst().first == "--check" {
            let start = Date()
            let data = Monitor.read(home: FileManager.default.homeDirectoryForCurrentUser, now: start)
            for report in data.reports {
                let usage = Usage(report.sessions)
                print("\(report.source.rawValue) available=\(report.available) agentLabels=\(report.agents.count) sessions=\(report.sessions.count) known=\(usage.known) tokens=\(usage.total.map(String.init) ?? "unavailable") warnings=\(report.warnings.count)")
                print(Activity.allCases.map { state in "\(state.rawValue)=\(report.sessions.filter { $0.status == state }.count)" }.joined(separator: " "))
            }
            print("Read in \(Int(Date().timeIntervalSince(start)*1000)) ms")
            exit(data.connected ? 0 : 1)
        }
        #if DEBUG
        if arguments.count == 3 && arguments[1] == "--render-qa" {
            do { try RenderQA.run(URL(fileURLWithPath: arguments[2], isDirectory: true)) }
            catch { print("Render failed: \(error)"); exit(1) }
            return
        }
        #endif
        DashboardApp.main()
    }
}

struct DashboardApp: App {
    @StateObject private var monitor = Monitor()
    var body: some Scene {
        Window("Agent Dashboard", id: "dashboard") {
            Dashboard(monitor: monitor).task { await monitor.run() }
        }.defaultSize(width: 1250, height: 790).windowResizability(.contentMinSize)
    }
}
