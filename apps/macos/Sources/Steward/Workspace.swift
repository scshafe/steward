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
    @Environment(\.openWindow) private var openWindow
    @State private var shelf = Desk.Shelf.all
    @State private var palette = false
    @State private var searchOnly = false
    @State private var inspector = false
    private static let samplePreferences = UserDefaults(suiteName: "Steward.FictionalReading")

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
                .navigationSubtitle(desk.sessions[desk.selected].group)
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
                    ToolbarItemGroup(placement: .primaryAction) {
                        if desk.canReturn {
                            Button { desk.goBack() } label: { Label("Back to reading", systemImage: "arrow.uturn.backward") }
                                .keyboardShortcut("[", modifiers: [.command, .option])
                        }
                        Button { searchOnly = false; palette = true } label: {
                            Label("Command palette", systemImage: "command")
                        }.keyboardShortcut("k").help("Find a conversation or command · ⌘K")
                        Button { desk.openStaff(); inspector.toggle() } label: {
                            Label("Chief of staff", systemImage: "sidebar.right")
                        }.help("Show fictional work, knowledge and decisions")
                        AppearanceMenu(style: $style)
                    }
                }
        }
        .inspector(isPresented: $inspector) {
            StaffPanel(desk: $desk).inspectorColumnWidth(min: 260, ideal: 320, max: 460)
        }
        .sheet(isPresented: $palette) { WorkspaceFinder(desk: $desk, searchOnly: searchOnly) }
        .onAppear {
            desk.openWorkspace(preferred: savedMode)
            for id in Self.samplePreferences?.stringArray(forKey: "workspace.pins") ?? [] where !desk.pins.contains(id) {
                desk.togglePin(id)
            }
            for i in desk.sessions.indices {
                let id = desk.sessions[i].id
                if let raw = Self.samplePreferences?.string(forKey: "mode.\(id)"), let value = Mode(rawValue: raw) {
                    desk.sessions[i].mode = value
                }
            }
        }
        .onChange(of: desk.pins) { Self.samplePreferences?.set(desk.pins.sorted(), forKey: "workspace.pins") }
        .onDisappear { desk.leaveWorkspace() }
        // Observe actual mode edits (including commands), not the selected
        // row's current value. A sidebar visit is not a preference change.
        .onChange(of: desk.sessions.map(\.mode)) { previous, current in
            let index = desk.selected
            if previous.indices.contains(index), previous[index] != current[index] {
                savedMode = current[index]
                Self.samplePreferences?.set(current[index].rawValue, forKey: "mode.\(desk.sessions[index].id)")
            }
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
            searchOnly = true
            palette = true
        }
        #endif
    }

    private var sidebar: some View {
        let results = desk.indices(on: shelf)
        let groups = results.reduce(into: [String]()) { list, index in
            let group = desk.sessions[index].group
            if !list.contains(group) { list.append(group) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Brand().frame(width: 30, height: 30)
                Text("Steward").font(.system(size: 18, weight: .semibold, design: .rounded))
            }.padding(.top, 12).padding(.horizontal, 16)
            Button { searchOnly = true; palette = true } label: {
                HStack { Label("Search", systemImage: "magnifyingglass"); Spacer(); Text("⌘F").font(.caption) }
                    .padding(8).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).padding(.horizontal, 12)
            Picker("Show", selection: $shelf) {
                ForEach(Desk.Shelf.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.padding(.horizontal, 14)
            List(selection: Binding<Int?>(get: { desk.selected }, set: { if let i = $0 { desk.select(i) } })) {
                ForEach(shelf == .recent ? ["Recent"] : groups, id: \.self) { group in
                    let matches = results.filter { shelf == .recent || desk.sessions[$0].group == group }
                    if !matches.isEmpty {
                        Section(group) {
                            ForEach(matches, id: \.self) { index in
                                let session = desk.sessions[index]
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Label(session.title, systemImage: session.symbol).lineLimit(1)
                                        if let lab = session.exercise {
                                            Text(lab.status).font(.caption).foregroundStyle(.secondary)
                                        } else if shelf == .recent { Text(session.group).font(.caption) }
                                    }
                                    Spacer(minLength: 2)
                                    if desk.pins.contains(session.id) { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                                    if desk.needsAttention(index) { Image(systemName: "exclamationmark.triangle").accessibilityLabel("Needs attention") }
                                    if !session.draft.isEmpty || session.enclosure != nil {
                                        Image(systemName: "pencil").accessibilityLabel("Unsent draft")
                                    }
                                    if desk.unread(index) > 0 { Text("\(desk.unread(index)) new").font(.caption.bold()) }
                                }.padding(.vertical, 4).tag(index)
                                .contextMenu {
                                    Button(desk.pins.contains(session.id) ? "Unpin" : "Pin") { desk.togglePin(session.id) }
                                    Button("Open read-only reference") {
                                        openWindow(id: "sample-reference", value: SampleReference(session: session.id))
                                    }
                                }
                            }
                        }
                    }
                }
                if results.isEmpty {
                    Text("No conversations here").foregroundStyle(.secondary)
                }
            }.listStyle(.sidebar)
            Divider()
            if desk.labUnavailable { Text("Development lab unavailable").padding(.horizontal) }
            Label("Fictional sessions", systemImage: "lock").font(.callout)
                .foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 16)
        }
    }
}

