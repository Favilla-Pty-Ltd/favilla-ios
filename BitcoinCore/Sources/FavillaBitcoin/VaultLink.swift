// VaultLink.swift - a vault's search handed to the owner's computer over Nostr (7 Dec 2026, firmware issue #120,
// the KEY's docs/PQSB_SPLIT.md 4.7, "Over Nostr instead of QR"; the reference is the vault page's "Nostr link").
//
// The iPhone has its own random Nostr key for this and nothing else: not the KEY's Nostr key, not a wallet key.
// A message is a kind 8333 rumor, sealed (kind 13) and gift-wrapped (kind 1059) to the other side's key
// (NIP-59, NIP-44 v2): a relay sees a wrap for a key, not who sent it or what is in it.
// What is here: BIP-340 signatures, NIP-44 v2, Nostr events, the wrap and unwrap, and the messages themselves.
// Nothing that arrives is trusted: an answer still goes through VaultSpend.taking(searchAnswer:).
//
// The link key signs and decrypts on the iPhone with this file's plain arithmetic, which is not constant time.
// That is accepted for this key only: it guards a search job (public numbers) and status lines, never money.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// MARK: - BIP-340 (Schnorr signatures) and the shared point

extension Secp256k1 {
    static func tagged(_ tag: String, _ d: Data) -> Data {
        let t = Hash.sha256(Data(tag.utf8))
        return Hash.sha256(t + t + d)
    }

    static func scalar(_ secret: Data) -> U256? {
        guard let d = U256(be: secret), !d.isZero, d < n else { return nil }
        return d
    }

    /// The x-only public key (32 bytes) of a secret key.
    public static func xonly(secret: Data) -> Data? {
        guard let d = scalar(secret), let pt = Point.g.multiplied(by: d).affine else { return nil }
        return pt.0.be
    }

    /// A BIP-340 signature (64 bytes) over a message, checked before it is returned.
    public static func schnorrSign(secret: Data, message: Data, aux: Data) -> Data? {
        guard aux.count == 32, let d0 = scalar(secret), let pt = Point.g.multiplied(by: d0).affine else { return nil }
        let px: Data = pt.0.be
        let d: U256 = pt.1.isOdd ? N.neg(d0) : d0
        let mask = [UInt8](tagged("BIP0340/aux", aux)), db = [UInt8](d.be)
        var t = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 { t[i] = db[i] ^ mask[i] }
        guard let kRaw = U256(be: tagged("BIP0340/nonce", Data(t) + px + message)) else { return nil }
        let k0: U256 = N.reduce(kRaw)
        guard !k0.isZero, let rp = Point.g.multiplied(by: k0).affine else { return nil }
        let k: U256 = rp.1.isOdd ? N.neg(k0) : k0
        let rx: Data = rp.0.be
        guard let eRaw = U256(be: tagged("BIP0340/challenge", rx + px + message)) else { return nil }
        let e: U256 = N.reduce(eRaw)
        let s: U256 = N.add(k, N.mul(e, d))
        let sig: Data = rx + s.be
        return schnorrVerify(pub: px, message: message, sig: sig) ? sig : nil
    }

    /// Check a BIP-340 signature against an x-only public key.
    public static func schnorrVerify(pub: Data, message: Data, sig: Data) -> Bool {
        guard pub.count == 32, sig.count == 64, let key = point(Data([2]) + pub) else { return false }
        let rBytes = Data([UInt8](sig)[0..<32]), sBytes = Data([UInt8](sig)[32..<64])
        guard let r = U256(be: rBytes), let s = U256(be: sBytes), r < p, s < n,
              let eRaw = U256(be: tagged("BIP0340/challenge", rBytes + pub + message)) else { return false }
        let e: U256 = N.reduce(eRaw)
        let sum = Point.g.multiplied(by: s).adding(key.multiplied(by: N.neg(e)))
        guard let pt = sum.affine else { return false }
        return !pt.1.isOdd && pt.0 == r
    }

    /// The x coordinate of secret * the point of an x-only public key (what NIP-44 starts from).
    public static func sharedX(secret: Data, pub: Data) -> Data? {
        guard pub.count == 32, let d = scalar(secret), let key = point(Data([2]) + pub),
              let pt = key.multiplied(by: d).affine else { return nil }
        return pt.0.be
    }
}

// MARK: - NIP-44 version 2

public enum Nip44 {
    public enum Problem: Error, Equatable { case key, length, payload, version, mac, padding }

