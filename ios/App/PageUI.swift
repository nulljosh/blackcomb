import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#endif

// What a page asks the browser for: dialogs, passwords, files, another app, printing.

/// One box in a dialog.
struct AskField {
    var placeholder = ""
    var text = ""
    var secure = false
}

/// Shows a dialog over the window `web` is in and returns what was typed, or nil if it was cancelled.
/// A page that is not on screen gets no dialog.
@MainActor
func ask(over web: WKWebView, title: String, message: String = "", fields: [AskField] = [],
         ok: String = "OK", cancel: Bool = true) async -> [String]? {
    #if os(macOS)
    guard let window = web.window else { return nil }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: ok)
    if cancel { alert.addButton(withTitle: "Cancel") }
    let boxes = fields.map { field -> NSTextField in
        let box: NSTextField = field.secure ? NSSecureTextField() : NSTextField()
        box.placeholderString = field.placeholder
        box.stringValue = field.text
        return box
    }
    if !boxes.isEmpty {
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: CGFloat(boxes.count) * 30))
        for (i, box) in boxes.enumerated() {
            box.frame = NSRect(x: 0, y: CGFloat(boxes.count - 1 - i) * 30 + 3, width: 260, height: 24)
            holder.addSubview(box)
        }
        alert.accessoryView = holder
        alert.window.initialFirstResponder = boxes[0]
    }
    guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
    return boxes.map(\.stringValue)
    #else
    guard var top = web.window?.rootViewController else { return nil }
    while let next = top.presentedViewController { top = next }
    // Nothing can be shown over another dialog, and an answer that never comes would hang the page.
    if top is UIAlertController || top.isBeingDismissed { return nil }
    return await withCheckedContinuation { done in
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for field in fields {
            alert.addTextField { box in
                box.placeholder = field.placeholder
                box.text = field.text
                box.isSecureTextEntry = field.secure
                box.autocapitalizationType = .none
                box.autocorrectionType = .no
            }
        }
        if cancel { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) }) }
        alert.addAction(UIAlertAction(title: ok, style: .default) { _ in
            done.resume(returning: (alert.textFields ?? []).map { $0.text ?? "" })
        })
        top.present(alert, animated: true)
    }
    #endif
}

extension Page {
    /// A page stuck opening dialogs in a loop stops being heard after five. A loop reopens at once;
    /// someone answering and then clicking again takes longer, and starts the count over.
    private func mayAsk() -> Bool {
        if Date().timeIntervalSince(lastAnswer) > 1 { dialogs = 0 }
        dialogs += 1
        return dialogs <= 5
    }

    private func who(_ frame: WKFrameInfo) -> String {
        let host = frame.securityOrigin.host
        return host.isEmpty ? "This page says" : "\(host) says"
    }

    /// Asks before a link opens another app. Counted with the page's other dialogs, so it can't nag in a loop.
    func mayLeave(for scheme: String) async -> Bool {
        guard mayAsk() else { return false }
        let yes = await ask(over: web, title: "Open in another app?",
                            message: "\(web.url?.host() ?? "This page") wants to open a \(scheme) link.", ok: "Open") != nil
        lastAnswer = Date()
        return yes
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard mayAsk() else { return }
        _ = await ask(over: webView, title: who(frame), message: message, cancel: false)
        lastAnswer = Date()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard mayAsk() else { return false }
        let yes = await ask(over: webView, title: who(frame), message: message) != nil
        lastAnswer = Date()
        return yes
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard mayAsk() else { return nil }
        let typed = await ask(over: webView, title: who(frame), message: prompt, fields: [AskField(text: defaultText ?? "")])
        lastAnswer = Date()
        return typed?.first
    }

    /// Sites behind a name and password (HTTP authentication). Certificates and the rest stay with the system.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let methods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
        guard methods.contains(space.authenticationMethod), challenge.previousFailureCount < 3 else {
            return (.performDefaultHandling, nil)
        }
        let warning = space.receivesCredentialSecurely ? "" : "\nThe connection is not secure, so others may be able to read it."
        guard let typed = await ask(over: webView, title: "Sign in to \(space.host)", message: (space.realm ?? "") + warning,
                                    fields: [AskField(placeholder: "Name"), AskField(placeholder: "Password", secure: true)],
                                    ok: "Sign In"), typed.count == 2
        else { return (.performDefaultHandling, nil) }   // the site's own "not signed in" page
        return (.useCredential, URLCredential(user: typed[0], password: typed[1], persistence: .forSession))
    }

    #if os(macOS)
    /// A page's "Choose File" button. iPhone and iPad do this by themselves.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window = webView.window else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
    #else
    /// Long press on a link: the usual menu, plus opening it in a tab.
    func webView(_ webView: WKWebView, contextMenuConfigurationFor element: WKContextMenuElementInfo) async
        -> UIContextMenuConfiguration? {
        guard let url = element.linkURL, ["http", "https"].contains(url.scheme?.lowercased()), onBackgroundTab != nil else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            let tab = UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { _ in
                self?.onBackgroundTab?(url)
            }
            return UIMenu(children: [tab] + suggested)
        }
    }
    #endif

    func webViewDidClose(_ webView: WKWebView) { onClose?(self) }

    func printPage() {
        #if os(macOS)
        guard let window = web.window else { return }
        let operation = web.printOperation(with: .shared)
        operation.view?.frame = web.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        #else
        let printer = UIPrintInteractionController.shared
        printer.printFormatter = web.viewPrintFormatter()
        if UIDevice.current.userInterfaceIdiom == .pad {   // an iPad needs somewhere to point the sheet from
            printer.present(from: CGRect(x: web.bounds.midX, y: 0, width: 1, height: 1), in: web, animated: true)
        } else {
            printer.present(animated: true)
        }
        #endif
    }
}

#if os(macOS)
/// WebKit's "Open Link in New Window" lands in a tab here, so it says so.
final class BrowserWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where item.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" {
            item.title = "Open Link in New Tab"
        }
    }
}
#else
typealias BrowserWebView = WKWebView
#endif
