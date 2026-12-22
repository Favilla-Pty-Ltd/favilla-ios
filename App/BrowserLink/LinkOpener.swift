// LinkOpener.swift - the browser link opened from outside the app (firmware
// issue #144, 22 Dec 2026): the phone's own camera reads the extension's QR as
// https://favillakey.io/link/#... and iOS hands the link to the app.
//
// Any web page on the phone can open such a link, so nothing is relaxed for
// it: it goes to the same page and the same checks as a scan (expiry,
// signature, paired, the pairing page, the warning). The link holds the site
// and the username: it is never logged and is kept only until the page has it.

import SwiftUI
import UIKit

@MainActor
final class LinkOpener: ObservableObject {
    static let shared = LinkOpener()

    /// Browser link pages on screen (the one from VAULT > the plus counts too).
    var pagesOpen = 0
    /// Goes up when a link arrives for a page that is already open.
    @Published private(set) var arrived = 0
    private var waiting: String?
    private var last: (text: String, at: Date)?

    /// The link an open page was told about, once.
    func take() -> String? { defer { waiting = nil }; return waiting }

    /// True when the address is the browser link's and was taken here. iOS can
    /// hand one link over twice (as a URL and as a web activity): the second
    /// within a few seconds is the same tap, not a second QR.
    @discardableResult
    func open(_ url: URL?) -> Bool {
        guard let url, LinkOpener.isOurs(url) else { return false }
        let text = url.absoluteString
        if let last, last.text == text, Date().timeIntervalSince(last.at) < 5 { return true }
        last = (text, Date())
        Bunker.log("browser link: a link from outside the app")       // never the link itself
        if pagesOpen > 0 { waiting = text; arrived += 1 } else { present(text, tries: 10) }
        return true
    }

    /// favillakey.io/link/ over https. What follows is the reader's to judge
    /// (BrowserLink.readQr takes the address exactly as written, or refuses).
    static func isOurs(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "favillakey.io" && (url.path == "/link/" || url.path == "/link")
    }

    /// Over whatever is on screen: Home, VAULT, NOSTR, BITCOIN, Settings or
    /// another sheet. From a cold start the window may not be up yet.
    private func present(_ text: String, tries: Int) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow ?? scenes.compactMap(\.keyWindow).first
        guard var top = window?.rootViewController else {
            guard tries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.present(text, tries: tries - 1) }
            return
        }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(BrowserLinkView(initial: text) { [weak host] in host?.dismiss(animated: true) })
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: true)
    }
}
