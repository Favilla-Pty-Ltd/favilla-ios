import Foundation

/// A quantum-safe vault's public lock (6 Dec 2026, firmware issues #115 and #116; the KEY's g0/src/pqv.h and
/// harness/pqsb_split/phone.py, whose `PublicLock` and `script_of` this follows). A TEST: not reviewed yet.
///
/// A vault is a P2WSH address locked by hashes of 79 secret numbers instead of a key. The KEY shows the lock
/// ("FVPL" v1, UR `bytes`): the address's program, the commitments, the co-signing key, and the top 51 bits of
/// each secret (the coarse values, used by the search when spending). This phone rebuilds the script from the
/// commitments and takes the lock only if SHA256(script) is the program, so the address is proved, not trusted.
///
///   "FVPL" | ver 1 | level | index u32 LE | program 32 | pub 33 | n (79) | n x commitment 20 | n x coarse 7 (BE)
///
/// Two locks (8 Dec 2026, firmware issue #122, the KEY's docs/PQSB_SPLIT.md section 12). V1 is the lock with pins
/// above: 79 entries, 9 positions. V2 is the lock with tags over groups (VaultTags.swift): the level byte has 0x80
/// set (0xD0 is level 80, 0xD8 level 88), 113 entries, 8 positions, about 20 times fewer tries at the same level.
/// The level shown is the byte without 0x80. Vault n at a level in V1 and in V2 are different vaults.
public struct VaultLock: Equatable {
    public enum Problem: Error, Equatable { case notALock, version, level, count, length, mismatch }

    public static let entries = 79, positions = 9, pinned = 4
    /// The length each position's opening must have, by level.
    /// By level byte: nine positions for V1, eight for V2 (the byte with 0x80).
    public static let layouts: [UInt8: [Int]] = {
        var m = [UInt8: [Int]]()
        for (level, first) in [(UInt8(64), 58), (72, 57), (80, 56), (88, 55)] {
            m[level] = [first] + Array(repeating: 59, count: 8)
            m[level | tagFlag] = [first] + Array(repeating: 59, count: 7)
        }
        return m
    }()
    /// V2, the lock with tags: its mark in the level byte, and its sizes.
    public static let tagFlag: UInt8 = 0x80
    public static let tagEntries = 113, tagPositions = 8, tagGroups = 3
    /// The levels a KEY makes (firmware 7d098c9, 7 Dec 2026): 80, a phone's search in minutes, and 88, 256 times
    /// the work. The owner picks it on the KEY, never the phone. 64 and 72 are test levels and never taken from a KEY.
    public static let keyLevels: Set<UInt8> = [80, 88]
    /// The V2 level bytes a KEY makes: level 80 and level 88. NOT taken from a KEY yet: V2 has not run on a real KEY
    /// (firmware issue #121 is at the bench), so nothing passes these as `levels` until the owner says it has passed.
    public static let keyLevelsV2: Set<UInt8> = [0xD0, 0xD8]
    /// How many tries a search is expected to take at a level: V1 2^31.79 at 80, V2 2^27.46 at 80; 256 times that at 88.
    public static func expectedTries(level: UInt8, tagged: Bool = false) -> Double { pow(2.0, Double(level) - (tagged ? 52.54 : 48.21)) }
    public var expectedTries: Double { VaultLock.expectedTries(level: level, tagged: tagged) }
    public static let length = 76 + entries * 20 + entries * 7
    public static let tagLength = 76 + tagEntries * 20 + tagEntries * 7

    /// The level byte as the KEY sends it (0x80 set for V2), and what is shown: the level without the mark, V1 or V2.
    public let levelByte: UInt8
    public var level: UInt8 { levelByte & 0x7f }
    public var tagged: Bool { levelByte & VaultLock.tagFlag != 0 }
    public var version: String { tagged ? "V2" : "V1" }
    /// How many entries the lock has, and how many positions a spend opens.
    public var n: Int { tagged ? VaultLock.tagEntries : VaultLock.entries }
    public var h: Int { tagged ? VaultLock.tagPositions : VaultLock.positions }
    /// The length each position's opening must have.
    public var layout: [Int] { VaultLock.layouts[levelByte] ?? [] }
    public let index: UInt32
    public let program: Data
    public let pub: Data
    public let commitments: [Data]
    public let coarse: [Data]
    /// The witness script, and where each digest's script code starts in it.
    public let script: Data
    public let codes: [Int]
    public let serialized: Data

