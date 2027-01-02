// BunkerLink.swift - a bunker:// link for another Nostr app's sign-in box, made
// from the AutoFill sheet (firmware issue #189, the owner's idea, 2 Jan 2027).
//
// The other app's page has a box that takes a bunker:// link. The owner opens
// Favilla on that box (AutoFill > Passwords > Favilla), the sheet asks the KEY
// for a new link (BUNKER_MINT 0x5C, one press of ENTER on the KEY, collected
// with 0x5D), and the link goes into the box as text. This is the link the
// owner makes by hand today in Connect apps: the same trust, made where it is
// needed. No firmware change (KEY 11jg and later).
//
// The firmware chat's rules, from the code (issue #189):
//   - NOSTR over Bluetooth, unlocked. BUNKER_INFO with bit 0 goes first in that
//     life, or the link gets no bunker key of its own.
//   - 0x5C to 0x5D on one connection: a disconnect wipes the held link.
//   - The link has a new bunker key. Before the text goes into the box the phone
//     must be able to hear a `connect` to that key: it is registered with the
//     push bridge (the KEY's own relays, as for every bunker key) and kept in
//     the shared container for the main app. If the bridge has not confirmed in
//     a few seconds the sheet says "Open Favilla, then press Continue" and the
//     owner fills it with a tap, never in silence.
//
// The link holds the secret: it is never logged and never stored. NOT RUN ON A
// PHONE OR AGAINST A KEY YET.

import Foundation

enum BunkerLink {
    static let cMint: UInt8 = 0x5C
    static let cResult: UInt8 = 0x5D
    /// Encrypted: [state] (+ [shown] while asking, + [bunker key 32][secret 32 ASCII hex] when allowed).
    static let rResult: UInt8 = 0xC8

