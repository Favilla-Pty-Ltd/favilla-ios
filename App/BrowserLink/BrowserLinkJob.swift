// BrowserLinkJob.swift - one run of the browser link (firmware issue #136, 21 Dec 2026; the KEY's
// docs/BROWSER_LINK.md). The bytes are BitcoinCore's BrowserLink.swift, held to the extension's vectors.
//
// The owner scans the QR the browser extension shows. This iPhone says hello to the browser (so its popup
// shows the same six digits), asks the KEY with the commands it already has (GEN_PW, PW_SAVE, FILL), and
// sends the result back over the relays the QR names, encrypted to the browser's one-time key.
//
// Nothing is kept: the session's key and the password live in this object's memory for the run and are
// dropped with it. No clipboard, no log line, no file. The only thing this iPhone remembers is the list of
// paired browsers (a public key, a name, a date).

import Foundation
import SwiftUI
import UIKit

/// The browsers this iPhone has paired. A lost list only means pairing again.
@MainActor
final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()
    private static let key = "browserLinkPaired"
    @Published private(set) var browsers: [BrowserLink.Browser] = []

    private init() {
        if Demo.mode != nil { browsers = BrowserStore.sample; return }
        if let d = UserDefaults.standard.data(forKey: BrowserStore.key), let b = try? JSONDecoder().decode([BrowserLink.Browser].self, from: d) { browsers = b }
    }
    static let sample = [BrowserLink.Browser(key: "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798", name: "Chrome on Windows", pairedAt: 1_797_800_000),
                         BrowserLink.Browser(key: String(repeating: "11", count: 32), name: "Firefox on Linux", pairedAt: 1_797_100_000)]

    private func save() {
        guard Demo.mode == nil else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(browsers), forKey: BrowserStore.key)
    }
    func pair(_ f: BrowserLink.Fields) {
        let key = f.b.hex
        browsers.removeAll { $0.key == key }
        browsers.insert(BrowserLink.Browser(key: key, name: f.name.isEmpty ? "A browser" : f.name, pairedAt: Int(Date().timeIntervalSince1970)), at: 0)
        save()
        Bunker.log("browser link: a browser was paired (\(browsers.count) in all)")
    }
    func forget(_ b: BrowserLink.Browser) { browsers.removeAll { $0.key == b.key }; save() }
}

@MainActor
final class BrowserLinkJob: ObservableObject {
    enum Phase: Equatable {
        case pairing                 // an unpaired browser: waiting for the owner's answer
        case connecting              // reaching the KEY
        case onKey(String)           // the KEY is asking: what to do on it
        case sending                 // the result is on its way to the browser
        case sent                    // a relay took it; waiting for the browser to say it filled
        case filled(Int)             // the browser said so
        case notHeard                // sent, but the browser did not say it filled in time
        case failed(String)          // it did not happen; the browser was told why if it could be
        // Page by page (op 4, firmware issue #145):
        case waiting(String)         // nothing is asked now: waiting for the browser's next page. What came of the last one
        case ended(String)           // the session is over: the browser finished, the owner stopped it, or its five minutes ran out
    }
    @Published private(set) var phase: Phase
    /// The hello reached a relay, so the browser's popup can show the code.
    @Published private(set) var helloTook: Bool? = nil
    let fields: BrowserLink.Fields
    let trust: BrowserLink.Trust
    let code: String
    private let session: BrowserLink.Session
    /// Op 4: the phone's side of the page-by-page session. nil for ops 1 to 3.
    private let pages: BrowserLink.Pages?
    var paged: Bool { pages != nil }
    /// Op 4: what the page being answered asked for ("user", "login", ...), and how many pages were answered.
    /// It ended well, or the owner stopped it: the page closes by itself after a moment (the owner,
    /// 22 Dec 2026). A failure, or the five minutes running out, stays until it is read.
    @Published private(set) var autoClose = false
    @Published private(set) var asking: String?
    @Published private(set) var answered = 0
    private var queued: [BrowserLink.Ask] = []
    private var askWaiter: CheckedContinuation<BrowserLink.Ask?, Never>?
    private var pagesTask: Task<Void, Never>?
    private var sockets: [URLSessionWebSocketTask] = []
    private var closed = false
    private var seen = Set<String>()

