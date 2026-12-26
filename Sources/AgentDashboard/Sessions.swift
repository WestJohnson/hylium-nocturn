import SwiftUI

struct SessionList: View {
    @ObservedObject var monitor: Monitor
    let rows: [Session]
    let available: Bool
    private var emptyTitle: String {
        if !available { return "No local reading" }
        switch monitor.filter {
        case Filter(section: .attention): return "Nothing needs attention"
        case Filter(section: .attention, recentOnly: true): return "No issues in the last 24 hours"
        case Filter(status: .working): return "No sessions working right now"
        default: return "No matching sessions"
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Agent & task").frame(maxWidth: .infinity, alignment: .leading)
                Text("Project & model").frame(width: 156, alignment: .leading)
                Text("Status").frame(width: 100, alignment: .leading)
                Text("Time").frame(width: 78, alignment: .trailing)
                Text("Tokens").frame(width: 73, alignment: .trailing)
                Color.clear.frame(width: 10, height: 1)
            }.eyebrow().padding(.horizontal, 18).frame(height: 34).background(Color.panel)
            Color.line.frame(height: 1)
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: available ? "rectangle.stack" : "externaldrive.badge.questionmark").font(.largeTitle).foregroundStyle(Color.quiet)
                    Text(emptyTitle).font(.headline)
                    if available {
                        if monitor.filter.section == .attention && monitor.filter.recentOnly {
                            Button("Include older activity") { monitor.filter.recentOnly = false }
                        } else {
                            Button("Show all sessions") { monitor.navigate(Filter(section: .sessions)) }
                        }
                    } else {
                        Text("Check source details at the bottom of the sidebar.").foregroundStyle(Color.quiet)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            SessionLine(row: row, masked: monitor.masked, at: monitor.snapshot.at) { monitor.selected = row.id }
                            Color.line.opacity(0.66).frame(height: 1).padding(.horizontal, 18)
                        }
                    }
                }.id(monitor.filter)
            }
        }.background(Color.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line))
    }
}

private struct SessionLine: View {
    let row: Session
    let masked: Bool
    let at: Date
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HStack(spacing: 11) {
                    Image(systemName: row.source.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(row.status == .working ? row.source.tint : Color.quiet)
                        .frame(width: 24, height: 30)
                        .accessibilityLabel(row.source.rawValue)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(masked ? row.source.rawValue : row.agent).font(.system(size: 13, weight: .semibold))
                        Text(masked ? row.reason : (row.task ?? row.reason)).foregroundStyle(Color.quiet).font(.system(size: 12))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
                    Text(masked ? "Hidden" : row.project ?? "—")
                    Text(row.model ?? "—").font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.quiet)
                }.frame(width: 156, alignment: .leading)
                StatusTag(activity: row.status).frame(width: 100, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    let active = row.status == .working
                    Text(Format.span(since: active ? row.turnStarted ?? row.started : row.updated, until: at)).monospacedDigit()
                    Text(active ? (row.turnStarted != nil ? "elapsed" : "session") : "last seen").font(.system(size: 10)).foregroundStyle(Color.quiet)
                }.frame(width: 78, alignment: .trailing)
                Text(Format.tokens(row.tokens)).font(.system(size: 12, weight: .medium, design: .monospaced)).frame(width: 73, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(over ? Color.ember : Color.quiet.opacity(0.58)).frame(width: 10)
            }.lineLimit(1).padding(.horizontal, 18).frame(height: 62).contentShape(Rectangle())
                .background(over ? Color.ink.opacity(0.06) : row.status == .working ? Color.ember.opacity(0.045) : .clear)
                .overlay(alignment: .leading) {
                    if row.status == .working { Color.sage.frame(width: 2, height: 34) }
                }
        }.buttonStyle(.plain).onHover { over = $0 }
    }
}

struct Inspector: View {
    @ObservedObject var monitor: Monitor
    let row: Session
    var body: some View {
        let masked = monitor.masked
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(row.source.rawValue, systemImage: row.source.symbol).foregroundStyle(row.source.tint).fontWeight(.semibold)
                Spacer()
                ToolIcon(symbol: "xmark", label: "Close details") { monitor.selected = nil }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text(masked ? "Private session" : row.task ?? "Session details").font(.system(size: 22, weight: .semibold)).tracking(-0.4).fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        StatusTag(activity: row.status).fixedSize()
                        Text(row.reason).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                    Color.line.frame(height: 1)
                    Text("Session").eyebrow()
                    field("Agent", masked ? "Hidden" : row.agent)
                    if !masked, let project = row.project {
                        Button { monitor.navigate(Filter(project: project)) } label: {
                            HStack {
                                Text("Project").foregroundStyle(Color.quiet)
                                Spacer()
                                Text(project).multilineTextAlignment(.trailing)
                                Image(systemName: "arrow.up.right").font(.caption)
                            }.foregroundStyle(Color.ember).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Show sessions in this project")
                    } else {
                        field("Project", masked ? "Hidden" : nil)
                    }
                    field("Model", row.model)
                    if !masked { field("Session", row.id) }
                    Color.line.frame(height: 1)
                    Text("Timeline").eyebrow()
                    field("Started", stamp(row.started))
                    field("Last activity", stamp(row.updated))
                    if row.ended != nil { field(row.source == .codex ? "Turn ended" : "Ended", stamp(row.ended)) }
                    if row.status == .working { field(row.turnStarted == nil ? "Session age" : "Turn elapsed", Format.span(since: row.turnStarted ?? row.started, until: monitor.snapshot.at)) }
                    Color.line.frame(height: 1)
                    Text("Usage").eyebrow()
                    field("Total tokens", row.tokens?.formatted())
                    field("Input", row.input?.formatted())
                    field("Output", row.output?.formatted())
                    field("API calls", row.calls?.formatted())
                    let related = monitor.snapshot.rows.filter { $0.id == row.parent || $0.parent == row.id }
                    if !related.isEmpty {
                        Color.line.frame(height: 1)
                        Text("Related sessions").eyebrow()
                        ForEach(related) { other in
                            Button { monitor.selected = other.id } label: {
                                HStack {
                                    Text(other.id == row.parent ? "Parent" : "Child").foregroundStyle(Color.quiet)
                                    Text(masked ? other.source.rawValue : other.task ?? other.agent).lineLimit(1)
                                    Spacer(); Image(systemName: "arrow.right")
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                    Text("—  Not provided by this source").font(.caption).foregroundStyle(Color.quiet)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(row.id)
        }.padding(24).frame(width: 394).background(Color.panel).shadow(color: .black.opacity(0.35), radius: 30)
    }
    private func stamp(_ date: Date?) -> String? { date?.formatted(date: .abbreviated, time: .standard) }
    private func field(_ name: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Color.quiet)
            Spacer(minLength: 20)
            Text(value ?? "—").monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
