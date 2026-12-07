import AppKit
import FleetCore
import SwiftUI

struct MachineAccessButtons: View {
    let reading: MachineStatus
    let fresh: Bool
    @State private var error: String?
    private var screen: ScreenSharingSession { .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if reading.sshURL != nil {
                    Button("Terminal", systemImage: "terminal") { press(.terminal) }
                        .help(availability(reading.access?.ssh?.available, name: "SSH"))
                }
                if let request = reading.screenSharingConnection {
                    Button(screen.busy.contains(request) ? "Connecting…" : "Screen Sharing", systemImage: "display") {
                        press(.screenSharing)
                    }
                    .disabled(screen.busy.contains(request))
                    .help("Open Screen Sharing through this server's SSH connection.")
                    .accessibilityIdentifier("screen-sharing-\(reading.agent)")
                    if screen.opened.contains(request) {
                        Button("Disconnect Screen Sharing", systemImage: "xmark.circle") {
                            Task { await screen.close(request) }
                        }.labelStyle(.iconOnly).disabled(screen.busy.contains(request))
                            .help("Close Founderizer's SSH connection for this screen.")
                    }
                } else if reading.screenSharingURL != nil {
                    Button("Screen Sharing", systemImage: "display") { press(.screenSharing) }
                        .help(availability(reading.access?.screen_sharing?.available, name: String(l10n: "Screen Sharing")))
                }
            }.buttonStyle(.plain).font(FormMetrics.detail)
            if let error { Text(error).font(FormMetrics.detail).foregroundStyle(.orange) }
            if let request = reading.screenSharingConnection, let detail = screen.errors[request] {
                Text(detail).font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func availability(_ value: Bool?, name: String) -> String {
        guard fresh, let value else { return String(l10n: "Open \(name) · Service status not confirmed") }
        return value ? String(l10n: "Open \(name) · Service on at last server check. Connection from this Mac is not checked.")
            : String(l10n: "Open \(name) · Service off at last server check. Connection from this Mac is not checked.")
    }
    private func press(_ way: Way) {
        let reading = reading, screen = screen
        Task { error = await Self.press(way, of: reading, screen: screen, open: { NSWorkspace.shared.open($0) }) }
    }

    /// The two kinds of button of a machine's access.
    enum Way { case terminal, screenSharing }

    /// **A press of Terminal or Screen Sharing, the buttons' one path**: nil when it opened, or the words of the line
    /// under the buttons. Each way opens only at an address that this Mac's own Tailscale names as the reading's
    /// machine (`ScreenSharingSession.device`), as every way that this Mac opens with an address of the hub's (the Door
    /// area's rule of bind-tools round 20; the coordinator's validator, BT19-M1 and BT19-S1): Terminal (`ssh://`, where
    /// the owner's own ssh can ask for a password), Screen Sharing straight (`vnc://`, where the server asks for a name
    /// and a password), and Screen Sharing through the tunnel (`ScreenSharingSession.open`, which makes the same check
    /// and keeps its words in its own errors). `open`: what opens an address; a test gives its own.
    static func press(_ way: Way, of reading: MachineStatus, screen: ScreenSharingSession,
                      open: (URL) -> Bool) async -> String? {
        if way == .screenSharing, let request = reading.screenSharingConnection {
            await screen.open(request, machine: reading.machine)
            return nil
        }
        guard let url = way == .terminal ? reading.sshURL : reading.screenSharingURL else { return nil }
        guard let address = reading.address, await screen.device(address) == reading.machine else {
            return way == .terminal ? String(l10n: "\(reading.machine) cannot be reached now")
                : String(l10n: "Screen Sharing could not connect.")
        }
        if open(url) { return nil }
        return url.scheme.map { scheme in
            String(l10n: "No app opened this connection. Check the default app for \(scheme.uppercased()) links.")
        } ?? String(l10n: "No app opened this connection. Check the default app for remote links.")
    }
}