private struct StaffPanel: View {
    private enum Page: String, CaseIterable {
        case overview = "Today", projects = "Projects", tasks = "Objectives & tasks", teams = "Agent activity"
        case inbox = "Decisions", memory = "Knowledge", resources = "Resources"
    }
    @Binding var desk: Desk
    @State private var page = Page.overview
    @State private var title = ""
    @State private var query = ""
    @State private var replacement = ""
    @State private var selectedFact: UUID?
    @State private var subject = ""
    @State private var relation = ""
    @State private var value = ""

    var body: some View {
        if let version = desk.detachedRevision {
            VStack(alignment: .leading, spacing: 12) {
                Label("Fictional inspector disconnected", systemImage: "wifi.slash").font(.headline)
                Text("Only previously assigned sample steps can advance. Reconnect never sends or applies anything.")
                Button("Simulate one host step") { desk.advanceDetachedFixture(at: version) }
                Button("Reconnect inspector") { desk.reconnectStaff() }
                if let message = desk.staffMessage { Text(verbatim: message) }
            }.padding()
        } else { connected }
    }

    private var connected: some View {
        let book = desk.staff, stamp = desk.revision
        return VStack(alignment: .leading, spacing: 10) {
            if let stamp {
                Menu("Fictional recovery") {
                    Button("Disconnect inspector") { desk.disconnectStaff(at: stamp) }
                    Button("Compact context") { desk.organize(at: stamp) { $0.compactContext() } }
                    Button("Simulate host restart and reconcile") { desk.restartFictionalStaff(at: stamp) }
                }
            }
            if desk.missedCount > 0 { Text("Last reconnect: \(desk.missedCount) missed changes").font(.caption) }
            if stamp != nil { panel(book, stamp) }
            else { Text(verbatim: desk.staffMessage ?? "Fictional sources unavailable") }
        }
    }