    var op: Int { fields.op }
    /// The browser stops listening 5 minutes after it made the QR.
    var deadline: Date { Date(timeIntervalSince1970: TimeInterval(fields.t + BrowserLink.sessionTTL)) }
    private var now: Int { Int(Date().timeIntervalSince1970) }

    init?(_ fields: BrowserLink.Fields, paired: [BrowserLink.Browser]) {
        guard let s = BrowserLink.Session(fields) else { return nil }
        self.fields = fields
        session = s
        if fields.op == BrowserLink.opPages {
            guard let p = BrowserLink.Pages(fields) else { return nil }
            pages = p; code = p.code
        } else { pages = nil; code = s.code }
        trust = BrowserLink.trust(fields, paired: paired)
        phase = trust == .known ? .connecting : .pairing
    }

    #if targetEnvironment(simulator)
    /// Sample pages only (no KEY, no relay).
    init?(sample fields: BrowserLink.Fields, trust: BrowserLink.Trust, phase: Phase) {
        guard let s = BrowserLink.Session(fields, secret: Data(hex: "0000000000000000000000000000000000000000000000000000000000000003")) else { return nil }
        self.fields = fields; session = s; code = s.code; self.trust = trust; self.phase = phase
        pages = fields.op == BrowserLink.opPages ? BrowserLink.Pages(fields, secret: Data(hex: "0000000000000000000000000000000000000000000000000000000000000003")) : nil
        helloTook = true
        if case .onKey = phase, pages != nil { asking = "login"; answered = 1 }
        if case .waiting = phase { answered = 1 }
    }
    #endif

    // MARK: The relays

    private func publish(_ ev: LinkEvent) async -> Int {
        let frame = "[\"EVENT\"," + ev.json + "]"
        var took = 0
        await withTaskGroup(of: Bool.self) { g in
            for r in fields.relayURLs { if let u = URL(string: r) { g.addTask { await Vault.publish(frame: frame, relay: u, timeout: 8)?.ok == true } } }
            for await ok in g where ok { took += 1 }
        }
        return took
    }