    static func hmac(_ key: Data, _ d: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: d, using: SymmetricKey(data: key))) }

    /// The key two parties share: HKDF-extract of the shared point's x with the salt "nip44-v2".
    public static func conversationKey(secret: Data, pub: Data) -> Data? {
        guard let x = Secp256k1.sharedX(secret: secret, pub: pub) else { return nil }
        return hmac(Data("nip44-v2".utf8), x)
    }

    /// HKDF-expand of the conversation key with the message's nonce: the cipher key, its nonce, the MAC key.
    public static func messageKeys(conversationKey: Data, nonce: Data) -> (key: Data, nonce: Data, mac: Data)? {
        guard conversationKey.count == 32, nonce.count == 32 else { return nil }
        var out = Data(), block = Data()
        var count: UInt8 = 1
        while out.count < 76 {
            block = hmac(conversationKey, block + nonce + Data([count]))
            out += block
            count += 1
        }
        let b = [UInt8](out)
        return (Data(b[0..<32]), Data(b[32..<44]), Data(b[44..<76]))
    }

    /// The length a message of this many bytes is padded to.
    public static func paddedLength(_ len: Int) -> Int {
        if len <= 32 { return 32 }
        var next = 1
        while next < len { next <<= 1 }
        let chunk = next <= 256 ? 32 : next / 8
        return chunk * ((len - 1) / chunk + 1)
    }

    private static func rotl(_ v: UInt32, _ c: UInt32) -> UInt32 { (v << c) | (v >> (32 - c)) }
    private static func quarter(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        x[a] = x[a] &+ x[b]; x[d] = rotl(x[d] ^ x[a], 16)
        x[c] = x[c] &+ x[d]; x[b] = rotl(x[b] ^ x[c], 12)
        x[a] = x[a] &+ x[b]; x[d] = rotl(x[d] ^ x[a], 8)
        x[c] = x[c] &+ x[d]; x[b] = rotl(x[b] ^ x[c], 7)
    }
    private static func word(_ b: [UInt8], _ i: Int) -> UInt32 {
        let lo: UInt32 = UInt32(b[i]) | (UInt32(b[i + 1]) << 8)
        let hi: UInt32 = (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
        return lo | hi
    }

    /// ChaCha20 (RFC 8439: a 32-byte key, a 12-byte nonce, the counter from 0) over the input.
    static func chacha20(key: Data, nonce: Data, _ input: Data) -> Data {
        let k = [UInt8](key), nn = [UInt8](nonce), inp = [UInt8](input)
        guard k.count == 32, nn.count == 12 else { return Data() }
        var state = [UInt32](repeating: 0, count: 16)
        state[0] = 0x6170_7865; state[1] = 0x3320_646e; state[2] = 0x7962_2d32; state[3] = 0x6b20_6574
        for i in 0..<8 { state[4 + i] = word(k, 4 * i) }
        for i in 0..<3 { state[13 + i] = word(nn, 4 * i) }
        var out = [UInt8]()
        out.reserveCapacity(inp.count)
        var at = 0
        while at < inp.count {
            var x = state
            for _ in 0..<10 {
                quarter(&x, 0, 4, 8, 12); quarter(&x, 1, 5, 9, 13); quarter(&x, 2, 6, 10, 14); quarter(&x, 3, 7, 11, 15)
                quarter(&x, 0, 5, 10, 15); quarter(&x, 1, 6, 11, 12); quarter(&x, 2, 7, 8, 13); quarter(&x, 3, 4, 9, 14)
            }
            let end = min(inp.count, at + 64)
            for j in at..<end {
                let n = j - at
                let v: UInt32 = x[n / 4] &+ state[n / 4]
                let ks = UInt8((v >> UInt32(8 * (n % 4))) & 0xff)
                out.append(inp[j] ^ ks)
            }
            at += 64
            state[12] = state[12] &+ 1
        }
        return Data(out)
    }

    /// Encrypt with a given 32-byte nonce (random in use; fixed in the tests). The payload is base64.
    public static func encrypt(_ plaintext: String, conversationKey: Data, nonce: Data) throws -> String {
        let text = [UInt8](plaintext.utf8)
        guard text.count >= 1, text.count <= 65535 else { throw Problem.length }
        guard let keys = messageKeys(conversationKey: conversationKey, nonce: nonce) else { throw Problem.key }
        var padded: [UInt8] = [UInt8(text.count >> 8), UInt8(text.count & 0xff)]
        padded += text
        padded += [UInt8](repeating: 0, count: paddedLength(text.count) - text.count)
        let cipher = chacha20(key: keys.key, nonce: keys.nonce, Data(padded))
        let mac = hmac(keys.mac, nonce + cipher)
        return (Data([2]) + nonce + cipher + mac).base64EncodedString()
    }

    /// Decrypt a payload: the version, the MAC (compared in constant time) and the padding all have to hold.
    public static func decrypt(_ payload: String, conversationKey: Data) throws -> String {
        let size = payload.utf8.count
        guard size > 0, !payload.hasPrefix("#") else { throw Problem.version }
        guard size >= 132, size <= 87472, let raw = Data(base64Encoded: payload), raw.count >= 99, raw.count <= 65603 else { throw Problem.payload }
        let b = [UInt8](raw)
        guard b[0] == 2 else { throw Problem.version }
        let nonce = Data(b[1..<33]), cipher = Data(b[33..<(b.count - 32)]), mac = [UInt8](b[(b.count - 32)...])
        guard let keys = messageKeys(conversationKey: conversationKey, nonce: nonce) else { throw Problem.key }
        let want = [UInt8](hmac(keys.mac, nonce + cipher))
        var diff: UInt8 = 0
        for i in 0..<32 { diff |= want[i] ^ mac[i] }
        guard diff == 0 else { throw Problem.mac }
        let padded = [UInt8](chacha20(key: keys.key, nonce: keys.nonce, cipher))
        guard padded.count >= 2 else { throw Problem.padding }
        let len = (Int(padded[0]) << 8) | Int(padded[1])
        guard len > 0, padded.count == 2 + paddedLength(len), let text = String(bytes: padded[2..<(2 + len)], encoding: .utf8) else { throw Problem.padding }
        return text
    }
}

