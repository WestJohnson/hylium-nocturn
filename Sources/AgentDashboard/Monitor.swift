import SwiftUI

struct Sample: Identifiable {
    let id: Date
    let tokens: Int64?
}

@MainActor final class Monitor: ObservableObject {
    @Published var snapshot = Snapshot([], at: .distantPast)
    @Published var loading = false
    @Published var paused = false
    @Published var filter = Filter()
    @Published var selected: String?
    @Published var masked = false
    @Published private(set) var samples = [Sample]()
    var matches: [Session] { snapshot.matching(filter, privateMode: masked) }
    var selection: Session? { snapshot.rows.first { $0.id == selected } }

    nonisolated static func read(home: URL, now: Date) -> Snapshot {
        Snapshot([Hermes.read(home: home, now: now), Codex.read(home: home, now: now)], at: now)
    }
    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let fresh = await Task.detached(priority: .utility) {
            Self.read(home: FileManager.default.homeDirectoryForCurrentUser, now: Date())
        }.value
        accept(fresh)
    }
    func accept(_ fresh: Snapshot) {
        if !snapshot.reports.isEmpty {
            samples.append(Sample(id: fresh.at, tokens: Usage.delta(snapshot.rows, fresh.rows)))
            samples = Array(samples.suffix(60))
        }
        snapshot = fresh
        if selection == nil { selected = nil }
    }
    func run() async {
        while !Task.isCancelled {
            if !paused { await refresh() }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }
    func navigate(_ next: Filter) {
        selected = nil
        filter = next
    }
    var displayAgent: String? {
        guard let agent = filter.agent else { return nil }
        return masked ? "Private bot" : agent
    }
    func toggleWorking() {
        var next = filter
        if next.section == .attention || next.section == .usage { next = next.scope }
        next.status = next.status == .working ? nil : .working
        navigate(next)
    }
    func togglePrivacy() {
        masked.toggle()
        filter.search = ""
        filter.agent = nil
        filter.project = nil
    }
}
