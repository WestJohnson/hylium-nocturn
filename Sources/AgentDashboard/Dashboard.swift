import SwiftUI

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    @FocusState private var searching: Bool
    private var filter: Filter { monitor.filter }
    private var data: Snapshot { monitor.snapshot }
    private var available: Bool {
        data.reports.contains { $0.available && (filter.source == nil || $0.source == filter.source) }
    }
    private var title: String {
        if filter.section == .overview { return monitor.displayAgent ?? filter.source?.rawValue ?? "Overview" }
        if filter.section == .usage, let scope = filter.project ?? monitor.displayAgent ?? filter.source?.rawValue { return "Token usage · " + scope }
        return filter.section.rawValue
    }
    var body: some View {
        let matches = monitor.matches
        HStack(spacing: 0) {
            Sidebar(monitor: monitor)
            Color.line.frame(width: 1)
            VStack(alignment: .leading, spacing: 20) {
                header
                if data.reports.isEmpty {
                    ProgressView("Reading local sessions…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if data.partial {
                        Label("Some telemetry is unavailable. See source details in the sidebar.", systemImage: "exclamationmark.triangle").foregroundStyle(Color.honey)
                    }
                    if filter.section == .usage {
                        UsageView(monitor: monitor, rows: matches)
                    } else {
                        if filter.section == .overview {
                            Summary(monitor: monitor, rows: data.matching(filter.scope), available: available)
                        }
                        VStack(spacing: 12) {
                            controls(matches.count)
                            SessionList(monitor: monitor, rows: matches, available: available)
                        }
                    }
                }
            }.padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 22).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Color.canvas).disabled(monitor.selection != nil).accessibilityHidden(monitor.selection != nil)
        .overlay(alignment: .trailing) {
            if let row = monitor.selection {
                ZStack(alignment: .trailing) {
                    Color.black.opacity(0.4).onTapGesture { monitor.selected = nil }
                    Inspector(monitor: monitor, row: row)
                }
            }
        }.font(.system(size: 13)).foregroundStyle(Color.ink).tint(.ember).preferredColorScheme(.dark).environment(\.colorScheme, .dark)
            .frame(minWidth: 1020, minHeight: 650)
    }
    private var header: some View {
        HStack(spacing: 9) {
            Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.6).lineLimit(1)
            Spacer()
            if filter.section == .attention {
                quickFilter("Last 24h", icon: "clock", selected: filter.recentOnly) {
                    monitor.filter.recentOnly.toggle()
                }.help("Only show attention items with activity in the last 24 hours")
            } else if filter.section != .usage {
                quickFilter("Working", icon: "waveform", selected: filter.status == .working) {
                    monitor.toggleWorking()
                }.help("Toggle working sessions · ⌘L").keyboardShortcut("l")
            }
            if filter.section != .usage {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.quiet)
                    TextField(monitor.masked ? "Search model or status" : "Search sessions", text: $monitor.filter.search).textFieldStyle(.plain).focused($searching)
                    if !filter.search.isEmpty {
                        Button { monitor.filter.search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    } else {
                        Button("⌘F") { searching = true }.buttonStyle(.plain).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.quiet).keyboardShortcut("f")
                    }
                }.padding(.horizontal, 10).frame(width: 222, height: 32).panelStyle(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(searching ? Color.focusRing : .clear))
            }
            ToolIcon(symbol: monitor.masked ? "eye.slash.fill" : "eye", label: monitor.masked ? "Reveal labels" : "Hide sensitive labels") { monitor.togglePrivacy() }
            ToolIcon(symbol: monitor.paused ? "play.fill" : "pause.fill", label: monitor.paused ? "Resume refresh" : "Pause refresh") { monitor.paused.toggle() }
            ToolIcon(symbol: "arrow.clockwise", label: "Refresh now") { Task { await monitor.refresh() } }.disabled(monitor.loading).keyboardShortcut("r")
        }
    }
    private func quickFilter(_ label: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon).font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.ember : Color.quiet)
                .frame(width: 100, height: 32)
                .background(selected ? Color.ember.opacity(0.14) : Color.panel, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func controls(_ count: Int) -> some View {
        HStack(spacing: 12) {
            Text(filter.section == .overview ? "Workload" : "Session history").font(.system(size: 16, weight: .semibold))
            Text(available ? count.formatted() : "—").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.quiet)
            Spacer()
            if filter != Filter(section: filter.section) {
                Button("Reset") { monitor.navigate(Filter(section: filter.section)) }.buttonStyle(.plain).foregroundStyle(Color.ember)
            }
            if !monitor.masked { ProjectPicker(monitor: monitor) }
            if filter.agent == nil {
                filterMenu("Source", value: filter.source?.rawValue ?? "All sources", width: 132) {
                    Picker("Source", selection: $monitor.filter.source) {
                        Text("All sources").tag(nil as Source?)
                        ForEach(Source.allCases, id: \.self) { source in Text(source.rawValue).tag(Optional(source)) }
                    }.labelsHidden()
                }
            }
            filterMenu("Status", value: filter.status?.rawValue ?? "All states", width: 114) {
                Picker("Status", selection: $monitor.filter.status) {
                    Text("All states").tag(nil as Activity?)
                    ForEach(Activity.allCases.filter { filter.section != .attention || $0.attention }, id: \.self) { state in Text(state.rawValue).tag(Optional(state)) }
                }.labelsHidden()
            }
        }
    }
    private func filterMenu<Content: View>(_ title: String, value: String, width: CGFloat,
                                           @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) { Text(value) }
            .menuStyle(.borderlessButton).menuIndicator(.visible).tint(Color.ink)
            .frame(width: width - 18, height: 26).padding(.horizontal, 9).panelStyle(6)
            .accessibilityLabel(title).accessibilityValue(value)
    }
}
