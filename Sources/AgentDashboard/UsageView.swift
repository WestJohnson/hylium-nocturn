import SwiftUI

struct Cohort: Identifiable {
    let id: Date
    let usage: Usage
    let count: Int
    static func days(_ n: Int, through end: Date, rows: [Session]) -> [Cohort] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: end)
        let dated = rows.compactMap { row in row.started.map { (calendar.startOfDay(for: $0), row) } }
        let grouped = Dictionary(grouping: dated, by: { $0.0 })
        return (0..<n).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let group = (grouped[day] ?? []).map { $0.1 }
            return Cohort(id: day, usage: Usage(group), count: group.count)
        }
    }
}

struct Bars: View {
    let values: [Int64?]
    let labels: [String]
    var gap: CGFloat = 4
    var capacity: Int? = nil
    @State private var hovered: Int?
    var body: some View {
        let peak = max(1, values.compactMap { $0 }.max() ?? 1)
        GeometryReader { box in
            HStack(alignment: .bottom, spacing: gap) {
                if let capacity, capacity > values.count {
                    // Keep the live chart on a fixed timeline. Empty space is not a zero reading.
                    let pitch = (box.size.width + gap) / CGFloat(capacity)
                    Color.clear.frame(width: max(0, pitch * CGFloat(capacity - values.count) - gap))
                        .accessibilityHidden(true)
                }
                ForEach(values.indices, id: \.self) { i in
                    let value = values[i]
                    let fraction = Double(value ?? 0) / Double(peak)
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.ink.opacity(hovered == i ? 0.09 : 0.045))
                        if value != nil {
                            RoundedRectangle(cornerRadius: 2).fill(hovered == i ? Color.sand : Color.copper)
                                .frame(height: max(1, fraction * box.size.height))
                        }
                    }.contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hovered = i } else if hovered == i { hovered = nil }
                        }
                        .help(labels[i]).accessibilityLabel(labels[i])
                }
            }
        }
    }
}

struct Summary: View {
    @ObservedObject var monitor: Monitor
    let rows: [Session]
    let available: Bool
    var body: some View {
        let working = rows.filter { $0.status == .working }
        let projects = Set(working.compactMap(\.project))
        let needs = rows.filter { $0.status.attention }
        let blocked = needs.filter { $0.status == .blocked }.count
        let errors = needs.filter { $0.status == .error }.count
        let usage = Usage(rows)
        let days = Cohort.days(14, through: monitor.snapshot.at, rows: rows)
        HStack(spacing: 0) {
            metric("Working", "waveform", .sage, working.count, projects.isEmpty ? "Active sessions" : "\(projects.count) known project\(projects.count == 1 ? "" : "s")") {
                monitor.filter.status = .working
            }
            StripRule()
            metric("Needs attention", "exclamationmark.circle", .honey, needs.count, "\(blocked) blocked · \(errors) error\(errors == 1 ? "" : "s") · \(needs.filter { $0.status == .stale }.count) stale") {
                var filter = monitor.filter; filter.section = .attention; filter.status = nil; monitor.navigate(filter)
            }
            StripRule()
            Button {
                var scope = monitor.filter.scope
                scope.section = .usage
                monitor.navigate(scope)
            } label: {
                cell("Reported tokens", "chart.bar.fill", .ember, "Lifetime · bars by start date, 14d") {
                    HStack(spacing: 14) {
                        // Fixed slot, so a changing total never resizes the bars.
                        figure(Format.tokens(usage.total)).minimumScaleFactor(0.7).frame(width: 100, alignment: .leading)
                        Bars(values: days.map { $0.usage.total }, labels: days.map(\.tooltip), gap: 3).frame(height: 32)
                    }
                }
            }.buttonStyle(.plain).disabled(!available).help("Totals from \(usage.known) of \(rows.count) sessions. Bars group lifetime tokens by session start, not daily spend.")
        }.lineLimit(1).frame(height: 108).panelStyle(10)
    }
    private func metric(_ title: String, _ icon: String, _ tint: Color, _ count: Int, _ note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            cell(title, icon, tint, available ? note : "No reading") {
                figure(available ? count.formatted() : "—")
            }
        }.buttonStyle(.plain).disabled(!available)
    }
    private func figure(_ text: String) -> some View {
        Text(text).font(.system(size: 30, weight: .semibold)).tracking(-0.5).monospacedDigit().foregroundStyle(Color.ink)
    }
    private func cell<Figure: View>(_ title: String, _ icon: String, _ tint: Color, _ note: String, @ViewBuilder figure: () -> Figure) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink.opacity(0.85))
            }.frame(height: 16)
            figure().frame(height: 36).padding(.vertical, 6)
            Text(note).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.quiet).frame(height: 14)
        }.padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).hoverWash(inset: 4)
    }
}

