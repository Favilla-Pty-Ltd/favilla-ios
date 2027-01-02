// BunkerService.swift - the app's side of the Bluetooth bunker (9 Nov 2026).
//
// Josh: "turn the nostr client into a bunker like amber so you can be bluetooth
// connected - app - to other client". Other Nostr apps (Amethyst, Primal,
// Coracle) connect to the KEY's own NIP-46 bunker with the bunker:// link the
// PWA's Settings > Connect apps makes (the same page as on Wi-Fi; the KEY lets
// it work in Bluetooth mode from the issue #11 drop). In Bluetooth mode the KEY
// has no internet, so this iPhone carries the requests:
//
//  - App open: listen to the bunker relays here (kind 24133, #p the KEY), hand
//    each request to the KEY on the shared Bluetooth link (NostrLink), publish
//    the replies. A heartbeat in the app group tells the extension to stand back.
//  - App closed: the push bridge on relay.favillakey.io watches the same relays
//    and wakes the notification extension, which does the same (PushProbe).
//  - Coming back to the app: fetch anything the extension missed from the bridge,
//    and poll the KEY once for replies it finished after the extension ran out
//    of time (an approval on the KEY).
//
// Turning it on: BUNKER_INFO (0x3D) gives the KEY's bunker pubkey and relays;
// the push token goes to the bridge with them.

