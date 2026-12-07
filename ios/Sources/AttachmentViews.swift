import FleetCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The "+" of a composer: the owner picks pictures from the library or a file from Files (owner feature
/// `attachments`). What comes back goes to the store, which writes the bytes on this phone before anything travels.
struct AttachmentButton: View {
    let store: MobileStore
    /// The composer that the files belong to: one chat, or one open item of Needs you.
    let composer: String
    /// A plain "+" with its 44-point touch, as it stands inside a chat's glass composer (D-6); a round button beside
    /// an answer's field otherwise.
    var bare = false
    /// **The picker that is up** (#201): one value, so the library and Files are never both asked for; they were two
    /// flags, each set by its own press.
    enum Picker: Equatable { case none, photos, files }
    @State private var picker = Picker.none
    @State private var picked: [PhotosPickerItem] = []
    /// **The picks that are being taken, one after the other** (#201): each pick waits for the one before it and reads
    /// the message's room again at each file. Two picks side by side each counted the room at their start, and the
    /// second one's last files ended on the line "A message carries at most 4 files.".
    @State private var taking: Task<Void, Never>?
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 30

    /// How many more files this message may carry.
    private var room: Int { max(0, MessageAttachment.perMessage - store.stagedFiles(for: composer).count) }

    var body: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { picker = .photos }
            Button("Files", systemImage: "folder") { picker = .files }
        } label: {
            if bare {
                // Two thirds of the round one's size, so it grows with the text as far as the composer lets it: it
                // stood at 20 points beside the text of the largest sizes.
                Image(systemName: "plus")
                    .font(.system(size: size * 2 / 3, weight: .medium))
                    .foregroundStyle(room > 0 ? Brand.muted : Color(.tertiaryLabel))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            } else {
                // A 44-point touch around the 30-point circle, as Send has; the composer keeps the circle's size.
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: size))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(room > 0 ? Color.secondary : Color(.tertiaryLabel))
                    .frame(width: max(44, size), height: max(44, size))
                    .contentShape(Rectangle())
            }
        }
        .padding(bare ? 0 : -(max(44, size) - size) / 2)
        // (and while this phone's key is not in hand: a file then waits for it, as every write does)
        .disabled(room == 0 || store.storageError != nil || store.keyIsHeldBack)
        // **Every part of it named for VoiceOver** (fix round 2, item 56): the system's menu put a second, unnamed
        // button inside "Add a file" on every composer and answer box. VoiceOver reads the same menu, by its words.
        // **One name** (fix round 3, HIG): the menu read "Add a file, Photos". The button is "Add a file", and its two
        // ways are its actions.
        .accessibilityRepresentation {
            Button("Add a file") { picker = .photos }
                .accessibilityActions {
                    Button("Photos") { picker = .photos }
                    Button("Files") { picker = .files }
                }
        }
        .accessibilityIdentifier("add-file")
        .photosPicker(isPresented: isUp(.photos), selection: $picked, maxSelectionCount: room, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            take { fleet in await takePhotos(items, of: fleet) }
        }
        .fileImporter(isPresented: isUp(.files), allowedContentTypes: Self.fileTypes(office: store.supportsOfficeFiles),
                      allowsMultipleSelection: true) { result in
            take { fleet in await takeFiles(result, of: fleet) }
        }
    }

    /// `which` is the picker that is up: the system's end of it puts none up, and never ends the other one.
    private func isUp(_ which: Picker) -> Binding<Bool> {
        Binding(get: { picker == which }, set: { up in
            if up { picker = which } else if picker == which { picker = .none }
        })
    }

    /// One pick is taken after the picks before it (`taking`). **It ends by itself, and is never stopped**: the files
    /// that he picked are his message's, also when he leaves the page meanwhile. It stops only when the phone reads
    /// another hub or generation (`fleet`: `MobileStore.filesGeneration` at his pick), whose composers are not his
    /// pick's.
    private func take(_ pick: @escaping @MainActor (Int) async -> Void) {
        let before = taking, fleet = store.filesGeneration
        taking = Task { @MainActor in
            await before?.value
            await pick(fleet)
        }
    }

    /// The types that the hub takes, as the Files picker names them: Word, Excel and PowerPoint too for a hub with the
    /// feature `office_files` (`MessageAttachment.sendable`).
    private static let types: [UTType] = [.png, .jpeg, .gif, .webP, .pdf, .zip, .plainText, .commaSeparatedText,
                                          .json, UTType(filenameExtension: "md") ?? .plainText]
    private static let officeTypes: [UTType] =
        MessageAttachment.agentTypes.values.sorted().compactMap { UTType(filenameExtension: $0) }
    private static func fileTypes(office: Bool) -> [UTType] { office ? types + officeTypes : types }

    /// A picture from the library. An iPhone photo is HEIC and a photo is large, so the bytes become a JPEG of a size
    /// that travels well; a PNG (a screenshot) goes as it is.
    private func takePhotos(_ items: [PhotosPickerItem], of fleet: Int) async {
        for item in items {
            // the message's room, read again at each file: a pick before this one may have filled it
            guard room > 0, store.filesGeneration == fleet else { return }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    store.fileFailed(String(l10n: "That picture did not open."))
                    continue
                }
                let picture = try MessageAttachment.imageForSending(data)
                let name = item.itemIdentifier.map { "photo-\(String($0.prefix(8))).\(picture.mime == "image/png" ? "png" : "jpg")" }
                    ?? "photo.\(picture.mime == "image/png" ? "png" : "jpg")"
                await store.stage(picture.data, name: name, mime: picture.mime, for: composer, sending: false)
                // each one shows at once and goes up while the next one loads; one run sends them in turn
                Task { await store.sendStaged(in: composer) }
            } catch {
                store.fileFailed((error as? LocalizedError)?.errorDescription ?? String(l10n: "That picture did not open."))
            }
        }
    }

    /// A file from Files. The picker gives a place outside this app, so the bytes are read while that place is open
    /// and nothing else is kept.
    private func takeFiles(_ result: Result<[URL], Error>, of fleet: Int) async {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result {
                store.fileFailed(String(l10n: "That file did not open."), detail: error.localizedDescription)
            }
            return
        }
        for url in urls {
            // the message's room, read again at each file: a pick before this one may have filled it
            guard room > 0, store.filesGeneration == fleet else { return }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            guard let mime = MessageAttachment.mime(forName: url.lastPathComponent, office: store.supportsOfficeFiles) else {
                store.fileFailed(MessageAttachment.typeWords(office: store.supportsOfficeFiles))
                continue
            }
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
                store.fileFailed(String(l10n: "That file did not open."))
                continue
            }
            if mime.hasPrefix("image/"), let picture = try? MessageAttachment.imageForSending(data) {
                await store.stage(picture.data, name: url.lastPathComponent, mime: picture.mime, for: composer,
                                  sending: false)
            } else {
                await store.stage(data, name: url.lastPathComponent, mime: mime, for: composer, sending: false)
            }
            Task { await store.sendStaged(in: composer) }
        }
    }
}