/// Hairline between neighbouring cells of one continuous strip.
private struct StripRule: View {
    var body: some View { Rectangle().fill(Color.line).frame(width: 1).padding(.vertical, 16) }
}

extension Cohort {
    var tooltip: String {
        "\(id.formatted(date: .abbreviated, time: .omitted)) · \(usage.total?.formatted() ?? "—") tokens · \(usage.known)/\(count) reporting"
    }
}

struct UsageView: View {
    @ObservedObject var monitor: Monitor
    let rows: [Session]
    var body: some View {
        let usage = Usage(rows)
        let days = Cohort.days(14, through: monitor.snapshot.at, rows: rows)
        let sources = Source.allCases.filter { monitor.filter.source == nil || monitor.filter.source == $0 }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    heading("Lifetime tokens by session start")
                    Text(usage.total?.formatted() ?? "—").font(.system(size: 32, weight: .semibold)).tracking(-0.6).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.top, 8)
                    Text("\(usage.known) of \(rows.count) sessions reporting · All start dates").font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(Color.quiet).padding(.top, 4)
                    Bars(values: days.map { $0.usage.total }, labels: days.map(\.tooltip)).frame(height: 124).padding(.top, 22)
                    Rectangle().fill(Color.line).frame(height: 1).padding(.top, 4)
                    HStack(spacing: 4) {
                        ForEach(days) { day in
                            Text(day.id.formatted(.dateTime.day())).font(.system(size: 11, design: .monospaced)).frame(maxWidth: .infinity)
                        }
                    }.foregroundStyle(Color.quiet).padding(.top, 7)
                    note("Last 14 start dates. Bars show each group’s lifetime total, not tokens spent that day. Hover for exact counts.").padding(.top, 14)
                }.padding(20).panelStyle(10)
                HStack(spacing: 0) {
                    ForEach(sources, id: \.self) { source in
                        let value = Usage(rows.filter { $0.source == source })
                        if source != sources.first { StripRule() }
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 7) {
                                Image(systemName: source.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(source.tint)
                                Text(source.rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink.opacity(0.85))
                            }
                            Text(value.total?.formatted() ?? "—").font(.system(size: 20, weight: .semibold)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(source == .hermes ? "Input + output" : "Thread counter").font(.system(size: 11)).foregroundStyle(Color.quiet)
                        }.padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.fixedSize(horizontal: false, vertical: true).panelStyle(10)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        heading("Live changes · All sources")
                        Spacer()
                        if let sample = monitor.samples.last {
                            Text(sample.tokens.map { "+\($0.formatted()) since refresh" } ?? "No comparison")
                                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                .foregroundStyle(sample.tokens == nil ? Color.quiet : Color.ember)
                        }
                    }
                    // Both states share one height, so the first reading does not push content down.
                    Group {
                        if monitor.samples.contains(where: { $0.tokens != nil }) {
                            Bars(values: monitor.samples.map(\.tokens), labels: monitor.samples.map { "\($0.id.formatted(date: .omitted, time: .standard)) · \($0.tokens?.formatted() ?? "—")" }, capacity: 60)
                        } else {
                            Text("Waiting for comparable readings…").foregroundStyle(Color.quiet).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                    }.frame(height: 68)
                    note("Increases between refreshes for matching sessions only. New sessions and counter resets are excluded. Last 60 readings held in memory.")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20).panelStyle(10)
                Text("Source counters can differ in how they account for cached context. These are not billing figures. A dash means unavailable.")
                    .font(.system(size: 12)).foregroundStyle(Color.quiet).padding(.horizontal, 2)
            }.foregroundStyle(Color.ink).padding(.bottom, 22)
        }
    }
    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 14, weight: .semibold))
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Color.quiet)
    }
}
