import UIKit
import UniformTypeIdentifiers

/// Share extension principal class (iPhone and iPad). Takes the web link from Safari's share sheet,
/// asks where it should go, leaves it in the app group inbox (`ShareInbox`), and closes. Blackcomb
/// opens it in a new tab or the second Pair pane the next time it comes forward.
///
/// Not in the app yet: the BlackcombShare target in ios/project.yml builds it on its own. When the
/// app group and bundle ID are registered with Apple, give the extension and the iOS app the
/// `ShareInbox.suiteName` app group entitlement, set up signing for the extension, and add it to the
/// Blackcomb target's dependencies (iOS only) so it is embedded.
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
            DispatchQueue.main.async {
                if let url = item as? URL { self.ask(url) } else { self.finish() }
            }
        }
    }

    private func ask(_ url: URL) {
        let alert = UIAlertController(title: "Blackcomb", message: url.absoluteString, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Open in New Tab", style: .default) { _ in self.save(url, pair: false) })
        alert.addAction(UIAlertAction(title: "Open in Pair", style: .default) { _ in self.save(url, pair: true) })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in self.finish() })
        present(alert, animated: true)
    }

    private func save(_ url: URL, pair: Bool) {
        ShareInbox.add(url, pair: pair, to: UserDefaults(suiteName: ShareInbox.suiteName))
        finish()
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
