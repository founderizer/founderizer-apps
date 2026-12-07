import AppKit
import FleetCore
import ImageIO
import Observation
import SwiftUI

/// **What the checked outputs of one task show, in one value** (`ArtifactPreview`): nothing with the words of what
/// went wrong, the list on its way, or the list with what stands under it (`Opened`): nothing, one file on its way, its
/// verified text or picture, or why it did not open. They were seven values (the files, the chosen one, its text, its
/// picture, the error, the loading words and "listed"), which could hold a text and a picture at once, or loading
/// words beside an error.
struct ArtifactShown<Picture> {
    /// What stands under the list.
    enum Opened {
        case nothing
        case loading(CheckedArtifact)
        case text(CheckedArtifact, String)
        case picture(CheckedArtifact, Picture)
        case failed(String)
    }

    enum Phase {
        /// No list: before the first press, after a list that did not come (its words), after Close or Cancel, or after
        /// a reading went old.
        case idle(String?)
        case listing
        case listed([CheckedArtifact], Opened)
    }

    private(set) var phase = Phase.idle(nil)
    /// The task whose outputs these are: another task's begin with nothing.
    private(set) var context: ArtifactContext?
    /// One more at each step that ends the work on its way: the answer of a read that began before it is dropped.
    private(set) var epoch = 0

    var files: [CheckedArtifact] { if case .listed(let files, _) = phase { files } else { [] } }
    var listed: Bool { if case .listed = phase { true } else { false } }
    /// A read is on its way: the list's, or one file's.
    var busy: Bool {
        switch phase {
        case .listing, .listed(_, .loading): true
        default: false
        }
    }
    var listing: Bool { if case .listing = phase { true } else { false } }
    var error: String? {
        switch phase {
        case .idle(let words): words
        case .listed(_, .failed(let words)): words
        default: nil
        }
    }
    var selected: CheckedArtifact? {
        switch phase {
        case .listed(_, .text(let file, _)), .listed(_, .picture(let file, _)): file
        default: nil
        }
    }
    var text: String? { if case .listed(_, .text(_, let text)) = phase { text } else { nil } }
    var picture: Picture? { if case .listed(_, .picture(_, let picture)) = phase { picture } else { nil } }

    /// Everything goes, with the work on its way: Close, Cancel, a reading that went old, the section's end.
    mutating func clear(message: String? = nil) {
        epoch += 1
        phase = .idle(message)
    }

    /// The list of `context` is asked for: what stood goes. The number of this read, for its answer.
    mutating func list(_ context: ArtifactContext) -> Int {
        epoch += 1
        self.context = context
        phase = .listing
        return epoch
    }

    /// `file` of the list is asked for: what stood under the list goes, and the list stays. The number of this read,
    /// or nil where no list of this task stands (the press is of a row that went).
    mutating func view(_ file: CheckedArtifact, in context: ArtifactContext) -> Int? {
        guard self.context == context, case .listed(let files, _) = phase else { return nil }
        epoch += 1
        phase = .listed(files, .loading(file))
        return epoch
    }

    /// The answer of the read `read` is this one's to keep: nothing ended it meanwhile.
    func current(_ read: Int) -> Bool { read == epoch }

    mutating func listed(_ files: [CheckedArtifact], read: Int) {
        guard current(read), case .listing = phase else { return }
        phase = .listed(files, .nothing)
    }

    mutating func listFailed(_ words: String, read: Int) {
        guard current(read), case .listing = phase else { return }
        phase = .idle(words)
    }

    mutating func opened(_ opened: Opened, read: Int) {
        guard current(read), case .listed(let files, .loading) = phase else { return }
        phase = .listed(files, opened)
    }

    /// The file did not open. `listGone`: the list is not the task's any more (a newer snapshot, another task), so it
    /// goes with it and he lists again.
    mutating func openFailed(_ words: String, listGone: Bool, read: Int) {
        guard current(read), case .listed(let files, .loading) = phase else { return }
        phase = listGone ? .idle(words) : .listed(files, .failed(words))
    }

    /// Close of the file that shows, and Cancel of a read on its way: everything goes, the list too, and the button
    /// says "View outputs" again, as it did before these states.
    mutating func close() { clear() }
}

@MainActor @Observable
private final class ArtifactPreview {
    private(set) var shown = ArtifactShown<NSImage>()
    private let client = HubClient()
    @ObservationIgnored private var operation: Task<Void, Never>?

    var loading: String? {
        guard shown.busy else { return nil }
        return shown.listing ? String(l10n: "Loading checked outputs…") : String(l10n: "Loading and verifying output…")
    }

    func clear(message: String? = nil) {
        operation?.cancel()
        operation = nil
        shown.clear(message: message)
    }

    /// Close of the file that shows, and Cancel of a read on its way.
    func close() {
        operation?.cancel()
        operation = nil
        shown.close()
    }