    private func panel(_ book: StaffBook, _ stamp: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Inspect", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Text("Fictional · day \(book.today) · memory only").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: book.overview).font(.callout).monospacedDigit()
            if let reason = desk.staffMessage { Text(verbatim: reason).foregroundStyle(.orange) }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch page {
                    case .overview:
                        Button("Advance sample day") { desk.organize(at: stamp) { try $0.moveClock(to: book.today + 1) } }
                        Text("Suggestions · not assigned").font(.headline)
                        ForEach(book.suggestions()) { idea in
                            Text(verbatim: idea.next).fontWeight(.medium)
                            Text(verbatim: idea.because)
                            origin(idea.link)
                            Divider()
                        }
                    case .projects:
                        ForEach(book.projects) { project in
                            Text(verbatim: project.id).font(.headline)
                            Text(verbatim: project.charter)
                            ForEach(desk.sessions.indices.filter { desk.sessions[$0].group == project.id }, id: \.self) { index in
                                Button(desk.sessions[index].title) { desk.select(index) }
                            }
                            Divider()
                        }
                    case .tasks: tasks(book, stamp)
                    case .teams: teams(book, stamp)
                    case .inbox: decisions(book, stamp)
                    case .memory: knowledge(book, stamp)
                    case .resources:
                        Text("Work: \(book.workCapacity) available · \(book.quota.consumed) used")
                        Text("Reset day \(book.quota.resetsOn) · \(book.occupiedSlots)/\(book.quota.concurrent) slots in use")
                        Text("Zero additional spend · fictional engines only")
                        Text(verbatim: book.resourceAdvice).foregroundStyle(.secondary)
                        Stepper("Reserve \(book.quota.reserve) of \(book.quota.limit) for chat", value: Binding(
                            get: { book.quota.reserve }, set: { amount in
                                var policy = book.quota
                                policy.reserve = amount
                                desk.organize(at: stamp) { try $0.configure(policy) }
                            }), in: 1...book.quota.limit)
                        Toggle("Local fixture available", isOn: Binding(get: { book.quota.localAvailable }, set: { enabled in
                            var policy = book.quota
                            policy.localAvailable = enabled
                            desk.organize(at: stamp) { try $0.configure(policy) }
                        }))
                        Text("Changing capacity never starts work.").font(.caption)
                        ForEach(book.missions.flatMap(\.evidence)) { e in
                            Text(verbatim: "\(e.role.rawValue) · \(e.engine.rawValue) · \(e.actual) units (estimate \(e.estimated))")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(14).controlSize(.small)
        .onChange(of: desk.selected) { clearFields() }
        .onDisappear { clearFields() }
    }

    private func clearFields() {
        title = ""; replacement = ""; query = ""; selectedFact = nil
        subject = ""; relation = ""; value = ""
    }

    private func origin(_ link: StaffBook.Link) -> some View {
        Button("\(link.project) · \(link.session) #\(link.position)") { desk.locate(link) }.buttonStyle(.link)
            .accessibilityLabel("Read source \(link.session), event \(link.position)")
    }

    @ViewBuilder private func tasks(_ book: StaffBook, _ stamp: UUID?) -> some View {
        if let link = desk.currentLink, let stamp {
            let item = desk.sessions[desk.selected]
            GroupBox("Source · \(item.title) #\(link.position)") {
                VStack(alignment: .leading) {
                    TextField("Proposed task", text: $title)
                    Button("Link without delegating") {
                        let saved = desk.planLinked(title, source: link, reader: item.readingIdentity, at: stamp)
                        if saved { title.removeAll() }
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        } else { Text("Select a published sample event to link a task.").foregroundStyle(.secondary) }
        ForEach(book.goals.filter { !$0.archived }) { task in
            Text(verbatim: task.name).fontWeight(.medium)
            origin(task.link)
            ProgressView(value: Double(task.percent), total: 100).accessibilityLabel("Progress")
            Text(verbatim: "\(task.level.rawValue) · priority \(task.rank)" + (task.deadline.map { " · due day \($0)" } ?? ""))
            if let hold = task.hold { Text(verbatim: hold) }
            let prerequisite = book.pending(task).first.flatMap { book.goal($0) }
            let waiting = prerequisite ?? book.goals.first { $0.parent == task.id && !$0.archived && $0.percent < 100 }
            if let waiting { Text(verbatim: "Waiting for " + waiting.name).foregroundStyle(.secondary) }
            if task.percent == 100 {
                Button("Archive") { desk.organize(at: stamp) { try $0.fileCompleted(task.id) } }
            } else if book.missions.contains(where: { $0.goal == task.id && $0.phase == .declined }) {
                Button("Archive declined task") { desk.organize(at: stamp) { try $0.archiveDeclined(task.id) } }
                    .help("Remove it from its parent’s scope without satisfying any prerequisites")
            } else if !book.missions.contains(where: { $0.goal == task.id || $0.parts.contains(task.id) }) {
                if task.link.session == "playback" && task.level == .task,
                   !book.missions.contains(where: { $0.project == task.link.project }),
                   let source = book.messages.first(where: { $0.link == task.link }) {
                    Text(verbatim: source.text).font(.callout).foregroundStyle(.secondary)
                    Button("Delegate marker fixture") {
                        if desk.organize(at: stamp, { _ = try $0.delegateFixture(task.id) }) { page = .teams }
                    }
                }
                Button("Mark complete") { desk.organize(at: stamp) { try $0.progress(task.id, to: 100) } }
                    .disabled(waiting != nil)
            }
            Divider()
        }
    }

    @ViewBuilder private func teams(_ book: StaffBook, _ stamp: UUID?) -> some View {
        if book.missions.isEmpty { Text("No teams assigned. Delegate the marker task under Objectives & tasks.") }
        ForEach(book.missions) { team in
            Text(verbatim: team.project + " · " + team.phase.rawValue).font(.headline)
            if let task = book.goal(team.goal) { origin(task.link) }
            if let patch = team.change {
                DisclosureGroup("Proposed · " + patch.path) {
                    Text(verbatim: patch.diff).font(.system(.callout, design: .monospaced))
                }
            }
            ForEach(team.evidence) { evidence in
                Text(verbatim: evidence.worker).foregroundStyle(Color.tide)
                Text(verbatim: evidence.result)
            }
            if team.active {
                Button("Run next fictional step") { desk.organize(at: stamp) { try $0.advance(team.id) } }
            } else if team.phase == .decision { Button("Inspect proposal") { page = .inbox } }
            else if team.phase == .authorized, let decision = book.inbox.first(where: { $0.mission == team.id && $0.answer == .accepted }) {
                Button("Reserve simulated change") { desk.organize(at: stamp) { _ = try $0.reserve(decision.id) } }
            } else if team.phase == .reserved, let operation = team.operation {
                if book.applied[operation] == nil {
                    Button("Apply to fictional chart") { desk.organize(at: stamp) { try $0.applyFixture(operation) } }
                }
                Button(book.applied[operation] == nil ? "Simulate interruption · do not retry" : "Reconcile receipt") {
                    desk.organize(at: stamp) { try $0.reconcile(operation) }
                }
            } else if team.phase == .unresolved { Text("No receipt · do not repeat the action") }
            else if team.phase == .declined { Text("Declined · no change applied") }
            else if team.phase == .finished, let op = team.operation, let receipt = team.receipt, book.applied[op] == receipt {
                Text(verbatim: "Simulated receipt · " + receipt.uuidString).font(.caption).textSelection(.enabled)
            }
            Divider()
        }
    }

    @ViewBuilder private func decisions(_ book: StaffBook, _ stamp: UUID?) -> some View {
        if book.inbox.isEmpty { Text("No proposals yet") }
        ForEach(book.inbox.reversed()) { review in
            Text(verbatim: "v\(review.version) · " + review.patch.path).font(.headline)
            if let mission = book.missions.first(where: { $0.id == review.mission }), let task = book.goal(mission.goal) {
                origin(task.link)
            }
            Text(verbatim: review.patch.diff).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            ForEach(review.evidence) { receipt in Text(verbatim: receipt.worker + ": " + receipt.result) }
            Text(verbatim: review.consequences)
            Text(verbatim: review.alternative).foregroundStyle(.secondary)
            if let answer = review.answer { Text(verbatim: answer.rawValue).bold() }
            else {
                HStack {
                    Button("Accept v\(review.version)") {
                        if desk.organize(at: stamp, { try $0.decide(review, accept: true) }) { page = .teams }
                    }
                    Button("Decline") { desk.organize(at: stamp) { try $0.decide(review, accept: false) } }
                }
                if review.version == 1 {
                    Button("Rehearse revised proposal") {
                        desk.organize(at: stamp) { try $0.revise(review, consequences: "Replace only the fictional marker expression. Recheck the starting value first.") }
                    }
                }
            }
            Divider()
        }
    }

    @ViewBuilder private func knowledge(_ book: StaffBook, _ stamp: UUID?) -> some View {
        let domain = desk.sessions[desk.selected].group
        Text(verbatim: domain).font(.headline)
        if let link = desk.currentLink {
            DisclosureGroup("Confirm a fact at #\(link.position)") {
                TextField("Subject", text: $subject)
                TextField("Relationship", text: $relation)
                TextField("Value", text: $value)
                Button("Confirm fictional fact") {
                    guard link == desk.currentLink else { return }
                    if desk.organize(at: stamp, { book in
                        try book.remember(subject, relation: relation, value: value, category: .fact, basis: .confirmed, from: link)
                    }) { subject = ""; relation = ""; value = "" }
                }.disabled(subject.isEmpty || relation.isEmpty || value.isEmpty)
            }
        }
        TextField("Find knowledge in this group", text: $query)
        let results = book.recall(query, in: domain)
        if results.isEmpty { Text("No matching knowledge") }
        ForEach(results) { fact in
            Text(verbatim: fact.subject + " · " + fact.relation).fontWeight(.medium)
            Text(verbatim: fact.value)
            Text(verbatim: "\(fact.basis.rawValue) · \(fact.confidence)% · day \(fact.observed)")
            Text(verbatim: fact.rationale).foregroundStyle(.secondary)
            if book.conflicts(fact) { Text("Conflicting values · withheld from team context") }
            if fact.verifyAfter <= book.today { Text("Verification overdue · withheld from team context") }
            origin(fact.link)
            if selectedFact == fact.id {
                TextField("Confirmed correction", text: $replacement)
                Button("Save correction") {
                    guard let link = desk.currentLink, link.project == domain else { return }
                    if desk.organize(at: stamp, { _ = try $0.correct(fact.id, value: replacement, from: link) }) {
                        selectedFact = nil; replacement = ""
                    }
                }.disabled(replacement.isEmpty)
            } else { Button("Correct") { selectedFact = fact.id; replacement = "" } }
            Button("Forget and remove inferences", role: .destructive) {
                desk.organize(at: stamp) { try $0.forget(fact.id) }
            }
            Divider()
        }
    }
}

private struct WorkspaceFinder: View {
    @Binding var desk: Desk
    let searchOnly: Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool
    @State private var phrase = ""
    @State private var scope = 0
    @State private var page = 0
    @State private var hits: [Desk.Match] = []
    @State private var scan: Desk.Scan?
    @State private var searched: Request?
    @State private var selection: String?

    private struct Request: Equatable {
        let phrase: String
        let ids: [String]
        let revisions: [UUID?]
        let readers: [UUID]
        let page: Int
    }

    private var request: Request {
        let active = desk.sessions[desk.selected]
        let items = desk.sessions.filter { scope == 0 || (scope == 1 ? $0.group == active.group : $0.id == active.id) }
        return Request(phrase: phrase, ids: items.map(\.id), revisions: items.map { $0.readingTranscript?.revision },
                       readers: items.map(\.readingIdentity), page: page)
    }

    var body: some View {
        let key = request
        let names = desk.sessions.indices.filter { key.ids.contains(desk.sessions[$0].id) &&
            (phrase.isEmpty || desk.sessions[$0].title.localizedCaseInsensitiveContains(phrase)) }
        let modes = Mode.allCases.filter { !searchOnly && (phrase.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(phrase)) }
        let commands = modes.map { "mode:" + $0.rawValue } + names.map { "go:" + desk.sessions[$0].id }
        let choices = commands + (searched == key ? hits.map(\.id) : [])
        return VStack(spacing: 12) {
            TextField(searchOnly ? "Search messages and receipts" : "Find a conversation or command", text: $phrase)
                .textFieldStyle(.roundedBorder).focused($focus)
                .onKeyPress(.downArrow) { choose(1, in: choices); return .handled }
                .onKeyPress(.upArrow) { choose(-1, in: choices); return .handled }
                .onSubmit {
                    if let selection, choices.contains(selection) { activate(selection, key: key) }
                    else if !searchOnly, let first = commands.first { activate(first, key: key) }
                    else if searched == key, let hit = hits.first { activate(hit.id, key: key) }
                    else if searched == key, let first = commands.first { activate(first, key: key) }
                }
            Picker("Scope", selection: $scope) {
                Text("Workspace").tag(0); Text("This group").tag(1); Text("Conversation").tag(2)
            }.pickerStyle(.segmented)
            ScrollViewReader { proxy in
              List(selection: $selection) {
                if !searchOnly {
                    ForEach(modes, id: \.self) { mode in
                        option("Show \(mode.rawValue)", "mode:\(mode.rawValue)", key)
                    }
                }
                ForEach(names, id: \.self) { i in
                    let item = desk.sessions[i]
                    option("\(item.group) · \(item.title)", "go:\(item.id)", key)
                }
                if searched == key {
                    ForEach(hits) { hit in
                        if let row = desk.resolve(hit), let item = desk.sessions.first(where: { $0.id == hit.session }) {
                            option("\(item.title) · #\(row.id) · " + (row.status?.title ?? String(row.entry.source.prefix(72))), hit.id, key)
                        }
                    }
                    if hits.isEmpty && commands.isEmpty && !phrase.isEmpty {
                        Text(scan?.finished == false ? "No match in this page" : "No visible results").foregroundStyle(.secondary)
                    }
                }
              }.onKeyPress(.return) { if let selection, choices.contains(selection) { activate(selection, key: key) }; return .handled }
               .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
            }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if searched == key && scan?.finished == false {
                    Button("More results") {
                        guard request == key else { return }
                        page += 1; focus = true
                    }.keyboardShortcut(.downArrow, modifiers: .command).help("Next search page · ⌘↓")
                }
            }
        }.frame(width: 500, height: 400).padding(20)
        .onAppear { focus = true; scope = searchOnly ? 2 : 0 }
        .onChange(of: phrase) { page = 0 }
        .onChange(of: scope) { page = 0 }
        .task(id: key) {
            selection = nil
            var next = Desk.Scan(query: key.phrase, scope: key.ids)
            if let searched, searched.phrase == key.phrase, searched.ids == key.ids,
               searched.revisions == key.revisions, searched.readers == key.readers,
               key.page == searched.page + 1, let scan { next = scan }
            var matches: [Desk.Match] = []
            if key.page == 0 && !next.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            }
            // A miss must not drain a 10k-row history for every keystroke.
            for _ in 0..<4 {
                if next.finished || matches.count == 20 { break }
                guard !Task.isCancelled, request == key else { return }
                matches += next.page(in: desk, limit: 20 - matches.count)
                await Task.yield()
            }
            guard !Task.isCancelled, request == key else { return }
            hits = matches; searched = key; scan = key.phrase.isEmpty ? nil : next
        }
    }

    private func choose(_ delta: Int, in options: [String]) {
        guard !options.isEmpty else { selection = nil; return }
        let start = selection.flatMap { options.firstIndex(of: $0) } ?? (delta > 0 ? -1 : 0)
        selection = options[(start + delta + options.count) % options.count]
    }

    private func option(_ title: String, _ id: String, _ key: Request) -> some View {
        Button { activate(id, key: key) } label: {
            Text(verbatim: title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).tag(id).id(id)
    }

    private func activate(_ id: String, key: Request) {
        guard request == key else { return }
        if let i = desk.sessions.firstIndex(where: { "go:" + $0.id == id && key.ids.contains($0.id) }) { desk.select(i) }
        else if !searchOnly, let mode = Mode.allCases.first(where: { "mode:" + $0.rawValue == id }) { desk.sessions[desk.selected].mode = mode }
        else { guard searched == key, let hit = hits.first(where: { $0.id == id }), desk.visit(hit) else { return } }
        dismiss()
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