/// The files that wait in one composer: a picture shows itself, another file its kind. Each one says when it is
/// going up or did not go, and the x takes it out again.
struct AttachmentStrip: View {
    let store: MobileStore
    let composer: String
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 54
    /// nil: the files that still wait in the composer. A list of numbers: only those files, as a message that is on
    /// its way shows them, and none of them can be taken out any more.
    var sending: [Int]?
    /// The records of files that the hub took and that left the composer, which the row draws until its item folds.
    var held: [MobileStore.StagedFile]?

    private var files: [MobileStore.StagedFile] {
        if let held { return held }
        // (every request of the Outbox that this composer's files go with, in any lane: R23)
        let onItsWay = store.filesOnTheirWay(in: composer)
        return store.stagedFiles(for: composer).filter { file in
            guard let id = file.attachmentID else { return sending == nil }
            return sending.map { $0.contains(id) } ?? !onItsWay.contains(id)
        }
    }

    var body: some View {
        if !files.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(files) { file in
                        // a voice note waits as its chip, "Voice note · 0:12" (element 3)
                        if file.mime == VoiceNote.mime {
                            VoiceNoteChip(store: store, file: file, composer: composer, removable: sending == nil)
                        } else {
                            chip(file)
                        }
                    }
                }
                .padding(.top, 8)
            }
            .scrollClipDisabled()
        }
    }

    private func chip(_ file: MobileStore.StagedFile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                StagedPicture(store: store, file: file, side: side)
                if sending == nil {
                    // A 44-point touch around the 17-point mark, which keeps its place in the picture's corner.
                    Button {
                        store.removeStaged(file, for: composer)
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.55))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(-13.5)
                    .padding(3)
                    .accessibilityLabel("Take \(file.name) out")
                }
            }
            Text(file.failure == nil ? file.name : String(l10n: "Not sent"))
                .font(.caption2).foregroundStyle(file.failure == nil ? Brand.muted : Brand.warning)
                .lineLimit(1).truncationMode(.middle).frame(width: side, alignment: .leading)
        }
        .accessibilityIdentifier("staged-\(file.name)")
    }
}

