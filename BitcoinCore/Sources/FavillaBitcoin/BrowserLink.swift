// BrowserLink.swift - the browser link (firmware issue #136, 21 Dec 2026; the KEY's docs/BROWSER_LINK.md).
//
// A computer the KEY is not plugged into: the browser extension shows a QR, the iPhone scans it and asks the
// KEY, and the answer goes back to that browser as kind 28333 Nostr events, NIP-44 v2 encrypted between two
// one-time keys. This file is the phone's side with no screen, no network and no storage in it: read and check
// the QR, the six digits, the three messages. It reuses the vault link's BIP-340 and NIP-44 (VaultLink.swift).
// Both apps are held to the extension's own vectors (Vectors/browser_link_vectors.json, the firmware's
// extension/link_vectors.json): never change the vectors to fit the code.
//
// Nothing is kept: the phone's key for a session lives in memory for that session, and a password passes
// through and is dropped.
import Foundation

public enum BrowserLink {
    public static let kind = 28333
    public static let qrTTL = 120          // a QR runs out 2 minutes after it was made
    public static let skew = 30            // and may be at most 30 s ahead of the phone's clock
    public static let sessionTTL = 300     // the browser stops listening 5 minutes after the QR
    public static let prefix = "favilla:link?"
    /// The camera form (22 Dec 2026, firmware issue #144): the same QR as a web
    /// link, so the phone's own camera opens the app. Everything after `#` is
    /// exactly what follows `favilla:link?`. Either prefix, exactly as written,
    /// and no other (no `www.`, no `http:`, no query).
    public static let webPrefix = "https://favillakey.io/link/#"
    public static let opNew = 1, opChange = 2, opFill = 3

    /// The reasons the extension knows; anything else it shows as "error".
    public static let why = ["declined", "locked", "busy", "timeout", "no-login", "not-vault", "error"]

    /// A QR that is not taken, with the reason in a word (for the log; the page has its own sentences).
    public struct Refused: Error, Equatable {
        public let why: String
        public init(_ why: String) { self.why = why }
    }

    public struct Fields: Equatable {
        public var op: Int
        public var b: Data               // the browser's long-term public key (x-only, 32)
        public var e: Data               // this session's public key (x-only, 32)
        public var t: Int                // when the QR was made, Unix seconds
        public var relays: [String]      // host names as written in the QR, no wss://
        public var name: String          // the browser's name for the pairing page, or empty
        public var site: String
        public var user: String          // or empty
        public var relayURLs: [String] { relays.map { "wss://" + $0 } }
        public init(op: Int, b: Data, e: Data, t: Int, relays: [String], name: String, site: String, user: String) {
            self.op = op; self.b = b; self.e = e; self.t = t; self.relays = relays; self.name = name; self.site = site; self.user = user
        }
    }