// MARK: - Nostr events

/// A Nostr event (NIP-01). A rumor is one with no signature.
public struct LinkEvent: Equatable {
    public var id: String
    public var pubkey: String           // 64 hex, x-only
    public var createdAt: Int
    public var kind: Int
    public var tags: [[String]]
    public var content: String
    public var sig: String?

    /// A string as JSON writes it (the escapes NIP-01 names; everything else as it is).
    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x22: out += "\\\""
            case 0x5c: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0a: out += "\\n"
            case 0x0c: out += "\\f"
            case 0x0d: out += "\\r"
            case 0..<0x20: out += String(format: "\\u%04x", Int(u.value))
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
    static func tagsJSON(_ tags: [[String]]) -> String {
        "[" + tags.map { "[" + $0.map { quote($0) }.joined(separator: ",") + "]" }.joined(separator: ",") + "]"
    }

    /// The event's id: SHA-256 of [0, pubkey, created_at, kind, tags, content] as NIP-01 writes it.
    public static func hash(pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) -> String {
        let s = "[0," + quote(pubkey) + "," + String(createdAt) + "," + String(kind) + "," + tagsJSON(tags) + "," + quote(content) + "]"
        return Hash.sha256(Data(s.utf8)).hex
    }

    /// An unsigned event (a rumor) with its id.
    public init(pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) {
        self.pubkey = pubkey; self.createdAt = createdAt; self.kind = kind; self.tags = tags; self.content = content
        id = LinkEvent.hash(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
        sig = nil
    }

    /// A signed event.
    public init?(secret: Data, createdAt: Int, kind: Int, tags: [[String]], content: String, aux: Data) {
        guard let pub = Secp256k1.xonly(secret: secret) else { return nil }
        self.init(pubkey: pub.hex, createdAt: createdAt, kind: kind, tags: tags, content: content)
        guard let h = Data(hex: id), let s = Secp256k1.schnorrSign(secret: secret, message: h, aux: aux) else { return nil }
        sig = s.hex
    }

    /// An event read from JSON text; nil unless every field is there and of the right kind.
    public init?(json text: String) {
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return nil }
        self.init(object: o)
    }
    public init?(object: Any) {
        guard let d = object as? [String: Any], let pubkey = d["pubkey"] as? String, let createdAt = d["created_at"] as? Int,
              let kind = d["kind"] as? Int, let content = d["content"] as? String, let tags = d["tags"] as? [[String]] else { return nil }
        self.pubkey = pubkey.lowercased(); self.createdAt = createdAt; self.kind = kind; self.tags = tags; self.content = content
        id = (d["id"] as? String ?? "").lowercased()
        sig = d["sig"] as? String
    }

