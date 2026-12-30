// NostrClientView.swift - the Nostr client: the KEY's own PWA in a web view (7 Nov 2026).
//
// The page is Nostr/pwa.html, a copy of favilla-key-firmware src/pwa.html (see
// Nostr/PWA_SOURCE.txt and scripts/sync_pwa.sh), served from the app bundle at
// favilla://localhost/. Nostr/bridge.js catches its calls to the KEY and hands
// them to KeyApi (Bluetooth or Wi-Fi). Relays, media and everything else go out
// over the phone's own internet, exactly as in Safari.
//
// Rules for the web view:
//  - only the bundled page is ever loaded in it; links open in Safari;
//  - camera and microphone (pairing QR, calls) are granted to the bundled page only;
//  - the page's storage (localStorage) persists in the app's default data store.

import Combine
import SwiftUI
import WebKit

struct NostrClientView: UIViewRepresentable {
    var onOpenSettings: () -> Void
    var onOpenModes: () -> Void = {}
    /// bridge.js couldn't put its NOSTR chip in the page's header.
    var onChipMissing: () -> Void = {}
    /// The page's background colour (status bar strip) as it changes with the theme.
    var onPageColour: (UIColor) -> Void = { _ in }
    @Binding var routeText: String

    static let scheme = "favilla"
    static let origin = "favilla://localhost"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true   // the call window opens on a lock-screen answer too
        cfg.setURLSchemeHandler(context.coordinator.files, forURLScheme: Self.scheme)
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let uc = cfg.userContentController
        context.coordinator.installScripts(uc)
        uc.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "favillaKey")
        uc.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "favillaPreview")
        uc.add(context.coordinator, name: "favillaKeyCancel")
        uc.add(context.coordinator, name: "favillaApp")

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.hideInputBar()
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        wv.scrollView.contentInsetAdjustmentBehavior = .never   // below the status bar to the bottom edge, no insets: as the home-screen PWA
        wv.allowsBackForwardNavigationGestures = false
        #if DEBUG
        if #available(iOS 16.4, *) { wv.isInspectable = true }
        #endif
        context.coordinator.webView = wv
        // Answer / decline from the lock-screen call UI run the PWA's own call code.
        CallRing.shared.onCommand = { [weak wv] cmd in
            wv?.evaluateJavaScript("window.__favillaCall && window.__favillaCall('\(cmd)')")
        }
        // A ring started from a push: the client gets the call wraps the bridge
        // kept (the offer is ephemeral; a client that wasn't connected missed it).
        context.coordinator.bunkerWatch = BunkerService.shared.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak c = context.coordinator] _ in c?.pushBunker() }
        context.coordinator.connectObserver = NotificationCenter.default.addObserver(forName: SettingsStart.openConnect, object: nil, queue: .main) { [weak wv] _ in
            wv?.evaluateJavaScript("window.__favillaOpenConnect && window.__favillaOpenConnect()")
        }
        context.coordinator.wakeObserver = NotificationCenter.default.addObserver(forName: CallRing.wake, object: nil, queue: .main) { [weak wv] _ in
            guard let wv else { return }
            Task { @MainActor in await Coordinator.feedCallWraps(wv) }
        }
        // Passwords handed over by Apple Passwords (CredentialImport): the PWA's
        // Passwords page takes them as it takes a CSV export (bridge.js).
        context.coordinator.importObserver = NotificationCenter.default.addObserver(forName: CredentialImport.handoff, object: nil, queue: .main) { [weak wv] n in
            guard let wv, let json = n.userInfo?["json"] as? String else { return }
            let meta = (try? JSONSerialization.data(withJSONObject: [n.userInfo?["from"] as? String ?? "", n.userInfo?["note"] as? String ?? ""])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\",\"\"]"
            wv.evaluateJavaScript("window.__favillaImport ? window.__favillaImport(\(json), \(meta)[0], \(meta)[1]) : 'no bridge'") { r, e in
                if let e { Bunker.log("import: the page refused the hand-over: \(e.localizedDescription)") }
                else if let r = r as? String, !r.isEmpty { Bunker.log("import: page: \(r)") }
            }
        }
        // The KEY was set up again, or the app re-paired (issue #22): the client's
        // pinned device key and session are stale. Cleared before its first
        // session (a script at document start), and on a HELLO that says so.
        if PairIdentity.resetNeeded {
            cfg.userContentController.addUserScript(WKUserScript(source: PairIdentity.clearScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            PairIdentity.resetDone()
            Bunker.log("client: device pairing cleared (the KEY's pairing identity changed)")
        }
        // A failed reach (scan or connect) counts as gone as much as a drop.
        context.coordinator.stateSink = NostrLink.shared.$state.receive(on: DispatchQueue.main).sink { [weak wv] st in
            guard let wv, KeyRoute.current == .bluetooth, case .failed(let why) = st else { return }
            wv.evaluateJavaScript("window.__favillaKeyGone && window.__favillaKeyGone('\(why.replacingOccurrences(of: "'", with: ""))')") { _, _ in }
        }
        // KEY 11bx (issue #25): the KEY says at once when it locks or unlocks. The
        // page's own link probe is the judge (it wipes plaintext DMs on a lock);
        // the nudge only makes it look now, not at its next 10 s tick.
        context.coordinator.lockObserver = NotificationCenter.default.addObserver(forName: NostrLink.nudged, object: nil, queue: .main) { [weak wv, weak coordinator = context.coordinator] n in
            guard let wv, KeyRoute.current == .bluetooth, let l = n.userInfo?["lock"] as? Int else { return }
            // 23 Nov: the state in every nudge counts, not only the one marked
            // "changed" (that one can be missed: link down, page reloading). A
            // locked KEY is passed on with every nudge (3 s), so the page wipes
            // whatever is in memory; an unlock once, when the state turns.
            let edge = UInt8(truncatingIfNeeded: l) & Bunker.lockChanged != 0
            let unlocked = UInt8(truncatingIfNeeded: l) & Bunker.lockUnlocked != 0
            let turned = coordinator?.lastUnlocked != unlocked
            guard edge || turned || !unlocked else { return }
            coordinator?.lastUnlocked = unlocked
            if edge || turned { Bunker.log("client: the KEY is " + (unlocked ? "unlocked" : "locked") + (edge ? " (it said so at once)" : " (from its regular nudge)")) }
            let say = edge || turned
            wv.evaluateJavaScript("window.__favillaLockChanged ? window.__favillaLockChanged(\(unlocked), \(say)) : 'the page has no lock hook'") { r, e in
                // One line per change: what the page held and what was left (bench, 23 Nov).
                if say { Bunker.log("client: lock passed to the page: " + ((r as? String) ?? e?.localizedDescription ?? "no answer")) }
            }
        }
        context.coordinator.goneObserver = NotificationCenter.default.addObserver(forName: NostrLink.keyGone, object: nil, queue: .main) { [weak wv] n in
            guard let wv, KeyRoute.current == .bluetooth else { return }
            let why = (n.userInfo?["why"] as? String ?? "KEY gone").replacingOccurrences(of: "'", with: "")
            wv.evaluateJavaScript("window.__favillaKeyGone && window.__favillaKeyGone('\(why)')") { _, _ in }
        }
        // Back from the background (12 Nov): the drop above is a transition, and
        // the app may have been suspended through it (the KEY switched off or
        // walked away while the phone sat locked). On return, check the standing
        // state: not connected after a moment is gone, however it got there.
        context.coordinator.activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak wv] _ in
            guard KeyRoute.current == .bluetooth else { return }
            let check: (Bool) -> Void = { [weak wv] final in
                guard let wv else { return }
                switch NostrLink.shared.state {
                case .ready: return
                case .connecting where !final: return
                default:
                    wv.evaluateJavaScript("window.__favillaKeyGone && window.__favillaKeyGone('not connected after the app came back')") { _, _ in }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { check(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { check(true) }
        }
        context.coordinator.resetObserver = NotificationCenter.default.addObserver(forName: PairIdentity.cleared, object: nil, queue: .main) { [weak wv] _ in
            guard let wv else { return }
            PairIdentity.resetDone()
            wv.evaluateJavaScript(PairIdentity.clearScript + ";location.reload();") { _, _ in }
            Bunker.log("client: device pairing cleared and the page reloaded")
        }
        // Issue #63: the app paired while this page was running (under Home, or
        // behind the settings sheet). Its device key and session belong to the
        // old pairing: clear them and load again, now, not at the next launch.
        context.coordinator.pairedObserver = NotificationCenter.default.addObserver(forName: PairIdentity.paired, object: nil, queue: .main) { [weak wv] _ in
            guard let wv else { return }
            PairIdentity.resetDone()
            wv.evaluateJavaScript(PairIdentity.clearScript + ";location.reload();") { _, _ in }
            Bunker.log("client: the app was paired; device pairing cleared and the page reloaded")
        }
        wv.load(URLRequest(url: URL(string: Self.origin + "/")!))
        #if targetEnvironment(simulator)
        // A sample run that opens a profile page (CI, against the real relays):
        // the profile-notes path in bridge.js, with its lines in the log.
        if Demo.mode == "nostr-profiles" {
            // Many profile pages one after another on one page load: does a later one come back empty?
            let authors = ["3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d", "82341f882b6eabcd2ba7f1ef90aad961cf074af15b9ef44a09f9d2a8fbfbe6a2",
                           "32e1827635450ebb3c5a7d12c1f8e7b2b514439ac10a67eef3d9fd9c5c68e245", "04c915daefee38317fa734444acee390a8269fe5810b2241e5e6dd343dfbecc9",
                           "97c70a44366a6535c145b333f973ea86dfdc2d7a99da618c40c64705ad98e322"]
            for i in 0..<14 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 14 + Double(i) * 10) { [weak wv] in
                    let a = authors[i % authors.count]
                    wv?.evaluateJavaScript("(function(){ try { openUserProfilePage('\(a)'); } catch (e) { return 'threw ' + e; } var open = 0, all = 0; try { Object.keys(state.sockets).forEach(function(k){ all++; if (state.sockets[k] && state.sockets[k].readyState === 1) open++; }); } catch (e) {} return 'sockets open ' + open + ' of ' + all; })()") { r, e in
                        Bunker.log("sample run: profile \(i + 1) of 14 (\(a.prefix(8))): \(r.map { "\($0)" } ?? "error \(String(describing: e))")")
                    }
                }
            }
        }
        if Demo.mode == "nostr-connect" {
            // The Connect apps page with the app's own card on it, as on Bluetooth.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak wv] in
                wv?.evaluateJavaScript("window.__favillaOpenConnect && window.__favillaOpenConnect(); window.__favillaSetRoute && window.__favillaSetRoute('Bluetooth', 'bluetooth', 'on'); window.__favillaSetBunker && window.__favillaSetBunker(true, 'On. Listening on 4 relays while Favilla is open. When it is closed, a notification wakes this iPhone for each request.', false); 'ok'") { r, e in
                    Bunker.log("sample run: connect apps \(r.map { "\($0)" } ?? "error \(String(describing: e))")")
                }
            }
        }
        if Demo.mode == "nostr-profile" {
            let author = "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d"   // a well-known public account
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak wv] in
                wv?.evaluateJavaScript("typeof openUserProfilePage === 'function' ? (openUserProfilePage('\(author)'), 'opened') : 'no openUserProfilePage'") { r, e in
                    Bunker.log("sample run: profile page \(r.map { "\($0)" } ?? "error \(String(describing: e))"), wrapper \(Demo.mode ?? "")")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak wv] in
                wv?.evaluateJavaScript("String(!!(window.fetchEventsAcrossRelays && window.fetchEventsAcrossRelays.__fv))") { r, _ in
                    Bunker.log("sample run: profile fetch goes through bridge.js: \(r.map { "\($0)" } ?? "?")")
                }
            }
        }
        #endif
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        context.coordinator.parent = self
        // A new route: start the page again with it, so the PWA's launch (saved
        // host, reconnect) runs against the right link from its first call.
        if context.coordinator.loadedRoute != KeyRoute.current {
            context.coordinator.installScripts(wv.configuration.userContentController)
            wv.reload()
            return
        }
        context.coordinator.pushRoute(routeText)
    }

    static func dismantleUIView(_ wv: WKWebView, coordinator: Coordinator) {
        let uc = wv.configuration.userContentController
        uc.removeAllScriptMessageHandlers()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var parent: NostrClientView
        weak var webView: WKWebView?
        let files = BundleFiles()
        private var tasks: [Int: Task<Void, Never>] = [:]
        private var lastRoute = ""

        private(set) var loadedRoute = KeyRoute.current
        var wakeObserver: NSObjectProtocol?
        var importObserver: NSObjectProtocol?
        var resetObserver: NSObjectProtocol?
        var goneObserver: NSObjectProtocol?
        var lockObserver: NSObjectProtocol?
        /// The lock state last passed to the page (from the KEY's nudges).
        var lastUnlocked: Bool?
        var pairedObserver: NSObjectProtocol?
        var activeObserver: NSObjectProtocol?
        var stateSink: AnyCancellable?

        /// The bridge's recent call wraps, into the PWA (bridge.js). Kept up
        /// while the ring is up and the client hasn't got the call: on a cold
        /// start the client needs a few seconds for its KEY session, and a wrap
        /// handed over before that is dropped.
        private static var feeding = false
        @MainActor static func feedCallWraps(_ wv: WKWebView) async {
            guard let pk = Bunker.ClientInfo.load()?.pubkey, !feeding else { return }
            feeding = true
            defer { feeding = false }
            var evs: [[String: Any]] = []
            for i in 0..<20 {
                guard CallRing.shared.current != nil, !CallRing.shared.clientHasCall else { return }
                if evs.isEmpty || i % 5 == 0 {
                    // Only this call's wraps: the bridge keeps 90 s of them, and
                    // the last call's offer must not be decrypted again.
                    let since = CallRing.shared.ringSince - 5
                    evs = await Bunker.callWraps(pubkey: pk).filter { (($0["created_at"] as? Double) ?? 0) >= since }
                }
                if !evs.isEmpty, let d = try? JSONSerialization.data(withJSONObject: evs), let js = String(data: d, encoding: .utf8) {
                    wv.evaluateJavaScript("window.__favillaCallWraps && window.__favillaCallWraps(\(js))") { _, _ in }
                    Bunker.log("call: \(evs.count) wrap(s) handed to the client (try \(i + 1))")
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }

        init(_ p: NostrClientView) { parent = p }

        /// The route goes in ahead of bridge.js, so the bridge knows it before the
        /// PWA's own scripts run (its launch reconnect happens at parse time).
        func installScripts(_ uc: WKUserContentController) {
            uc.removeAllUserScripts()
            loadedRoute = KeyRoute.current
            uc.addUserScript(WKUserScript(source: "window.__favillaInitialRoute = '\(loadedRoute.rawValue)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
            if let url = Bundle.main.url(forResource: "bridge", withExtension: "js"), let js = try? String(contentsOf: url, encoding: .utf8) {
                uc.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }

        /// The bunker's state for the Connect apps page (its switch and line; bridge.js).
        func pushBunker() {
            let b = BunkerService.shared
            let line: String
            if b.busy, !b.status.isEmpty { line = b.status }
            else if !b.on { line = b.status.isEmpty ? "" : "Off. " + b.status }
            else if b.listening > 0 { line = "On. Listening on \(b.listening) relay\(b.listening == 1 ? "" : "s") while Favilla is open. When it is closed, a notification wakes this iPhone for each request." }
            else { line = "On. Favilla isn't listening right now; a notification wakes this iPhone for each request." }
            let arg = (try? String(data: JSONSerialization.data(withJSONObject: [b.on, line, b.busy]), encoding: .utf8)) ?? "[false, \"\", false]"
            guard arg != lastBunker, let wv = webView else { return }
            lastBunker = arg
            wv.evaluateJavaScript("window.__favillaSetBunker && window.__favillaSetBunker(\(arg)[0], \(arg)[1], \(arg)[2])")
        }
        var lastBunker = ""
        var bunkerWatch: AnyCancellable?
        var connectObserver: NSObjectProtocol?

        func pushRoute(_ text: String) {
            pushBunker()
            let route = KeyRoute.current.rawValue
            let bunker = Bunker.on ? "on" : "off"         // the Connect apps note (bridge.js)
            guard text + route + bunker != lastRoute, let wv = webView else { return }
            lastRoute = text + route + bunker
            let arg = (try? String(data: JSONSerialization.data(withJSONObject: [text, route, bunker]), encoding: .utf8)) ?? "[\"\", \"bluetooth\", \"off\"]"
            wv.evaluateJavaScript("window.__favillaSetRoute && window.__favillaSetRoute(\(arg)[0], \(arg)[1], \(arg)[2])")
        }

        // The page has loaded: give it the route (the Settings row and the Bluetooth Connect).
        func webView(_ wv: WKWebView, didFinish navigation: WKNavigation!) {
            lastRoute = ""; lastBunker = ""
            pushRoute(parent.routeText)
        }

        // A call to the KEY from the page (bridge.js). Answered with
        // {status, contentType, body (base64)} or an error string.
        func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
            if message.name == "favillaPreview" {
                // A link card's preview (bridge.js): the page's og: tags, read by the iPhone.
                guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == NostrClientView.scheme,
                      let m = message.body as? [String: Any], let url = m["url"] as? String else { replyHandler(nil, "refused"); return }
                Task {
                    let c = await LinkPreview.card(for: url)
                    let out: [String: Any]? = c.map { c in
                        var d: [String: Any] = [:]
                        if let v = c.title { d["title"] = v }; if let v = c.desc { d["desc"] = v }
                        if let v = c.image { d["image"] = v }; if let v = c.site { d["site"] = v }
                        return d
                    }
                    await MainActor.run { replyHandler(out, nil) }
                }
                return
            }
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == NostrClientView.scheme,
                  let m = message.body as? [String: Any],
                  let id = m["id"] as? Int,
                  let method = m["method"] as? String,
                  let path = m["path"] as? String, path.hasPrefix("/api/") else {
                replyHandler(nil, "refused"); return
            }
            let host = m["host"] as? String ?? ""
            let headers = (m["headers"] as? [String: String]) ?? [:]
            let body = Data(base64Encoded: m["body"] as? String ?? "") ?? Data()
            let ms = (m["timeoutMs"] as? Double) ?? 30000
            let req = ApiRequest(method: method.uppercased(), host: host, path: path, headers: headers, body: body, timeout: max(1, min(ms / 1000, 120)))
            let transport = KeyApi.transport
            tasks[id] = Task { [weak self] in
                let reply: (Any?, String?)
                do {
                    let r = try await transport.send(req)
                    reply = (["status": r.status, "contentType": r.contentType, "body": r.body.base64EncodedString()], nil)
                } catch KeyApiError.notReady(let why) {
                    reply = (nil, why)
                } catch {
                    reply = (nil, "\(error)")
                }
                await MainActor.run {
                    self?.tasks[id] = nil
                    replyHandler(reply.0, reply.1)
                    // KEY 11hf (issue #103): a bunker link is a new key, a revoke takes one away.
                    if path.hasPrefix("/api/bunker") { BunkerService.shared.refreshKeys(why: "after \(path.split(separator: "?").first ?? "")") }
                }
            }
        }

        // Cancels (the page's AbortSignal fired) and app requests from the page.
        func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == NostrClientView.scheme,
                  let m = message.body as? [String: Any] else { return }
            if message.name == "favillaKeyCancel", let id = m["id"] as? Int {
                tasks[id]?.cancel(); tasks[id] = nil
            } else if message.name == "favillaApp", m["open"] as? String == "settings" {
                parent.onOpenSettings()
            } else if message.name == "favillaApp", m["open"] as? String == "bunkerLog" {
                SettingsStart.next = .bunkerLog
                parent.onOpenSettings()
            } else if message.name == "favillaApp", let want = m["bunker"] as? String {
                // The switch on the Connect apps page.
                if want == "on" { BunkerService.shared.turnOn() } else { BunkerService.shared.turnOff() }
            } else if message.name == "favillaApp", m["open"] as? String == "modes" {
                parent.onOpenModes()
            } else if message.name == "favillaApp", m["chip"] as? String == "missing" {
                Bunker.log("client: no place for the NOSTR chip in the page's header; the app shows its own")
                parent.onChipMissing()
            } else if message.name == "favillaApp", let id = m["youtube"] as? String {
                WebExtras.playYouTube(id, from: webView)
            } else if message.name == "favillaApp", let pk = m["identity"] as? String {
                // Who you are and where calls arrive: the push bridge rings for this.
                let relays = (m["callRelays"] as? [String] ?? []).filter { $0.hasPrefix("wss://") }
                BunkerService.shared.clientInfo(pubkey: pk, relays: relays)
                // A ring may be up from before this page loaded (the app was closed).
                if CallRing.shared.current != nil, let wv = webView { Task { @MainActor in await Coordinator.feedCallWraps(wv) } }
            } else if message.name == "favillaApp", let line = m["log"] as? String {
                // Secure-chat lines have their own log (Diagnostics > Secure chat log).
                if line.contains("[mmx]") { Bunker.chatLog(line) } else { Bunker.log("pwa: " + line) }
            } else if message.name == "favillaApp", let name = m["callIncoming"] as? String {
                CallRing.shared.pwaIncoming(name: String(name.prefix(60)), video: m["video"] as? Bool ?? false)
            } else if message.name == "favillaApp", let phase = m["callPhase"] as? String {
                CallRing.shared.pwaState(phase)
                // The call is over in the client: a call window still up (its page
                // didn't close itself) goes, so the next call gets a fresh one.
                if phase == "idle", let w = callWindow { w.closed(); Bunker.log("call window: closed with the call") }
            } else if message.name == "favillaApp", let bg = m["bg"] as? String, let c = Coordinator.colour(css: bg) {
                webView?.backgroundColor = c
                webView?.scrollView.backgroundColor = c
                parent.onPageColour(c)
            }
        }

        /// "rgb(r, g, b)" or "rgba(r, g, b, a)" from getComputedStyle.
        static func colour(css: String) -> UIColor? {
            let n = css.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap(Double.init)
            guard css.hasPrefix("rgb"), n.count >= 3 else { return nil }
            return UIColor(red: n[0] / 255, green: n[1] / 255, blue: n[2] / 255, alpha: 1)
        }

        // Only the bundled page loads here. Links open in the in-app browser; the PWA's one
        // allowed frame (YouTube embeds, frame-src in its CSP) loads in place.
        func webView(_ wv: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = a.request.url else { decisionHandler(.cancel); return }
            // The call window: its own page (and the redirect /call.html -> /call)
            // load in place; a link inside it goes to the in-app browser.
            if wv !== webView {
                let s = url.scheme?.lowercased() ?? ""
                if a.targetFrame?.isMainFrame == true, s == "https", CallWindow.isCall(url) || a.navigationType == .other { decisionHandler(.allow); return }
                if a.targetFrame?.isMainFrame == false || ["about", "blob", "data"].contains(s) { decisionHandler(.allow); return }
                WebExtras.open(url, from: wv)
                decisionHandler(.cancel); return
            }
            if url.scheme == NostrClientView.scheme { decisionHandler(.allow); return }
            if a.targetFrame?.isMainFrame == false, url.host?.hasSuffix("youtube.com") == true { decisionHandler(.allow); return }
            if a.targetFrame?.isMainFrame == false, url.scheme == "about" { decisionHandler(.allow); return }
            if ["http", "https", "lightning", "bitcoin", "nostr", "mailto"].contains(url.scheme ?? "") {
                WebExtras.open(url, from: wv)
            }
            decisionHandler(.cancel)
        }

        func webViewWebContentProcessDidTerminate(_ wv: WKWebView) { wv.reload() }

        // window.open / target=_blank: the in-app browser.
        func webView(_ wv: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
            guard let url = a.request.url else { return nil }
            // The call window: a real child web view, so the PWA keeps its handle
            // on it (window.open's return, postMessage both ways). See CallWindow.
            if wv === webView, CallWindow.isCall(url) {
                if let old = callWindow { old.onClose = nil; old.closed(); callWindow = nil; Bunker.log("call window: replaced one left from the last call") }
                c.allowsInlineMediaPlayback = true
                c.mediaTypesRequiringUserActionForPlayback = []
                let child = WKWebView(frame: .zero, configuration: c)
                child.hideInputBar()
                child.navigationDelegate = self
                child.uiDelegate = self
                let w = CallWindow(child)
                // Over, not instead of: a .fullScreen presentation takes the
                // client's view out of the hierarchy, WebKit then throttles the
                // page, its pings to the call window stop, and the window's
                // watchdog hangs up ("You hung up", 11 Nov). The client keeps
                // relaying the signalling at full speed behind this one.
                w.modalPresentationStyle = .overFullScreen
                w.onClose = { [weak self] in self?.callWindow = nil }
                callWindow = w
                showCallWindow()
                return child
            }
            WebExtras.open(url, from: wv)
            return nil
        }

        private var callWindow: CallWindow?
        private var callWindowWait: NSObjectProtocol?

        /// Put the call window on screen. Answered from the lock screen, the
        /// page can open it before the app is in front (no window to present
        /// from yet): then it goes up as soon as the app is active.
        func showCallWindow() {
            guard let w = callWindow, w.presentingViewController == nil else { return }
            if let top = WebExtras.top(from: webView), UIApplication.shared.applicationState == .active {
                top.present(w, animated: true) { Bunker.log("call window: shown") }
                return
            }
            Bunker.log("call window: waiting for the app to come to the front")
            if callWindowWait == nil {
                callWindowWait = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    guard let self else { return }
                    if let o = self.callWindowWait { NotificationCenter.default.removeObserver(o); self.callWindowWait = nil }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showCallWindow() }
                }
            }
        }

        // The call window closed itself (hang-up).
        func webViewDidClose(_ wv: WKWebView) {
            if let w = callWindow, w.web === wv { w.closed() }
        }

        // Camera (scanning the KEY's pairing code) and microphone, for the bundled
        // page, and camera and microphone for the call window the page opened
        // (iOS still asks the first time, per its own permission).
        func webView(_ wv: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            if wv === webView { decisionHandler(origin.protocol == NostrClientView.scheme && frame.isMainFrame ? .grant : .deny); return }
            if let w = callWindow, w.web === wv, origin.protocol == "https", frame.isMainFrame { decisionHandler(.grant); return }
            decisionHandler(.deny)
        }

        func webView(_ wv: WKWebView, runJavaScriptAlertPanelWithMessage msg: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            present(UIAlertController(title: nil, message: msg, preferredStyle: .alert), actions: [("OK", .default, completionHandler)])
        }

        func webView(_ wv: WKWebView, runJavaScriptConfirmPanelWithMessage msg: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            present(UIAlertController(title: nil, message: msg, preferredStyle: .alert),
                    actions: [("Cancel", .cancel, { completionHandler(false) }), ("OK", .default, { completionHandler(true) })])
        }

        func webView(_ wv: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
            let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            a.addTextField { $0.text = defaultText }
            present(a, actions: [("Cancel", .cancel, { completionHandler(nil) }), ("OK", .default, { completionHandler(a.textFields?.first?.text) })])
        }

        private func present(_ a: UIAlertController, actions: [(String, UIAlertAction.Style, () -> Void)]) {
            for (t, s, f) in actions { a.addAction(UIAlertAction(title: t, style: s) { _ in f() }) }
            guard let root = webView?.window?.rootViewController else { actions.first?.2(); return }
            var top = root; while let p = top.presentedViewController { top = p }
            top.present(a, animated: true)
        }
    }
}

