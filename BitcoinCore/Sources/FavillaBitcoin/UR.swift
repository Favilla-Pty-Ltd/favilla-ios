// UR.swift - Uniform Resources (BCR-2020-005): how a PSBT or a wallet crosses
// between the phone's screen and camera and the KEY's, as one QR code or an
// animated run of them. Bytewords (minimal style), CRC-32, and the fountain
// code that lets a reader recover from missed frames.
// Checked against @ngraveio/bc-ur, part for part (btctests).
import Foundation

public enum Bytewords {
    static let words = Array("ableacidalsoapexaquaarchatomauntawayaxisbackbaldbarnbeltbetabiasbluebodybragbrewbulbbuzzcalmcashcatschefcityclawcodecolacookcostcruxcurlcuspcyandarkdatadaysdelidicedietdoordowndrawdropdrumdulldutyeacheasyechoedgeepicevenexamexiteyesfactfairfernfigsfilmfishfizzflapflewfluxfoxyfreefrogfuelfundgalagamegeargemsgiftgirlglowgoodgraygrimgurugushgyrohalfhanghardhawkheathelphighhillholyhopehornhutsicedideaidleinchinkyintoirisironitemjadejazzjoinjoltjowljudojugsjumpjunkjurykeepkenokeptkeyskickkilnkingkitekiwiknoblamblavalazyleaflegsliarlimplionlistlogoloudloveluaulucklungmainmanymathmazememomenumeowmildmintmissmonknailnavyneednewsnextnoonnotenumbobeyoboeomitonyxopenovalowlspaidpartpeckplaypluspoempoolposepuffpumapurrquadquizraceramprealredorichroadrockroofrubyruinrunsrustsafesagascarsetssilkskewslotsoapsolosongstubsurfswantacotasktaxitenttiedtimetinytoiltombtoystriptunatwinuglyundouniturgeuservastveryvetovialvibeviewvisavoidvowswallwandwarmwaspwavewaxywebswhatwhenwhizwolfworkyankyawnyellyogayurtzapszerozestzinczonezoom".utf8)
    static let lookup: [UInt16: UInt8] = {
        var m = [UInt16: UInt8]()
        for i in 0..<256 { m[UInt16(words[i * 4]) << 8 | UInt16(words[i * 4 + 3])] = UInt8(i) }
        return m
    }()

    /// Two letters per byte (the first and last of its word), with a CRC-32 on the end.
    public static func encode(_ d: Data) -> String {
        var out = [UInt8]()
        for b in d + CRC32.bytes(d) { out.append(words[Int(b) * 4]); out.append(words[Int(b) * 4 + 3]) }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decode(_ s: String) -> Data? {
        let c = Array(s.lowercased().utf8)
        guard c.count % 2 == 0, c.count >= 8 else { return nil }
        var out = [UInt8]()
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let b = lookup[UInt16(c[i]) << 8 | UInt16(c[i + 1])] else { return nil }
            out.append(b)
        }
        let body = Data(out.prefix(out.count - 4))
        return CRC32.bytes(body) == Data(out.suffix(4)) ? body : nil
    }
}

public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func checksum(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
    static func bytes(_ d: Data) -> Data { be32(checksum(d)) }
    static func be32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
}