    public var json: String {
        var s = "{\"id\":" + LinkEvent.quote(id) + ",\"pubkey\":" + LinkEvent.quote(pubkey) + ",\"created_at\":" + String(createdAt)
        s += ",\"kind\":" + String(kind) + ",\"tags\":" + LinkEvent.tagsJSON(tags) + ",\"content\":" + LinkEvent.quote(content)
        if let sig { s += ",\"sig\":" + LinkEvent.quote(sig) }
        return s + "}"
    }

    /// The id is the hash of the fields.
    public var idHolds: Bool { id == LinkEvent.hash(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content) }
    /// The id holds and the signature is the pubkey's over it.
    public var signatureHolds: Bool {
        guard idHolds, let s = sig.flatMap({ Data(hex: $0) }), let pub = Data(hex: pubkey), let h = Data(hex: id) else { return false }
        return Secp256k1.schnorrVerify(pub: pub, message: h, sig: s)
    }
}

// MARK: - The gift wrap (NIP-59)

public enum GiftWrap {
    public static let sealKind = 13, wrapKind = 1059
    static let twoDays = 2 * 24 * 60 * 60

    /// Random bytes from the system.
    public static func systemRandom(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    /// A time up to two days back, as NIP-59 asks of seals and wraps.
    static func blurred(_ now: Int, _ random: (Int) -> Data) -> Int {
        let r = [UInt8](random(4))
        let v: Int = (Int(r[0]) << 24) | (Int(r[1]) << 16) | (Int(r[2]) << 8) | Int(r[3])
        return now - v % twoDays
    }

    /// A fresh secret key from random bytes (tried again in the one-in-2^128 case it is out of range).
    static func freshSecret(_ random: (Int) -> Data) -> Data? {
        for _ in 0..<8 { let s = random(32); if Secp256k1.xonly(secret: s) != nil { return s } }
        return nil
    }

    /// A rumor of this kind and content from `secret`, sealed and wrapped to `to` (x-only, 32 bytes).
    public static func wrap(kind: Int, content: String, tags: [[String]], secret: Data, to: Data, now: Int,
                            random: (Int) -> Data = GiftWrap.systemRandom) -> LinkEvent? {
        guard let me = Secp256k1.xonly(secret: secret), let mine = Nip44.conversationKey(secret: secret, pub: to),
              let once = freshSecret(random), let theirs = Nip44.conversationKey(secret: once, pub: to) else { return nil }
        let rumor = LinkEvent(pubkey: me.hex, createdAt: now, kind: kind, tags: tags, content: content)
        guard let sealed = try? Nip44.encrypt(rumor.json, conversationKey: mine, nonce: random(32)),
              let seal = LinkEvent(secret: secret, createdAt: blurred(now, random), kind: sealKind, tags: [], content: sealed, aux: random(32)),
              let wrapped = try? Nip44.encrypt(seal.json, conversationKey: theirs, nonce: random(32)) else { return nil }
        return LinkEvent(secret: once, createdAt: blurred(now, random), kind: wrapKind, tags: [["p", to.hex]], content: wrapped, aux: random(32))
    }

    /// A wrap opened with `secret`: the rumor inside and who sealed it. The sender is the seal's key: the seal's
    /// signature must hold, it must decrypt with that key, and the rumor must name the same key. Nil otherwise.
    public static func unwrap(_ wrap: LinkEvent, secret: Data) -> (sender: String, rumor: LinkEvent)? {
        guard wrap.kind == wrapKind, let outer = Data(hex: wrap.pubkey), let k1 = Nip44.conversationKey(secret: secret, pub: outer),
              let sealText = try? Nip44.decrypt(wrap.content, conversationKey: k1), let seal = LinkEvent(json: sealText),
              seal.kind == sealKind, seal.signatureHolds,
              let from = Data(hex: seal.pubkey), let k2 = Nip44.conversationKey(secret: secret, pub: from),
              let rumorText = try? Nip44.decrypt(seal.content, conversationKey: k2), var rumor = LinkEvent(json: rumorText),
              rumor.pubkey == seal.pubkey else { return nil }
        rumor.id = LinkEvent.hash(pubkey: rumor.pubkey, createdAt: rumor.createdAt, kind: rumor.kind, tags: rumor.tags, content: rumor.content)
        return (seal.pubkey, rumor)
    }
}

// MARK: - The messages between the phone and the computer

public enum VaultLink {
    public static let kind = 8333
    public static let tags = [["t", "favilla-vault-search"]]
    public static let defaultRelays = ["wss://nos.lol", "wss://relay.damus.io", "wss://relay.primal.net"]

