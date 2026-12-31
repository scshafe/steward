// A temporary, headless macOS client, compiled with the app's unmodified
// DesktopLink, DesktopVault and StewardCore. Never accepts text or a command.
import Foundation
import Darwin
import StewardCore

@main
struct LinkCheck {
    static func main() async {
        var stage = "enrollment"
        do {
            guard CommandLine.arguments.count == 2,
                  let enrollment = try Enrollment.load(for: .rehearsal) else { throw LinkError.configuration }
            let action = CommandLine.arguments[1]
            guard ["prepare", "read", "send-sample", "inspect"].contains(action) else { throw LinkError.invalid }
            stage = "private bookmark"
            let vault = try DesktopVault(enrollment.stream)
            let client = try DesktopSession(stream: enrollment.stream, checkpoint: vault.load(), save: vault.save)
            let sample = "Run the fictional paper kite check."
            let draft = "Second fictional draft"
            if action == "prepare" {
                guard client.draft.isEmpty, client.outcome == nil, !client.visible else { throw LinkError.invalid }
                print("New private bookmark ready; no connection made.")
                return
            }
            let link = DesktopLink(enrollment)
            defer { link.disconnect() }
            func exchange(_ op: DesktopSession.Action) async throws {
                let query = try client.begin(op)
                let page = try await link.exchange(query, open: op == .read)
                try client.receive(page)
            }
            stage = "authenticated read"
            try await exchange(.read)
            guard client.visible, !client.composing, !client.behind,
                  client.rows.first?.body == "Fictional connection check only" else { throw LinkError.invalid }
            if action == "read" {
                stage = "second read on the same channel"
                try await exchange(.read)
                guard client.rows.count == 1, client.mayClaim, !client.composing,
                      client.status == .idle, client.outcome == nil else { throw LinkError.invalid }
                print("Two authenticated reads on one channel. No claim or submission.")
            } else if action == "send-sample" {
                stage = "initial scope"
                guard client.rows.count == 1, client.draft.isEmpty, client.outcome == nil,
                      client.status == .idle, client.mayClaim else { throw LinkError.invalid }
                stage = "explicit claim"
                try await exchange(.claim)
                try client.edit(sample)
                guard client.canSend else { throw LinkError.invalid }
                stage = "one submission; inspect only from here"
                try await exchange(.submit)
                guard client.outcome == .accepted, client.status == .running else { throw LinkError.invalid }
                try client.edit(draft)
                stage = "streaming; inspect only"
                for _ in 0..<6 where client.progress.isEmpty {
                    try await exchange(.read)
                }
                guard client.progress == "Counting paper kites…", client.rows.last?.kind == .tool,
                      client.status == .running else { throw LinkError.invalid }
                client.disconnect()
                guard client.rows.isEmpty && !client.composing else { throw LinkError.invalid }
                print("One admission; progress received. Disconnecting with a second draft while running.")
            } else {
                stage = "read-only recovery"
                guard !client.composing, !client.mayClaim, !client.canSend,
                      client.draft == draft, client.outcome == .completed, client.status == .idle,
                      client.rows.map(\.kind) == [.notice, .owner, .tool, .answer],
                      client.rows[1].body == sample, client.rows.last?.body == "Two paper kites."
                else { throw LinkError.invalid }
                print("Recovered read-only: one owner, one activity, one answer, completed receipt, second draft intact.")
            }
        } catch {
            print("Stopped at \(stage). No automatic retry.")
            exit(1)
        }
    }
}
