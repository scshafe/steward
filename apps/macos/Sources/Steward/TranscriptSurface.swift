import AppKit
import SwiftUI
import StewardCore

enum ReadingPreferences {
    static let mode = "reading.mode"
    static let divider = "reading.leftFraction"
}

// Keep section IDs distinct from the integer activity IDs used by readingRow.
private enum ReadingEdge: Hashable { case tail, chapter(Int?) }

// Recreate the shortcut registration, not the scroll view that contains it.
private struct ReadingShortcutID: Hashable {
    enum Action: Hashable { case previous, next, latest, back(UInt64), nextIssue }
    let action: Action
    let revision: [UUID]
    let localGeneration: UInt64
}

/// Neither pane owns a session, draft, submission action or network connection.
/// Change identity when replacing the reader/grant, not when changing mode.
/// Pass nil to withdraw history. Recheck current disclosure, generation and
/// exact event revision inside host callbacks, including delayed menu actions.
struct TranscriptSurface<Attachment: View, Composer: View>: View {
    typealias Entry = ReadingTranscript.Entry
    let identity: UUID
    let transcript: ReadingTranscript?
    let mode: Mode
    let anchor: Int?
    let sample: Bool
    let progress: String
    let followLatest: Binding<Bool>?
    let style: ReadingStyle
    let shortcutRevision: [UUID]
    let resolve: (Entry) -> String?
    let pin: (Entry) -> Void
    let edit: ((Entry, Bool) -> Void)?
    let attachment: (Entry, Mode) -> Attachment
    let composer: Composer

    @AppStorage(ReadingPreferences.divider) private var fraction = ReadingSplit.initial
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var location = ReadingLocation()
    @State private var locationOwner: UUID?
    @State private var entryGeneration: UInt64 = 0
    @State private var backGeneration: UInt64 = 0
    @GestureState private var dragFraction: Double? = nil

    init(identity: UUID, transcript: ReadingTranscript?, mode: Mode, anchor: Int?, sample: Bool,
         progress: String = "", followLatest: Binding<Bool>? = nil,
         style: ReadingStyle = ReadingStyle(), shortcutRevision: [UUID] = [],
         resolve: @escaping (Entry) -> String?,
         pin: @escaping (Entry) -> Void, edit: ((Entry, Bool) -> Void)? = nil,
         @ViewBuilder attachment: @escaping (Entry, Mode) -> Attachment,
         @ViewBuilder composer: () -> Composer) {
        self.identity = identity
        self.transcript = transcript
        self.mode = mode
        self.anchor = anchor
        self.sample = sample
        self.progress = transcript == nil ? "" : progress
        self.followLatest = followLatest
        self.style = style
        self.shortcutRevision = shortcutRevision
        self.resolve = resolve
        self.pin = pin
        self.edit = edit
        self.attachment = attachment
        self.composer = composer()
    }

    private var terminalScheme: ColorScheme {
        switch style.palette {
        case .system: return systemScheme
        case .graphite: return .dark
        case .paper: return .light
        }
    }

