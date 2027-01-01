import AppKit
import SwiftUI
import StewardCore

@main
struct StewardApp: App {
    @State private var desk = Desk()
    @State private var searchRequest = 0
    @State private var composeRequest = 0
    @State private var demo = false
    @AppStorage(DevelopmentLaunch.preview ? "preview.mode" : ReadingPreferences.mode) private var mode: Mode = .chat

    var body: some Scene {
        Window("Steward", id: "desk") {
            Group {
                if demo {
                    Workspace(desk: $desk, searchRequest: searchRequest, composeRequest: composeRequest)
                        .toolbar { Button("Back to development") { demo = false } }
                } else {
                    DevelopmentWindow(mode: $mode, composeRequest: composeRequest) {
                        desk.select(desk.sessions.count - 1)
                        demo = true
                    }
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
            CommandMenu("Session") {
                Button("Chat") { select(.chat) }.keyboardShortcut("1")
                Button("Terminal") { select(.terminal) }.keyboardShortcut("2")
                Button("Split") { select(.split) }.keyboardShortcut("3")
                Divider()
                Button("Find Session") { searchRequest += 1 }.keyboardShortcut("f").disabled(!demo)
                Button("Focus Composer") { composeRequest += 1 }.keyboardShortcut("l")
                if demo {
                    Button("Previous Session") { desk.select(desk.selected - 1) }
                        .disabled(desk.selected == 0).keyboardShortcut("[")
                    Button("Next Session") { desk.select(desk.selected + 1) }
                        .disabled(desk.selected == desk.sessions.count - 1).keyboardShortcut("]")
                    Divider()
                    Button("Previous Event") { desk.sessions[desk.selected].move(by: -1) }
                        .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    Button("Next Event") { desk.sessions[desk.selected].move(by: 1) }
                        .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                    Button("Jump to Latest") { desk.sessions[desk.selected].move(by: desk.sessions[desk.selected].events.count) }
                        .keyboardShortcut("j")
                }
            }
        }
    }

    private func select(_ value: Mode) {
        if demo { desk.sessions[desk.selected].mode = value } else { mode = value }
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
