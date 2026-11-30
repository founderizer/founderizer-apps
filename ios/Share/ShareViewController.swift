import SwiftUI
import UIKit

// The share extension's own file. The app's target compiles it too in Debug only, so that the iPhone's
// tests reach it (`SampleFleetTests`); the app that ships holds none of it.
#if SHARE_EXTENSION || DEBUG

/// **Founderizer in the share sheet of every app** (`ShareModel` says what it does). iOS starts this controller in a
/// process of its own when the owner picks Founderizer; it hosts the two SwiftUI pages and ends the request when the
/// hub confirmed the message, or when the owner closes the sheet. A swipe down closes it as the close button does, also
/// while its files go up, which stop (`ShareModel.cancel`). **While the message itself goes (15 s at most) the sheet
/// holds a swipe** (`isModalInPresentation`; the readers of 26 November 2026): a swipe then took the sheet away with
/// no line when the hub did not confirm, and he shared the message again.
final class ShareViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private var model: ShareModel?

    /// A check gives the sheet a model of its own (`SampleFleetTests`); iOS makes the sheet with none, and the sheet
    /// makes its own. (The app compiles this file too, only so that the iPhone's tests reach it.)
    convenience init(model: ShareModel) {
        self.init(nibName: nil, bundle: nil)
        self.model = model
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(named: "BrandCanvas")
        let model = self.model ?? ShareModel(
            finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) },
            cancel: { [weak self] in self?.cancel() })
        self.model = model
        let host = UIHostingController(rootView: ShareRoot(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { await model.take(items) }
        holdWhileTheMessageGoes()
    }

    /// The sheet holds a swipe only while the message's own request goes (`ShareModel.messageGoes`).
    private func holdWhileTheMessageGoes() {
        withObservationTracking { isModalInPresentation = model?.messageGoes == true } onChange: { [weak self] in
            Task { @MainActor in self?.holdWhileTheMessageGoes() }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        (navigationController ?? self).presentationController?.delegate = self
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let model { model.cancel() } else { cancel() }
    }

    private func cancel() {
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}

#endif
