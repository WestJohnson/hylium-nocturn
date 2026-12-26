import SwiftUI

struct ProjectPicker: View {
    @ObservedObject var monitor: Monitor
    @State private var showing = false
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 11))
                Text(monitor.filter.project ?? "All projects").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9))
            }.foregroundStyle(monitor.filter.project == nil ? Color.ink : .ember)
                .padding(.horizontal, 9).frame(width: 142, height: 26).panelStyle(6)
        }.buttonStyle(.plain).help("Filter by project · ⌘P").keyboardShortcut("p")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                if !monitor.masked { menu }
            }
            .onChange(of: showing) { _, open in if !open { query = "" } }
    }

    private var menu: some View {
        let choices = monitor.snapshot.projects(in: monitor.filter).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Find a project", text: $query).focused($focused).textFieldStyle(.roundedBorder)
                .onSubmit { if let first = choices.first { select(first.name) } }
            option(nil)
            Color.line.frame(height: 1)
            if choices.isEmpty {
                Text("No matching projects").foregroundStyle(Color.quiet).padding(8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(choices, id: \.name) { project in option(project) }
                    }
                }.frame(height: min(CGFloat(choices.count) * 31, 276)).id(query)
            }
        }.padding(12).frame(width: 300).background(Color.panel).onAppear { focused = true }
    }
    private func select(_ project: String?) {
        monitor.filter.project = project
        showing = false
    }
    private func option(_ project: ProjectCount?) -> some View {
        Button { select(project?.name) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(monitor.filter.project == project?.name ? 1 : 0)
                    .foregroundStyle(Color.ember)
                Text(project?.name ?? "All projects").lineLimit(1).truncationMode(.middle)
                Spacer()
                if let project {
                    if project.working > 0 {
                        Label("\(project.working)", systemImage: "waveform").foregroundStyle(Color.sage)
                            .accessibilityLabel("\(project.working) working")
                    }
                    Text(project.total.formatted()).foregroundStyle(Color.quiet).monospacedDigit()
                }
            }.padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).help(project?.name ?? "All projects")
    }
}
