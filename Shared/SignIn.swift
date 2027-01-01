// SignIn.swift - "Sign in with Favilla" (firmware issue #183, KEY 11jh):
// another Nostr app shows a nostrconnect:// request (NIP-46), as a link that
// opens Favilla or as a QR code Favilla scans. The owner says ALLOW on the
// iPhone and presses ENTER on the KEY; the KEY makes the answer and the iPhone
// carries it to the relays the request named. The twin of the Android app's
// protocol/.../SignIn.kt, held to the same vectors (Tests/sign_in_vectors.json).
//
// The request holds the secret: it is never logged and never stored. Any web
// page can open the link, so nothing is relaxed for it and nothing is asked of
// the KEY before the owner's ALLOW.

import Foundation

enum SignIn {
    static let cAccept: UInt8 = 0x5F        // encrypted body: [n][name][client pubkey 32][s][secret] -> 0xB1 [status]
    static let cResult: UInt8 = 0x5D        // BUNKER_MINT_RESULT, no body
    static let rResult: UInt8 = 0xC8        // encrypted: [state] (+ [shown] while asking, + [bunker key 32] when allowed)
    static let webPrefix = "https://favillakey.io/connect/#"
    static let scheme = "nostrconnect://"
    static let oldFirmware = "This KEY's firmware cannot do Sign in with Favilla yet. It needs KEY 11jh or later."
    static let maxRelays = 4

    /// What a request asks, read and checked. name: as the app calls itself, for the iPhone's page.
    struct Request: Equatable {
        var client: String        // 64 hex, lower case
        var relays: [String]
        var secret: String
        var name: String
        var callback: String?
        /// The name the KEY shows (BUNKER_MINT's rules).
        var label: String { SignIn.label(name) }
        /// What tells one request from another: the same one opened again within a minute gets the same answer.
        var same: String { client + "|" + secret }
    }