    private var typography: ReadingStyle {
        var result = style
        result.size *= scale
        result.mono *= scale
        return result
    }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            let split = mode == .split && transcript != nil
            let left = split ? ReadingSplit.left(width: width, fraction: dragFraction ?? fraction) : width
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let transcript {
                        conversation(transcript).id(identity).transition(.identity)
                    } else {
                        ContentUnavailableView("History hidden", systemImage: "lock")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    // Never move or replace the host editor during a mode change.
                    composer
                }
                .frame(width: left).frame(maxHeight: .infinity).background(Color.paper)
                .environment(\.colorScheme, mode == .terminal ? terminalScheme : systemScheme)
                if split, let transcript {
                    ReadingDivider(width: width, left: left, fraction: $fraction)
                        .gesture(resize(width: width))
                    turnOutline(transcript)
                    .id(identity).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.paper).environment(\.colorScheme, terminalScheme)
                    .transition(.identity)
                }
            }
        }
        .onChange(of: transcript == nil) {
            if transcript == nil {
                locationOwner = nil
                _ = location.contentChanged(in: nil)
            }
        }
        .transaction {
            if reduceMotion || transcript == nil {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        }
        .environment(\.openURL, OpenURLAction { _ in .discarded })
    }

    private func resize(width: CGFloat) -> some Gesture {
        let initial = ReadingSplit.left(width: width, fraction: fraction)
        return DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($dragFraction) { value, live, _ in
                live = ReadingSplit.fraction(width: width, left: initial + value.translation.width)
            }.onEnded { value in
                fraction = ReadingSplit.fraction(width: width, left: initial + value.translation.width)
            }
    }

    private func checked(_ entry: Entry) -> String? {
        entry.currentSource(using: resolve)
    }

    // A copy or disclosure can outlive the other half of a displayed pair.
    private func sources(for row: ReadingTranscript.Row) -> (Entry) -> String? {
        { part in
            guard part.id == row.id || part.id == row.result?.id else { return nil }
            if let result = row.result, checked(part.id == row.id ? result : row.entry) == nil { return nil }
            return checked(part)
        }
    }

    private func conversation(_ feed: ReadingTranscript) -> some View {
        let terminal = mode == .terminal
        return ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: terminal ? 12 : 20) {
                        ForEach(feed.rows) { row in
                            let link = mode == .split ? feed.receipt(for: row.id)?.id : nil
                            TranscriptRow(row: row, mode: mode, style: typography, sample: sample,
                                          visit: location.inspection == row.id ? location.inspectionVisit : nil,
                                          resolve: sources(for: row), edit: edit, link: link, jump: {
                                location.showReceipt(for: row.id, in: feed, resolve: resolve)
                            }, attachment: attachment(row.entry, mode))
                            .frame(maxWidth: .infinity, alignment: .leading).readingRow(row.id)
                        }
                        if !progress.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Label("Provisional", systemImage: "clock").font(.callout).foregroundStyle(.secondary)
                                Text(verbatim: progress)
                                    .font(terminal ? .system(size: typography.mono, design: .monospaced) : .system(size: typography.size))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .textSelection(.disabled).allowsHitTesting(false).accessibilityElement(children: .combine)
                        }
                        Color.clear.frame(height: 1).id(ReadingEdge.tail).accessibilityHidden(true)
                    }
                    .onReadingScroll { position in
                        if let entry = location.observe(position, origin: .user, in: feed, resolve: resolve) {
                            bookmark(entry)
                        }
                    }
                    .frame(maxWidth: terminal ? .infinity : style.width)
                    .padding(.horizontal, terminal ? 16 : 24).padding(.vertical, terminal ? 16 : 24)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityLabel(terminal ? "Terminal transcript, not a shell" : "Conversation")
                if followLatest != nil || !feed.rows.isEmpty { controls(feed, proxy) }
            }
            .onAppear {
                if locationOwner != identity {
                    location = ReadingLocation(anchor: anchor, in: feed, followLatest: followLatest?.wrappedValue)
                    locationOwner = identity
                }
                scroll(location.destination, proxy)
            }
            .onChange(of: anchor) { alignWithHost(feed, proxy) }
            .onChange(of: followLatest?.wrappedValue) { alignWithHost(feed, proxy) }
            .onChange(of: feed.entries) {
                // Samples have no host revision. Observe replacements as well as appends.
                if shortcutRevision.isEmpty { entryGeneration &+= 1 }
                scroll(location.contentChanged(in: feed), proxy)
            }
            .onChange(of: progress) { scroll(location.contentChanged(in: feed), proxy) }
            .onChange(of: location.inspectionVisit) {
                if location.inspection != nil { scroll(location.destination, proxy) }
            }
            .onChange(of: mode) {
                location.changeMode(mode)
                scroll(location.destination, proxy)
            }
        }
    }

    private func scroll(_ destination: ReadingLocation.Destination?, _ proxy: ScrollViewProxy) {
        switch destination {
        case let .row(id)?:
            guard let visible = transcript?.row(at: id), visible.id == id,
                  visible.isCurrent(using: resolve) else { return }
            proxy.scrollTo(id, anchor: .top)
        case .tail?:
            guard let transcript, transcript.rows.last?.isCurrent(using: resolve) != false else { return }
            proxy.scrollTo(ReadingEdge.tail, anchor: .bottom)
        case nil: break
        }
    }

    private func alignWithHost(_ feed: ReadingTranscript, _ proxy: ScrollViewProxy) {
        if let anchor, anchor > 0 {
            if let id = feed.row(at: anchor)?.id, id == location.reading { return } // Pin echo.
            location.navigate(to: anchor, in: feed)
        } else if let follow = followLatest?.wrappedValue, follow != location.following {
            guard follow else { location.pause(in: feed); return }
            location.jumpToLatest()
        } else { return }
        scroll(location.destination, proxy)
    }

    private func bookmark(_ entry: Entry) {
        if let followLatest, followLatest.wrappedValue { followLatest.wrappedValue = false }
        pin(entry)
    }

    private func step(_ offset: Int, in feed: ReadingTranscript, _ proxy: ScrollViewProxy) {
        guard let entry = location.step(by: offset, in: feed, resolve: resolve) else { return }
        bookmark(entry)
        scroll(location.destination, proxy)
    }

    private func shortcutID(_ action: ReadingShortcutID.Action) -> ReadingShortcutID {
        ReadingShortcutID(action: action, revision: shortcutRevision, localGeneration: entryGeneration)
    }

    private func controls(_ feed: ReadingTranscript, _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 12) {
            if let detour = location.inspectionVisit {
                Button {
                    guard detour == location.inspectionVisit,
                          feed.row(at: detour.position)?.isCurrent(using: resolve) == true else { return }
                    location.resume()
                    scroll(location.destination, proxy)
                } label: { Label("Back to reading", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut(.escape, modifiers: []).help("Return to your reading position · Esc")
                .id(shortcutID(.back(backGeneration)))
            }
            Spacer(minLength: 0)
            if let followLatest {
                Group {
                    Button { step(-1, in: feed, proxy) } label: { Label("Previous row", systemImage: "chevron.up") }
                        .keyboardShortcut(.upArrow, modifiers: [.option, .command]).help("Previous row · ⌥⌘↑")
                        .id(shortcutID(.previous))
                    Button { step(1, in: feed, proxy) } label: { Label("Next row", systemImage: "chevron.down") }
                        .keyboardShortcut(.downArrow, modifiers: [.option, .command]).help("Next row · ⌥⌘↓")
                        .id(shortcutID(.next))
                }.labelStyle(.iconOnly).disabled(feed.rows.isEmpty)
                if location.following {
                    Button {
                        guard feed.rows.last?.isCurrent(using: resolve) != false else { return }
                        location.pause(in: feed)
                        followLatest.wrappedValue = false
                    } label: { Label("Pause scrolling", systemImage: "pause") }
                }
                Button {
                    guard feed.rows.last?.isCurrent(using: resolve) != false else { return }
                    location.jumpToLatest()
                    followLatest.wrappedValue = true
                    scroll(location.destination, proxy)
                } label: {
                    if location.following { Image(systemName: "arrow.down.to.line") }
                    else { Label("Jump to latest", systemImage: "arrow.down.to.line") }
                }
                .keyboardShortcut("j", modifiers: .command).help("Jump to latest · ⌘J").accessibilityLabel("Jump to latest")
                .id(shortcutID(.latest))
            } else if let last = feed.rows.last {
                Button {
                    guard last.isCurrent(using: resolve) else { return }
                    location.navigate(to: last.id, in: feed)
                    pin(last.entry)
                    proxy.scrollTo(last.id, anchor: .bottom)
                } label: { Label("Latest", systemImage: "arrow.down.to.line") }
                .help("Jump to the latest event")
            }
        }.buttonStyle(.plain).font(.callout).foregroundStyle(Color.tide)
            .padding(.horizontal, 20).padding(.vertical, 6)
    }

    private struct ActivityTurn: Identifiable {
        let owner: Int?
        var id: ReadingEdge { .chapter(owner) }
        var records: [ReadingTranscript.Row] = []
    }

    private func chapters(_ history: ReadingTranscript) -> [ActivityTurn] {
        var outline: [ActivityTurn] = []
        var chapter = ActivityTurn(owner: nil)
        // Owner boundaries include messages without status. Summarize only
        // the displayed records, never an inferred number of operations.
        for record in history.rows {
            if record.entry.role == .owner {
                if !chapter.records.isEmpty { outline.append(chapter) }
                chapter = ActivityTurn(owner: record.id)
            }
            guard record.isActivity else { continue }
            chapter.records.append(record)
        }
        if !chapter.records.isEmpty { outline.append(chapter) }
        return outline
    }

    private func turnHeading(_ chapter: ActivityTurn) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: chapter.owner.map { "Turn #\($0)" } ?? "Introduction").fontWeight(.medium)
            Spacer(minLength: 4)
            Text(chapter.records.count == 1 ? "1 entry" : "\(chapter.records.count) entries")
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .padding(.vertical, 7).background(Color.paper)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private var chapterVisit: ReadingLocation.Visit? {
        locationOwner == identity ? location.receiptVisit : nil
    }

    private func turnRecord(_ record: ReadingTranscript.Row, history: ReadingTranscript) -> some View {
        let expansion = chapterVisit.flatMap { $0.position == record.id ? $0 : nil }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            ReceiptJump(position: record.id, toExecution: false) {
                let previous = location.inspectionVisit
                location.inspect(record.id, in: history, resolve: resolve)
                if location.inspectionVisit != previous { backGeneration &+= 1 }
            }
            if record.status == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notice · #\(record.id)").font(.callout.weight(.medium))
                    Text(verbatim: record.entry.source).textSelection(.enabled)
                }
            } else {
                ReceiptLine(row: record, sample: sample, mono: typography.mono,
                            terminal: false, visit: expansion, resolve: sources(for: record))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func revealChapter(in history: ReadingTranscript, with outline: ScrollViewProxy,
                               link: ReadingLocation.Visit? = nil) {
        guard locationOwner == identity else { return }
        // Stage the reducer's opening choice until both halves are authorized.
        // A visit, unlike an opening, must still own the execution cursor.
        var proposed = location
        if let link {
            guard link == proposed.receiptVisit, link.position == proposed.execution else { return }
        } else {
            proposed.openExecution(in: history)
        }
        guard let position = proposed.execution, let record = history.row(at: position),
              record.id == position, record.isActivity, record.isCurrent(using: resolve) else { return }
        if position != location.execution { location = proposed }
        outline.scrollTo(position, anchor: .center)
    }

    private func turnOutline(_ feed: ReadingTranscript) -> some View {
        let turns = chapters(feed)
        return VStack(spacing: 0) {
            HStack {
                Text("Execution").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if !feed.attention.isEmpty {
                    Button {
                        location.nextIssue(in: feed, resolve: checked)
                    } label: {
                        Label("\(feed.attention.count)", systemImage: "exclamationmark.triangle")
                    }.buttonStyle(.plain).keyboardShortcut("e", modifiers: [.command, .shift])
                        .accessibilityLabel("\(feed.attention.count) need attention. Show next issue")
                        .help("Next item needing attention · ⇧⌘E")
                        .id(shortcutID(.nextIssue))
                }
            }.padding(14)
            Divider()
            if turns.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "list.bullet")
            } else {
                ScrollViewReader { outline in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
                            ForEach(turns) { chapter in
                                Section {
                                    ForEach(chapter.records) { record in
                                        turnRecord(record, history: feed).readingRow(record.id)
                                    }
                                } header: {
                                    turnHeading(chapter).readingHeading()
                                }
                            }
                        }
                        .onReadingScroll { leadingEntry in
                            guard locationOwner == identity else { return }
                            location.scrollExecution(to: leadingEntry, in: feed, resolve: resolve)
                        }
                        .padding(.horizontal, 14).padding(.bottom, 14)
                    }
                    .accessibilityLabel("Execution receipts by turn")
                    // Wait for the conversation to initialize this reader, even
                    // when both panes appear together. Never replay a prior link.
                    .onChange(of: locationOwner, initial: true) { _, reader in
                        if reader == identity { revealChapter(in: feed, with: outline) }
                    }
                    .onChange(of: chapterVisit) { _, link in
                        if let link { revealChapter(in: feed, with: outline, link: link) }
                    }
                }
            }
        }
    }
}

private struct ReadingDivider: View {
    let width, left: CGFloat
    @Binding var fraction: Double
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    private func adjust(_ offset: CGFloat) {
        fraction = ReadingSplit.fraction(width: width, left: left + offset)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(Color.primary.opacity(contrast == .increased ? 0.6 : 0.16)).frame(width: 1)
            Capsule().fill(focused ? Color.tide : Color.secondary).frame(width: 4, height: 30)
        }
        .frame(width: ReadingSplit.divider).contentShape(Rectangle())
        .onTapGesture(count: 2) { fraction = ReadingSplit.initial }
        .focusable().focused($focused)
        .onKeyPress(.leftArrow) { adjust(-16); return .handled }
        .onKeyPress(.rightArrow) { adjust(16); return .handled }
        .accessibilityLabel("Conversation width")
        .accessibilityValue("\(Int(100 * left / max(1, width - ReadingSplit.divider))) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(16)
            case .decrement: adjust(-16)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Reset split")) { fraction = ReadingSplit.initial }
        .help("Drag or use the arrow keys to resize. Double-click to reset to 65%.")
    }
}