/// One staged file as a 54-point square: the picture itself, or the symbol of its kind, with a mark while it goes up
/// and a Retry when it did not.
private struct StagedPicture: View {
    let store: MobileStore
    let file: MobileStore.StagedFile
    let side: CGFloat
    @State private var picture: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.bubble)
            if let picture {
                Image(decorative: picture, scale: 1)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: file.mime.hasPrefix("image/") ? "photo" : "doc")
                    .font(.title3).foregroundStyle(.secondary)
            }
            if store.uploading.contains(file.requestID) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.45))
                ProgressView().controlSize(.small).tint(.white)
            } else if file.failure != nil {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.45))
                Button {
                    guard let composer = store.composerOf(file) else { return }
                    Task { await store.upload(file, for: composer) }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 17)).foregroundStyle(Brand.warning)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send \(file.name) again")
            }
        }
        .frame(width: side, height: side)
        .task(id: file.requestID) { picture = store.stagedThumbnail(file) }
    }
}

/// **A picture has its slot from the first frame, and keeps it** (T-34): its size is decided once, when the tile
/// first draws. A picture this phone already holds takes its own shape with the box's area, so a tall screenshot
/// stands as tall as a wide picture is wide: in the 240 × 150 box it was 91 points wide, 2.7 times narrower than the
/// grey box around it. A picture that is still on its way has the 240 × 150 box and is fitted into it when its bytes
/// come, so nothing around it moves. The hub does not send a picture's size; with it, every slot would take the
/// picture's shape from the first frame.
private struct PictureTile: View {
    let store: MobileStore
    let file: MessageAttachment
    @State private var slot: CGSize

    init(store: MobileStore, file: MessageAttachment) {
        self.store = store
        self.file = file
        _slot = State(initialValue: Self.slot(for: store.picture(of: file)))
    }

    /// The chat's box for a picture whose shape is not known.
    static let box = CGSize(width: 240, height: 150)
    /// The tallest a picture stands.
    static let tallest: CGFloat = 280

    /// The picture's own shape with the box's area, no wider than the box and no taller than `tallest`.
    static func slot(for picture: CGImage?) -> CGSize {
        guard let picture, picture.width > 0, picture.height > 0 else { return box }
        let ratio = CGFloat(picture.width) / CGFloat(picture.height)
        var width = (box.width * box.height * ratio).squareRoot()
        var height = width / ratio
        if width > box.width { width = box.width; height = width / ratio }
        if height > tallest { height = tallest; width = height * ratio }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    var body: some View {
        ZStack {
            Brand.bubble
            if let picture = store.picture(of: file) {
                Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                // **Until it comes, the grey plate and the photo mark; "Reading…" only after a second** (fix round 3,
                // item 45, as the Mac's tile). **The words' room is kept from the first frame** (T-34, fix round
                // 3d), so the mark stands where it will stand: it slid 8 points up when the words came.
                VStack(spacing: 6) {
                    Image(systemName: file.symbol).font(.title3).foregroundStyle(.secondary)
                    ZStack {
                        Text("Reading…").font(.footnote).hidden()
                        Held { Text("Reading…").font(.footnote).foregroundStyle(Brand.muted) }
                    }
                }
            }
        }
        .shrinksToRoom(slot)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // Read again after a new hub or generation, which empties the store's files, and when this tile's number
        // names another file: a tile that SwiftUI keeps would stand on "Reading…" for ever.
        .task(id: "\(store.filesGeneration) \(file.sha256)") {
            if store.picture(of: file) == nil { await store.load(file) }
        }
    }
}

/// **A picture's tile is never wider than the room that it is given** (`PictureTile`, a picture that did not come): at
/// its own size where the room takes it, else as wide as the room, in its own shape. A fixed 240 points under his
/// bubble's 75-point room was wider than the column of a 320-point screen (an iPhone mini with Display Zoom), and it
/// made the whole chat wider than the screen, cut at both edges (the readers of 1 December 2026).
private struct ShrinkToRoom: Layout {
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(size.width, max(0, proposal.width ?? size.width))
        // a whole number of points high, as the slots are (`PictureTile.slot`)
        return CGSize(width: width, height: size.width > 0 ? (width * size.height / size.width).rounded() : size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

private extension View {
    /// This view at `size`, or narrower in the same shape where the room is narrower (`ShrinkToRoom`).
    func shrinksToRoom(_ size: CGSize) -> some View { ShrinkToRoom(size: size) { self } }
}

/// The files of one message, under its text: a picture is shown, another file is a row with its kind, its name and
/// its size. A tap opens it in the system's own viewer, from bytes whose SHA-256 the app checked.
struct AttachmentGallery: View {
    /// **A file's size, ≥ 5:1 on his dark bubble** (fix round 3, item 30): the quiet colour read 4.72:1 on #303030 there.
    static let sizeInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark && traits.accessibilityContrast != .high
            ? UIColor(red: 0xAE / 255, green: 0xAE / 255, blue: 0xB2 / 255, alpha: 1)
            : UIColor(named: "BrandMuted", in: nil, compatibleWith: traits) ?? .secondaryLabel
    })

