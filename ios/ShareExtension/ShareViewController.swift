import UIKit
import UniformTypeIdentifiers

/// Share extension principal class (iPhone and iPad). Takes the web link from Safari's share sheet,
/// leaves it in the app group inbox (`ShareInbox`), and closes. Blackcomb opens it as a new tab.
///
/// Not built yet: this folder is outside the targets in ios/project.yml. When the extension is
/// registered with Apple (app group, bundle ID, signing), add a share extension target that compiles
/// this file together with ios/App/ShareInbox.swift, and give it the same app group entitlement.
final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        saveLink()
    }

    private func saveLink() {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) else {
            finish()
            return
        }
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
            if let url = item as? URL {
                ShareInbox.add(url, to: UserDefaults(suiteName: ShareInbox.suiteName))
            }
            DispatchQueue.main.async { self.finish() }
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
