import SwiftUI
import StewardCore

struct ReadingStyle {
    enum Palette: String, CaseIterable { case system = "System", graphite = "Graphite", paper = "Paper" }
    var size: CGFloat = 16
    var width: CGFloat = 700
    var mono: CGFloat = 13
    var palette = Palette.system
}

struct Workspace: View {
    @Binding var desk: Desk
    let searchRequest: Int
    let composeRequest: Int
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var style = ReadingStyle()
    @AppStorage("sample.reading.mode") private var savedMode: Mode = .chat
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar.navigationSplitViewColumnWidth(min: 192, ideal: 220, max: 260)
        } detail: {
            Reader(session: $desk.sessions[desk.selected], style: style, composeRequest: composeRequest)
                .id(desk.sessions[desk.selected].id)
                .navigationTitle(desk.sessions[desk.selected].title)
                .navigationSubtitle(desk.sessions[desk.selected].origin.subtitle)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("Presentation", selection: $desk.sessions[desk.selected].mode) {
                            ForEach(Mode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                        .help("Chat ⌘1   Terminal ⌘2   Split ⌘3")
                    }
                    ToolbarItem(placement: .primaryAction) { AppearanceMenu(style: $style) }
                }
        }
        .onAppear { desk.openWorkspace(preferred: savedMode) }
        .onDisappear { desk.leaveWorkspace() }
        // Observe actual mode edits (including commands), not the selected
        // row's current value. A sidebar visit is not a preference change.
        .onChange(of: desk.sessions.map(\.mode)) { previous, current in
            let index = desk.selected
            if previous.indices.contains(index), previous[index] != current[index] { savedMode = current[index] }
        }
        // The invented run is independent of the selected sidebar row. It
        // does not survive quitting the app or contact any remote manager.
        .task(id: desk.needsTick) {
            while desk.needsTick {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                desk.advanceLab()
            }
        }
        .onChange(of: searchRequest) {
            columns = .all
            searching = true
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Brand().frame(width: 30, height: 30)
                Text("Steward").font(.system(size: 18, weight: .semibold, design: .rounded))
            }.padding(.top, 12).padding(.horizontal, 16)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a session", text: $query).textFieldStyle(.plain).focused($searching)
                    .onSubmit {
                        if let match = desk.sessions.firstIndex(where: { $0.matches(query) }) { desk.select(match) }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                } else {
                    Text("⌘F").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(7).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12)
            List(selection: Binding<Int?>(get: { desk.selected }, set: { if let i = $0 { desk.select(i) } })) {
                ForEach(Origin.allCases, id: \.self) { group in
                    let matches = desk.sessions.indices.filter {
                        desk.sessions[$0].origin == group && desk.sessions[$0].matches(query)
                    }
                    if !matches.isEmpty {
                        Section(group.rawValue) {
                            ForEach(matches, id: \.self) { index in
                                let session = desk.sessions[index]
                                HStack {
                                    Label(session.title, systemImage: session.symbol).lineLimit(1)
                                    Spacer(minLength: 2)
                                    if !session.draft.isEmpty {
                                        Image(systemName: "pencil").accessibilityLabel("Unsent draft")
                                    }
                                }.padding(.vertical, 4).tag(index)
                            }
                        }
                    }
                }
                if !desk.sessions.contains(where: { $0.matches(query) }) {
                    Text("No matching sessions").foregroundStyle(.secondary)
                }
            }.listStyle(.sidebar)
            Divider()
            if desk.labUnavailable { Text("Development lab unavailable").padding(.horizontal) }
            Label("Fictional sessions", systemImage: "lock").font(.callout)
                .foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 16)
        }
    }
}

private struct AppearanceMenu: View {
    @Binding var style: ReadingStyle
    var body: some View {
        Menu {
            Picker("Chat text", selection: $style.size) {
                ForEach([14, 16, 18, 20], id: \.self) { Text("\($0) pt").tag(CGFloat($0)) }
            }
            Picker("Reading width", selection: $style.width) {
                Text("Narrow").tag(CGFloat(560))
                Text("Standard").tag(CGFloat(700))
                Text("Wide").tag(CGFloat(860))
            }
            Divider()
            Picker("Terminal theme", selection: $style.palette) {
                ForEach(ReadingStyle.Palette.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Terminal text", selection: $style.mono) {
                ForEach([11, 13, 15, 17], id: \.self) { Text("\($0) pt").tag(CGFloat($0)) }
            }
        } label: { Label("Appearance", systemImage: "textformat.size") }
        .help("Reading width, fonts and terminal theme")
    }
}