    static func plain(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E } }

    /// A relay as the QR may write it: a lower-case host name, optionally :port.
    static func relayOK(_ r: String) -> Bool {
        let u = Array(r.utf8)
        var host = u[...], port: ArraySlice<UInt8>? = nil
        if let c = u.firstIndex(of: 0x3A) { host = u[..<c]; port = u[(c + 1)...] }
        if let p = port { guard p.count >= 1, p.count <= 5, p.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return false } }
        func alnum(_ x: UInt8) -> Bool { (x >= 0x61 && x <= 0x7A) || (x >= 0x30 && x <= 0x39) }
        guard host.count >= 1, host.count <= 100, let first = host.first, let last = host.last, alnum(first), alnum(last) else { return false }
        return host.allSatisfy { alnum($0) || $0 == 0x2E || $0 == 0x2D }
    }

    /// base64url with no padding, as the extension reads it: only the alphabet, and a length that can be whole bytes.
    public static func unb64url(_ s: String) -> Data? {
        let u = Array(s.utf8)
        guard u.count % 4 != 1 else { return nil }
        var out = [UInt8](), acc: UInt32 = 0, bits = 0
        for ch in u {
            let v: UInt32
            switch ch {
            case 0x41...0x5A: v = UInt32(ch - 0x41)
            case 0x61...0x7A: v = UInt32(ch - 0x61) + 26
            case 0x30...0x39: v = UInt32(ch - 0x30) + 52
            case 0x2D: v = 62
            case 0x5F: v = 63
            default: return nil
            }
            acc = ((acc << 6) | v) & 0xFFFFFF; bits += 6
            if bits >= 8 { bits -= 8; out.append(UInt8((acc >> UInt32(bits)) & 0xFF)) }
        }
        return Data(out)
    }

    /// Percent-decoding, as decodeURIComponent, for text that must come out as printable ASCII.
    static func unpercent(_ s: String) -> String? {
        let u = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func hex(_ x: Unicode.Scalar) -> UInt32? {
            switch x.value {
            case 0x30...0x39: return x.value - 0x30
            case 0x41...0x46: return x.value - 0x41 + 10
            case 0x61...0x66: return x.value - 0x61 + 10
            default: return nil
            }
        }
        while i < u.count {
            if u[i] == "%" {
                guard i + 2 < u.count, let hi = hex(u[i + 1]), let lo = hex(u[i + 2]) else { return nil }
                let v = hi * 16 + lo
                guard v >= 0x20, v <= 0x7E, let sc = Unicode.Scalar(v) else { return nil }   // anything else could not pass the printable-ASCII rule
                out.append(sc); i += 3
            } else { out.append(u[i]); i += 1 }
        }
        return String(out)
    }

    /// What the browser key signs: SHA-256 of the nine lines.
    public static func digest(_ f: Fields) -> Data {
        let lines: [String] = ["favilla-link-1", String(f.op), f.b.hex, f.e.hex, String(f.t), f.relays.joined(separator: ","), f.name, f.site, f.user]
        return Hash.sha256(Data(lines.joined(separator: "\n").utf8))
    }

    /// Read and check a scanned QR. Throws Refused unless every check passes. `now` is the phone's clock, Unix seconds.
    public static func readQr(_ uri: String, now: Int) throws -> Fields {
        guard uri.utf16.count <= 1200, let lead = [prefix, webPrefix].first(where: { uri.hasPrefix($0) }) else { throw Refused("not a link QR") }
        var q: [String: String] = [:]
        for kv in String(uri.dropFirst(lead.count)).components(separatedBy: "&") {
            guard let eq = kv.firstIndex(of: "="), eq != kv.startIndex else { throw Refused("bad field") }
            let k = String(kv[..<eq])
            if q[k] != nil { throw Refused("field twice") }
            guard k.unicodeScalars.count == 1, "vobetrnsug".contains(k) else { throw Refused("unknown field") }
            q[k] = String(kv[kv.index(after: eq)...])
        }
        guard q["v"] == "1" else { throw Refused("unknown version") }
        let o = q["o"] ?? "", ts = q["t"] ?? ""
        guard o == "1" || o == "2" || o == "3" else { throw Refused("bad field") }
        guard ts.utf8.count == 10, ts.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let t = Int(ts), let op = Int(o) else { throw Refused("bad field") }
        guard let b = unb64url(q["b"] ?? ""), let e = unb64url(q["e"] ?? ""), let g = unb64url(q["g"] ?? "") else { throw Refused("bad base64") }
        guard b.count == 32, e.count == 32, g.count == 64 else { throw Refused("bad key") }
        guard let name = unpercent(q["n"] ?? ""), let site = unpercent(q["s"] ?? ""), let user = unpercent(q["u"] ?? "") else { throw Refused("bad text") }
        guard t >= 1_700_000_000, t <= 4_102_444_800 else { throw Refused("bad time") }
        let relays = (q["r"] ?? "").components(separatedBy: ",")
        guard relays.count >= 1, relays.count <= 4 else { throw Refused("bad relays") }
        guard relays.allSatisfy({ relayOK($0) }) else { throw Refused("bad relay") }
        guard !site.trimmingCharacters(in: .whitespaces).isEmpty, site.unicodeScalars.count <= 100, plain(site) else { throw Refused("bad site") }
        guard user.unicodeScalars.count <= 100, plain(user) else { throw Refused("bad user") }
        guard name.unicodeScalars.count <= 40, plain(name) else { throw Refused("bad name") }
        let f = Fields(op: op, b: b, e: e, t: t, relays: relays, name: name, site: site, user: user)
        guard Secp256k1.schnorrVerify(pub: b, message: digest(f), sig: g) else { throw Refused("bad signature") }
        if now < t - skew { throw Refused("from the future") }
        if now > t + qrTTL { throw Refused("expired") }
        return f
    }

    /// The six digits both screens show: over the browser key, the session key and the phone's one-time key.
    public static func code(b: Data, e: Data, p: Data) -> String {
        let h = [UInt8](Hash.sha256(Data("FAVILLA-LINK-CODE-1".utf8) + b + e + p))
        let n: UInt64 = (UInt64(h[0]) << 24) | (UInt64(h[1]) << 16) | (UInt64(h[2]) << 8) | UInt64(h[3])
        let s = String(n % 1_000_000)
        return String(repeating: "0", count: 6 - s.count) + s
    }

    // MARK: The bodies, written out so they are the extension's JSON byte for byte

    /// The phone's name for the hello: printable ASCII, 40 at most.
    public static func phoneName(_ raw: String) -> String {
        let kept = String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value <= 0x7E }))
        return String(kept.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    public static func helloBody(name: String) -> String { "{\"t\":\"hello\",\"v\":1,\"n\":" + LinkEvent.quote(phoneName(name)) + "}" }

    /// The login for the page. `user` only when it differs from the QR's or the QR had none; `current` only for a change.
    public static func resultBody(password: String, user: String? = nil, current: String? = nil) -> String? {
        guard !password.isEmpty, password.utf16.count <= 200 else { return nil }
        if let user, user.utf16.count > 100 { return nil }
        if let current, current.isEmpty || current.utf16.count > 200 { return nil }
        var s = "{\"t\":\"result\",\"ok\":true,\"p\":" + LinkEvent.quote(password)
        if let user { s += ",\"u\":" + LinkEvent.quote(user) }
        if let current { s += ",\"c\":" + LinkEvent.quote(current) }
        return s + "}"
    }

    public static func failedBody(_ reason: String) -> String {
        "{\"t\":\"result\",\"ok\":false,\"why\":" + LinkEvent.quote(why.contains(reason) ? reason : "error") + "}"
    }

    // MARK: Events

    /// One message: a kind 28333 event from `secret` to `to` (x-only), the body NIP-44 v2 encrypted.
    public static func seal(secret: Data, to: Data, body: String, now: Int, nonce: Data = GiftWrap.systemRandom(32), aux: Data = GiftWrap.systemRandom(32)) -> LinkEvent? {
        guard let key = Nip44.conversationKey(secret: secret, pub: to), let content = try? Nip44.encrypt(body, conversationKey: key, nonce: nonce) else { return nil }
        return LinkEvent(secret: secret, createdAt: now, kind: kind, tags: [["p", to.hex]], content: content, aux: aux)
    }

    public struct Opened {
        public let from: String
        public let at: Int
        public let body: [String: Any]
    }

    /// Open an event addressed to `secret`'s key. nil unless its kind, its one tag, its id, its signature and its JSON all hold.
    public static func open(secret: Data, _ ev: LinkEvent) -> Opened? {
        guard ev.kind == kind, ev.content.utf16.count <= 8192, let me = Secp256k1.xonly(secret: secret)?.hex,
              ev.tags.count == 1, ev.tags[0].count == 2, ev.tags[0][0] == "p", ev.tags[0][1] == me, ev.signatureHolds,
              let from = Data(hex: ev.pubkey), let key = Nip44.conversationKey(secret: secret, pub: from),
              let text = try? Nip44.decrypt(ev.content, conversationKey: key),
              let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], body["t"] is String else { return nil }
        return Opened(from: ev.pubkey, at: ev.createdAt, body: body)
    }

    /// The phone's side of one session: one key made for it, the hello, one result, and the browser's "done".
    public final class Session {
        public let fields: Fields
        private let secret: Data
        public let pub: Data
        public let code: String
        private var sent = false, finished = false

        /// nil only if the given secret is not a key (the default is a fresh one).
        public init?(_ fields: Fields, secret: Data? = nil) {
            guard let s = secret ?? Session.freshSecret(), let p = Secp256k1.xonly(secret: s) else { return nil }
            self.fields = fields; self.secret = s; pub = p
            code = BrowserLink.code(b: fields.b, e: fields.e, p: p)
        }

        public func hello(name: String, now: Int, nonce: Data = GiftWrap.systemRandom(32), aux: Data = GiftWrap.systemRandom(32)) -> LinkEvent? {
            BrowserLink.seal(secret: secret, to: fields.e, body: BrowserLink.helloBody(name: name), now: now, nonce: nonce, aux: aux)
        }

        /// The one result of this session. A second call gives nil: a session answers once.
        public func result(_ body: String, now: Int, nonce: Data = GiftWrap.systemRandom(32), aux: Data = GiftWrap.systemRandom(32)) -> LinkEvent? {
            guard !sent, let ev = BrowserLink.seal(secret: secret, to: fields.e, body: body, now: now, nonce: nonce, aux: aux) else { return nil }
            sent = true
            return ev
        }

        /// What to ask a relay for: messages to this session's phone key.
        public func filter() -> String {
            "{\"kinds\":[\(BrowserLink.kind)],\"#p\":[" + LinkEvent.quote(pub.hex) + "],\"since\":" + String(fields.t - 60) + "}"
        }

        /// The browser's "done": how many boxes it filled. nil for anything else: only this session's browser
        /// key counts, only after the result went out, only once, and only inside the session's time.
        public func done(_ ev: LinkEvent, now: Int) -> Int? {
            guard sent, !finished, now <= fields.t + BrowserLink.sessionTTL + 60, let m = BrowserLink.open(secret: secret, ev),
                  m.from == fields.e.hex, m.at >= fields.t - 60, m.at <= fields.t + BrowserLink.sessionTTL + 60,
                  (m.body["t"] as? String) == "done", let n = m.body["filled"] as? Double, n >= 0, n <= 100, n == n.rounded() else { return nil }
            finished = true
            return Int(n)
        }

        static func freshSecret() -> Data? {
            for _ in 0..<8 { let s = GiftWrap.systemRandom(32); if Secp256k1.xonly(secret: s) != nil { return s } }
            return nil
        }
    }

    // MARK: Paired browsers: what the phone remembers (a key, a name, a date). Never a site, a username or a password.

    public struct Browser: Equatable, Codable, Identifiable {
        public var key: String           // 64 hex
        public var name: String
        public var pairedAt: Int
        public var id: String { key }
        public init(key: String, name: String, pairedAt: Int) { self.key = key; self.name = name; self.pairedAt = pairedAt }
    }

    /// What the page must do with a good QR before anything is asked of the KEY.
    public enum Trust: Equatable {
        case known       // a paired browser: the code is shown, no extra tap
        case first       // no browser paired yet: the pairing page, the owner says the codes match
        case unknown     // browsers are paired and this is not one of them: the warning, hard to tap through
    }

    /// A saved password (op 3) never goes to a browser that is not already paired without the warning.
    public static func trust(_ f: Fields, paired: [Browser]) -> Trust {
        let key = f.b.hex
        if paired.contains(where: { $0.key == key }) { return .known }
        return paired.isEmpty && f.op != opFill ? .first : .unknown
    }
}