    let store: MobileStore
    let files: [MessageAttachment]
    var alignment: HorizontalAlignment = .trailing
    @State private var opened: URL?

    var body: some View {
        VStack(alignment: alignment, spacing: 8) {
            ForEach(files) { file in
                if file.isImage && store.didNotLoad(file) {
                    notLoaded(file)
                } else {
                    Button { open(file) } label: { item(file) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(file.name), \(file.sizeWords)")
                        .accessibilityIdentifier("file-\(file.id)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        .quickLookPreview($opened)
    }

    @ViewBuilder private func item(_ file: MessageAttachment) -> some View {
        if file.isImage {
            PictureTile(store: store, file: file)
        } else {
            HStack(spacing: 10) {
                Image(systemName: file.symbol).font(.title3).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.subheadline)
                        .lineLimit(1).truncationMode(.middle)
                    Text(file.sizeWords)
                        .font(.caption).foregroundStyle(Self.sizeInk)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Brand.bubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            // On the gallery's side (margins pass, fault 1): under his bubble the row stood at the left of its
            // 240 points and stopped 40.7 points before the bubble's right edge, where his pictures end.
            .frame(maxWidth: 240, alignment: alignment == .trailing ? .trailing : .leading)
            .task { await store.load(file) }
        }
    }

    /// **A picture that did not come says so on its tile, with a ↻ that reads it again** (the owner's yes of 28
    /// October 2026 to D-7). The tile keeps its place and its size, so nothing moves when the picture comes; it said
    /// nothing and drew the kind's symbol for ever, and the reason stood under the composer.
    private func notLoaded(_ file: MessageAttachment) -> some View {
        ZStack {
            Brand.bubble
            // Its name and "Not loaded" (fix round 3, item 45); after ↻ the tile reads again, quiet for a second.
            VStack(spacing: 4) {
                Text(file.name).font(.footnote).lineLimit(1).truncationMode(.middle).padding(.horizontal, 40)
                Text("Not loaded").font(.footnote).foregroundStyle(Brand.warning)
            }
        }
        .shrinksToRoom(PictureTile.box)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .topTrailing) {
            // A 28-point circle with the platform's 44-point touch around it.
            Button { Task { await store.readAgain(file) } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 28, height: 28)
                    .background(Brand.surface, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(2)
            .accessibilityLabel("Read \(file.name) again")
            .accessibilityIdentifier("reload-\(file.id)")
        }
    }

    /// The system's viewer opens a file, never an address: the bytes come from the hub, checked, and are written
    /// where only this app can read them.
    private func open(_ file: MessageAttachment) {
        Task { if let place = await Self.place(of: file, store: store) { opened = place } }
    }

    /// **Where the system's viewer opens a file of the hub, at full screen** (`quickLookPreview`): its bytes, read with
    /// this phone's own read and checked, written where only this app reads them; nil when they did not come or did
    /// not write. A file of a message and a picture of a request's option (`NeedPictures`) open the same way. **A press
    /// while the file's own read runs (its tile's) waits for that read**, and opens the file when it came: `load`
    /// returns at once then, and the press opened nothing. A read that failed says so where it says it for any read:
    /// a picture's tile "Not loaded", the line under a composer for another file.
    static func place(of file: MessageAttachment, store: MobileStore) async -> URL? {
        await store.load(file)
        // the read that ran before the press: it ends with the bytes or with its failure, within the read's own limit
        // (a read that a new generation overtook ends, and the next one is no read of this press)
        if store.heldBytes(of: file) == nil { await store.untilReadEnds(file) }
        guard let data = store.heldBytes(of: file) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attachments", isDirectory: true)
        let place = folder.appendingPathComponent("\(file.id)-\(file.name)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: place, options: [.atomic, .completeFileProtection])
            return place
        } catch {
            store.fileFailed(String(l10n: "This file did not open on the phone."), detail: error.localizedDescription)
            return nil
        }
    }
}
