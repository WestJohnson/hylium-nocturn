#if DEBUG
import SwiftUI
import AppKit

/// Capture the real view hierarchy offscreen. Only masked metadata is eligible for capture.
@MainActor enum RenderQA {
    enum Failure: Error { case noImage, noSessions, filterMismatch }
    static func run(_ destination: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let monitor = Monitor()
        monitor.masked = true
        monitor.snapshot = Monitor.read(home: FileManager.default.homeDirectoryForCurrentUser, now: Date())
        guard !monitor.snapshot.rows.isEmpty else { throw Failure.noSessions }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let frame = NSRect(x: 0, y: 0, width: 1250, height: 790)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Dashboard(monitor: monitor))
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        defer { window.close() }
        func capture(_ name: String, compact: Bool = false) throws {
            precondition(monitor.masked && monitor.filter.search.isEmpty)
            let size = compact ? NSSize(width: 1020, height: 650) : frame.size
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure.noImage }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure.noImage }
            try png.write(to: destination.appendingPathComponent(name + ".png"), options: .atomic)
            print("\(name) \(Int(host.bounds.width))x\(Int(host.bounds.height)) \(png.count) bytes")
        }
        try capture("overview-compact", compact: true)
        try capture("overview")
        // Deliver events directly to this offscreen window. Never use global mouse or event taps.
        func click(x: CGFloat, top: CGFloat) {
            let point = NSPoint(x: x, y: window.contentLayoutRect.height - top)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { window.sendEvent(event) }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        click(x: 382, top: monitor.snapshot.partial ? 345 : 309)
        guard monitor.selection?.id == monitor.matches.first?.id, monitor.selection != nil else { throw Failure.filterMismatch }
        print("Row click: selected first session")
        try capture("detail", compact: true)
        click(x: 120, top: 295)
        guard monitor.selection == nil else { throw Failure.filterMismatch }
        click(x: 83, top: 138)
        guard monitor.filter.section == .sessions else { throw Failure.filterMismatch }
        print("Dismiss and sidebar clicks: closed and navigated")
        monitor.navigate(Filter(section: .sessions, source: .codex))
        guard monitor.selection == nil, monitor.matches.allSatisfy({ $0.source == .codex }) else { throw Failure.filterMismatch }
        try capture("sessions", compact: true)
        click(x: 82, top: 172)
        guard monitor.filter.section == .attention else { throw Failure.filterMismatch }
        guard monitor.matches.allSatisfy({ $0.status.attention }) else { throw Failure.filterMismatch }
        try capture("attention")
        click(x: 1250 - 425, top: 40)
        guard monitor.filter.recentOnly, monitor.matches.allSatisfy({ row in
            guard let when = row.updated ?? row.started else { return false }
            return (0...86400).contains(monitor.snapshot.at.timeIntervalSince(when))
        }) else { throw Failure.filterMismatch }
        try capture("recent-attention", compact: true)
        print("Attention recency filter: last 24 hours")
        click(x: 82, top: 105)
        click(x: 1020 - 425, top: 40)
        guard monitor.filter.status == .working else { throw Failure.filterMismatch }
        click(x: 1020 - 425, top: 40)
        guard monitor.filter.status == nil else { throw Failure.filterMismatch }
        print("Working quick filter: enabled and cleared")
        click(x: 310, top: monitor.snapshot.partial ? 169 : 130)
        guard monitor.filter.status == .working, monitor.matches.allSatisfy({ $0.status == .working }) else { throw Failure.filterMismatch }
        print("Working card click: filtered")
        try capture("working", compact: true)
        click(x: 82, top: 205)
        guard monitor.filter.section == .usage else { throw Failure.filterMismatch }
        let refresh = Task { await monitor.run() }
        let deadline = Date().addingTimeInterval(12)
        while monitor.samples.count < 2 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        refresh.cancel()
        guard monitor.samples.count >= 2, monitor.samples[1].id > monitor.samples[0].id else { throw Failure.filterMismatch }
        print("Usage click and automatic refresh: two consecutive readings")
        try capture("usage", compact: false)
        try capture("usage-compact", compact: true)
        monitor.navigate(Filter())
        // Exercise the real project binding offscreen. Never export names or capture this state.
        if let project = monitor.snapshot.projects(in: Filter()).first?.name {
            monitor.togglePrivacy()
            monitor.filter.project = project
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            guard !monitor.matches.isEmpty, monitor.matches.allSatisfy({ $0.project == project }) else { throw Failure.filterMismatch }
            click(x: 865, top: monitor.snapshot.partial ? 169 : 130)
            guard monitor.filter.section == .usage, monitor.filter.project == project,
                  monitor.matches.allSatisfy({ $0.project == project }) else { throw Failure.filterMismatch }
            monitor.togglePrivacy()
            guard monitor.masked, monitor.filter.project == nil else { throw Failure.filterMismatch }
            print("Project filter: scoped usage and privacy reset")
        }
        monitor.navigate(Filter())
        monitor.snapshot = Snapshot(Source.allCases.map { Report(source: $0, available: false) }, at: Date())
        try capture("unavailable", compact: true)
    }
}
#endif
