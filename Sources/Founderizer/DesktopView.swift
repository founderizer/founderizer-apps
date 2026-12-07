import AppKit
import FleetCore
import SwiftUI

struct DesktopView: View {
    let context: DesktopContext
    let isFresh: Bool
    @State private var feed = DesktopFeed.closed
    @Environment(\.scenePhase) private var scenePhase
    private var viewing: Bool { feed.isOpen }
    private var running: Bool { viewing && isFresh && scenePhase != .background }
    /// **The poll is of one task's attempt**: a new context ends the poll of the one before, also while the view stays
    /// open, so that no frame of an older attempt lands under this one.
    private var poll: DesktopFeed.Poll { DesktopFeed.Poll(context: context, running: running) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Live desktop", systemImage: "desktopcomputer").font(FormMetrics.detailTitle)
                Spacer()
                Button(viewing ? "Close view" : "Watch desktop") { feed.toggle() }
                    .buttonStyle(FleetOutlineButtonStyle()).disabled(!isFresh)
                    .accessibilityIdentifier("watch-desktop")
            }
            if case .open(let image, let captured, let status) = feed {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 440)
                        .accessibilityLabel("Live desktop of this task").accessibilityIdentifier("live-desktop-image")
                } else {
                    RoundedRectangle(cornerRadius: FormMetrics.inner).fill(FleetStyle.canvas).frame(height: 180)
                        .overlay(Image(systemName: "desktopcomputer").font(IconMetrics.symbol(28)).foregroundStyle(FleetStyle.muted))
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let age = captured.map { max(0, Int(timeline.date.timeIntervalSince1970 - $0)) }
                    Text(!isFresh ? String(l10n: "Connection lost. View stopped.") : age.map { $0 > 5 ? String(l10n: "No fresh frame · \($0)s ago") : String(l10n: "Live · \($0)s ago · view only") } ?? status)
                        .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                        .accessibilityIdentifier("desktop-status")
                }
            }
        }.padding(12).background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
            .task(id: poll) {
                feed.clearFrame()
                guard poll.running else { return }
                let context = poll.context
                feed.say(String(l10n: "Connecting to the worker…"))
                let client = HubClient()
                while !Task.isCancelled {
                    do {
                        let frame = try await client.desktop(in: context)
                        let data = try frame.validatedImage(in: context)
                        try Task.checkCancellation()
                        let status: String = switch frame.status {
                        case "permission_required": String(l10n: "On the agent's Mac, allow “Fleet Worker”, as System Settings names it, in Privacy & Security → Screen & System Audio Recording.")
                        case "locked": String(l10n: "The worker desktop is locked. Unlock it to continue.")
                        case "unavailable": String(l10n: "Desktop capture is unavailable. Check the worker installer and screen permission.")
                        default: String(l10n: "Waiting for a fresh frame…")
                        }
                        feed.show(data.flatMap(NSImage.init(data:)), captured: frame.captured_at, status: status)
                    } catch {
                        guard !Task.isCancelled else { return }
                        feed.say(HubError.said(error) ?? String(l10n: "View stopped or connection unavailable."))
                    }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .onDisappear { feed = .closed }
    }
}

/// **The live desktop view of a task, as one closed state** (`DesktopView`): closed, or open with its last frame (none
/// yet, or one that a failure took away), the frame's time and the line that says how the view stands. A frame or a line
/// that comes after the view closed never opens it again.
enum DesktopFeed {
    case closed
    case open(image: NSImage?, captured: Double?, status: String)

    /// What the view's poll runs for: one task's attempt, while the view runs.
    struct Poll: Hashable {
        let context: DesktopContext
        let running: Bool
    }

    var isOpen: Bool { if case .open = self { true } else { false } }

    /// Watch desktop and Close view.
    mutating func toggle() {
        self = isOpen ? .closed : .open(image: nil, captured: nil, status: String(l10n: "Open the view to watch this task."))
    }

    /// A poll begins or ends: the frame of the one before goes, the line stays.
    mutating func clearFrame() {
        guard case .open(_, _, let status) = self else { return }
        self = .open(image: nil, captured: nil, status: status)
    }

    mutating func show(_ image: NSImage?, captured: Double?, status: String) {
        guard isOpen else { return }
        self = .open(image: image, captured: captured, status: status)
    }

    /// A line with no frame: the poll's start, or a failure, which takes the frame away.
    mutating func say(_ status: String) {
        guard isOpen else { return }
        self = .open(image: nil, captured: nil, status: status)
    }
}