    /// `levels`: the levels taken. From a KEY, 80 or 88; 64 is only the public test vector's.
    public init(fvpl raw: Data, levels: Set<UInt8> = VaultLock.keyLevels) throws {
        let b = [UInt8](raw)
        guard b.count >= 76, Array(b[0..<4]) == Array("FVPL".utf8) else { throw Problem.notALock }
        guard b[4] == 1 else { throw Problem.version }
        guard levels.contains(b[5]), let layout = VaultLock.layouts[b[5]] else { throw Problem.level }
        let isTagged = b[5] & VaultLock.tagFlag != 0
        let count = isTagged ? VaultLock.tagEntries : VaultLock.entries
        guard b[75] == UInt8(count) else { throw Problem.count }
        guard b.count == 76 + 27 * count else { throw Problem.length }
        levelByte = b[5]
        var number: UInt32 = 0
        for n in 0..<4 { number |= UInt32(b[6 + n]) << UInt32(8 * n) }
        index = number
        program = Data(b[10..<42]); pub = Data(b[42..<75])
        var coms = [Data](), tops = [Data]()
        for j in 0..<count { coms.append(Data(b[76 + 20 * j..<96 + 20 * j])) }
        let at = 76 + 20 * count
        for j in 0..<count { tops.append(Data(b[at + 7 * j..<at + 7 * j + 7])) }
        commitments = coms; coarse = tops
        let made = isTagged ? VaultTags.script(commitments: coms, pub: pub, layout: layout) : VaultLock.script(commitments: coms, pub: pub, layout: layout)
        guard Hash.sha256(made.script) == program else { throw Problem.mismatch }
        script = made.script; codes = made.codes
        serialized = raw
    }

    public var scriptPubKey: Data { Data([0x00, 0x20]) + program }

    /// A number as a script push: OP_0, OP_1 to OP_16, or the smallest little-endian bytes with a sign byte.
    static func num(_ v: Int) -> [UInt8] {
        if v == 0 { return [0x00] }
        if v <= 16 { return [UInt8(0x50 + v)] }
        var e = [UInt8](), x = v
        while x > 0 { e.append(UInt8(x & 0xff)); x >>= 8 }
        if e[e.count - 1] & 0x80 != 0 { e.append(0) }
        return [UInt8(e.count)] + e
    }

    private struct Item: Equatable { let kind: UInt8; let i: Int }     // kind: 0 tag, 1 T, 2 A, 3 H, 4 B, 5 idx

    /// The lock script (SegWit PQSB with pins), as `script_of` builds it.
    public static func script(commitments coms: [Data], pub: Data, layout D: [Int]) -> (script: Data, codes: [Int]) {
        let H = positions, K = pinned
        var below = [Item]()
        for i in (0..<H).reversed() {
            if i < K { below.append(Item(kind: 0, i: i)) }
            for kind in [UInt8(1), 2, 3, 4, 5] { below.append(Item(kind: kind, i: i)) }
        }
        var pool = entries, top = 0
        func depth(_ it: Item) -> Int { top + pool + below.count - 1 - (below.firstIndex(of: it) ?? 0) }
        func drop(_ it: Item) { if let k = below.firstIndex(of: it) { below.remove(at: k) } }
        var s = [UInt8]()
        for j in stride(from: entries, to: 0, by: -1) { s.append(20); s += [UInt8](coms[j - 1]) }
        for i in 0..<H {
            let idx = Item(kind: 5, i: i)
            if i < K { s += num(depth(idx)); s.append(0x79) }
            else { s += num(depth(idx)); s.append(0x7a); drop(idx) }
            s.append(0x7a); pool -= 1; top = 1
            s += num(depth(Item(kind: 3, i: i))); s += [0x79, 0xa9, 0x88]; top = 0
            if i < K {
                s += num(depth(idx)); s.append(0x7a); drop(idx)
                if i > 0 { s += num(i); s.append(0x93) }
                s.append(0x7a); pool -= 1; top = 1
                let tag = Item(kind: 0, i: i)
                s += num(depth(tag)); s += [0x7a, 0xa6, 0x88]; drop(tag); top = 0
            }
        }
        return gatesAndKey(s, pool: pool, pub: pub, layout: D)
    }

    /// The end of both locks' scripts: the pool dropped, the gate of each position, the co-signature key.
    static func gatesAndKey(_ start: [UInt8], pool: Int, pub: Data, layout D: [Int]) -> (script: Data, codes: [Int]) {
        var s = start
        s += [UInt8](repeating: 0x6d, count: pool / 2) + [UInt8](repeating: 0x75, count: pool % 2)
        var codes = [0]
        for i in 0..<D.count {
            s.append(0x78); s += num(3); s += [0x79, 0xad]; s += num(3); s += [0x79, 0x82]; s += num(D[i]); s += [0x88, 0x78, 0xad, 0xab]
            codes.append(s.count)
            s += [0xad, 0xad]
        }
        s.append(33); s += [UInt8](pub); s.append(0xac)
        return (Data(s), codes)
    }
}