    /// One line to every relay in the QR, asking for messages to this session's key: the browser's "done".
    private func listen() { for r in fields.relayURLs { if let u = URL(string: r) { dial(u) } } }
    private func dial(_ u: URL) {
        guard !closed else { return }
        let req = "[\"REQ\",\"bl\"," + (pages?.filter() ?? session.filter()) + "]"
        let ws = URLSession.shared.webSocketTask(with: u)
        sockets.append(ws)
        ws.resume()
        ws.send(.string(req)) { _ in }
        receive(ws, u)
    }
    private func receive(_ ws: URLSessionWebSocketTask, _ u: URL) {
        ws.receive { [weak self] result in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                guard case .success(let m) = result else {
                    // A page-by-page session listens for minutes (and the app may have been out of
                    // sight): a line that drops is dialled again while the session lasts.
                    self.sockets.removeAll { $0 === ws }
                    guard self.pages != nil, Date() < self.deadline else { return }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    self.dial(u)
                    return
                }
                if case .string(let s) = m { self.frame(s) }
                self.receive(ws, u)
            }
        }
    }
    private func frame(_ s: String) {
        guard let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], j.count >= 3, j[0] as? String == "EVENT",
              let ev = LinkEvent(object: j[2]), !seen.contains(ev.id) else { return }
        seen.insert(ev.id)
        if let pages { if let step = pages.feed(ev, now: now) { pageStep(step) }; return }
        guard let n = session.done(ev, now: now) else { return }      // anything but this browser's done is ignored without a word
        phase = .filled(n)
        if n > 0 { autoClose = true }
        stopListening()
    }
    private func stopListening() {
        for s in sockets { s.cancel(with: .goingAway, reason: nil) }
        sockets = []
    }

    // MARK: The run

    /// Straight after a good scan: the hello, so the popup shows the code. Then the KEY, unless the browser is not paired yet.
    func start() {
        guard Demo.mode == nil else { return }
        listen()
        Task {
            let name = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
            if let ev = pages?.hello(name: name, now: now) ?? session.hello(name: name, now: now) {
                helloTook = await publish(ev) > 0
            } else { helloTook = false }
        }
        if trust == .known { go() }
    }

    private func go() {
        if pages != nil { pagesTask = Task { await pagesRun() } } else { Task { await run() } }
    }

    /// The owner says this is their browser: remember it, then go on.
    func pairAndGo() {
        guard phase == .pairing else { return }
        BrowserStore.shared.pair(fields)
        phase = .connecting
        go()
    }

    /// The owner says no (the codes differ, or this is not their browser): the browser is told, nothing is asked of the KEY.
    func refuse() {
        guard phase == .pairing else { return }
        phase = .failed("Stopped. Nothing was asked of the KEY and nothing was sent.")
        if pages != nil { Task { await sendEnd(); close() }; return }
        Task { await answer(BrowserLink.failedBody("declined")); close() }
    }

    // MARK: Page by page (op 4, firmware issue #145): one scan, then one ENTER on the KEY for each page

    /// One step from the browser, already checked by Pages (its key, its time, once, in order).
    private func pageStep(_ step: BrowserLink.Pages.Step) {
        switch step {
        case .asked(let ask):
            // Answered once the owner has passed the pairing page.
            if let w = askWaiter { askWaiter = nil; w.resume(returning: ask) } else { queued.append(ask) }
        case .done(_, let filled):
            if case .waiting = phase {
                phase = .waiting(filled == 0 ? "The browser got the answer but found no box to fill on the page."
                                             : "The browser filled \(filled) box\(filled == 1 ? "" : "es") on the page.")
            }
        case .end:
            phase = .ended("The browser has finished. Nothing is kept on this iPhone or in the browser.")
            autoClose = true
            close()
        }
    }

    private func nextAsk() async -> BrowserLink.Ask? {
        if closed { return nil }
        if !queued.isEmpty { return queued.removeFirst() }
        return await withCheckedContinuation { askWaiter = $0 }
    }

    /// The owner's Stop, or the page being closed: the browser is told, and nothing after it counts.
    func stop() {
        guard pages != nil, !closed else { return }
        phase = .ended("Stopped. The browser was told, and nothing more will be sent.")
        autoClose = true
        Task { await sendEnd(); close() }
    }

    private func sendEnd() async {
        guard let ev = pages?.end(now: now) else { return }
        _ = await publish(ev)
    }

    private func show(asking a: BrowserLink.Ask) { guard !closed else { return }; asking = a.what; phase = .onKey("Reaching your KEY for this page.") }

    /// One page's answer to the browser. `failed` is the sentence for the iPhone when it did not happen.
    private func sendGot(_ a: BrowserLink.Ask, _ body: String, _ failed: String) async {
        guard let pages else { return }
        var took = false
        if let ev = pages.got(a.i, body, now: now) { took = await publish(ev) > 0 }
        guard !closed else { return }
        asking = nil
        if failed.isEmpty, took { answered += 1 }
        phase = .waiting(!failed.isEmpty ? failed + " The browser was told."
                         : !took ? "The KEY answered, but no relay took the answer, so the browser has nothing to fill. Check this iPhone's internet."
                         : "Sent to the browser, encrypted for it alone.")
    }

    /// Nothing is asked of the KEY before the browser asks. The KEY's link is opened at the first ask and
    /// kept up between asks, so the next page is quick; it is given back at `end`, at Stop, or five minutes
    /// after the QR was made. An ask that fails is answered with its reason and the session stays open.
    private func pagesRun() async {
        guard let pages else { return }
        for _ in 0..<100 where helloTook == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if helloTook == false {
            phase = .failed("None of the QR's relays could be reached, so the browser cannot be answered. Nothing was asked of the KEY. Check this iPhone's internet, then make a new QR in the browser.")
            close(); return
        }
        guard !closed else { return }
        phase = .waiting("")
        Task { [weak self] in
            guard let self else { return }
            let left = self.deadline.timeIntervalSinceNow
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            guard !self.closed else { return }
            self.phase = .ended("The browser stops listening five minutes after it makes a QR, and that time is up. Make a new QR to go on.")
            await self.sendEnd(); self.close()
        }
        let fields = self.fields
        let say: @Sendable (String) -> Void = { [weak self] s in Task { @MainActor in if let self, !self.closed { self.phase = .onKey(s) } } }
        var pending: BrowserLink.Ask?
        while !closed {
            let first: BrowserLink.Ask
            if let p = pending { first = p; pending = nil } else { guard let a = await nextAsk() else { return }; first = a }
            NewPassword.holdKey(300)
            defer { NewPassword.releaseKey() }
            do {
                // The closure's answer: an ask to try once more on a new link, or nil.
                pending = try await VaultService.shared.withKey("Signing in on a computer…", wait: 30) { [weak self] s -> BrowserLink.Ask? in
                    let life = await BrowserLinkJob.life(s)
                    var ask: BrowserLink.Ask? = first
                    var fresh = true                 // nothing has been answered on this link yet
                    while let a = ask {
                        guard let me = self, await !me.closed else { return nil }
                        await me.show(asking: a)
                        do {
                            let body = try await BrowserLinkJob.page(s, fields, a, life: life, say: say)
                            await me.sendGot(a, body, "")
                        } catch let e as Stop {
                            await me.sendGot(a, BrowserLink.gotFailed(i: a.i, e.reason), e.text)
                            // The KEY's mode or lock may change before the next page: ask it afresh then.
                            if ["locked", "not-vault", "busy"].contains(e.reason) { return nil }
                        } catch {
                            // A link that went quiet between pages: the same ask once more on a new link.
                            if !fresh { return a }
                            await me.sendGot(a, BrowserLink.gotFailed(i: a.i, "error"), "\(error)")
                            return nil
                        }
                        fresh = false
                        ask = await me.nextAsk()
                    }
                    return nil
                }
            } catch {
                // The KEY could not be reached at all: this page is answered with the reason, the session stays open.
                if pages.waiting?.i == first.i { await sendGot(first, BrowserLink.gotFailed(i: first.i, "busy"), "\(error)") }
            }
        }
    }

    /// HELLO on the session: the KEY's life (1 VAULT, PIN not in; 2 VAULT; 3 and 4 not VAULT).
    nonisolated private static func life(_ s: KeySession) async -> UInt8? {
        guard let a = try? await s.request(AppChannel.cHello, Data(), timeout: 6), a.rsp == AppChannel.rHello, a.body.count >= 2 else { return nil }
        KeyLife.heard(helloBody: a.body, from: "browser link")
        return a.body[a.body.startIndex + 1]
    }

    /// One page of op 4 on an open VAULT session: the `got` body for the browser. A Stop here answers this
    /// page with its reason and leaves the session open. For `user` the KEY's answer has the password in
    /// it: it is dropped here and goes nowhere.
    nonisolated private static func page(_ s: KeySession, _ f: BrowserLink.Fields, _ ask: BrowserLink.Ask, life: UInt8?, say: @escaping @Sendable (String) -> Void) async throws -> String {
        do {
            switch life {
            case 1: throw Stop(reason: "locked", text: "The KEY is locked. Enter the VAULT PIN on the KEY, then make a new QR in the browser.")
            case 3, 4: throw Stop(reason: "not-vault", text: "The KEY is not in VAULT mode. Restart the KEY and choose VAULT, then make a new QR in the browser.")
            default: break
            }
            var g = f
            g.user = ask.user ?? f.user
            func other(_ u: String) -> String? { !u.isEmpty && (ask.user == nil || u != ask.user) ? u : nil }
            let tooLong = Stop(reason: "error", text: "That login is too long to send to the browser.")
            switch ask.what {
            case "user":
                let login = try await fill(s, g, say: say, ask: "The page asks for your username. The KEY shows \(f.site). Press ENTER there.")
                guard let body = BrowserLink.gotBody(i: ask.i, what: "user", user: login.user) else { throw Stop(reason: "no-login", text: "The KEY's login for \(f.site) has no username to send.") }
                return body
            case "login":
                let login = try await fill(s, g, say: say, ask: "The page asks for your password. The KEY shows \(f.site). Press ENTER there.")
                guard let body = BrowserLink.gotBody(i: ask.i, what: "login", user: other(login.user), password: login.password) else { throw tooLong }
                return body
            case "code":
                guard let site = KeyLink.siteBytes(site: f.site, appName: false) else { throw Stop(reason: "error", text: "The KEY cannot take this site's name.") }
                say("The page asks for a one-time code. The KEY shows the code for \(f.site). Press ENTER there.")
                let a = try await s.request(AppChannel.cOtp, AppChannel.otpBody(site: site), timeout: 35)
                guard a.rsp == AppChannel.rOtp else { throw refusal(a.body.first ?? 0xFF, "The KEY refused.") }
                let code: String
                do { code = try AppChannel.parseOtp(a.body) }
                catch AppChannel.BodyFailure.status(let st) {
                    switch st {
                    case 0x02: throw Stop(reason: "declined", text: "Cancelled on the KEY, or nobody pressed ENTER in time. Nothing was sent.")
                    case 0x03: throw Stop(reason: "no-login", text: "The KEY has no one-time code saved for \(f.site).")
                    default: throw refusal(st, "The KEY refused.")
                    }
                }
                catch { throw Stop(reason: "error", text: "The KEY's answer couldn't be read.") }
                guard let body = BrowserLink.gotBody(i: ask.i, what: "code", code: code) else { throw Stop(reason: "error", text: "The KEY's code is not one this page can take.") }
                return body
            case "new":
                let hits = try await logins(s, f.site)
                let entry = hits.first { $0.user.lowercased() == g.user.lowercased() }
                let site = entry?.site ?? NewPassword.family(NewPassword.name(f.site, isApp: false))
                let new = try await makeAndSave(s, entry: entry, site: site, user: entry?.user ?? g.user, say: say,
                                                ask: entry == nil ? "The page asks for a new password. The KEY shows NEW ENTRY for \(site). Hold ENTER there to save it."
                                                                  : "The KEY already has this login, so it shows CHANGE ENTRY for \(site). Hold ENTER there to save the new password.")
                guard let body = BrowserLink.gotBody(i: ask.i, what: "new", password: new) else { throw Stop(reason: "error", text: "The new password could not be sent to the browser.") }
                return body
            case "change":
                let login = try await fill(s, g, say: say, ask: "Step 1 of 2. The KEY shows \(f.site). Press ENTER there to send the current password to the browser's form.")
                let hits = try await logins(s, f.site)
                guard let entry = hits.first(where: { $0.user.lowercased() == login.user.lowercased() }) else { throw Stop(reason: "no-login", text: "The KEY has no login for \(f.site) to change.") }
                let new = try await makeAndSave(s, entry: entry, site: entry.site, user: entry.user, say: say, ask: "Step 2 of 2. The KEY shows CHANGE ENTRY for \(f.site). Hold ENTER there to save the new password.")
                guard let body = BrowserLink.gotBody(i: ask.i, what: "change", user: other(login.user), password: new, current: login.password) else { throw tooLong }
                return body
            default:
                throw Stop(reason: "error", text: "The browser asked for something this app does not know.")
            }
        } catch let e as Stop {
            // The session stays open: the browser can ask again, so no new QR is needed.
            throw Stop(reason: e.reason, text: e.text.replacingOccurrences(of: "then make a new QR in the browser.", with: "then ask again from the browser."))
        }
    }

    private struct Stop: Error { let reason: String; let text: String }

    private func run() async {
        guard !closed else { return }
        if Date() > deadline { phase = .failed("The browser has stopped waiting for this QR. Make a new one in the browser and scan it."); close(); return }
        // No relay, no way to tell the browser: stop before the KEY is asked to change anything.
        for _ in 0..<100 where helloTook == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if helloTook == false {
            phase = .failed("None of the QR's relays could be reached, so the browser cannot be answered. Nothing was asked of the KEY. Check this iPhone's internet, then make a new QR in the browser.")
            close(); return
        }
        let fields = self.fields
        let say: @Sendable (String) -> Void = { [weak self] s in Task { @MainActor in if let self, !self.closed { self.phase = .onKey(s) } } }
        NewPassword.holdKey(240)
        defer { NewPassword.releaseKey() }
        let out: Result<String, Stop>
        do {
            out = try await VaultService.shared.withKey("Signing in on a computer…", wait: 30) { s in
                do { return .success(try await BrowserLinkJob.onKey(s, fields, say: say)) }
                catch let e as Stop { return .failure(e) }
                catch { return .failure(Stop(reason: "error", text: "\(error)")) }
            }
        } catch { out = .failure(Stop(reason: "busy", text: "\(error)")) }
        guard !closed else { return }
        switch out {
        case .success(let body):
            phase = .sending
            if await answer(body) {
                phase = .sent
                // The browser answers within a second or two of filling. Wait a while, then say plainly that it did not.
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if phase == .sent { phase = .notHeard; stopListening() }
            } else {
                phase = .failed(op == BrowserLink.opFill
                    ? "No relay took the answer, so the browser has nothing to fill. Nothing was changed on the KEY. Check this iPhone's internet and scan a new QR."
                    : "The KEY saved the new password, but no relay took the answer, so the browser has nothing to fill. The password is on the KEY: scan a new QR and choose Sign in to send it.")
                close()
            }
        case .failure(let stop):
            phase = .failed(stop.text)
            await answer(BrowserLink.failedBody(stop.reason))
            close()
        }
    }

    /// The one result of the session, to every relay in the QR. true when one took it.
    @discardableResult
    private func answer(_ body: String) async -> Bool {
        guard let ev = session.result(body, now: now) else { return false }
        return await publish(ev) > 0
    }

    func close() {
        closed = true
        if let w = askWaiter { askWaiter = nil; w.resume(returning: nil) }
        queued = []
        pagesTask?.cancel()
        stopListening()
    }

    /// The page is being left: a page-by-page session is told it is over (`end`); the others just close.
    func leave() { if pages != nil, !closed { stop() } else { close() } }

    // MARK: What is asked of the KEY (nothing new: HELLO, FIND, FILL, GEN_PW, PW_SAVE, PW_RESULT)

    nonisolated private static func onKey(_ s: KeySession, _ f: BrowserLink.Fields, say: @escaping @Sendable (String) -> Void) async throws -> String {
        // The KEY's mode first, so the browser can say what to do.
        if let a = try? await s.request(AppChannel.cHello, Data(), timeout: 6), a.rsp == AppChannel.rHello, a.body.count >= 2 {
            KeyLife.heard(helloBody: a.body, from: "browser link")
            switch a.body[a.body.startIndex + 1] {
            case 1: throw Stop(reason: "locked", text: "The KEY is locked. Enter the VAULT PIN on the KEY, then make a new QR in the browser.")
            case 3, 4: throw Stop(reason: "not-vault", text: "The KEY is not in VAULT mode. Restart the KEY and choose VAULT, then make a new QR in the browser.")
            default: break
            }
        }
        switch f.op {
        case BrowserLink.opFill:
            let login = try await fill(s, f, say: say, ask: "The KEY shows \(f.site). Press ENTER there to send this login to the browser.")
            guard let body = BrowserLink.resultBody(password: login.password, user: login.user != f.user ? login.user : nil) else { throw Stop(reason: "error", text: "That login is too long to send to the browser.") }
            return body
        case BrowserLink.opChange:
            // The page may ask for the current password, and the phone never holds one: the KEY sends it first
            // (one ENTER), then makes and saves the new one (a held ENTER).
            let login = try await fill(s, f, say: say, ask: "Step 1 of 2. The KEY shows \(f.site). Press ENTER there to send the current password to the browser's form.")
            let hits = try await logins(s, f.site)
            guard let entry = hits.first(where: { $0.user.lowercased() == login.user.lowercased() }) else {
                throw Stop(reason: "no-login", text: "The KEY has no login for \(f.site) to change.")
            }
            let new = try await makeAndSave(s, entry: entry, site: entry.site, user: entry.user, say: say, ask: "Step 2 of 2. The KEY shows CHANGE ENTRY for \(f.site). Hold ENTER there to save the new password.")
            guard let body = BrowserLink.resultBody(password: new, user: login.user != f.user ? login.user : nil, current: login.password) else { throw Stop(reason: "error", text: "That login is too long to send to the browser.") }
            return body
        default:
            // A new login. If the KEY already has this site and username it is a change, the old one kept as an (old) copy.
            let hits = try await logins(s, f.site)
            let entry = hits.first { $0.user.lowercased() == f.user.lowercased() }
            let site = entry?.site ?? NewPassword.family(NewPassword.name(f.site, isApp: false))
            let new = try await makeAndSave(s, entry: entry, site: site, user: entry?.user ?? f.user, say: say,
                                            ask: entry == nil ? "The KEY shows NEW ENTRY for \(site). Hold ENTER there to save it."
                                                              : "The KEY already has this login, so it shows CHANGE ENTRY for \(site). Hold ENTER there to save the new password.")
            guard let body = BrowserLink.resultBody(password: new) else { throw Stop(reason: "error", text: "The new password could not be sent to the browser.") }
            return body
        }
    }

    nonisolated private static func refusal(_ st: UInt8, _ what: String) -> Stop {
        switch st {
        case 0x04: return Stop(reason: "not-vault", text: "The KEY is not in VAULT mode. Restart the KEY and choose VAULT, then make a new QR in the browser.")
        case 0x05: return Stop(reason: "locked", text: "The KEY is locked. Enter the VAULT PIN on the KEY, then make a new QR in the browser.")
        case 0x06: return Stop(reason: "busy", text: "The KEY is busy with another request. Finish it on the KEY, then make a new QR in the browser.")
        default: return Stop(reason: "error", text: what + " " + AppChannel.pwStatusText(st))
        }
    }

    /// This site's logins on the KEY (FIND).
    nonisolated private static func logins(_ s: KeySession, _ site: String) async throws -> [AppChannel.ListEntry] {
        switch try await ListCache.find(s, site: NewPassword.name(site, isApp: false), isApp: false) {
        case .hits(let h): return h.filter { $0.id != nil }
        case .refused(let st): throw refusal(st, "The KEY would not look up this site.")
        case .old: throw Stop(reason: "error", text: "This needs newer KEY firmware (11gm or later).")
        }
    }

    /// FILL: the KEY shows the site, the owner picks the login and presses ENTER.
    nonisolated private static func fill(_ s: KeySession, _ f: BrowserLink.Fields, say: (String) -> Void, ask: String) async throws -> Ctap.Login {
        guard let whole = KeyLink.fillBody(site: f.site, appName: false, user: f.user) else { throw Stop(reason: "error", text: "The KEY cannot take this site's name.") }
        let ack = try await s.request(AppChannel.cFill, Data(whole.dropFirst()), timeout: 8)
        if ack.rsp == AppChannel.rErr { throw refusal(ack.body.first ?? 0xFF, "The KEY refused.") }
        var a = ack
        if ack.rsp == AppChannel.rAck {
            guard ack.body.first == 0x00 else { throw refusal(ack.body.first ?? 0xFF, "The KEY refused.") }
            say(ask)
            a = try await s.later(ack, timeout: 125)
        }
        guard a.rsp == AppChannel.rLogin else { throw Stop(reason: "error", text: "The KEY's answer couldn't be read.") }
        do { return try Ctap.parseFill(a.body) }
        catch Ctap.FillFailure.status(let st) {
            switch st {
            case 0x02: throw Stop(reason: "declined", text: "Cancelled on the KEY, or nobody pressed ENTER in time. Nothing was sent.")
            case 0x03: throw Stop(reason: "no-login", text: "The KEY has no saved login for \(f.site).")
            default: throw refusal(st, "The KEY refused.")
            }
        }
        catch { throw Stop(reason: "error", text: "The KEY's answer couldn't be read.") }
    }

    /// GEN_PW, then PW_SAVE and the owner's held ENTER. The new password, in memory only.
    nonisolated private static func makeAndSave(_ s: KeySession, entry: AppChannel.ListEntry?, site: String, user: String, say: (String) -> Void, ask: String) async throws -> String {
        let g = try await s.request(AppChannel.cGenPw, NewPassword.genBody(NewPassword.Rules(), kind: 0x01), timeout: 8)
        if g.rsp == AppChannel.rErr { throw g.body.first == 0x07 ? Stop(reason: "error", text: "This KEY can't make passwords for the app yet: it needs firmware 11bi.") : refusal(g.body.first ?? 0xFF, "The KEY would not make a password.") }
        guard g.rsp == AppChannel.rGenPw else { throw Stop(reason: "error", text: "The KEY's answer couldn't be read.") }
        let pass: String
        switch NewPassword.parseGen(g.body) {
        case .success(let p): pass = p
        case .failure(.status(let st)): throw Stop(reason: "error", text: NewPassword.genText(st))
        }
        // A change keeps the old password as an "(old)" copy, unless an earlier change is still unconfirmed.
        var flags: UInt8? = entry != nil ? 0x01 : nil
        if entry != nil, ListCache.waiting.contains(user.lowercased()) { flags = nil }
        for round in 0..<2 {
            let body: Data
            switch AppChannel.pwSaveBody(id: entry?.id, site: site, user: user, pass: pass, note: "", flags: flags) {
            case .success(let b): body = b
            case .failure(let p): throw Stop(reason: "error", text: AppChannel.pwProblemText(p))
            }
            let a = try await s.request(AppChannel.cPwSave, body, timeout: 10)
            if a.rsp == AppChannel.rErr { throw refusal(a.body.first ?? 0xFF, "The KEY would not save it.") }
            guard a.rsp == AppChannel.rAck, a.body.first == 0x00 else { throw refusal(a.body.first ?? 0xFF, "The KEY would not save it.") }
            say(ask)
            var again = false
            let until = Date().addingTimeInterval(170)
            poll: while Date() < until {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let r0 = try await s.request(AppChannel.cPwResult, Data(), timeout: 6)
                guard r0.rsp == AppChannel.rAck, let r = AppChannel.parsePwResult(r0.body) else { continue }
                switch r.state {
                case 0x00: continue
                case 0x01: return pass
                case 0x02: throw Stop(reason: "declined", text: "Cancelled on the KEY. Nothing was changed.")
                case 0x03: throw Stop(reason: "timeout", text: "No answer on the KEY in time. Nothing was changed.")
                case 0x05:
                    if r.reason == 0x17, flags != nil, round == 0 { flags = nil; again = true; break poll }
                    throw Stop(reason: "error", text: AppChannel.pwFailedText(r.reason))
                default: throw Stop(reason: "error", text: "The KEY lost the request. Nothing was changed.")
                }
            }
            if !again { throw Stop(reason: "timeout", text: "No answer on the KEY in time. Nothing was changed.") }
        }
        throw Stop(reason: "error", text: "The KEY would not save the new password.")
    }
}