    /// The name the KEY shows under NEW APP: printable ASCII, 1 to 23 bytes, with a letter or digit.
    /// A site's host is used as it is. With nothing usable the KEY shows "New app": the name is
    /// what the owner typed or what the phone was told, never a guess.
    static func label(_ site: String) -> String {
        var s = site.trimmingCharacters(in: .whitespacesAndNewlines)
        // An address is cut down to its host, lower case. A name is kept as it was typed.
        if s.contains("."), !s.contains(" ") {
            s = s.lowercased()
            for p in ["https://", "http://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
            if let cut = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { s = String(s[..<cut]) }
            if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        }
        let kept = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }))
        let folded = kept.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let short = String(folded.prefix(23)).trimmingCharacters(in: .whitespaces)
        return short.contains(where: { $0.isLetter || $0.isNumber }) ? short : "New app"
    }

    static func mintBody(_ label: String) -> Data { let n = Data(label.utf8.prefix(23)); return Data([UInt8(n.count)]) + n }

    enum Result: Equatable {
        /// The KEY is asking. `shown` false: the KEY is in a menu, so the page is not on its screen yet.
        case asking(shown: Bool)
        case allowed(bunkerKey: String, secret: String)
        case declined, timedOut, nothing
    }

    /// The decrypted 0xC8 body, or nil when it is not one. The secret is 32 lower-case hex characters.
    static func parseResult(_ body: Data) -> Result? {
        let b = [UInt8](body)
        guard let st = b.first else { return nil }
        switch st {
        case 0x00: return b.count == 2 ? .asking(shown: b[1] != 0) : b.count == 1 ? .asking(shown: true) : nil
        case 0x01:
            guard b.count == 65 else { return nil }
            let secret = String(decoding: b[33...], as: UTF8.self)
            guard secret.utf8.count == 32, secret.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
            return .allowed(bunkerKey: b[1..<33].map { String(format: "%02x", $0) }.joined(), secret: secret)
        case 0x02: return b.count == 1 ? .declined : nil
        case 0x03: return b.count == 1 ? .timedOut : nil
        case 0x04: return b.count == 1 ? .nothing : nil
        default: return nil
        }
    }

    /// bunker://<bunker key>?relay=<relay>&relay=<relay>&secret=<secret> (NIP-46). Relays are wss:// only;
    /// nil with no relay, a key that is not 64 hex or a secret that is not 32 hex.
    static func url(bunkerKey: String, relays: [String], secret: String) -> String? {
        func hex(_ s: String, _ n: Int) -> Bool { s.utf8.count == n && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) } }
        let rs = relays.filter { $0.hasPrefix("wss://") && $0.utf8.count <= 120 }
        guard hex(bunkerKey, 64), hex(secret, 32), !rs.isEmpty else { return nil }
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~")
        let parts = rs.prefix(6).map { "relay=" + ($0.addingPercentEncoding(withAllowedCharacters: ok) ?? "") }
        return "bunker://" + bunkerKey + "?" + parts.joined(separator: "&") + "&secret=" + secret
    }

    // MARK: - Which relays go into the link

    /// How one relay answered the last time it was asked: nil never asked, or asked too long ago.
    struct RelayCheck: Codable, Equatable {
        /// Milliseconds to the end of a subscription. nil: it did not answer.
        var ms: Int?
        var at: Double
        /// iOS's or OkHttp's word for the failure, for the log. Empty when it answered.
        var why: String = ""
    }
    static let checkAge: TimeInterval = 6 * 3600

    /// The best three relays for a new link: those that answered, fastest first; then those never
    /// asked (or asked over six hours ago), in the KEY's order; then those that failed, so a link
    /// is never left with none. The phone listens on every one of the KEY's relays whatever this
    /// picks, so an app connected earlier is still heard on a slow relay it was given.
    static func pick(_ relays: [String], checks: [String: RelayCheck], now: Double = Date().timeIntervalSince1970, count: Int = 3) -> [String] {
        let all = relays.filter { $0.hasPrefix("wss://") }
        func fresh(_ r: String) -> RelayCheck? { checks[r].flatMap { now - $0.at <= checkAge ? $0 : nil } }
        let good = all.filter { fresh($0)?.ms != nil }.sorted { (fresh($0)?.ms ?? 0) < (fresh($1)?.ms ?? 0) }
        let unknown = all.filter { fresh($0) == nil }
        let bad = all.filter { if let c = fresh($0) { return c.ms == nil } else { return false } }
        return Array((good + unknown + bad).prefix(count))
    }

    /// What the KEY refused with, in the owner's words.
    static func refusal(_ st: UInt8) -> String {
        switch st {
        case 0x04: return Words.notNostr
        case 0x05: return Words.locked
        case 0x06: return "Your KEY is busy with another question, or one was just declined. Wait 15 seconds and try again."
        case 0x07: return "Your KEY's firmware is too old to make a sign-in link from here. Update the KEY."
        case 0x0C: return "Your KEY already has 16 apps. On the KEY, remove one you no longer use, then try again."
        default: return AppChannel.statusText(st)
        }
    }

    /// BUNKER_INFO first (its relays go into the link), then BUNKER_MINT and BUNKER_MINT_RESULT each
    /// second until the owner has answered on the KEY. All on one connection.
    static func mint(name: String, via k: ChannelCaller, seconds: TimeInterval = 95, poll: TimeInterval = 1,
                     onAsking: (Bool) -> Void = { _ in }) async throws -> (info: Bunker.Info, bunkerKey: String, secret: String) {
        let i = try await k.request(Bunker.cInfo, Bunker.infoWithKeys, timeout: 6)
        if i.rsp == AppChannel.rErr { throw KeySession.Failure(refusal(i.body.first ?? 0xFF)) }
        guard i.rsp == Bunker.rInfo, let info = Bunker.decodeInfo(i.body), !info.relays.isEmpty else {
            throw KeySession.Failure("Your KEY did not say which relays it uses. Open Favilla, then try again.")
        }
        let a = try await k.request(cMint, mintBody(name), timeout: 6)
        let st = a.body.first ?? 0xFF
        guard a.rsp == AppChannel.rAck, st == 0x00 else { throw KeySession.Failure(refusal(a.rsp == AppChannel.rAck || a.rsp == AppChannel.rErr ? st : 0xFF)) }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
            let r = try await k.request(cResult, Data(), timeout: 6)
            if r.rsp == AppChannel.rErr { throw KeySession.Failure(refusal(r.body.first ?? 0xFF)) }
            guard r.rsp == rResult, let p = parseResult(r.body) else { throw KeySession.Failure("The KEY's answer couldn't be read.") }
            switch p {
            case .asking(let shown): onAsking(shown)
            case .allowed(let key, let secret): return (info, key, secret)
            case .declined: throw KeySession.Failure(Words.declined)
            case .timedOut: throw KeySession.Failure(Words.timedOut)
            case .nothing: throw KeySession.Failure("Your KEY has no link waiting. Try again.")
            }
        }
        throw KeySession.Failure(Words.timedOut)
    }

    /// The same words in both apps (tested).
    enum Words {
        static let row = "Sign-in link for a Nostr app"
        static let rowDetail = "A new bunker link from your KEY, for a box that asks for bunker://"
        static let title = "Sign-in link"
        static let connecting = "Connecting to your KEY"
        static let press = "Press ENTER on your KEY"
        static let pressMenu = "Go back to the KEY's home page, then press ENTER"
        static let listening = "Getting ready to hear the app"
        static let keyShows = "Your KEY shows NEW APP and this name. ENTER allows it, BACK declines."
        /// KEY 11kk: a new app can sign and cannot read messages until the owner turns that on.
        static let whatItIs = "It will be able to ask your KEY to sign as you. It cannot read your messages unless you turn that on."
        static let notNostr = "Your KEY has to be in NOSTR over Bluetooth for this. On the KEY, switch to NOSTR, then try again."
        static let locked = "Your KEY is locked. Enter the NOSTR PIN on the KEY, then try again."
        static let declined = "Declined on the KEY. Nothing was made."
        static let timedOut = "Nobody pressed ENTER on the KEY in time. Nothing was made."
        static let turnOn = "Sign for other apps is off. Open Favilla > Settings > Sign for other apps and turn it on, then try again."
        static let openFirst = "Open Favilla, then press Continue"
        static func openFirstWhy(device: String) -> String {
            "The link is made, but Favilla could not confirm that this \(device) will be woken when the app connects. Fill the link, open Favilla, then go back and press Continue."
        }
        static let fill = "FILL THE LINK"
    }

    #if DEBUG
    static let pushEnv = "development"
    #else
    static let pushEnv = "production"
    #endif

    // MARK: - Asking the relays (in the background, while the KEY waits for ENTER)

    private static let checksKey = "bunkerRelayChecks"
    static var storedChecks: [String: RelayCheck] {
        get { Bunker.store.data(forKey: checksKey).flatMap { try? JSONDecoder().decode([String: RelayCheck].self, from: $0) } ?? [:] }
        set { Bunker.store.set(try? JSONEncoder().encode(newValue), forKey: checksKey) }
    }

    /// One relay: a subscription that matches nothing, timed to its end (EOSE).
    static func check(_ relay: String, timeout: TimeInterval = 4) async -> RelayCheck {
        let t0 = Date()
        func failed(_ why: String) -> RelayCheck { RelayCheck(ms: nil, at: Date().timeIntervalSince1970, why: why) }
        guard let url = URL(string: relay) else { return failed("not an address") }
        let ws = URLSession.shared.webSocketTask(with: url)
        ws.resume()
        defer { ws.cancel(with: .goingAway, reason: nil) }
        return await withTaskGroup(of: RelayCheck?.self) { g in
            g.addTask {
                do {
                    try await ws.send(.string("[\"REQ\",\"fvcheck\",{\"kinds\":[24133],\"limit\":0}]"))
                    while true {
                        if case .string(let s) = try await ws.receive(), s.hasPrefix("[\"EOSE\"") {
                            return RelayCheck(ms: Int(Date().timeIntervalSince(t0) * 1000), at: Date().timeIntervalSince1970)
                        }
                    }
                } catch { return failed(String((error as NSError).localizedDescription.prefix(80))) }
            }
            // The time limit closes the socket itself, so a relay that never answers cannot hold the check.
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)); ws.cancel(with: .goingAway, reason: nil); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            // A failure that came early is the relay's own (refused, no such host); one at the limit is "no answer".
            if let first, first.ms != nil || Date().timeIntervalSince(t0) < timeout - 0.2 { return first }
            return failed("no answer in \(Int(timeout)) s")
        }
    }

    /// Ask every relay at once and keep the answers. Returns them for the log.
    @discardableResult
    static func checkAll(_ relays: [String]) async -> [String: RelayCheck] {
        let found = await withTaskGroup(of: (String, RelayCheck).self) { g -> [String: RelayCheck] in
            for r in relays { g.addTask { (r, await check(r)) } }
            var out: [String: RelayCheck] = [:]
            for await (r, c) in g { out[r] = c }
            return out
        }
        var kept = storedChecks.filter { relays.contains($0.key) }
        for (r, c) in found { kept[r] = c }
        storedChecks = kept
        return found
    }

    /// One line for the log: each relay by name and how it answered. No address but the relay's own.
    static func checkLine(_ found: [String: RelayCheck]) -> String {
        found.keys.sorted().map { r in
            let host = r.replacingOccurrences(of: "wss://", with: "")
            if let ms = found[r]?.ms { return "\(host) \(ms) ms" }
            return "\(host) failed (\(found[r]?.why ?? ""))"
        }.joined(separator: "; ")
    }

    /// The new bunker key, where the main app and the notification extension find it, and with the
    /// push bridge (the KEY's own relays). True when the bridge confirmed inside `seconds`.
    static func makeHeard(_ info: Bunker.Info, bunkerKey: String, seconds: TimeInterval = 4) async -> Bool {
        await makeHeardWhy(info, bunkerKey: bunkerKey, seconds: seconds).isEmpty
    }

    /// The same, saying why when it is not confirmed (empty when it is): no push token, the
    /// bridge's own refusal, or no answer in time.
    static func makeHeardWhy(_ info: Bunker.Info, bunkerKey: String, seconds: TimeInterval = 4) async -> String {
        var i = info
        if !i.all.contains(bunkerKey) { i.keys = (i.keys ?? []) + [bunkerKey] }
        i.save()
        let token = Bunker.store.string(forKey: "pushToken") ?? ""
        guard !token.isEmpty else { return "this iPhone has no push token yet (open Favilla and allow notifications)" }
        let relays = info.relays
        return await withTaskGroup(of: String.self) { g in
            g.addTask {
                do { try await Bunker.register(token: token, env: pushEnv, info: Bunker.Info(pubkey: bunkerKey, relays: relays)); return "" }
                catch {
                    let n = error as NSError
                    return n.domain == "bunker" ? "the bridge refused (\(n.code)\(n.code == 429 ? ", slow down" : ""))" : "the bridge could not be reached: " + Bunker.reason(error)
                }
            }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return "no answer from the bridge in \(Int(seconds)) s" }
            let first = await g.next() ?? "no answer"
            g.cancelAll()
            return first
        }
    }
}