    func list(_ context: ArtifactContext) {
        operation?.cancel()
        let read = shown.list(context)
        operation = Task {
            do {
                let result = try await client.artifacts(in: context)
                guard !Task.isCancelled else { return }
                shown.listed(result.artifacts, read: read)
            } catch {
                guard !Task.isCancelled else { return }
                shown.listFailed(error.localizedDescription, read: read)
            }
        }
    }

    func view(_ file: CheckedArtifact, context: ArtifactContext) {
        operation?.cancel()
        guard let read = shown.view(file, in: context) else { return }
        operation = Task {
            do {
                let content = try await client.artifact(file, in: context)
                guard !Task.isCancelled else { return }
                switch content {
                case .text(let value): shown.opened(.text(file, value), read: read)
                case .image(let data):
                    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 2048,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true
                          ] as CFDictionary) else { throw ArtifactError.image }
                    shown.opened(.picture(file, NSImage(cgImage: thumbnail, size: .zero)), read: read)
                }
            } catch {
                guard !Task.isCancelled else { return }
                var listGone = false
                if case ArtifactError.stale = error { listGone = true }
                if case ArtifactError.identity = error { listGone = true }
                shown.openFailed(error.localizedDescription, listGone: listGone, read: read)
            }
        }
    }
}

struct ArtifactSection: View {
    let context: ArtifactContext
    let isFresh: Bool
    @State private var preview = ArtifactPreview()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Checked outputs", systemImage: "doc.text").font(FormMetrics.detailTitle)
                Spacer()
                Button(preview.shown.listed ? "Reload outputs" : "View outputs") { preview.list(context) }
                    .buttonStyle(FleetOutlineButtonStyle()).controlSize(.small).disabled(!isFresh || preview.loading != nil)
                    .accessibilityIdentifier("view-checked-outputs")
            }
            // **No line of its own for an old reading** (the owner's yes of 17 November 2026 to the pictures of the Task
            // page): the window's notice says it, and View waits until a reading is current. Two orange lines stood
            // here for that one cause ("Connection required…", "Output discarded…").
            if let loading = preview.loading {
                HStack {
                    Text(loading).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                    Spacer()
                    Button("Cancel") { preview.close() }.buttonStyle(FleetOutlineButtonStyle()).controlSize(.small)
                }
            }
            if let error = preview.shown.error {
                Text(error).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                    .accessibilityIdentifier("artifact-error")
            }
            if preview.shown.listed && preview.shown.files.isEmpty {
                Text("No supported output files are listed for this checked task.")
                    .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
            }
            ForEach(preview.shown.files) { file in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: file.isImage ? "photo" : "doc.text").foregroundStyle(FleetStyle.muted)
                    Text(file.path).font(FormMetrics.detail).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("View") { preview.view(file, context: context) }
                        .buttonStyle(FleetOutlineButtonStyle()).controlSize(.small).disabled(!isFresh || preview.loading != nil)
                        .accessibilityLabel("View \(file.path)")
                }
            }
            if let selected = preview.shown.selected {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(selected.path).font(FormMetrics.detailTitle).textSelection(.enabled)
                        Spacer()
                        Button("Close") { preview.close() }.buttonStyle(FleetOutlineButtonStyle()).controlSize(.small)
                            .accessibilityIdentifier("close-artifact")
                    }
                    if let image = preview.shown.picture {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 340)
                            .accessibilityLabel("Verified image: \(selected.path)")
                            .accessibilityIdentifier("artifact-image")
                    }
                    if let text = preview.shown.text {
                        if text.isEmpty {
                            Text("Empty text file").foregroundStyle(FleetStyle.muted)
                        } else {
                            let lines = text.lazy.filter { $0 == "\n" }.prefix(17).count + 1
                            ScrollView {
                                Text(verbatim: text).font(FormMetrics.code)
                                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }.frame(height: min(320, max(80, CGFloat(lines) * 18 + 16)))
                                .accessibilityIdentifier("artifact-text")
                        }
                    }
                    FoldRow(title: String(l10n: "Verified download · \(ByteCountFormatter.string(fromByteCount: Int64(selected.bytes), countStyle: .file))"), symbol: "checkmark.shield") {
                        VStack(alignment: .leading, spacing: 8) {
                            DetailField(title: String(l10n: "Snapshot commit"), value: selected.commit)
                            DetailField(title: "SHA-256", value: selected.sha256)
                            DetailField(title: String(l10n: "Type"), value: selected.mime)
                        }
                    }
                }.padding(12).background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
            }
        }
        // An output that shows goes with a reading that is not current, as before, and says nothing of its own.
        .onChange(of: isFresh) { _, fresh in
            if !fresh { preview.clear() }
        }
        // The outputs of one task never stand under another's: the section of a new task begins with nothing.
        .onChange(of: context) { _, _ in preview.clear() }
        .onDisappear { preview.clear() }
    }
}