/// Serves the bundled page at favilla://localhost/. Only pwa.html; anything else
/// the page asks for from its own origin (launch images, icons) is a 404.
final class BundleFiles: NSObject, WKURLSchemeHandler {
    private lazy var page: Data? = Bundle.main.url(forResource: "pwa", withExtension: "html").flatMap { try? Data(contentsOf: $0) }

    func webView(_ wv: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path
        if (path == "/" || path == "/index.html" || path == "/pwa.html"), let d = page {
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Length": "\(d.count)", "Cache-Control": "no-store"])!
            task.didReceive(r); task.didReceive(d); task.didFinish()
        } else {
            let r = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!
            task.didReceive(r); task.didFinish()
        }
    }

    func webView(_ wv: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - No form bar above the keyboard (20 Nov 2026)
//
// A web view puts iOS's form bar (previous, next, done) above the keyboard for
// every text box. Over the Nostr client it floats on top of the reply sheet
// and the DM composer. The client has its own send and close buttons, so the
// bar goes: the web view's content view is given a subclass whose
// inputAccessoryView is nil.

private final class NoInputBar: NSObject {
    @objc var inputAccessoryView: UIView? { nil }
}

extension WKWebView {
    func hideInputBar() {
        guard let content = scrollView.subviews.first(where: { NSStringFromClass(type(of: $0)).hasPrefix("WKContent") }) else { return }
        let base: AnyClass = type(of: content)
        let name = NSStringFromClass(base) + "_FavillaNoBar"
        var made: AnyClass? = NSClassFromString(name)
        if made == nil, let sub = objc_allocateClassPair(base, name, 0),
           let m = class_getInstanceMethod(NoInputBar.self, #selector(getter: NoInputBar.inputAccessoryView)) {
            class_addMethod(sub, #selector(getter: UIResponder.inputAccessoryView), method_getImplementation(m), method_getTypeEncoding(m))
            objc_registerClassPair(sub)
            made = sub
        }
        if let made { object_setClass(content, made) }
    }
}