/// The small part of CBOR that UR and its registry types use (with tags, which CTAP2 does not).
public indirect enum URCBOR: Equatable {
    case uint(UInt64), bytes(Data), text(String), array([URCBOR]), map([(URCBOR, URCBOR)]), tagged(UInt64, URCBOR), bool(Bool), null

    public static func == (a: URCBOR, b: URCBOR) -> Bool { a.encoded() == b.encoded() }

    static func head(_ major: UInt8, _ n: UInt64) -> Data {
        let m = major << 5
        if n < 24 { return Data([m | UInt8(n)]) }
        if n <= 0xFF { return Data([m | 24, UInt8(n)]) }
        if n <= 0xFFFF { return Data([m | 25, UInt8(n >> 8), UInt8(n & 0xFF)]) }
        if n <= 0xFFFF_FFFF { return Data([m | 26]) + Data((0..<4).map { UInt8((n >> (24 - 8 * UInt64($0))) & 0xFF) }) }
        return Data([m | 27]) + Data((0..<8).map { UInt8((n >> (56 - 8 * UInt64($0))) & 0xFF) })
    }

    public func encoded() -> Data {
        switch self {
        case .uint(let v): return URCBOR.head(0, v)
        case .bytes(let d): return URCBOR.head(2, UInt64(d.count)) + d
        case .text(let s): let u = Data(s.utf8); return URCBOR.head(3, UInt64(u.count)) + u
        case .array(let a): return a.reduce(URCBOR.head(4, UInt64(a.count))) { $0 + $1.encoded() }
        case .map(let m): return m.reduce(URCBOR.head(5, UInt64(m.count))) { $0 + $1.0.encoded() + $1.1.encoded() }
        case .tagged(let t, let v): return URCBOR.head(6, t) + v.encoded()
        case .bool(let b): return Data([b ? 0xF5 : 0xF4])
        case .null: return Data([0xF6])
        }
    }

    public static func decode(_ d: Data) -> URCBOR? {
        var pos = 0
        let b = [UInt8](d)
        guard let v = item(b, &pos, 0), pos == b.count else { return nil }
        return v
    }

    static func item(_ b: [UInt8], _ pos: inout Int, _ depth: Int) -> URCBOR? {
        guard depth < 24, pos < b.count else { return nil }
        let ib = b[pos]; pos += 1
        let major = ib >> 5, info = ib & 0x1F
        var n: UInt64 = 0
        switch info {
        case 0..<24: n = UInt64(info)
        case 24, 25, 26, 27:
            let k = info == 24 ? 1 : info == 25 ? 2 : info == 26 ? 4 : 8
            guard pos + k <= b.count else { return nil }
            for i in 0..<k { n = n << 8 | UInt64(b[pos + i]) }
            pos += k
        default: if major != 7 { return nil }
        }
        switch major {
        case 0: return .uint(n)
        case 2, 3:
            guard n <= UInt64(b.count - pos) else { return nil }
            let s = Array(b[pos..<pos + Int(n)]); pos += Int(n)
            return major == 2 ? .bytes(Data(s)) : .text(String(decoding: s, as: UTF8.self))
        case 4:
            guard n <= UInt64(b.count) else { return nil }
            var a = [URCBOR]()
            for _ in 0..<Int(n) { guard let v = item(b, &pos, depth + 1) else { return nil }; a.append(v) }
            return .array(a)
        case 5:
            guard n <= UInt64(b.count) else { return nil }
            var m = [(URCBOR, URCBOR)]()
            for _ in 0..<Int(n) { guard let k = item(b, &pos, depth + 1), let v = item(b, &pos, depth + 1) else { return nil }; m.append((k, v)) }
            return .map(m)
        case 6: guard let v = item(b, &pos, depth + 1) else { return nil }; return .tagged(n, v)
        case 7: return info == 20 ? .bool(false) : info == 21 ? .bool(true) : info == 22 ? .null : nil
        default: return nil
        }
    }

    public subscript(_ key: UInt64) -> URCBOR? {
        guard case .map(let m) = self else { return nil }
        for (k, v) in m { if case .uint(let x) = k, x == key { return v } }
        return nil
    }
    public var data: Data? { if case .bytes(let d) = self { return d }; return nil }
    public var uintValue: UInt64? { if case .uint(let v) = self { return v }; return nil }
    public var list: [URCBOR]? { if case .array(let a) = self { return a }; return nil }
    /// The value inside a tag, or the value itself when it has none.
    public var untagged: URCBOR { if case .tagged(_, let v) = self { return v }; return self }
    public var tag: UInt64? { if case .tagged(let t, _) = self { return t }; return nil }
}