    /// A key as an npub (NIP-19: Bech32 of the 32 bytes).
    public static func npub(_ pub: Data) -> String {
        let five = Bech32.convert([UInt8](pub), from: 8, to: 5, pad: true) ?? []
        let pm = Bech32.polymod(Bech32.expand("npub") + five + [0, 0, 0, 0, 0, 0]) ^ 1
        let chk = (0..<6).map { UInt8((pm >> UInt32(5 * (5 - $0))) & 31) }
        return "npub1" + String(decoding: (five + chk).map { Bech32.charset[Int($0)] }, as: UTF8.self)
    }
    /// "npub1abcdefg...uvwxyz", as the vault page shortens it.
    public static func short(_ pub: Data) -> String {
        let n = npub(pub)
        return String(n.prefix(12)) + "..." + String(n.suffix(6))
    }

    /// A link code read: "nostr:npub1...", a bare npub, or 64 hex. Nil unless it is a key on the curve.
    public static func parse(code: String) -> Data? {
        var s = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("nostr:") { s = String(s.dropFirst(6)) }
        guard s == s.lowercased() || s == s.uppercased() else { return nil }
        s = s.lowercased()
        var key: Data?
        if s.hasPrefix("npub1") {
            var data = [UInt8]()
            for c in s.dropFirst(5).utf8 { guard let i = Bech32.charset.firstIndex(of: c) else { return nil }; data.append(UInt8(i)) }
            guard data.count == 58, Bech32.polymod(Bech32.expand("npub") + data) == 1,
                  let bytes = Bech32.convert(Array(data[0..<52]), from: 5, to: 8, pad: false) else { return nil }
            key = Data(bytes)
        } else if s.count == 64 { key = Data(hex: s) }
        guard let k = key, k.count == 32, Secp256k1.isValidPublicKey(Data([2]) + k) else { return nil }
        return k
    }

    /// A fresh job id: 16 hex.
    public static func newId(random: (Int) -> Data = GiftWrap.systemRandom) -> String { random(8).hex }

    /// The job message's content.
    public static func jobContent(id: String, job: Data) -> String {
        "{\"type\":\"job\",\"v\":1,\"id\":" + LinkEvent.quote(id) + ",\"job\":" + LinkEvent.quote(job.hex) + "}"
    }

    /// The job, wrapped for the computer.
    public static func jobWrap(id: String, job: Data, secret: Data, computer: Data, now: Int, random: (Int) -> Data = GiftWrap.systemRandom) -> LinkEvent? {
        GiftWrap.wrap(kind: kind, content: jobContent(id: id, job: job), tags: tags, secret: secret, to: computer, now: now, random: random)
    }

    /// What the phone asks a relay for: wraps to its key. Wraps carry times up to two days back.
    public static func filter(pub: Data, now: Int) -> String {
        "{\"kinds\":[1059],\"#p\":[" + LinkEvent.quote(pub.hex) + "],\"since\":" + String(now - 2 * 86400 - 3600) + "}"
    }

    public enum Message: Equatable { case status(String), error(String), answer(Data) }

    /// A wrap that arrived, for the phone: a message only if it opens with the phone's key, was sealed by the
    /// linked computer, is a kind 8333 rumor, and is for the job that was sent. Anything else is nil and ignored.
    /// An answer is still only bytes here: it goes through VaultSpend.taking(searchAnswer:) like a scanned one.
    public static func take(wrap: LinkEvent, secret: Data, computer: Data, id: String) -> (message: Message, rumorId: String)? {
        guard let got = GiftWrap.unwrap(wrap, secret: secret), got.sender == computer.hex, got.rumor.kind == kind,
              let o = (try? JSONSerialization.jsonObject(with: Data(got.rumor.content.utf8))) as? [String: Any],
              let type = o["type"] as? String, (o["id"] as? String) == id else { return nil }
        switch type {
        case "status": guard let t = o["text"] as? String else { return nil }; return (.status(String(t.prefix(240))), got.rumor.id)
        case "error": guard let t = o["text"] as? String else { return nil }; return (.error(String(t.prefix(240))), got.rumor.id)
        case "answer": guard let a = (o["ans"] as? String).flatMap({ Data(hex: $0) }) else { return nil }; return (.answer(a), got.rumor.id)
        default: return nil
        }
    }
}