import CryptoKit
import Foundation
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class BunkerService: ObservableObject {
    static let shared = BunkerService()

    @Published private(set) var on = Bunker.on
    @Published private(set) var info = Bunker.Info.load()
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var listening = 0          // relays connected
    @Published private(set) var log: [String] = []

    private var sockets: [URLSessionWebSocketTask] = []
    private var beatTimer: Timer?
    private var active = false
    private var serving = false
    private var gen = 0                                 // bumped by stop(): a dropped socket from before doesn't reconnect
    private var queue: [(String, Data)] = []

    init() { reloadLog() }

    /// App launch (also a background relaunch by iOS for the Bluetooth link).
    func start() {
        guard nudgeObserver == nil else { return }
        KeySession.onVaultAsk = { bits in MainActor.assumeIsolated { VaultService.shared.asked(bits) } }
        nudgeObserver = NotificationCenter.default.addObserver(forName: NostrLink.nudged, object: nil, queue: .main) { n in
            let w = n.userInfo?["waiting"] as? Int ?? 0
            let v = n.userInfo?["vault"] as? Int ?? 0
            Task { @MainActor in
                // KEY 11js: the KEY scanned another app's sign-in code. BUNKER_SCANNED goes before
                // the next poll, and that run collects the KEY's outbox itself.
                if UInt8(truncatingIfNeeded: v) & SignIn.nudgeScanned != 0 { ScannedByKey.shared.ask("nudge") }
                else { BunkerService.shared.nudged(waiting: w) }
                // The vault's asks (bits 0 and 1) are not taken here any more: backup and
                // restore are in VAULT mode (firmware issue #131), where KeySession hears them.
                // KEY 11bt: DAILY in CIPHER was opened without today's block; the KEY waits 8 s.
                if UInt8(truncatingIfNeeded: v) & CipherDay.askBit != 0 { BunkerService.shared.cipherDay(fresh: true, why: "the KEY asked") }
            }
        }
        linkObserver = NotificationCenter.default.addObserver(forName: NostrLink.linked, object: nil, queue: .main) { _ in
            Task { @MainActor in
                BunkerService.shared.refreshKeys(why: "on connect")
                BunkerService.shared.cipherDay(fresh: false, why: "on connect")
            }
        }
        NostrLink.shared.stayUp()
    }

    private var nudgeObserver: NSObjectProtocol?
    private var linkObserver: NSObjectProtocol?

    /// CIPHER's daily block (KEY 11bt, issue #48): fetched from favillakey.io
    /// and handed to the KEY, also when iOS woke the app in the background.
    func cipherDay(fresh: Bool, why: String) {
        let bg = UIApplication.shared.beginBackgroundTask(withName: "cipher-day") {}
        Task {
            await CipherDay.send(via: NostrLink.shared, fresh: fresh, why: why)
            UIApplication.shared.endBackgroundTask(bg)
        }
    }
    private var nudging = false
    private var askedApproval = Set<String>()

    // MARK: - Path B: the KEY nudges the app over Bluetooth (KEY 11i)

    /// A nudge from the KEY (every few seconds while the link is up). iOS gives
    /// a backgrounded app about 10 s per nudge: ask the bridge for waiting
    /// requests, collect replies the KEY already built, hand the requests over on
    /// this link and publish the replies. In the foreground the relay listener
    /// does this already, so only the KEY's outbox is collected here.
    func nudged(waiting: Int) {
        // KEY 11gl (issue #52): a reply is ready and a request is already
        // polling for it. Its wait ends now; no second poll beside it.
        if waiting > 0, Bunker.replyReady() { return }
        guard !nudging else { return }
        // KEY 11o (issue #13): the KEY also nudges for its own events (SHARE RUN
        // in CIPHER), with the bunker off and without NUDGE_SET. Anything waiting
        // in its outbox is collected and published whatever the bunker switch says.
        guard on || waiting > 0 else { return }
        if active && waiting == 0 { return }
        nudging = true
        let bg = UIApplication.shared.beginBackgroundTask(withName: "bunker-nudge") {}
        Task {
            defer {
                nudging = false
                UIApplication.shared.endBackgroundTask(bg)
            }
            // The relays: saved when the bunker was turned on, else asked now.
            var known = info
            if known == nil, let got = try? await askInfo().get() {
                got.save(); info = got; known = got
            }
            let i = known ?? Bunker.Info(pubkey: "", relays: ["wss://relay.favillakey.io"])
            var reqs: [(String, Data)] = []
            if on, !active, !i.pubkey.isEmpty {
                reqs = await pendingAll(i, link: true).filter { r in !queue.contains { $0.0 == r.0 } }
            }
            guard !reqs.isEmpty || waiting > 0 else { return }
            if !reqs.isEmpty { Bunker.log("nudge: \(reqs.count) request\(reqs.count == 1 ? "" : "s") from the bridge") }
            var o = await Bunker.serve(reqs, via: NostrLink.shared, relays: i.allRelays, until: Date().addingTimeInterval(8), poll: waiting > 0)
            if o.taken + o.replies > 0 || o.error != nil {
                Bunker.log("nudge: taken \(o.taken), replies \(o.replies), accepted \(o.sent)" + (o.waiting ? ", still waiting" : "") + (o.error.map { ", \($0)" } ?? ""))
            }
            // A Nostr app sends its requests one after another, each when the last
            // is answered (19 Nov bench: 10 to 15 s apart). Don't wait for the next
            // nudge: keep asking the bridge for 6 s after each answer, 20 s at most.
            let stop = Date().addingTimeInterval(20)
            var quietAt = Date().addingTimeInterval(6)
            while on, !active, o.sent > 0, o.error == nil, !o.waiting, !i.pubkey.isEmpty, Date() < min(stop, quietAt) {
                try? await Task.sleep(nanoseconds: 400_000_000)
                // Only the keys just spoken to: the bridge allows 120 asks a minute.
                let next = await pendingAll(i, link: true, only: BunkerService.targets(of: reqs)).filter { r in !queue.contains { $0.0 == r.0 } }
                guard !next.isEmpty else { continue }
                Bunker.log("follow-on: \(next.count) request\(next.count == 1 ? "" : "s") from the bridge")
                reqs += next
                o = await Bunker.serve(next, via: NostrLink.shared, relays: i.allRelays, until: Date().addingTimeInterval(8))
                Bunker.log("follow-on: taken \(o.taken), replies \(o.replies), accepted \(o.sent)" + (o.waiting ? ", still waiting" : "") + (o.error.map { ", \($0)" } ?? ""))
                quietAt = Date().addingTimeInterval(6)
            }
            // Waiting for a button press on the KEY: say so once (no push came).
            let ids = Set(reqs.map { $0.0 })
            if o.waiting, !ids.isEmpty, !ids.isSubset(of: askedApproval), !active {
                askedApproval.formUnion(ids)
                let c = UNMutableNotificationContent()
                c.title = "Favilla bunker"
                c.body = "Signing request from a Nostr app. Approve it on your KEY."
                c.threadIdentifier = "bunker"
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "bunker-approve", content: c, trigger: nil))
            }
            if o.sent > 0 { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["bunker-approve"]) }
            // A CIPHER run the KEY handed over: the phone is the only side that sees the relays' answer.
            if !o.shared.isEmpty || o.sharedRefused {
                Bunker.log(o.shared.isEmpty ? "CIPHER run: no relay took it" : "CIPHER run shared: favillakey.io/cipher#run=\(o.shared[0])")
                let c = UNMutableNotificationContent()
                c.title = "CIPHER"
                c.body = o.shared.isEmpty ? "The relays didn't take your run. Press SHARE RUN on the KEY again." : "Score shared."
                c.threadIdentifier = "cipher"
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "cipher-share", content: c, trigger: nil))
            }
            if askedApproval.count > 200 { askedApproval.removeAll() }
            reloadLog()
        }
    }

    func reloadLog() { log = (Bunker.store.stringArray(forKey: "bunkerLog") ?? []).reversed() }

    #if DEBUG
    static let env = "development"
    #else
    static let env = "production"     // TestFlight and the App Store
    #endif

    // MARK: - On and off

    func turnOn() {
        guard !busy else { return }
        guard KeyRoute.current == .bluetooth else { status = "Choose Bluetooth above first. On Wi-Fi the KEY reaches the relays itself."; return }
        guard Credentials.isPaired else { status = NostrLink.notPaired; return }
        busy = true
        status = "Asking the KEY for its bunker relays..."
        Task {
            defer { busy = false }
            do {
                let i: Bunker.Info
                switch try await askInfo() {
                case .success(let got): i = got
                case .failure(let why): status = why.text; return
                }
                i.save(); info = i
                Bunker.on = true; on = true
                start()
                NostrLink.shared.stayUp()
                NostrLink.shared.setNudges(true)        // the link is already up: don't wait for the next connect (#102)
                active = UIApplication.shared.applicationState == .active   // the switch was tapped, so the app is open
                Bunker.log("turned on: \(i.relays.joined(separator: ", "))")
                await registerPush()
                startIfReady()
            } catch {
                status = "\(error)"
            }
        }
    }

    // MARK: - The KEY's bunker keys (KEY 11hf, issue #103)

    struct InfoRefusal: Error { let text: String }

    /// BUNKER_INFO with bit 0: the Nostr key, the relays and every bunker key.
    /// A KEY that refuses the flag byte as a bad request is asked the old way.
    private func askInfo() async throws -> Result<Bunker.Info, InfoRefusal> {
        var a = try await NostrLink.shared.call(Bunker.cInfo, Bunker.infoWithKeys)
        if a.rsp == AppChannel.rErr, a.body.first == 0x07 { a = try await NostrLink.shared.call(Bunker.cInfo, Data()) }
        if a.rsp == AppChannel.rErr { return .failure(InfoRefusal(text: Bunker.refusal(a.body.first ?? 0xFF))) }
        guard a.rsp == Bunker.rInfo, let i = Bunker.decodeInfo(a.body) else {
            return .failure(InfoRefusal(text: String(format: "The KEY answered type %02x. It needs the Bluetooth bunker drop (firmware issue #11).", a.rsp)))
        }
        return .success(i)
    }

    /// The requests waiting at the bridge for any of the KEY's keys.
    private func pendingAll(_ i: Bunker.Info, link: Bool = false, only: Set<String> = []) async -> [(String, Data)] {
        var out: [(String, Data)] = []
        let asked = i.all.filter { only.contains($0) }
        let keys = asked.isEmpty ? i.all : asked
        // One call for every key, where the bridge takes a list (a call a key used up its limit).
        if keys.count > 1, bridgeLists != false {
            if let got = await Bunker.pending(pubkeys: keys, link: link) { bridgeLists = true; return got }
            bridgeLists = false
        }
        for pk in keys {
            for r in (try? await Bunker.pending(pubkey: pk, link: link)) ?? [] where !out.contains(where: { $0.0 == r.0 }) { out.append(r) }
        }
        return out
    }

    /// The keys these requests were sent to (their "p" tags).
    static func targets(of reqs: [(String, Data)]) -> Set<String> {
        var out = Set<String>()
        for (_, d) in reqs {
            guard let ev = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let tags = ev["tags"] as? [[Any]] else { continue }
            for t in tags where t.count >= 2 && t[0] as? String == "p" { if let pk = t[1] as? String { out.insert(pk) } }
        }
        return out
    }

    private var refreshing = false
    /// Ask the KEY for its keys again: on each connect and after the client
    /// made a bunker link (a new key) or revoked an app. When the list
    /// changed, listen again with the new list and tell the push bridge. A
    /// request for a key this iPhone does not list never reaches the KEY.
    func refreshKeys(why: String) {
        guard on, !refreshing, KeyRoute.current == .bluetooth, Credentials.isPaired else { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            guard let got = try? await askInfo().get() else { return }
            let old = info
            guard got != old else { return }
            got.save(); info = got
            let n = got.keys?.count ?? 0
            Bunker.log("bunker keys \(why): listening for \(n) app key\(n == 1 ? "" : "s") and the Nostr key")
            // Keys that went (an app revoked on the KEY): the bridge forgets them.
            let tok = PushTest.shared.token
            if !tok.isEmpty { for gone in (old?.all ?? []) where !got.all.contains(gone) { bridgeHas[gone] = nil; await Bunker.unregister(token: tok, pubkey: gone) } }
            if active { stop(); startIfReady() }
            await registerPush()
            reloadLog()
        }
    }

    func turnOff() {
        NostrLink.shared.setNudges(false)   // the KEY stops nudging; on again in the same connection sends it again (#102)
        let tok = PushTest.shared.token
        bridgeHas = [:]; bridgeRetry?.cancel(); bridgeRetry = nil
        // The bunker's keys are taken back. Its Nostr key is also the one calls ring for, so
        // the call registration goes again afterwards (if the owner has calls ringing).
        if let i = info, !tok.isEmpty { Task { for pk in i.all { await Bunker.unregister(token: tok, pubkey: pk) }; await registerPush() } }
        Bunker.on = false; on = false
        Bunker.log("turned off")
        stop()
        status = "Off. Other apps can't reach your KEY through this iPhone."
        reloadLog()
    }

    /// The token goes to the bridge with the KEY's relays. Notifications must be
    /// allowed; PushTest asks iOS and keeps the token fresh.
    /// One registration covers the bunker (when on) and incoming calls (always,
    /// once the client has said who you are): the identity's pubkey, the union
    /// of the bunker's and the call relays, the APNs token and the VoIP token.
    /// What the bridge last took for each pubkey, and when: the same registration
    /// is not sent again within the hour. The bridge allows 20 calls a minute
    /// from one address, and every new bunker key used to send them all again
    /// (bench 3 Dec, issue #103: "slow down" after a new link, so its key was
    /// never registered).
    /// Kept across a restart (names and times only): a relaunch used to send every key again.
    private var bridgeHas: [String: (what: String, at: Date)] = BunkerService.loadBridgeHas() { didSet { BunkerService.saveBridgeHas(bridgeHas) } }
    private static func loadBridgeHas() -> [String: (what: String, at: Date)] {
        guard let d = UserDefaults.standard.dictionary(forKey: "bridgeHas") as? [String: [String: Any]] else { return [:] }
        var out: [String: (what: String, at: Date)] = [:]
        for (k, v) in d { if let w = v["what"] as? String, let t = v["at"] as? Double { out[k] = (w, Date(timeIntervalSince1970: t)) } }
        return out
    }
    private static func saveBridgeHas(_ h: [String: (what: String, at: Date)]) {
        UserDefaults.standard.set(h.mapValues { ["what": $0.what, "at": $0.at.timeIntervalSince1970] as [String: Any] }, forKey: "bridgeHas")
    }
    /// One registration run at a time, and the bridge is not called twice within 1.5 s: four calls
    /// in two seconds were answered "slow down" (the bench of 2 Jan 2027, firmware issue #183).
    /// Does the bridge take a list of keys in one call? Learnt from its own answer; nil until then.
    private var bridgeLists: Bool?
    private func digest(_ token: String, _ relays: [String], _ voip: String?) -> String {
        SHA256.hash(data: Data(([token, BunkerService.env, voip ?? ""] + relays.sorted()).joined(separator: "|").utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    private func taken(_ pubkey: String, _ what: String) -> Bool {
        if let h = bridgeHas[pubkey], h.what == what, Date().timeIntervalSince(h.at) < 3600 { return true }
        return false
    }
    private func pace() async {
        let gap = 1.5 - Date().timeIntervalSince(bridgeLast)
        if gap > 0 { try? await Task.sleep(nanoseconds: UInt64(gap * 1e9)) }
        bridgeLast = Date()
    }
    private var bridgeBusy = false
    private var bridgeAgain = false
    private var bridgeLast = Date.distantPast
    private var bridgeRetry: Task<Void, Never>?
    private var bridgeTries = 0

    private func registerOnce(token: String, pubkey: String, relays: [String], voip: String? = nil) async throws {
        // A digest, so the token itself is not what is kept.
        let what = digest(token, relays, voip)
        if taken(pubkey, what) { return }
        await pace()
        try await Bunker.register(token: token, env: BunkerService.env, info: Bunker.Info(pubkey: pubkey, relays: relays), voip: voip)
        bridgeHas[pubkey] = (what, Date())
    }

    func registerPush() async {
        // One run at a time: a second ask while one is going is made once, after it.
        if bridgeBusy { bridgeAgain = true; return }
        bridgeBusy = true
        await registerPushNow()
        bridgeBusy = false
        if bridgeAgain { bridgeAgain = false; await registerPush() }
    }

    private func registerPushNow() async {
        // What to register is worked out in one place (Bunker.pushPlan, tested): nothing for
        // calls while "Ring for calls when Favilla is closed" is off, nothing for the bunker
        // unless it is on and the app is paired (firmware issue #157).
        let plan = Bunker.pushPlan(bunkerOn: on, paired: Credentials.isPaired, calls: ringClosed,
                                   info: info, client: Bunker.ClientInfo.load())
        guard !plan.isEmpty else { return }
        let tok = PushTest.shared.token
        guard !tok.isEmpty else {
            if on {
                status = "Allow notifications so the KEY can sign while Favilla is closed..."
                PushTest.shared.enable()
            }
            return
        }
        let voip = CallRing.shared.voipToken
        do {
            // A key the owner is waiting on (a sign-in just allowed) goes first, then the newest.
            let order = Bunker.registerOrder(plan, first: heldKey)
            // One call for the keys that share relays, where the bridge takes a list.
            if bridgeLists != false {
                let plain = order.filter { !$0.ring && !taken($0.pubkey, digest(tok, $0.relays, nil)) }
                var groups: [[Bunker.PushEntry]] = []
                for e in plain {
                    if let i = groups.firstIndex(where: { Set($0[0].relays) == Set(e.relays) }) { groups[i].append(e) } else { groups.append([e]) }
                }
                for g in groups where g.count > 1 && bridgeLists != false {
                    do {
                        await pace()
                        try await Bunker.registerMany(token: tok, env: BunkerService.env, pubkeys: g.map { $0.pubkey }, relays: g[0].relays)
                        bridgeLists = true
                        for e in g {
                            bridgeHas[e.pubkey] = (digest(tok, e.relays, nil), Date())
                            Bunker.unregisterDue.removeAll { $0 == tok + "|" + e.pubkey }
                        }
                        Bunker.log("push bridge: \(g.count) keys registered in one call")
                    } catch let e as NSError where e.domain == "bunker" && e.code == 400 {
                        bridgeLists = false
                        Bunker.log("push bridge: it does not take a list of keys (an older bridge); one key a call, the newest first")
                    }
                }
            }
            for e in order {
                try await registerOnce(token: tok, pubkey: e.pubkey, relays: e.relays, voip: e.ring ? voip : nil)
                Bunker.unregisterDue.removeAll { $0 == tok + "|" + e.pubkey }     // registered again: nothing to take back
            }
            let rings = plan.contains { $0.ring }
            if on { status = "On. Other apps can reach your KEY through this iPhone, even with Favilla closed." }
            bridgeTries = 0; bridgeRetry?.cancel(); bridgeRetry = nil
            Bunker.log("push bridge: registered" + (!rings ? ", no call ring" : voip.isEmpty ? " (no call ring token yet)" : ", calls ring"))
        } catch let e as NSError where e.domain == "bunker" && e.code == 429 && bridgeTries < 4 {
            // The bridge's "slow down": what it took stays taken; the rest goes again once its minute has passed.
            bridgeTries += 1
            let wait = [20, 40, 70, 120][bridgeTries - 1]
            if on { status = "On. The push bridge asked for a pause; the rest of the registration goes again in \(wait) seconds." }
            Bunker.log("push bridge: asked to slow down, trying again in \(wait) s (try \(bridgeTries) of 4)")
            bridgeRetry?.cancel()
            bridgeRetry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.registerPush()
            }
        } catch {
            bridgeTries = 0
            if on { status = "On while Favilla is open. The push bridge isn't answering (\(error.localizedDescription)), so it can't sign while Favilla is closed." }
            Bunker.log("push bridge: \(error.localizedDescription)")
        }
        reloadLog()
    }

    // MARK: - Call alerts off, and forgetting (firmware issue #157)

    /// "Ring for calls when Favilla is closed". On by default.
    @Published private(set) var ringClosed = Bunker.ringClosed
    /// The bridge has not confirmed forgetting this iPhone yet (no connection): tried again when the app opens.
    @Published private(set) var forgetDue = !Bunker.unregisterDue.isEmpty

    func setRingClosed(_ yes: Bool) {
        guard yes != ringClosed else { return }
        Bunker.ringClosed = yes; ringClosed = yes
        Bunker.log(yes ? "calls: ring when Favilla is closed, on" : "calls: ring when Favilla is closed, off")
        Task {
            if !yes, let pk = Bunker.ClientInfo.load()?.pubkey {
                // Take the call registration back. If the bunker uses the same key it is
                // registered again straight after, without the call-ring token.
                await takeBack([pk])
            }
            await registerPush()
            reloadLog()
        }
    }

    /// Forget the app's pairing: every key this iPhone registered is taken back, and the
    /// client's identity is dropped, so nothing is registered again until the Nostr
    /// client next says who the owner is (and then only if the switch is on).
    func pairingForgotten() {
        var keys = info?.all ?? []
        if let pk = Bunker.ClientInfo.load()?.pubkey, !keys.contains(pk) { keys.append(pk) }
        Bunker.store.removeObject(forKey: Bunker.ClientInfo.key)
        Bunker.store.removeObject(forKey: "signInRelays")
        bridgeRetry?.cancel(); bridgeRetry = nil
        Bunker.log("pairing forgotten: taking back \(keys.count) registration\(keys.count == 1 ? "" : "s") at the push bridge")
        Task { await takeBack(keys); reloadLog() }
    }

    private func takeBack(_ keys: [String]) async {
        let tok = PushTest.shared.token
        guard !tok.isEmpty else { return }       // no token: nothing was ever registered from this install
        for pk in keys {
            bridgeHas[pk] = nil
            let item = tok + "|" + pk
            if !Bunker.unregisterDue.contains(item) { Bunker.unregisterDue.append(item) }
            if await Bunker.unregister(token: tok, pubkey: pk) { Bunker.unregisterDue.removeAll { $0 == item } }
        }
        forgetDue = !Bunker.unregisterDue.isEmpty
        Bunker.log(forgetDue ? "push bridge: not reached, will be told again to forget this iPhone" : "push bridge: told to forget this iPhone for \(keys.count) key\(keys.count == 1 ? "" : "s")")
    }

    /// The app opened: unregistrations the bridge never confirmed go again.
    private func retryTakeBack() {
        let due = Bunker.unregisterDue
        guard !due.isEmpty else { return }
        Task {
            for item in due {
                let p = item.split(separator: "|").map(String.init)
                guard p.count == 2 else { Bunker.unregisterDue.removeAll { $0 == item }; continue }
                if await Bunker.unregister(token: p[0], pubkey: p[1]) { Bunker.unregisterDue.removeAll { $0 == item } }
            }
            forgetDue = !Bunker.unregisterDue.isEmpty
        }
    }

    /// The Nostr client said who you are and which relays it takes calls on.
    func clientInfo(pubkey: String, relays: [String]) {
        let c = Bunker.ClientInfo(pubkey: pubkey, relays: relays)
        guard c != Bunker.ClientInfo.load() else { return }
        c.save()
        Task { await registerPush() }
    }

    /// A new push token arrived (PushTest calls this).
    func tokenChanged() { Task { await registerPush() } }

    // MARK: - App open: listen here

    private var relaysAsked = Date.distantPast

    func appActive(_ yes: Bool) {
        // The KEY's relays are asked in the background, an hour apart at most, so a new sign-in link
        // (firmware issue #189) can name the three that answer best.
        if yes, on, let rs = info?.relays, Date().timeIntervalSince(relaysAsked) > 3600 {
            relaysAsked = Date()
            Task.detached { let found = await BunkerLink.checkAll(rs); Bunker.log("relays: " + BunkerLink.checkLine(found)) }
        }
        if yes {
            retryTakeBack()
            NostrLink.shared.stayUp()
            // The quiet bunker notes in Notification Centre are history once you're here.
            let nc = UNUserNotificationCenter.current()
            nc.getDeliveredNotifications { all in
                nc.removeDeliveredNotifications(withIdentifiers: all.filter { $0.request.content.threadIdentifier == "bunker" || $0.request.content.userInfo["fv"] != nil }.map { $0.request.identifier })
            }
        }
        active = yes
        if yes { startIfReady() } else { stop() }
    }

    // MARK: - An app just let in: listen for it before its answer goes out (firmware issue #183, 1 Jan 2027)
    //
    // The other app sends its first request (switch_relays) the moment it has the KEY's answer, to
    // the relays its code named, and kind 24133 is not kept by relays. So the iPhone is subscribed
    // there, for the app's new bunker key, before the answer is published, and stays subscribed
    // with Favilla behind another app (background time from iOS) until the app has been answered
    // or the time is up. These sockets are apart from the everyday listener: stop() leaves them.

    private var heldSockets: [URLSessionWebSocketTask] = []
    private var heldUp = Set<String>()
    private var heldSeen = Set<String>()
    private var holdUntil = Date.distantPast, holdCap = Date.distantPast
    private var holdBg: UIBackgroundTaskIdentifier = .invalid
    private var holdGen = 0
    private var heldClient = "", heldKey = ""
    private var holdRegistered = false
    private var heldFaults: Set<String> = []
    /// Requests heard from the app being waited for: the page says "Signed in" at the first.
    @Published private(set) var heldAsks = 0
    var holding: Bool { Date() < holdUntil }

    /// Subscribe for the new app on the relays its code named, and on the KEY's own. Returns how
    /// many of the app's relays have their subscription up (waits 3 s at most). If Sign for other
    /// apps was off it is turned on; the new bunker key goes to the push bridge with the KEY's own
    /// relays, as every bunker key does, before the caller publishes.
    func hold(client: String, bunkerKey: String, relays: [String]) async -> Int {
        endHold()
        holdGen += 1
        let g = holdGen
        heldClient = client.lowercased(); heldKey = bunkerKey.lowercased()
        heldAsks = 0; heldSeen = []; heldFaults = []
        holdUntil = Date().addingTimeInterval(60); holdCap = Date().addingTimeInterval(180)
        holdBg = UIApplication.shared.beginBackgroundTask(withName: "sign-in") { [weak self] in
            Task { @MainActor in self?.endHold() }
        }
        let t0 = Date()
        for r in relays { listenHeld(r, gen: g) }
        func wait(_ limit: TimeInterval, until ok: () -> Bool) async {
            let from = Date()
            while !ok(), Date().timeIntervalSince(from) < limit { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        if !on {
            turnOn()                                       // asks BUNKER_INFO (the new key is in it) and registers
            await wait(6) { !self.busy }
        } else {
            if info == nil, let got = try? await askInfo().get() { got.save(); info = got }
            // Only a key the bridge has not heard of: it refuses to be asked again and again.
            if var i = info, !i.all.contains(heldKey) {
                i.keys = (i.keys ?? []) + [heldKey]; i.save(); info = i
                holdRegistered = false
                Task { await self.registerPush(); self.holdRegistered = true }
                await wait(3) { self.holdRegistered }
            }
        }
        guard holdGen == g else { return 0 }
        for r in info?.relays ?? [] where !relays.contains(r) { listenHeld(r, gen: g) }
        await wait(max(0.2, 3 - Date().timeIntervalSince(t0))) { relays.allSatisfy { self.heldUp.contains($0) } }
        let up = relays.filter { heldUp.contains($0) }.count
        Bunker.log("sign-in: listening for the new app on \(up) of its \(relays.count) relay\(relays.count == 1 ? "" : "s") before the answer goes")
        Task { [weak self] in
            while let s = self, s.holdGen == g, s.holding { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            if let s = self, s.holdGen == g { s.endHold() }
        }
        reloadLog()
        return up
    }

    /// The sign-in answer to every relay the app named, with Favilla listening first. Empty when a
    /// relay took it (or the app is already asking); else each relay that failed, and why. The
    /// relays that failed are in the log by name either way.
    func deliver(_ answer: Data, client: String, bunkerKey: String, relays: [String], what: String) async -> [(relay: String, why: String)] {
        _ = await hold(client: client, bunkerKey: bunkerKey, relays: relays)
        let results = await Bunker.publishReport([answer], to: relays, linger: 2)
        let failed = results.filter { $0.taken == 0 && !$0.why.hasPrefix("stopped") }.map { (relay: $0.relay, why: $0.why) }
        let taken = results.contains { $0.taken > 0 }
        if !failed.isEmpty { Bunker.log("\(what): did not take the answer: " + SignIn.Words.faultLine(failed)) }
        Bunker.log("\(what): " + (taken ? "the answer is with the app's relays" : "no relay took the answer"))
        reloadLog()
        if taken || heldAsks > 0 { return [] }
        endHold()
        return failed.isEmpty ? relays.map { (relay: $0, why: "") } : failed
    }

    /// A sign-in link made inside Favilla (the offer when an app's relay will not answer): its new
    /// bunker key is listened for and the push bridge told, before the link is handed over.
    func heard(_ got: Bunker.Info, bunkerKey: String) async {
        var i = got
        if !i.all.contains(bunkerKey) { i.keys = (i.keys ?? []) + [bunkerKey] }
        i.save(); info = i
        if !on { turnOn() } else { if active { stop(); startIfReady() }; Task { await self.registerPush() } }
        let from = Date()
        while listening == 0, Date().timeIntervalSince(from) < 4 { try? await Task.sleep(nanoseconds: 100_000_000) }
        Bunker.log("sign-in link: listening on \(listening) relay\(listening == 1 ? "" : "s") for the link's key before it is copied")
        reloadLog()
    }

    /// The hold is over: the everyday listener takes over, with the new key and relays.
    func endHold() {
        guard !heldSockets.isEmpty || holdBg != .invalid else { return }
        holdGen += 1
        holdUntil = .distantPast
        heldSockets.forEach { $0.cancel(with: .goingAway, reason: nil) }
        heldSockets = []; heldUp = []
        Bunker.log("sign-in: the new app sent \(heldAsks) request\(heldAsks == 1 ? "" : "s") while Favilla listened for it")
        if active { stop(); startIfReady() }
        let bg = holdBg; holdBg = .invalid
        if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
        reloadLog()
    }

    private func listenHeld(_ relay: String, gen g: Int) {
        guard let url = URL(string: relay) else { return }
        let ws = URLSession.shared.webSocketTask(with: url)
        heldSockets.append(ws)
        ws.resume()
        let sub: [Any] = ["REQ", "fvapp", ["kinds": [24133], "#p": [heldKey], "since": Int(Date().timeIntervalSince1970) - 10]]
        guard let d = try? JSONSerialization.data(withJSONObject: sub), let s = String(data: d, encoding: .utf8) else { return }
        ws.send(.string(s)) { _ in }
        receiveHeld(ws, relay: relay, gen: g)
    }

    private func receiveHeld(_ ws: URLSessionWebSocketTask, relay: String, gen g: Int) {
        ws.receive { [weak self] r in
            Task { @MainActor in
                guard let self, self.holdGen == g else { return }
                switch r {
                case .failure(let e):
                    // Once a relay a hold: which relay would not listen, and the system's own error.
                    if !self.heldUp.contains(relay), self.heldFaults.insert(relay).inserted {
                        Bunker.log("sign-in: could not listen on \(SignIn.Words.host(relay)): \(Bunker.reason(e))")
                    }
                    self.heldSockets.removeAll { $0 === ws }
                    self.heldUp.remove(relay)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if self.holdGen == g, self.holding { self.listenHeld(relay, gen: g) }
                case .success(let m):
                    if case .string(let s) = m { self.heldMessage(s, relay: relay) }
                    self.receiveHeld(ws, relay: relay, gen: g)
                }
            }
        }
    }

    private func heldMessage(_ s: String, relay: String) {
        guard let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], let what = j.first as? String else { return }
        if what == "EOSE" { heldUp.insert(relay); return }          // the subscription is up
        guard what == "EVENT", j.count >= 3, let ev = j[2] as? [String: Any] else { return }
        if (ev["pubkey"] as? String)?.lowercased() == heldClient, ev["kind"] as? Int == 24133,
           let id = ev["id"] as? String, !heldSeen.contains(id) {
            heldSeen.insert(id)
            heldAsks += 1
            // Its first requests follow each other: stay for the next, three minutes at most.
            holdUntil = min(holdCap, max(holdUntil, Date().addingTimeInterval(30)))
        }
        relayMessage(s, pubkeys: [heldKey])
    }

    /// True once the app being waited for has asked something, false if `seconds` pass first.
    func firstAsk(within seconds: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while heldAsks == 0, Date() < end, holding { try? await Task.sleep(nanoseconds: 200_000_000) }
        return heldAsks > 0
    }

    func refresh() { stop(); if active { startIfReady() }; NostrLink.shared.stayUp() }

    private func startIfReady() {
        guard active, on, let i = info, KeyRoute.current == .bluetooth, Credentials.isPaired else { return }
        guard sockets.isEmpty else { return }
        Bunker.beat()
        beatTimer?.invalidate()
        beatTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Bunker.beat() }
        // The KEY's relays, and those of apps signed in with "Sign in with Favilla" (firmware issue #183).
        // The push bridge is told the KEY's own only: nothing new leaves the iPhone for it.
        for r in i.allRelays { if let u = URL(string: r) { listen(u, pubkeys: i.all) } }
        // Anything the extension missed, and replies the KEY finished after it stopped.
        Task {
            let missed = await pendingAll(i)
            if !missed.isEmpty {
                Bunker.log("app: \(missed.count) missed request\(missed.count == 1 ? "" : "s") from the bridge")
                enqueue(missed)
            } else {
                await serveQueue(poll: true)
            }
        }
    }

    private func stop() {
        gen += 1
        beatTimer?.invalidate(); beatTimer = nil
        Bunker.stopBeat()
        sockets.forEach { $0.cancel(with: .goingAway, reason: nil) }
        sockets = []
        listening = 0
    }

    private func listen(_ url: URL, pubkeys: [String]) {
        let ws = URLSession.shared.webSocketTask(with: url)
        sockets.append(ws)
        ws.resume()
        let sub: [Any] = ["REQ", "fvbunker", ["kinds": [24133], "#p": pubkeys, "since": Int(Date().timeIntervalSince1970) - 10]]
        guard let d = try? JSONSerialization.data(withJSONObject: sub), let s = String(data: d, encoding: .utf8) else { return }
        ws.send(.string(s)) { _ in }
        listening += 1
        receive(ws, url: url, pubkeys: pubkeys, gen: gen)
    }

    private func receive(_ ws: URLSessionWebSocketTask, url: URL, pubkeys: [String], gen g: Int) {
        ws.receive { [weak self] r in
            Task { @MainActor in
                guard let self, self.sockets.contains(where: { $0 === ws }) else { return }
                switch r {
                case .failure:
                    // Dropped: try again in 5 s while still open.
                    self.sockets.removeAll { $0 === ws }
                    self.listening = max(0, self.listening - 1)
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if self.gen == g, self.active, self.on { self.listen(url, pubkeys: pubkeys) }
                case .success(let m):
                    if case .string(let s) = m { self.relayMessage(s, pubkeys: pubkeys) }
                    self.receive(ws, url: url, pubkeys: pubkeys, gen: g)
                }
            }
        }
    }

    private func relayMessage(_ s: String, pubkeys: [String]) {
        guard let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], j.count >= 3,
              j[0] as? String == "EVENT", let ev = j[2] as? [String: Any],
              let id = ev["id"] as? String, id.count == 64, ev["kind"] as? Int == 24133,
              let tags = ev["tags"] as? [[Any]], tags.contains(where: { $0.count >= 2 && $0[0] as? String == "p" && ($0[1] as? String).map(pubkeys.contains) == true }),
              !Bunker.seen(id), !queue.contains(where: { $0.0 == id }), !inHand.contains(id),
              let d = try? JSONSerialization.data(withJSONObject: ev) else { return }
        enqueue([(id, d)])
    }

    private func enqueue(_ reqs: [(String, Data)]) {
        queue.append(contentsOf: reqs)
        Task { await serveQueue(poll: false) }
    }

    /// The requests with the KEY right now: the same event from a second relay is not sent twice.
    private var inHand = Set<String>()

    private func serveQueue(poll: Bool) async {
        guard !serving, let i = info else { return }
        serving = true
        defer { serving = false; inHand = []; reloadLog() }
        repeat {
            let batch = queue; queue = []
            inHand = Set(batch.map { $0.0 })
            // An approval on the KEY can take a while; keep polling up to a minute (the KEY keeps replies 60 s).
            let o = await Bunker.serve(batch, via: NostrLink.shared, relays: i.allRelays, until: Date().addingTimeInterval(60), poll: poll)
            if o.taken + o.replies > 0 || o.error != nil {
                Bunker.log("app: taken \(o.taken), replies \(o.replies), accepted \(o.sent)" + (o.error.map { ", \($0)" } ?? ""))
            }
            if let e = o.error { status = e }
            if !o.later.isEmpty, active || holding {
                // The KEY was busy for these and stayed busy: try again in a few seconds.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                queue.append(contentsOf: o.later.filter { !Bunker.seen($0.0) })
            }
        } while !queue.isEmpty && (active || holding)
    }
}