/// The random numbers the fountain code is built on: xoshiro256**, seeded with SHA-256.
struct Xoshiro {
    var s: [UInt64]
    init(seed: Data) {
        let d = [UInt8](Hash.sha256(seed))
        s = (0..<4).map { i in (0..<8).reduce(UInt64(0)) { ($0 << 8) | UInt64(d[i * 8 + $1]) } }
    }
    static func rotl(_ x: UInt64, _ k: UInt64) -> UInt64 { (x << k) | (x >> (64 - k)) }
    mutating func next() -> UInt64 {
        let result = Xoshiro.rotl(s[1] &* 5, 7) &* 9
        let t = s[1] << 17
        s[2] ^= s[0]; s[3] ^= s[1]; s[1] ^= s[2]; s[0] ^= s[3]
        s[2] ^= t
        s[3] = Xoshiro.rotl(s[3], 45)
        return result
    }
    mutating func nextDouble() -> Double { Double(next()) / 18446744073709551616.0 }
    mutating func nextInt(_ low: Int, _ high: Int) -> Int { Int((nextDouble() * Double(high - low + 1)).rounded(.down)) + low }
}

public enum Fountain {
    /// Which fragments part `seqNum` (from 1) mixes: the first `seqLen` parts are one fragment each, the rest a random handful.
    static func chooseFragments(seqNum: UInt32, seqLen: Int, checksum: UInt32) -> [Int] {
        if Int(seqNum) <= seqLen { return [Int(seqNum) - 1] }
        var rng = Xoshiro(seed: CRC32.be32(seqNum) + CRC32.be32(checksum))
        // The degree, by alias sampling over 1/1, 1/2, ... 1/seqLen.
        let n = seqLen
        var p = (1...n).map { 1.0 / Double($0) }
        let sum = p.reduce(0, +)
        p = p.map { $0 * Double(n) / sum }
        var prob = [Double](repeating: 0, count: n), alias = [Int](repeating: 0, count: n)
        var small = [Int](), large = [Int]()
        for i in stride(from: n - 1, through: 0, by: -1) { if p[i] < 1 { small.append(i) } else { large.append(i) } }
        while !small.isEmpty && !large.isEmpty {
            let less = small.removeLast(), more = large.removeLast()
            prob[less] = p[less]; alias[less] = more
            p[more] = (p[more] + p[less]) - 1
            if p[more] < 1 { small.append(more) } else { large.append(more) }
        }
        while !large.isEmpty { prob[large.removeLast()] = 1 }
        while !small.isEmpty { prob[small.removeLast()] = 1 }
        let c = Int((rng.nextDouble() * Double(n)).rounded(.down))
        let degree = (rng.nextDouble() < prob[c] ? c : alias[c]) + 1
        var remaining = Array(0..<n), shuffled = [Int]()
        while !remaining.isEmpty { shuffled.append(remaining.remove(at: rng.nextInt(0, remaining.count - 1))) }
        return Array(shuffled.prefix(degree))
    }

    static func xor(_ a: Data, _ b: Data) -> Data { Data(zip(a, b).map { $0 ^ $1 }) }
}

/// Turns one message into as many UR parts as are asked for: "ur:type/seq-len/..." strings to show as QR codes one after another.
public struct UREncoder {
    public let type: String
    let message: Data
    let fragments: [Data]
    let checksum: UInt32
    public private(set) var seqNum: UInt32 = 0
    public var seqLen: Int { fragments.count }
    public var isSinglePart: Bool { fragments.count == 1 }

    /// `message` is the CBOR to carry; `maxFragment` the most bytes of it in one QR (the KEY shows 160; a phone screen reads well up to about 200).
    public init(type: String, cbor message: Data, maxFragment: Int = 160) {
        self.type = type; self.message = message
        checksum = CRC32.checksum(message)
        let count = max(1, (message.count + maxFragment - 1) / maxFragment)
        let len = max(1, (message.count + count - 1) / count)
        var fs = [Data]()
        for i in 0..<count {
            var f = Data(message.dropFirst(i * len).prefix(len))
            if f.count < len { f.append(Data(count: len - f.count)) }
            fs.append(f)
        }
        fragments = fs
    }

