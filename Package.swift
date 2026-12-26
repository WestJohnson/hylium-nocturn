// swift-tools-version: 5.10
import PackageDescription

let package = Package(name: "AgentDashboard", platforms: [.macOS(.v14)], targets: [
    .executableTarget(name: "AgentDashboard", linkerSettings: [.linkedLibrary("sqlite3")]),
    .testTarget(name: "AgentDashboardTests", dependencies: ["AgentDashboard"])
])
