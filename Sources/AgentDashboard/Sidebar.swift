import SwiftUI

struct Sidebar: View {
    @ObservedObject var monitor: Monitor
    private var data: Snapshot { monitor.snapshot }
    @State private var showHealth = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                SignalMark().fill(Color.ember).frame(width: 28, height: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agent Dashboard").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                    Text("Local workspace").font(.system(size: 11)).foregroundStyle(Color.quiet)
                }.lineLimit(1)
            }.frame(height: 34).padding(.horizontal, 9).padding(.top, 24).padding(.bottom, 30)
            ForEach(SectionName.allCases, id: \.self) { tab in
                let count = tab == .attention ? data.attention : tab == .sessions ? data.rows.count : nil
                railButton(tab.rawValue, tab.icon, monitor.filter.section == tab && (tab != .overview || monitor.filter.source == nil), data.connected ? count : nil) {
                    monitor.navigate(Filter(section: tab))
                }
            }
            caption("Sources")
            ForEach(Source.allCases, id: \.self) { source in
                let report = data.reports.first { $0.source == source }
                railButton(source.rawValue, source.symbol, monitor.filter.section == .overview && monitor.filter.source == source && monitor.filter.agent == nil,
                           report?.available == true ? report?.sessions.count : nil, source.tint) {
                    monitor.navigate(Filter(source: source))
                }
            }
            if let report = data.reports.first(where: { $0.source == .hermes && $0.available }) {
                let profiles = report.botRows
                if !profiles.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        caption("OMH bots · \(profiles.count)")
                        Spacer()
                        let running = profiles.filter { $0.working > 0 }.count
                        if running > 0 {
                            Text("\(running) active").font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.sage).padding(.trailing, 10)
                        }
                    }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(profiles, id: \.name) { profile in
                                let agent = profile.name
                                let active = profile.working
                                railButton(monitor.masked ? "Bot \(profile.number)" : agent, active > 0 ? "waveform" : "circle", monitor.filter.section == .overview && monitor.filter.agent == agent,
                                           active > 0 ? active : nil, active > 0 ? .sage : .quiet, active > 0 ? .sage : .quiet) {
                                    monitor.navigate(Filter(source: .hermes, agent: agent))
                                }.help(active > 0 ? "\(active) working" : "No active session observed")
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            Rectangle().fill(Color.line).frame(height: 1).padding(.bottom, 12)
            Button { showHealth.toggle() } label: {
                HStack(spacing: 9) {
                    Circle().fill(monitor.paused || data.partial ? Color.honey : data.connected ? .sage : .quiet).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(monitor.paused ? "Paused" : !data.connected ? (data.reports.isEmpty ? "Connecting…" : "Offline") : data.partial ? "Partial data" : "Live · 5s refresh")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink)
                        Text(data.reports.isEmpty ? "Reading local stores" : "Updated \(data.at.formatted(date: .omitted, time: .standard))")
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.quiet)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(Color.quiet)
                }.padding(.horizontal, 10).padding(.vertical, 5).hoverWash()
            }.buttonStyle(.plain).padding(.bottom, 13).popover(isPresented: $showHealth) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Local sources").font(.system(size: 14, weight: .semibold))
                    ForEach(data.reports, id: \.source) { item in
                        Text(item.source.rawValue).fontWeight(.semibold).foregroundStyle(item.source.tint)
                        Text(item.available ? "\(item.sessions.count) sessions" : "Unavailable").monospacedDigit()
                        ForEach(Array(item.warnings.enumerated()), id: \.offset) { _, warning in
                            Text(monitor.masked ? "Some source data could not be read" : warning).foregroundStyle(Color.honey)
                        }
                    }
                    Text("Read-only · No chat transcripts or network access").font(.system(size: 11)).foregroundStyle(Color.quiet)
                }.foregroundStyle(Color.ink).frame(width: 290, alignment: .leading).padding(20).background(Color.panel)
            }
        }.padding(.horizontal, 12).frame(width: 208).background(Color.rail)
    }
    private func caption(_ title: String) -> some View {
        Text(title).eyebrow().padding(.leading, 10).padding(.top, 24).padding(.bottom, 8)
    }
    private func railButton(_ title: String, _ icon: String, _ selected: Bool, _ count: Int?, _ color: Color = .quiet, _ countColor: Color = .quiet, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 16).font(.system(size: icon == "circle" ? 7 : 12.5)).foregroundStyle(selected ? Color.ember : color)
                Text(title).lineLimit(1).fontWeight(selected ? .medium : .regular).foregroundStyle(selected ? Color.ink : Color.ink.opacity(0.8))
                Spacer(minLength: 1)
                if let count { Text(count.formatted()).font(.system(size: 11, design: .monospaced)).foregroundStyle(countColor) }
            }.padding(.horizontal, 10).frame(height: 33)
                .background {
                    if selected { RoundedRectangle(cornerRadius: 6).fill(Color.ember.opacity(0.1)).padding(.vertical, 1) }
                }
                .overlay(alignment: .leading) {
                    if selected { RoundedRectangle(cornerRadius: 1).fill(Color.ember).frame(width: 2, height: 15) }
                }
                .hoverWash()
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A faint ivory tint under the pointer. Never changes layout; disabled controls stay flat.
private struct HoverWash: ViewModifier {
    let inset: CGFloat
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 6).fill(Color.ink.opacity(over && enabled ? 0.05 : 0)).padding(inset)
        }.contentShape(Rectangle()).onHover { over = $0 }
    }
}

extension View {
    func hoverWash(inset: CGFloat = 1) -> some View { modifier(HoverWash(inset: inset)) }
}
