@preconcurrency import AVFoundation
import FleetCore
import FleetMark
import SwiftUI
import Synchronization
import UIKit

/// Connection progress for adding a hub or pairing/claiming this phone.
enum HubConnectState: Equatable, Sendable {
    case idle
    case connecting
    case startingHub
    case connected
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .connecting, .startingHub, .connected: true
        case .idle, .failed: false
        }
    }

    var errorMessage: String? {
        if case .failed(let words) = self { return words }
        return nil
    }
}

/// Calm, consumer-friendly animated connection progress shared by `AddHubSheet` and `EnrollPage`.
/// Respects `accessibilityReduceMotion` and Dynamic Type.
struct HubConnectStatusView: View {
    let state: HubConnectState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var connectedBounce = false
    @State private var pulsing = false

    var body: some View {
        VStack(spacing: 18) {
            iconView
                .frame(width: 72, height: 72)

            VStack(spacing: 6) {
                titleView
                if state == .startingHub {
                    Text("This takes about half a minute.")
                        .font(.subheadline)
                        .foregroundStyle(Brand.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 24)
        .onAppear { updateAnimation(for: state) }
        .onChange(of: state) { _, next in updateAnimation(for: next) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityID)
    }

    private var accessibilityID: String {
        switch state {
        case .connecting: "hub-connect-connecting"
        case .startingHub: "hub-connect-starting"
        case .connected: "hub-connect-connected"
        case .idle, .failed: "hub-connect-status"
        }
    }

    @ViewBuilder
    private var iconView: some View {
        switch state {
        case .connecting:
            ZStack {
                Circle()
                    .fill(Brand.soft)
                    .scaleEffect(pulsing && !reduceMotion ? 1.08 : 0.96)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Brand.accent)
                    .symbolEffect(.rotate, isActive: !reduceMotion)
            }
        case .startingHub:
            ZStack {
                Circle()
                    .fill(Brand.soft)
                    .scaleEffect(pulsing && !reduceMotion ? 1.12 : 0.94)
                    .opacity(pulsing && !reduceMotion ? 0.85 : 0.45)
                FounderizerMark(size: 52, plate: Brand.violet)
                    .scaleEffect(pulsing && !reduceMotion ? 1.03 : 0.98)
            }
        case .connected:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 58))
                .foregroundStyle(Brand.online)
                .symbolEffect(.bounce, value: connectedBounce)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
        case .idle, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var titleView: some View {
        switch state {
        case .connecting:
            animatedHeading(String(l10n: "Connecting…"))
        case .startingHub:
            animatedHeading(String(l10n: "Starting your hub…"))
        case .connected:
            Text("Connected")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
        case .idle, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func animatedHeading(_ words: String) -> some View {
        if reduceMotion || typeSize.isAccessibilitySize {
            Text(verbatim: words)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
        } else {
            ShimmeringWords(text: words, style: .title3)
                .accessibilityLabel(words)
        }
    }

    private func updateAnimation(for next: HubConnectState) {
        switch next {
        case .connecting, .startingHub:
            connectedBounce = false
            guard !reduceMotion else { pulsing = false; return }
            pulsing = false
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        case .connected:
            pulsing = false
            if !reduceMotion {
                connectedBounce.toggle()
            }
        case .idle, .failed:
            pulsing = false
            connectedBounce = false
        }
    }
}

/// Shared friendly code entry section used in both `EnrollPage` and `AddHubSheet`.
/// Enforces strict live uppercase + auto-hyphen formatting, uses a friendly `"Enter code"` placeholder,
/// and provides an explicit prominent `Connect` button instead of silent auto-submit.
struct HubCodeEntrySection: View {
    @Binding var code: String
    let isClaim: Bool
    let canConnect: Bool
    let problem: String?
    var problemDetail: String?
    let onConnect: () -> Void
    @FocusState private var fieldFocused: Bool

    private var expectedLength: Int { isClaim ? 12 : 8 }

    private var formattedBinding: Binding<String> {
        Binding(
            get: { code },
            set: { typed in
                let formatted = MobileClient.formatCodeInput(typed, length: expectedLength)
                if formatted != code { code = formatted }
            }
        )
    }

    var body: some View {
        Section {
            TextField(
                text: formattedBinding,
                prompt: Text(String(l10n: "Enter code")).foregroundStyle(Brand.placeholder)
            ) {
                Text("Enter code")
            }
            .font(.title2.weight(.semibold))
            .tracking(2)
            .multilineTextAlignment(.center)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($fieldFocused)
            .onSubmit {
                if canConnect { onConnect() }
            }
            .padding(.vertical, 8)
            .accessibilityIdentifier("enroll-code")

            Button {
                fieldFocused = false
                onConnect()
            } label: {
                Text("Connect")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .controlSize(.large)
            .disabled(!canConnect)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .accessibilityIdentifier("enroll-send")
        } header: {
            GroupHeading(String(l10n: "The code"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !isClaim {
                    Text("In the Mac app: Settings, Servers, Add device, New code. The code works for ten minutes and once.")
                        .foregroundStyle(Brand.muted)
                }
                if let problem {
                    Text(problem)
                        .foregroundStyle(Brand.warning)
                        .accessibilityValue(problemDetail ?? "")
                        .accessibilityIdentifier("enroll-problem")
                }
            }
        }
        .brandRows()
    }
}

/// One-screen consumer-friendly sheet for connecting to a new or existing hub:
/// invite link + QR code first, manual address tucked inside a disclosure, smooth animated transitions
/// into code entry, post-claim hub startup polling, and a spring-animated Connected confirmation.
struct AddHubSheet: View {
    let store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Step: Equatable {
        case entry
        case enterCode(isClaim: Bool)
    }

    @State private var step: Step = .entry
    @State private var connectState: HubConnectState = .idle
    @State private var linkText = ""
    @State private var manualAddress = ""
    @State private var manualExpanded = false
    @State private var code = ""
    @State private var pendingBind: String?
    @State private var pendingHub: URL?
    @State private var showingScanner = false

    private var canContinueLink: Bool {
        !connectState.isBusy && !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canContinueManual: Bool {
        !connectState.isBusy && !manualAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canSubmitCode(isClaim: Bool) -> Bool {
        guard !connectState.isBusy else { return false }
        return isClaim
            ? MobileClient.normalizedClaimCode(code) != nil
            : MobileClient.normalizedCode(code) != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if connectState.isBusy {
                    VStack {
                        Spacer(minLength: 0)
                        HubConnectStatusView(state: connectState)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.canvas)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    Form {
                        switch step {
                        case .entry:
                            entryContent
                        case .enterCode(let isClaim):
                            codeContent(isClaim: isClaim)
                        }
                    }
                    .brandPage()
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity
                    ))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15), value: step)
            .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15), value: connectState)
            .navigationTitle("Add hub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if connectState != .connected {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .fullScreenCover(isPresented: $showingScanner) {
                QRScannerSheet { scanned in
                    showingScanner = false
                    linkText = scanned
                    Task { await handleLinkInput(scanned) }
                }
            }
        }
    }

    @ViewBuilder
    private var entryContent: some View {
        Section {
            VStack(spacing: 12) {
                FounderizerMark(size: 52, plate: Brand.violet)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowBackground(Brand.canvas)
        }
        .listRowSeparator(.hidden)

        Section {
            TextField(
                text: $linkText,
                prompt: Text(String(l10n: "Paste invite link")).foregroundStyle(Brand.placeholder)
            ) {
                Text("Invite link")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.continue)
            .onSubmit {
                if canContinueLink { Task { await handleLinkInput(linkText) } }
            }
            .accessibilityIdentifier("add-hub-link")

            if canContinueLink {
                Button {
                    Task { await handleLinkInput(linkText) }
                } label: {
                    Text("Continue")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
                .controlSize(.large)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                .accessibilityIdentifier("add-hub-continue-link")
            }

            Button {
                showingScanner = true
            } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!QRScannerSheet.isCameraAvailable)
            .accessibilityIdentifier("add-hub-scan-qr")
        } header: {
            GroupHeading(String(l10n: "Invite link"))
        } footer: {
            if let error = connectState.errorMessage {
                Text(error)
                    .foregroundStyle(Brand.warning)
                    .accessibilityIdentifier("add-hub-error")
            }
        }
        .brandRows()

        Section {
            DisclosureGroup("Enter address manually", isExpanded: $manualExpanded) {
                TextField(
                    text: $manualAddress,
                    prompt: Text(verbatim: "hub.example").foregroundStyle(Brand.placeholder)
                ) {
                    Text("Address")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.continue)
                .onSubmit {
                    if canContinueManual { Task { await handleManualInput(manualAddress) } }
                }
                .accessibilityIdentifier("add-hub-manual-address")

                Button {
                    Task { await handleManualInput(manualAddress) }
                } label: {
                    Text("Continue")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
                .controlSize(.large)
                .disabled(!canContinueManual)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                .accessibilityIdentifier("add-hub-continue-manual")
            }
            .accessibilityIdentifier("add-hub-manual-disclosure")
        }
        .brandRows()
    }

    @ViewBuilder
    private func codeContent(isClaim: Bool) -> some View {
        HubCodeEntrySection(
            code: $code,
            isClaim: isClaim,
            canConnect: canSubmitCode(isClaim: isClaim),
            problem: connectState.errorMessage,
            problemDetail: store.enrollDetail,
            onConnect: {
                Task { await submitCode(isClaim: isClaim) }
            }
        )

        Section {
            Button("Use another hub") {
                code = ""
                pendingBind = nil
                pendingHub = nil
                connectState = .idle
                step = .entry
            }
            .foregroundStyle(Brand.accent)
            .accessibilityIdentifier("add-hub-change")
        }
        .brandRows()
    }

    // MARK: Flow logic

    private func handleLinkInput(_ raw: String) async {
        guard let parsed = HubInviteLink.parse(raw),
              parsed.hub.host?.lowercased() != SampleHub.host else {
            connectState = .failed(String(l10n: "Enter a valid invite link or hub address."))
            return
        }
        await connect(to: parsed)
    }

    private func handleManualInput(_ raw: String) async {
        guard let url = try? MobileClient.normalizedAddress(raw),
              url.host?.lowercased() != SampleHub.host else {
            connectState = .failed(MobileError.invalidAddress.localizedDescription)
            return
        }
        await connect(to: HubInviteLink(hub: url, code: nil, codeKind: nil, bind: nil))
    }

    private func connect(to parsed: HubInviteLink) async {
        pendingHub = parsed.hub
        pendingBind = parsed.bind
        connectState = .connecting

        // If the link already carried a code, automatically run claim or enroll with animated progress.
        if let linkCode = parsed.code, !linkCode.isEmpty {
            let join = UUID()
            store.joins.insert(join)
            let releaseJoining: () -> Void = {
                _ = store.joins.remove(join)
            }
            defer { releaseJoining() }
            await store.prepareHub(parsed.hub)

            let useClaim: Bool
            if parsed.codeKind == .claim {
                useClaim = true
            } else if parsed.codeKind == .enroll {
                useClaim = false
            } else {
                useClaim = await store.client.isUnclaimed(at: parsed.hub)
            }

            if useClaim {
                code = MobileClient.formatCodeInput(linkCode, length: 12)
                await runClaim(code: code, at: parsed.hub, onJoined: releaseJoining)
            } else {
                code = MobileClient.formatCodeInput(linkCode, length: 8)
                await runEnroll(code: code, bind: parsed.bind, at: parsed.hub, onJoined: releaseJoining)
            }
            return
        }

        // No code in input: check whether this phone already has a key for this hub, or probe the hub first
        // so an unreachable typo never pollutes savedHubs or disrupts the active hub.
        let targetKeyHolder = store.baseDeviceKey.forHub(parsed.hub)
        if targetKeyHolder.has || store.isActiveHub(parsed.hub.absoluteString) {
            await store.prepareHub(parsed.hub)
            await store.checkUnclaimed()
            if store.hubUnclaimed {
                code = ""
                step = .enterCode(isClaim: true)
                connectState = .idle
                return
            }
            await store.refresh()
            if store.hubUnclaimed {
                code = ""
                step = .enterCode(isClaim: true)
                connectState = .idle
            } else if store.needsEnrollment {
                code = ""
                step = .enterCode(isClaim: false)
                connectState = .idle
            } else if store.snapshot != nil && store.readError == nil {
                await finishConnected()
            } else {
                connectState = .failed(store.readError ?? store.keyWords ?? MobileError.noAnswer.localizedDescription)
            }
            return
        }

        if await store.client.isUnclaimed(at: parsed.hub) {
            await store.prepareHub(parsed.hub)
            store.hubUnclaimed = true
            code = ""
            step = .enterCode(isClaim: true)
            connectState = .idle
            return
        }

        do {
            _ = try await store.client.snapshot(at: parsed.hub, key: nil, database: nil, etag: nil)
            await store.prepareHub(parsed.hub)
            await store.refresh()
            if store.snapshot != nil && store.readError == nil {
                await finishConnected()
            } else if store.needsEnrollment {
                code = ""
                step = .enterCode(isClaim: false)
                connectState = .idle
            } else {
                connectState = .failed(store.readError ?? MobileError.noAnswer.localizedDescription)
            }
        } catch let error as MobileError {
            if let auth = error.auth,
               ["device_not_enrolled", "device_key_required", "device_key_mismatch"].contains(auth) {
                await store.prepareHub(parsed.hub)
                code = ""
                step = .enterCode(isClaim: false)
                connectState = .idle
            } else {
                connectState = .failed(MobileError.enrollWords(error))
            }
        } catch {
            connectState = .failed(MobileError.enrollWords(.noAnswer))
        }
    }

    private func submitCode(isClaim: Bool) async {
        let target = pendingHub ?? store.hub
        connectState = .connecting
        if isClaim {
            await runClaim(code: code, at: target)
        } else {
            await runEnroll(code: code, bind: pendingBind, at: target)
        }
    }

    private func runClaim(code typed: String, at target: URL, onJoined: (() -> Void)? = nil) async {
        let problem = await store.claim(code: typed, read: false)
        if let problem {
            step = .enterCode(isClaim: true)
            connectState = .failed(problem)
            return
        }
        onJoined?()
        connectState = .startingHub
        let ready = await store.waitForClaimedHub(at: target)
        if ready {
            await finishConnected()
        } else {
            step = .enterCode(isClaim: true)
            connectState = .failed(String(l10n: "Your hub is still starting. Try again in a moment."))
        }
    }

    private func runEnroll(code typed: String, bind: String?, at target: URL, onJoined: (() -> Void)? = nil) async {
        let problem = await store.enroll(code: typed, bind: bind, read: false)
        if let problem {
            step = .enterCode(isClaim: false)
            connectState = .failed(problem)
            return
        }
        onJoined?()
        await store.refresh()
        await finishConnected()
    }

    private func finishConnected() async {
        await store.readDevice()
        code = ""
        connectState = .connected
        try? await Task.sleep(for: .milliseconds(900))
        store.chatRoute = []
        store.tab = .chats
        dismiss()
    }
}

// MARK: - QR Code Scanner (AVFoundation)

/// Camera sheet for scanning a Founderizer QR code on iOS devices; safely guarded when camera is unavailable.
struct QRScannerSheet: View {
    let onScan: @MainActor @Sendable (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permission: Permission = .checking

    enum Permission {
        case checking, granted, denied, unavailable
    }

    static var isCameraAvailable: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return AVCaptureDevice.default(for: .video) != nil
        #endif
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch permission {
            case .granted:
                QRScannerRepresentable(onScan: onScan)
                    .ignoresSafeArea()
                viewfinderOverlay
            case .checking:
                ProgressView()
                    .tint(.white)
            case .denied:
                messageView(String(l10n: "Camera access is turned off. Allow Camera in Settings to scan a QR code."))
            case .unavailable:
                messageView(String(l10n: "Camera is not available on this device."))
            }
        }
        .overlay(alignment: .topLeading) {
            Button("Cancel") { dismiss() }
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.5), in: Capsule())
                .padding(.top, 16)
                .padding(.leading, 16)
        }
        .task { await checkPermission() }
    }

    private var viewfinderOverlay: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.85), lineWidth: 2.5)
                .frame(width: 240, height: 240)
            Text("Point the camera at the QR code.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: Capsule())
        }
        .allowsHitTesting(false)
    }

    private func messageView(_ words: String) -> some View {
        Text(verbatim: words)
            .font(.body)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(32)
    }

    private func checkPermission() async {
        guard Self.isCameraAvailable else {
            permission = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permission = .granted
        case .notDetermined:
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            permission = allowed ? .granted : .denied
        case .denied, .restricted:
            permission = .denied
        @unknown default:
            permission = .denied
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onScan: @MainActor @Sendable (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(onScan: onScan)
    }

    func updateUIViewController(_ controller: QRScannerViewController, context: Context) {}
}

private final class QRMetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let scannedOnce = Mutex(false)
    private let session: AVCaptureSession
    private let onScan: @MainActor @Sendable (String) -> Void

    init(session: AVCaptureSession, onScan: @escaping @MainActor @Sendable (String) -> Void) {
        self.session = session
        self.onScan = onScan
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return }

        let shouldDeliver = scannedOnce.withLock { already -> Bool in
            guard !already else { return false }
            already = true
            return true
        }
        guard shouldDeliver else { return }

        session.stopRunning()
        let deliver = onScan
        Task { @MainActor in
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            deliver(value)
        }
    }
}

private final class QRScannerViewController: UIViewController {
    private let onScan: @MainActor @Sendable (String) -> Void
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.founderizer.qr-scanner")
    private var relay: QRMetadataRelay?
    private var previewLayer: AVCaptureVideoPreviewLayer?

    init(onScan: @escaping @MainActor @Sendable (String) -> Void) {
        self.onScan = onScan
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let previewLayer {
            previewLayer.frame = view.bounds
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        nonisolated(unsafe) let capture = session
        sessionQueue.async {
            if !capture.isRunning { capture.startRunning() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        nonisolated(unsafe) let capture = session
        sessionQueue.async {
            if capture.isRunning { capture.stopRunning() }
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        let metadataRelay = QRMetadataRelay(session: session, onScan: onScan)
        relay = metadataRelay
        output.setMetadataObjectsDelegate(metadataRelay, queue: sessionQueue)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
    }
}