    /// The name the KEY shows: printable ASCII, spaces folded, 23 bytes at most; "app" when no letter or digit is left.
    static func label(_ name: String) -> String {
        var s = ""
        var space = false
        for u in name.unicodeScalars {
            let ch: Character = (u.value >= 0x20 && u.value <= 0x7E) ? Character(u) : " "
            if ch == " " { space = !s.isEmpty } else { if space { s.append(" "); space = false }; s.append(ch) }
        }
        let ascii = s.unicodeScalars
        if !ascii.contains(where: { ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A) }) { return "app" }
        var cut = String(s.prefix(23))
        while cut.hasSuffix(" ") { cut.removeLast() }
        return cut
    }

    private static func hexVal(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x61...0x66: return c - 0x61 + 10
        case 0x41...0x46: return c - 0x41 + 10
        default: return nil
        }
    }

    private static func percentDecode(_ s: String) -> String? {
        let b = Array(s.utf8)
        var out = [UInt8]()
        var i = 0
        while i < b.count {
            if b[i] == 0x25 {
                guard i + 2 < b.count, let h = hexVal(b[i + 1]), let l = hexVal(b[i + 2]) else { return nil }
                out.append(h * 16 + l); i += 3
            } else { out.append(b[i]); i += 1 }
        }
        return String(bytes: out, encoding: .utf8)       // nil when it is not valid UTF-8
    }

    private static func isAlnum(_ c: UInt8) -> Bool { (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }

    /// wss://host[:port][/path], the characters a relay address has and no others.
    static func relayOk(_ r: String) -> Bool {
        guard r.hasPrefix("wss://") else { return false }
        let b = Array(r.utf8.dropFirst(6))
        var i = 0
        while i < b.count, isAlnum(b[i]) || b[i] == 0x2E || b[i] == 0x2D { i += 1 }
        guard i >= 1, i <= 80 else { return false }
        if i < b.count, b[i] == 0x3A {
            var n = 0; i += 1
            while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { n += 1; i += 1 }
            guard n >= 1, n <= 5 else { return false }
        }
        if i < b.count {
            guard b[i] == 0x2F else { return false }
            i += 1
            var n = 0
            while i < b.count, isAlnum(b[i]) || [0x2E, 0x5F, 0x7E, 0x2F, 0x2D].contains(b[i]) { n += 1; i += 1 }
            guard n <= 60 else { return false }
        }
        return i == b.count
    }

    /// Schemes a callback may never have: a page's own, a file's, or one the phone itself acts on.
    private static let schemeNo: Set<String> = ["http", "javascript", "data", "file", "content", "intent", "about", "blob", "vbscript", "tel", "sms", "mailto", "market", "android-app", "ws", "wss", "ftp", "nostrconnect", "bunker", "nostrsigner"]

    /// A callback is https or an app's own scheme, and nothing else. nil: there is none to open.
    static func callback(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = Array(s.utf8)
        guard !b.isEmpty, b.count <= 512, !b.contains(where: { $0 < 0x21 || $0 > 0x7E }) else { return nil }
        guard let colon = b.firstIndex(of: 0x3A), colon >= 1 else { return nil }
        let sch = String(decoding: b[0..<colon], as: UTF8.self).lowercased()
        if sch == "https" { return b.count > 8 && b[5] == 0x3A && b[6] == 0x2F && b[7] == 0x2F && b[8] != 0x2F ? s : nil }
        let sb = Array(sch.utf8)
        guard sb.count >= 2, sb.count <= 41, sb[0] >= 0x61, sb[0] <= 0x7A else { return nil }
        guard sb.dropFirst().allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2B || $0 == 0x2E || $0 == 0x2D }) else { return nil }
        return schemeNo.contains(sch) ? nil : s
    }

    /// A scanned code or an opened link as a request, or nil. Takes "nostrconnect://..." and
    /// "https://favillakey.io/connect/#" followed by that, percent-encoded; both exactly as written.
    static func parse(_ text: String) -> Request? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.utf16.count <= 4096 else { return nil }
        if t.hasPrefix(webPrefix) {
            guard let d = percentDecode(String(t.dropFirst(webPrefix.count))) else { return nil }
            t = d
        }
        guard t.hasPrefix(scheme) else { return nil }
        let rest = Array(t.utf8.dropFirst(scheme.utf8.count))
        guard rest.count > 65, rest[64] == 0x3F, rest[0..<64].allSatisfy({ hexVal($0) != nil }) else { return nil }
        let client = String(decoding: rest[0..<64], as: UTF8.self).lowercased()
        let query = String(decoding: rest[65...], as: UTF8.self)
        var relays: [String] = []
        var secret: String?
        var name = ""
        var cb: String?
        for part in query.split(separator: "&", omittingEmptySubsequences: false) {
            guard let eq = part.firstIndex(of: "="), eq != part.startIndex else { continue }
            guard let v = percentDecode(String(part[part.index(after: eq)...])) else { return nil }
            switch String(part[..<eq]) {
            case "relay":
                var r = v.trimmingCharacters(in: .whitespacesAndNewlines)
                while r.hasSuffix("/") { r.removeLast() }
                if relayOk(r), !relays.contains(r), relays.count < maxRelays { relays.append(r) }
            case "secret":
                if secret != nil { return nil }
                secret = v
            case "name":
                if name.isEmpty {
                    let kept = String(String.UnicodeScalarView(v.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
                    name = String(kept.trimmingCharacters(in: .whitespaces).prefix(40))
                }
            case "callback":
                if cb == nil { cb = v }
            default: break
            }
        }
        guard let s = secret else { return nil }
        let sb = Array(s.utf8)
        guard !sb.isEmpty, sb.count <= 64, !sb.contains(where: { $0 < 0x21 || $0 > 0x7E }), !relays.isEmpty else { return nil }
        return Request(client: client, relays: relays, secret: s, name: name, callback: callback(cb))
    }

    /// BUNKER_ACCEPT's body (it crosses encrypted).
    static func acceptBody(_ r: Request) -> Data {
        let label = Array(r.label.utf8), s = Array(r.secret.utf8)
        var d = Data([UInt8(label.count)]); d.append(contentsOf: label)
        d.append(contentsOf: AppChannel.packHex(r.client) ?? [])
        d.append(UInt8(s.count)); d.append(contentsOf: s)
        return d
    }

    /// BUNKER_MINT_RESULT after BUNKER_ACCEPT, decrypted.
    enum Result: Equatable { case asking(shown: Bool), allowed(bunkerKey: String), declined, timedOut, nothing }
    static func parseResult(_ b: Data) -> Result? {
        let a = [UInt8](b)
        guard let st = a.first else { return nil }
        switch st {
        case 0x00: return a.count == 2 && a[1] <= 1 ? .asking(shown: a[1] == 1) : nil
        case 0x01: return a.count == 33 ? .allowed(bunkerKey: a[1...].map { String(format: "%02x", $0) }.joined()) : nil
        case 0x02: return a.count == 1 ? .declined : nil
        case 0x03: return a.count == 1 ? .timedOut : nil
        case 0x04: return a.count == 1 ? .nothing : nil
        default: return nil
        }
    }

    /// The 0xB1 status of BUNKER_ACCEPT when it is not 0x00.
    static func acceptText(_ st: UInt8) -> String {
        switch st {
        case 0x06: return "Your KEY is busy, or a new app was declined a moment ago. Wait 15 seconds and try again."
        case 0x07: return oldFirmware
        case 0x0C: return "Your KEY already has 16 apps. Remove one on the KEY (NOSTR > Apps), then try again."
        default: return Bunker.refusal(st)
        }
    }

    /// The KEY's answer to the other app: a relay message holding a kind 24133 event from the new
    /// bunker key, tagged to the request's client. Anything else among the replies is not it.
    static func isAnswer(_ message: Data, bunkerKey: String, client: String) -> Bool {
        guard let arr = (try? JSONSerialization.jsonObject(with: message)) as? [Any], arr.first as? String == "EVENT",
              let ev = arr.last as? [String: Any], (ev["kind"] as? NSNumber)?.intValue == 24133,
              (ev["pubkey"] as? String)?.lowercased() == bunkerKey.lowercased(), let tags = ev["tags"] as? [[Any]] else { return false }
        return tags.contains { $0.count >= 2 && $0[0] as? String == "p" && ($0[1] as? String)?.lowercased() == client.lowercased() }
    }

    /// BUNKER_ACCEPT, then BUNKER_MINT_RESULT about once a second until the owner has answered on
    /// the KEY, then the 0x3C poll that holds the answer event. Returns the new bunker key and the
    /// relay message to publish on the request's relays. Replies that are not the answer go to `stray`.
    static func accept(_ r: Request, via k: ChannelCaller, poll: TimeInterval = 1,
                       onAsking: @escaping (Bool) -> Void = { _ in }, stray: @escaping (Data) -> Void = { _ in }) async throws -> (bunkerKey: String, message: Data) {
        func pause(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let a = try await k.request(cAccept, acceptBody(r), timeout: 8)
        let st = a.body.first ?? 0xFF
        if a.rsp == AppChannel.rErr { throw KeySession.Failure(st == 0x07 ? oldFirmware : Bunker.refusal(st)) }
        guard a.rsp == AppChannel.rAck else { throw KeySession.Failure(oldFirmware) }
        guard st == 0x00 else { throw KeySession.Failure(acceptText(st)) }
        onAsking(true)
        var key: String?
        for _ in 0..<110 {
            await pause(poll)
            try Task.checkCancellation()
            let res = try await k.request(cResult, Data(), timeout: 8)
            if res.rsp == AppChannel.rErr { throw KeySession.Failure(Bunker.refusal(res.body.first ?? 0xFF)) }
            guard res.rsp == rResult, let p = parseResult(res.body) else { throw KeySession.Failure("The KEY's answer couldn't be read. Try again.") }
            switch p {
            case .asking(let shown): onAsking(shown)
            case .allowed(let bk): key = bk
            case .declined: throw KeySession.Failure("Not signed in: DECLINE was pressed on the KEY, or the KEY locked.")
            case .timedOut: throw KeySession.Failure("Not signed in: nobody pressed ENTER on the KEY in time.")
            case .nothing: throw KeySession.Failure("The KEY has no answer waiting. Try again.")
            }
            if key != nil { break }
        }
        guard let bunkerKey = key else { throw KeySession.Failure("Not signed in: nobody pressed ENTER on the KEY in time.") }
        for _ in 0..<20 {
            let p = try await k.request(Bunker.cPoll, Data(), timeout: 8)
            let replies = try Bunker.replies(p).get()
            var found: Data?
            for m in replies.messages { if found == nil, isAnswer(m, bunkerKey: bunkerKey, client: r.client) { found = m } else { stray(m) } }
            if let found { return (bunkerKey, found) }
            await pause(min(poll, 0.5))
        }
        throw KeySession.Failure("You pressed ENTER, but the KEY did not hand over its answer. Open the request again within a minute.")
    }

    /// The answers of the last minute, by request: the same request opened again (the other app was
    /// asleep) gets the same event again and the KEY is not asked. In memory only.
    final class Kept: @unchecked Sendable {
        private var held: [String: (at: Date, message: Data)] = [:]
        private let lock = NSLock()
        private let now: () -> Date
        private let life: TimeInterval
        /// `life`: a minute for a request opened again; 5 minutes where the answer is sent again to a relay that did not answer.
        init(life: TimeInterval = 60, now: @escaping () -> Date = { Date() }) { self.life = life; self.now = now }
        func put(_ r: Request, _ message: Data) { lock.lock(); trim(); held[r.same] = (now(), message); lock.unlock() }
        func get(_ r: Request) -> Data? { lock.lock(); defer { lock.unlock() }; trim(); return held[r.same]?.message }
        private func trim() { let t = now(); held = held.filter { t.timeIntervalSince($0.value.at) < life } }
    }

    // MARK: - A code the KEY scanned itself (KEY 11js, 1 Jan 2027)

    /// BUNKER_SCANNED, no body: the owner pointed the KEY's own camera at another app's code in
    /// Bluetooth mode and pressed ENTER there; the iPhone finishes it. Asked when a nudge has
    /// nudgeScanned set in its third byte, before the next 0x3C poll, and once after each connect.
    static let cScanned: UInt8 = 0x62
    /// Encrypted: [state]; 0x01 then [n][name][client pubkey 32][bunker key 32][count 1 to 3] and [len][url] each.
    static let rScanned: UInt8 = 0xCA
    static let nudgeScanned: UInt8 = 0x08

    /// The app the KEY let in: its name as the code gave it, its client key, the bunker key the KEY
    /// made for it, and the relays the code named.
    struct Scanned: Equatable { let name: String, client: String, bunkerKey: String, relays: [String] }
    enum ScannedAnswer: Equatable { case notReady, nothing, ready(Scanned) }

    /// The decrypted 0xCA body, or nil when it is not one. Relays that are not wss:// are refused.
    static func parseScanned(_ body: Data) -> ScannedAnswer? {
        let b = [UInt8](body)
        guard let st = b.first else { return nil }
        if st == 0x00 { return b.count == 1 ? .notReady : nil }
        if st == 0x04 { return b.count == 1 ? .nothing : nil }
        guard st == 0x01, b.count >= 2 else { return nil }
        let n = Int(b[1])
        var off = 2
        guard off + n + 65 <= b.count else { return nil }
        let raw = String(decoding: b[off..<off + n], as: UTF8.self); off += n
        let kept = String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
        let name = String(kept.trimmingCharacters(in: .whitespaces).prefix(40))
        let client = b[off..<off + 32].map { String(format: "%02x", $0) }.joined(); off += 32
        let bunkerKey = b[off..<off + 32].map { String(format: "%02x", $0) }.joined(); off += 32
        let count = Int(b[off]); off += 1
        guard count >= 1, count <= 3 else { return nil }
        var relays: [String] = []
        for _ in 0..<count {
            guard off < b.count else { return nil }
            let len = Int(b[off]); off += 1
            guard off + len <= b.count else { return nil }
            var url = String(decoding: b[off..<off + len], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines); off += len
            while url.hasSuffix("/") { url.removeLast() }
            guard relayOk(url) else { return nil }
            if !relays.contains(url) { relays.append(url) }
        }
        return off == b.count ? .ready(Scanned(name: name, client: client, bunkerKey: bunkerKey, relays: relays)) : nil
    }

    /// Ask BUNKER_SCANNED until the KEY has an answer (it says "not ready" while it pairs the app).
    /// nil: nothing for this install, or a KEY before 11js (it answers 0x07 and never sets the bit).
    static func scanned(via k: ChannelCaller, tries: Int = 12, poll: TimeInterval = 1) async throws -> Scanned? {
        for _ in 0..<tries {
            let a = try await k.request(cScanned, Data(), timeout: 8)
            if a.rsp == AppChannel.rErr {
                let st = a.body.first ?? 0xFF
                if st == 0x07 { return nil }
                throw KeySession.Failure(Bunker.refusal(st))
            }
            guard a.rsp == rScanned, let p = parseScanned(a.body) else { throw KeySession.Failure("The KEY's answer about the app it scanned couldn't be read.") }
            switch p {
            case .ready(let app): return app
            case .nothing: return nil
            case .notReady: try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
            }
        }
        return nil
    }

    /// The answers a run is waiting for. Every poll of the KEY's outbox passes what it collected
    /// through `sift`, whoever polled. The first event from the app's bunker key to its client is
    /// the sign-in's answer (the app cannot ask anything before it has it): it is kept here for the
    /// run, which publishes it on the app's relays after listening there. After that only that same
    /// event is held back (the KEY puts it in the outbox again each time 0x62 says 0x01, for 5
    /// minutes). Every other reply to the app goes on as usual: build 550 held all of them back,
    /// so the app's first request was never answered (the bench of 2 Jan 2027).
    enum Answers {
        private struct Entry { let client: String, bunkerKey: String; var answerId: String?; var early: Data?; let at: Date }
        private static var entries: [Entry] = []
        private static let lock = NSLock()
        private static func prune() { entries.removeAll { Date().timeIntervalSince($0.at) > 420 } }
        private static func index(_ client: String, _ bunkerKey: String) -> Int? { entries.firstIndex { $0.client == client && $0.bunkerKey == bunkerKey } }

        static func expect(client: String, bunkerKey: String) {
            lock.lock(); defer { lock.unlock() }
            prune()
            if index(client, bunkerKey) == nil { entries.append(Entry(client: client, bunkerKey: bunkerKey, answerId: nil, early: nil, at: Date())) }
        }
        /// The answer another poll collected for this run, once.
        static func take(client: String, bunkerKey: String) -> Data? {
            lock.lock(); defer { lock.unlock() }
            guard let i = index(client, bunkerKey) else { return nil }
            let m = entries[i].early; entries[i].early = nil
            return m
        }
        /// The run collected the answer with its own poll: later copies of it are held back.
        static func got(_ answer: Data, client: String, bunkerKey: String) {
            lock.lock(); defer { lock.unlock() }
            if let i = index(client, bunkerKey), entries[i].answerId == nil { entries[i].answerId = Bunker.eventId(of: answer) ?? "" }
        }
        /// The run is over. With no answer seen, nothing is held back for it any more.
        static func settle(client: String, bunkerKey: String) {
            lock.lock(); defer { lock.unlock() }
            guard let i = index(client, bunkerKey) else { return }
            entries[i].early = nil
            if entries[i].answerId == nil { entries.remove(at: i) }
        }
        /// What is left for the poll's own caller to publish.
        static func sift(_ messages: [Data]) -> [Data] {
            lock.lock(); defer { lock.unlock() }
            prune()
            guard !entries.isEmpty else { return messages }
            return messages.filter { m in
                guard let i = entries.firstIndex(where: { isAnswer(m, bunkerKey: $0.bunkerKey, client: $0.client) }) else { return true }
                let id = Bunker.eventId(of: m) ?? ""
                if let known = entries[i].answerId { return id != known }       // only the answer itself is held back
                entries[i].answerId = id; entries[i].early = m
                return false
            }
        }
        static func forgetAll() { lock.lock(); entries = []; lock.unlock() }
    }

    /// The KEY's answer for a scanned app, collected with 0x3C. One poll that fails (a timeout, the KEY
    /// busy with another request) does not end it: it keeps asking for `seconds` (the bench of 1 Jan
    /// 2027, where one failed poll told the owner to scan again). Anything else in the outbox goes to `stray`.
    static func collect(bunkerKey: String, client: String, via k: ChannelCaller, seconds: TimeInterval = 20,
                        pause: TimeInterval = 0.5, stray: (Data) -> Void = { _ in }) async -> Data? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            // Another poll may have collected it already (Answers.sift keeps it for this run).
            if let early = Answers.take(client: client, bunkerKey: bunkerKey) { return early }
            if let p = try? await k.request(Bunker.cPoll, Data(), timeout: 8), let replies = try? Bunker.replies(p).get() {
                var found: Data?
                for m in replies.messages { if found == nil, isAnswer(m, bunkerKey: bunkerKey, client: client) { found = m } else { stray(m) } }
                if let found { Answers.got(found, client: client, bunkerKey: bunkerKey); return found }
            }
            if Task.isCancelled { return nil }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        } while Date() < end
        return nil
    }

    /// What the page says once the answer is sent (firmware issue #183, 1 Jan 2027): "Signed in" only
    /// when the other app has asked the KEY something. The same words in both apps.
    enum Words {
        /// How long the app is given to ask its first question.
        static let patience: TimeInterval = 25
        static func app(_ name: String) -> String { name.isEmpty ? "the app" : name }
        static func waitingTitle(_ name: String) -> String { "Waiting for " + app(name) }
        static func waiting(_ name: String) -> String { "Sent. Waiting for \(app(name)). If it is on this phone, go back to it now." }
        static func signedIn(_ name: String) -> String { "\(name.isEmpty ? "The app" : name) is signed in. It has asked your KEY its first question." }
        static func silent(_ name: String, byKey: Bool) -> String {
            "\(name.isEmpty ? "The app" : name) has not answered. Reload its page and " + (byKey ? "scan the new code with your KEY." : "scan the new code.")
        }
        static func notCollected(_ name: String) -> String { "Your KEY scanned \(app(name))'s code, but its answer could not be collected in 20 seconds. On the KEY, scan the code again." }
        static func notTaken(_ name: String, device: String) -> String {
            "Your KEY said yes to \(app(name)), but none of the app's relays took the answer. Check this \(device)'s internet, reload the app's page and scan the new code."
        }
        /// A relay as the page and the log name it.
        static func host(_ relay: String) -> String {
            var s = relay
            for p in ["wss://", "ws://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
            while s.hasSuffix("/") { s = String(s.dropLast()) }
            return s
        }
        /// How long the KEY holds its answer: the phone sends it again for this long.
        static let holds: TimeInterval = 300
        /// Between tries made without a tap.
        static let retryEvery: TimeInterval = 20
        /// None of the app's relays took the answer (the bench of 2 Jan 2027: "Check this iPhone's
        /// internet" sent the owner the wrong way). The relay is named, and what to do in the app.
        static func relaysFailed(_ name: String, relays: [String]) -> String {
            let hosts = relays.map(host)
            let who = hosts.count == 1 ? "\(hosts[0]) did not answer." : hosts.isEmpty ? "The app named no relay."
                : "None of \(app(name))'s relays answered (\(hosts.joined(separator: ", ")))."
            return who + " In \(app(name)), choose another Connection Relay and scan the new code."
        }
        static let keepsTrying = "Favilla keeps trying for 5 minutes, while your KEY holds the answer."
        static let tryAgain = "TRY AGAIN"
        static let trying = "Trying again"
        static func stillFailed(_ name: String) -> String { "Still no answer? A sign-in link does not use \(app(name))'s relay: Favilla copies it and you paste it into the app's bunker box." }
        static let linkInstead = "USE A SIGN-IN LINK INSTEAD"
        static func linkCopied(_ name: String) -> String { "Copied for 2 minutes. In \(app(name)), choose to sign in with a bunker link and paste it." }
        /// One line for the log: each relay by name and why it failed.
        static func faultLine(_ faults: [(relay: String, why: String)]) -> String {
            faults.map { "\(host($0.relay)): \($0.why.isEmpty ? "no reason" : $0.why)" }.joined(separator: "; ")
        }
        /// KEY 11kk: a new app can sign and cannot read messages until the owner turns that on.
        static let whatItCanDo = "It will be able to ask your KEY to sign as you. It cannot read your messages unless you turn that on."
        static func turnedOn(device: String) -> String { "Sign for other apps was off. Favilla has turned it on, so this \(device) can carry the app's requests to your KEY." }
    }

    /// True when this reply is for an app that signed in with its own relays: it goes to every one of them.
    static func forSignedInApp(_ message: Data, lines: String) -> Bool {
        guard let ev = Bunker.event(of: message), let tags = ev["tags"] as? [[Any]] else { return false }
        let clients = Set(lines.split(separator: "\n").compactMap { $0.split(separator: "|").first.map(String.init) })
        return tags.contains { $0.count >= 2 && $0[0] as? String == "p" && ($0[1] as? String).map { clients.contains($0.lowercased()) } == true }
    }

    // MARK: - The relays to listen on for apps signed in this way, beside the KEY's own

    static func relaysLine(_ r: Request) -> String { r.client + "|" + r.relays.joined(separator: ",") }

    /// The relays in the stored lines ("client|relay,relay") that are not the KEY's own: 8 at most.
    static func extraRelays(_ lines: String, own: [String]) -> [String] {
        var out: [String] = []
        for l in lines.split(separator: "\n", omittingEmptySubsequences: true) {
            let b = Array(l.utf8)
            guard b.count > 65, b[64] == 0x7C else { continue }
            for u in String(decoding: b[65...], as: UTF8.self).split(separator: ",") {
                let s = String(u)
                if relayOk(s), !own.contains(s), !out.contains(s) { out.append(s) }
            }
        }
        return Array(out.prefix(8))
    }

    /// The stored lines with this request's added: one line a client, the newest 16 kept.
    static func withRelays(_ lines: String, _ r: Request) -> String { withRelays(lines, client: r.client, relays: r.relays) }
    static func withRelays(_ lines: String, client: String, relays: [String]) -> String {
        let c = client.lowercased()
        let old = lines.split(separator: "\n", omittingEmptySubsequences: true).map(String.init).filter { $0.utf8.count > 65 && !$0.hasPrefix(c + "|") }
        return (old + [c + "|" + relays.joined(separator: ",")]).suffix(16).joined(separator: "\n")
    }

    /// Kept while the app is paired (in the app group, beside the bunker's own record); dropped when
    /// the iPhone's pairing is forgotten. Never a secret.
    static var storedRelays: String {
        get { Bunker.store.string(forKey: "signInRelays") ?? "" }
        set { Bunker.store.set(newValue, forKey: "signInRelays") }
    }
}

extension Bunker.Info {
    /// The relays to listen and publish on: the KEY's own, and those named by apps that signed in
    /// with "Sign in with Favilla" (firmware issue #183), for as long as they are paired.
    var allRelays: [String] { relays + SignIn.extraRelays(SignIn.storedRelays, own: relays) }
}
