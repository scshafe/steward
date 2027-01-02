import AppKit
import SwiftUI
import StewardCore

struct SampleReference: Hashable, Codable {
    let session: String
    var instance = UUID()
}

// Missing focus (a sheet, closed reader or inactive app) grants no commands.
// In particular it must never be interpreted as the Development window.
enum SessionTarget: FocusedValueKey {
    typealias Value = SessionTarget
    case development(Binding<Mode>)
    case workspace(Binding<Desk>)
    case reference(Binding<Mode>)

    var hasEditor: Bool {
        if case .reference = self { return false }
        return true
    }

    func select(_ value: Mode) {
        switch self {
        case let .development(mode), let .reference(mode): mode.wrappedValue = value
        case let .workspace(desk):
            let selected = desk.wrappedValue.selected
            desk.wrappedValue.sessions[selected].mode = value
        }
    }
}

private struct SampleMovement: FocusedValueKey {
    typealias Value = (Int) -> Void
}

extension FocusedValues {
    var sessionTarget: SessionTarget? {
        get { self[SessionTarget.self] }
        set { self[SessionTarget.self] = newValue }
    }
    var sampleMovement: ((Int) -> Void)? {
        get { self[SampleMovement.self] }
        set { self[SampleMovement.self] = newValue }
    }
}

@main
struct StewardApp: App {
    @State private var desk = Desk()
    @State private var searchRequest = 0
    @State private var composeRequest = 0
    @State private var demo = false
    @AppStorage(DevelopmentLaunch.preview ? "preview.mode" : ReadingPreferences.mode) private var mode: Mode = .chat

    var body: some Scene {
        Window("Steward", id: "desk") {
            DevelopmentHost { connection in
                if demo {
                    Workspace(desk: $desk, searchRequest: searchRequest, composeRequest: composeRequest)
                        .focusedSceneValue(\.sessionTarget, .workspace($desk))
                        .toolbar { Button("Back to development") { demo = false } }
                } else {
                    DevelopmentWindow(connection: connection, mode: $mode, searchRequest: searchRequest, composeRequest: composeRequest) {
                        desk.select(desk.sessions.count - 1)
                        demo = true
                    }
                    .focusedSceneValue(\.sessionTarget, .development($mode))
                }
            }
                .frame(minWidth: 960, minHeight: 560)
                .tint(.tide)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
                .onAppear {
                    let icon = ImageRenderer(content: Brand().frame(width: 512, height: 512))
                    if let image = icon.nsImage { NSApp.applicationIconImage = image }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
            SessionMenu(searchRequest: $searchRequest, composeRequest: $composeRequest)
        }
        // A reference is a projection of an existing fictional session, not
        // another Desk, owner, transport, composer or clock. The scene value
        // contains only a sample ID and window nonce, never a grant or row.
        WindowGroup("Reading reference", id: "sample-reference", for: SampleReference.self) { $key in
            if demo, let key, let index = desk.sessions.firstIndex(where: { $0.id == key.session }) {
                ReferenceReader(source: desk.sessions[index]) {
                    guard demo else { return nil }
                    return desk.sessions.first { $0.id == key.session }
                }
                .frame(minWidth: 640, minHeight: 400).tint(.tide)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
            } else {
                ContentUnavailableView("No sample selected", systemImage: "lock")
            }
        }.defaultSize(width: 820, height: 660)
    }
}

private struct SessionMenu: Commands {
    @Binding var searchRequest: Int
    @Binding var composeRequest: Int
    @FocusedValue(\.sessionTarget) private var target
    @FocusedValue(\.sampleMovement) private var move

    var body: some Commands {
        CommandMenu("Session") {
            Group {
                Button("Chat") { target?.select(.chat) }.keyboardShortcut("1")
                Button("Terminal") { target?.select(.terminal) }.keyboardShortcut("2")
                Button("Split") { target?.select(.split) }.keyboardShortcut("3")
            }.disabled(target == nil)
            Divider()
            Button(workspace == nil ? "Find in Conversation" : "Find Session") {
                if target?.hasEditor == true { searchRequest += 1 }
            }.keyboardShortcut("f").disabled(target?.hasEditor != true)
            Button("Focus Composer") {
                if target?.hasEditor == true { composeRequest += 1 }
            }.keyboardShortcut("l").disabled(target?.hasEditor != true)
            if let desk = workspace {
                Button("Previous Session") { desk.wrappedValue.select(desk.wrappedValue.selected - 1) }
                    .disabled(desk.wrappedValue.selected == 0).keyboardShortcut("[")
                Button("Next Session") { desk.wrappedValue.select(desk.wrappedValue.selected + 1) }
                    .disabled(desk.wrappedValue.selected == desk.wrappedValue.sessions.count - 1).keyboardShortcut("]")
            }
            if sample {
                Divider()
                Group {
                    Button("Previous Event") { move?(-1) }.keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    Button("Next Event") { move?(1) }.keyboardShortcut(.downArrow, modifiers: [.option, .command])
                    Button("Jump to Latest") { move?(.max) }.keyboardShortcut("j")
                }.disabled(move == nil)
            }
        }
    }

    private var workspace: Binding<Desk>? {
        guard case let .workspace(desk) = target else { return nil }
        return desk
    }

    private var sample: Bool {
        switch target {
        case .workspace, .reference: return true
        default: return false
        }
    }
}

extension Color {
    static let tide = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.44, green: 0.84, blue: 0.75, alpha: 1)
            : NSColor(red: 0.02, green: 0.39, blue: 0.36, alpha: 1)
    })
    static let paper = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.105, green: 0.115, blue: 0.12, alpha: 1)
            : NSColor(red: 0.992, green: 0.989, blue: 0.977, alpha: 1)
    })
}

// Two folded sails. Also used for the local preview's Dock icon.
struct Brand: View {
    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            ctx.scaleBy(x: side / 100, y: side / 100)
            let tile = Path(roundedRect: CGRect(x: 3, y: 3, width: 94, height: 94), cornerRadius: 23)
            ctx.fill(tile, with: .linearGradient(Gradient(colors: [Color(red: 0.09, green: 0.55, blue: 0.48),
                Color(red: 0.025, green: 0.24, blue: 0.26)]), startPoint: .zero, endPoint: CGPoint(x: 76, y: 95)))
            var sail = Path()
            sail.move(to: CGPoint(x: 21, y: 66))
            sail.addLine(to: CGPoint(x: 58, y: 19))
            sail.addLine(to: CGPoint(x: 49, y: 59))
            sail.closeSubpath()
            ctx.fill(sail, with: .color(.white))
            var fold = Path()
            fold.move(to: CGPoint(x: 34, y: 77))
            fold.addLine(to: CGPoint(x: 63, y: 34))
            fold.addLine(to: CGPoint(x: 78, y: 66))
            fold.closeSubpath()
            ctx.fill(fold, with: .color(Color(red: 0.70, green: 0.94, blue: 0.83)))
        }
        .accessibilityHidden(true)
    }
}
