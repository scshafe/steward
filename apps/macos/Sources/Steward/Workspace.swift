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
        #if READING_STUDY
        if let store = UserDefaults(suiteName: "Steward.FictionalPerformance") {
            NativeReadingStudy().defaultAppStorage(store)
        } else {
            Text("Fictional study preferences unavailable")
        }
        #else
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
        #endif
    }

    private var sidebar: some View {
        let results = desk.sessions.indices.filter { desk.sessions[$0].matches(query) }
        return VStack(alignment: .leading, spacing: 12) {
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
                    let matches = results.filter { desk.sessions[$0].origin == group }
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
                if results.isEmpty {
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

#if READING_STUDY
// Compile-time opt-in, fictional workspace only. No transport, submission,
// automatic background loop, draft store or logged message contents.
private struct NativeReadingStudy: View {
    private static let initial = ReadingWorkload.sizes.first { size in
        CommandLine.arguments.contains("--reading-size=\(size)")
    } ?? 100
    @State private var run = ReadingWorkload.Run(rebuild: CommandLine.arguments.contains("--reading-rebuild"))
    @State private var reader = UUID()
    @State private var mode = Mode.chat
    @State private var anchor: Int?
    @State private var following = true
    @State private var draft = ""
    @State private var progress = ""
    @State private var streaming = false
    @State private var reconnecting = false
    @State private var replayEnd = 0
    @FocusState private var typing: Bool

    private let clock = ContinuousClock()
    private var busy: Bool { streaming || reconnecting }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Fictional · \(run.count)").monospacedDigit()
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button("Append") {
                    let before = run.projectionTime
                    run.advance(to: run.count + 1)
                    print("study append n=\(run.count) projection=\(run.projectionTime - before)")
                }.disabled(run.feed == nil || busy)
                Button("Stream") { streaming = true }.disabled(run.feed == nil || busy)
                Button(run.feed == nil ? "Reconnect" : "Disconnect") {
                    if run.feed == nil { reconnecting = true }
                    else {
                        replayEnd = run.count
                        reader = UUID()
                        run.withdraw()
                    }
                }.disabled(busy)
            }.padding(10)
            Divider()
            surface
        }
        .onAppear {
            guard replayEnd == 0 else { return }
            let start = clock.now
            replayEnd = Self.initial
            run.advance(to: Self.initial)
            print("study load n=\(run.count) rebuild=\(run.rebuild) projection=\(run.projectionTime) includingFixture=\(start.duration(to: clock.now))")
            typing = true
        }
        .task(id: streaming) {
            guard streaming else { return }
            for tick in 1...60 {
                guard !Task.isCancelled else { return }
                progress = ReadingWorkload.progress(tick)
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
            progress = ""
            streaming = false
        }
        .task(id: reconnecting) {
            guard reconnecting else { return }
            let start = clock.now
            run.advance(to: replayEnd - replayEnd / 10 + 2)
            let first = run.projectionTime
            while run.count < replayEnd {
                await Task.yield()
                guard !Task.isCancelled else { return }
                let end = min(replayEnd, run.count + 97)
                run.advance(to: end)
                guard run.count == end else { reconnecting = false; return }
            }
            reconnecting = false
            print("study reconnect n=\(run.count) prefix=\(first) pages=\(run.projectionTime - first) elapsed=\(start.duration(to: clock.now))")
        }
    }

    private var surface: some View {
        let owner = reader, version = run.feed?.revision
        let current: (ReadingTranscript.Entry) -> String? = { entry in
            guard owner == reader, let live = run.feed, version == live.revision,
                  let record = live.entry(at: entry.id), record == entry,
                  record.source.utf8.elementsEqual(entry.source.utf8) else { return nil }
            return record.source
        }
        let follow = Binding(get: { following }, set: { value in
            guard owner == reader, run.feed?.revision == version else { return }
            following = value
            if value { anchor = nil }
        })
        return TranscriptSurface(identity: owner, transcript: run.feed, mode: mode, anchor: anchor,
                                 sample: true, progress: progress, followLatest: follow,
                                 shortcutRevision: version.map { [$0] } ?? [], resolve: current,
                                 pin: { if current($0) != nil { anchor = $0.id } },
                                 attachment: { _, _ in EmptyView() }) {
            FictionalDraftField(text: $draft, terminal: mode == .terminal,
                                 font: mode == .terminal ? .system(size: 13, design: .monospaced) : .system(size: 16),
                                 height: 54, focus: $typing)
                .accessibilityLabel("Fictional typing study, no send").padding()
        }
    }
}
#endif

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