    /// The next part. After the first `seqLen` it never ends: every further part is a new mix.
    public mutating func nextPart() -> String {
        if isSinglePart { return "ur:\(type)/\(Bytewords.encode(message))" }
        seqNum += 1
        let idx = Fountain.chooseFragments(seqNum: seqNum, seqLen: seqLen, checksum: checksum)
        var mixed = Data(count: fragments[0].count)
        for i in idx { mixed = Fountain.xor(mixed, fragments[i]) }
        let part = URCBOR.array([.uint(UInt64(seqNum)), .uint(UInt64(seqLen)), .uint(UInt64(message.count)), .uint(UInt64(checksum)), .bytes(mixed)]).encoded()
        return "ur:\(type)/\(seqNum)-\(seqLen)/\(Bytewords.encode(part))"
    }
}

/// Collects scanned UR parts, in any order and with gaps, until the message is whole.
public struct URDecoder {
    public private(set) var type: String?
    public private(set) var result: Data?            // the message's CBOR, once complete
    public private(set) var expected = 0
    private var messageLen = 0, checksum: UInt32 = 0
    private var pure = [Int: Data]()
    private var mixed = [(Set<Int>, Data)]()
    private var seen = Set<UInt32>()

    public init() {}
    public var isComplete: Bool { result != nil }
    /// How far along, 0 to 1, for a progress bar.
    public var progress: Double { isComplete ? 1 : expected == 0 ? 0 : min(0.99, Double(pure.count) / Double(expected)) }

    /// Feed one scanned QR's text. False when it is not a UR part or belongs to another message.
    @discardableResult
    public mutating func receive(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.hasPrefix("ur:") else { return false }
        let comps = t.dropFirst(3).split(separator: "/").map(String.init)
        guard comps.count == 2 || comps.count == 3 else { return false }
        if let ty = type, ty != comps[0] { return false }
        if comps.count == 2 {
            guard let d = Bytewords.decode(comps[1]) else { return false }
            type = comps[0]; result = d; expected = 1
            return true
        }
        guard let body = Bytewords.decode(comps[2]), let a = URCBOR.decode(body)?.list, a.count == 5,
              let sn = a[0].uintValue, let sl = a[1].uintValue, let ml = a[2].uintValue, let cs = a[3].uintValue, let data = a[4].data,
              sl > 0, sl <= 1024, sn > 0, sn <= UInt64(UInt32.max), !data.isEmpty else { return false }
        if expected == 0 { type = comps[0]; expected = Int(sl); messageLen = Int(ml); checksum = UInt32(truncatingIfNeeded: cs) }
        guard expected == Int(sl), messageLen == Int(ml), checksum == UInt32(truncatingIfNeeded: cs) else { return false }
        if isComplete || seen.contains(UInt32(sn)) { return true }
        seen.insert(UInt32(sn))
        add(Set(Fountain.chooseFragments(seqNum: UInt32(sn), seqLen: expected, checksum: checksum)), data)
        if pure.count == expected {
            var msg = Data()
            for i in 0..<expected { msg.append(pure[i]!) }
            msg = Data(msg.prefix(messageLen))
            if CRC32.checksum(msg) == checksum { result = msg } else { pure.removeAll(); mixed.removeAll(); seen.removeAll() }
        }
        return true
    }

    /// Take one part in: strip from it every fragment already known, keep what is left, and let each new single fragment unlock the mixes waiting on it.
    private mutating func add(_ indexes: Set<Int>, _ data: Data) {
        var queue = [(indexes, data)]
        while let (idx0, d0) = queue.popLast() {
            var idx = idx0, d = d0
            for i in idx0 { if let p = pure[i] { d = Fountain.xor(d, p); idx.remove(i) } }
            if idx.isEmpty { continue }
            if idx.count == 1 {
                let i = idx.first!
                if pure[i] != nil { continue }
                pure[i] = d
                var rest = [(Set<Int>, Data)]()
                for m in mixed { if m.0.contains(i) { queue.append(m) } else { rest.append(m) } }
                mixed = rest
            } else if !mixed.contains(where: { $0.0 == idx }) {
                mixed.append((idx, d))
            }
        }
    }
}
