import Foundation

/// What the graphics kernel of the vault search works from, and the same sums written out for the processor
/// (6 Dec 2026, firmware issue #115 item 5).
///
/// The kernel is only a sieve. For each locktime it finishes the two BIP-143 digests of the strictest position
/// from their SHA-256 midstates and asks, on the top 64 bits alone and with room to spare, whether any entry
/// could pass there. It lets through everything that passes and a few that do not (about one try in 2^23 at
/// level 80); the processor then runs the exact test (`VaultSpend.solve`) on what comes through. So a mistake
/// in the kernel can lose a solution, never invent one.
public struct VaultKernel: Equatable {
    /// One of the two digests: the SHA-256 state after the whole blocks of the preimage, the last one or two
    /// blocks as big-endian words with the locktime's four bytes left zero, and where those bytes go.
    public struct Half: Equatable {
        public var mid: [UInt32]       // 8
        public var block: [UInt32]     // 32
        public var blocks: UInt32      // 1 or 2
        public var offset: UInt32      // the locktime's byte offset in the block(s)
    }
    public var z1: Half               // the position's own digest
    public var z0: Half               // the next one
    public var shift: UInt32          // a try passes when d + v lands within 2^shift of zero, either side
    public var tableHi: [UInt32]      // the top 64 bits of each entry-and-sign's v, sorted
    public var tableLo: [UInt32]

    static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
    static let iv: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]

    /// One SHA-256 block (16 big-endian words) into the state.
    static func compress(_ state: inout [UInt32], _ block: ArraySlice<UInt32>) {
        var w = [UInt32](repeating: 0, count: 64)
        for (i, x) in block.enumerated() { w[i] = x }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for i in 16..<64 {
            let x: UInt32 = w[i - 15], y: UInt32 = w[i - 2]
            let s0: UInt32 = rotr(x, 7) ^ rotr(x, 18) ^ (x >> 3)
            let s1: UInt32 = rotr(y, 17) ^ rotr(y, 19) ^ (y >> 10)
            let lowSum: UInt32 = w[i - 16] &+ s0
            w[i] = lowSum &+ w[i - 7] &+ s1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], h = state[7]
        for i in 0..<64 {
            let s1: UInt32 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch: UInt32 = (e & f) ^ (~e & g)
            let kw: UInt32 = k[i] &+ w[i]
            let t1: UInt32 = h &+ s1 &+ ch &+ kw
            let s0: UInt32 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj: UInt32 = (a & b) ^ (a & c) ^ (b & c)
            let t2: UInt32 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
        }
        let add = [a, b, c, d, e, f, g, h]
        for i in 0..<8 { state[i] = state[i] &+ add[i] }
    }

    static func words(_ bytes: [UInt8]) -> [UInt32] {
        var out = [UInt32]()
        out.reserveCapacity(bytes.count / 4)
        var i = 0
        while i + 3 < bytes.count {
            let a: UInt32 = UInt32(bytes[i]) << 24, b: UInt32 = UInt32(bytes[i + 1]) << 16
            let c: UInt32 = UInt32(bytes[i + 2]) << 8, d: UInt32 = UInt32(bytes[i + 3])
            out.append(a | b | c | d)
            i += 4
        }
        return out
    }

    /// The midstate and last block(s) of SHA-256 over `head` + locktime (4) + sighash type (01 00 00 00).
    static func half(head: Data) -> Half {
        let b = [UInt8](head)
        let whole = b.count / 64
        var state = iv
        let w = words(Array(b[0..<whole * 64]))
        for i in 0..<whole { compress(&state, w[i * 16..<i * 16 + 16]) }
        var rest = Array(b[(whole * 64)...])
        let offset = rest.count
        rest += [0, 0, 0, 0, 1, 0, 0, 0, 0x80]
        let blocks = rest.count + 8 <= 64 ? 1 : 2
        rest += [UInt8](repeating: 0, count: blocks * 64 - 8 - rest.count)
        let bits = UInt64(b.count + 8) * 8
        for n in 0..<8 { let sh: UInt64 = UInt64(56 - 8 * n); rest.append(UInt8((bits >> sh) & 0xff)) }
        var block = words(rest)
        block += [UInt32](repeating: 0, count: 32 - block.count)
        return Half(mid: state, block: block, blocks: UInt32(blocks), offset: UInt32(offset))
    }

    /// SHA256(SHA256(preimage)) for one locktime: the digest as eight big-endian words, most significant first.
    static func digest(_ h: Half, _ lt: UInt32) -> [UInt32] {
        var block = h.block
        for k in 0..<4 {
            let pos = Int(h.offset) + k
            let byte: UInt32 = (lt >> UInt32(8 * k)) & 0xff
            block[pos >> 2] |= byte << UInt32(24 - 8 * (pos & 3))
        }
        var state = h.mid
        compress(&state, block[0..<16])
        if h.blocks == 2 { compress(&state, block[16..<32]) }
        var second = iv
        compress(&second, (state + [0x8000_0000, 0, 0, 0, 0, 0, 0, 256])[0..<16])
        return second
    }

    /// The kernel's test for one locktime, in the same 32-bit steps the shader takes.
    public func passes(_ lt: UInt32) -> Bool {
        let a = VaultKernel.digest(z1, lt), b = VaultKernel.digest(z0, lt)
        // b - a over 256 bits, wrapping; only the top 65 bits are kept
        var borrow: UInt32 = 0
        var df = [UInt32](repeating: 0, count: 8)
        for i in stride(from: 7, through: 0, by: -1) {
            let x = b[i], y = a[i]
            let d1 = x &- y
            let d2 = d1 &- borrow
            borrow = (x < y || d1 < borrow) ? 1 : 0
            df[i] = d2
        }
        // twice that: the top 64 bits of d (give or take a few, which the room in `shift` covers)
        let dHi: UInt32 = (df[0] << 1) | (df[1] >> 31)
        let dLo: UInt32 = (df[1] << 1) | (df[2] >> 31)
        // x = -d - 2^shift; a table value v passes when v - x < 2^(shift + 1), all modulo 2^64
        let s: UInt64 = UInt64(dHi) << 32 | UInt64(dLo)
        let room: UInt64 = UInt64(1) << UInt64(shift)
        let x: UInt64 = (0 &- s) &- room
        let n = tableHi.count
        var lo = 0, hi = n
        while lo < hi {
            let mid = (lo + hi) / 2
            let v: UInt64 = UInt64(tableHi[mid]) << 32 | UInt64(tableLo[mid])
            if v < x { lo = mid + 1 } else { hi = mid }
        }
        let at = lo == n ? 0 : lo
        let v: UInt64 = UInt64(tableHi[at]) << 32 | UInt64(tableLo[at])
        let limit: UInt64 = UInt64(1) << UInt64(shift + 1)
        return (v &- x) < limit
    }
}

extension VaultSpend {
    /// The kernel's input for the current sequence number.
    public var kernel: VaultKernel {
        let f = first
        let top: [UInt64] = sortedTops
        return VaultKernel(z1: VaultKernel.half(head: preimageHead(at: lock.codes[f])), z0: VaultKernel.half(head: preimageHead(at: lock.codes[f + 1])),
                           shift: UInt32(8 * (strictest - 28) - 192),
                           tableHi: top.map { UInt32($0 >> 32) }, tableLo: top.map { UInt32($0 & 0xffff_ffff) })
    }

    /// The exact quick test for one locktime at the current sequence (what the kernel's sieve is checked against).
    public func passesExactly(_ lt: UInt32) -> Bool {
        var s = self; s.locktime = lt
        let f = first, z = [s.lock.codes[f], s.lock.codes[f + 1]].map { Hash.sha256d(s.preimageHead(at: $0) + s.tail) }
        return !candidates(d: VaultSpend.difference(z1: z[0], z0: z[1]), D: strictest).isEmpty
    }

    /// A kept request ("FVPS" v2, or the v1 part alone) read back: the same spend, its picks, and the deposit sent
    /// with it. Nil unless it is this lock's, whole, and of the kind the KEY signs.
    public static func read(lock: VaultLock, request: Data) -> (spend: VaultSpend, picks: [Pick], deposit: Data?)? {
        let b = [UInt8](request)
        func u32(_ k: Int) -> UInt32 { var v: UInt32 = 0; for n in 0..<4 { v |= UInt32(b[k + n]) << UInt32(8 * n) }; return v }
        func u64(_ k: Int) -> UInt64 { var v: UInt64 = 0; for n in 0..<8 { v |= UInt64(b[k + n]) << UInt64(8 * n) }; return v }
        guard b.count > 95, Array(b[0..<4]) == Array("FVPS".utf8), b[4] == 1 || b[4] == 2, b[5] == lock.levelByte, u32(6) == lock.index, Data(b[10..<42]) == lock.program else { return nil }
        var k = 95
        var outs = [TxOut]()
        for _ in 0..<Int(b[94]) {
            guard k + 9 <= b.count, k + 9 + Int(b[k + 8]) <= b.count else { return nil }
            outs.append(TxOut(value: u64(k), script: Data(b[k + 9..<k + 9 + Int(b[k + 8])]))); k += 9 + Int(b[k + 8])
        }
        let H = lock.h
        guard b.count >= k + 2 * H else { return nil }
        var picks = [Pick]()
        for i in 0..<H { picks.append(Pick(entry: Int(b[k + 2 * i]), sign: b[k + 2 * i + 1] == 0 ? 1 : -1)) }
        k += 2 * H
        if lock.tagged {
            // V2: the three tags' entries, which must be the ones these picks give
            let G = VaultLock.tagGroups
            guard b.count >= k + G, let tags = VaultTags.solve(picks.map { $0.entry }), tags == b[k..<k + G].map({ Int($0) }) else { return nil }
            k += G
        }
        var deposit: Data?
        if b[4] == 2 {
            guard k + 2 <= b.count, k + 2 + (Int(b[k]) | Int(b[k + 1]) << 8) == b.count else { return nil }
            deposit = Data(b[(k + 2)...])
        } else { guard k == b.count else { return nil } }
        guard var s = VaultSpend(lock: lock, prev: Data(b[42..<74]), vout: u32(74), amount: u64(78), outputs: outs) else { return nil }
        s.sequence = u32(86); s.locktime = u32(90)
        guard s.isTimely else { return nil }
        return (s, picks, deposit)
    }

    // MARK: Search on another computer (7 Dec 2026, firmware issue #120, the KEY's docs/PQSB_SPLIT.md 4.7)

    /// The search job ("FVSJ" v1) for a computer with a graphics card: the public lock and this payment, which is
    /// all a search needs. Nothing secret, and no opening: those the KEY gives only to the phone.
    ///   "FVSJ" | 1 | lock length u16 LE | FVPL | prev txid 32 | vout u32 LE | amount u64 LE | n_out | n_out x (value u64 LE | len u8 | script)
    public func job() -> Data {
        let fvpl = lock.serialized
        var b = Data("FVSJ".utf8) + Data([1, UInt8(fvpl.count & 0xff), UInt8(fvpl.count >> 8)]) + fvpl
        b += prev + VaultSpend.le32(vout) + VaultSpend.le64(amount)
        b.append(UInt8(outputs.count))
        for o in outputs { b += VaultSpend.le64(o.value); b.append(UInt8(o.script.count)); b += o.script }
        return b
    }

    /// A job read back (what the computer does; here for the tests). Nil unless it is whole and pays out no more than it holds.
    public static func read(job: Data, levels: Set<UInt8> = VaultLock.keyLevels) -> VaultSpend? {
        let b = [UInt8](job)
        func u32(_ k: Int) -> UInt32 { var v: UInt32 = 0; for n in 0..<4 { v |= UInt32(b[k + n]) << UInt32(8 * n) }; return v }
        func u64(_ k: Int) -> UInt64 { var v: UInt64 = 0; for n in 0..<8 { v |= UInt64(b[k + n]) << UInt64(8 * n) }; return v }
        guard b.count >= 8, Array(b[0..<4]) == Array("FVSJ".utf8), b[4] == 1 else { return nil }
        var k = 7 + (Int(b[5]) | Int(b[6]) << 8)
        guard b.count >= k + 45, let lock = try? VaultLock(fvpl: Data(b[7..<k]), levels: levels) else { return nil }
        let prev = Data(b[k..<k + 32]), vout = u32(k + 32), amount = u64(k + 36), n = Int(b[k + 44])
        k += 45
        guard (1...2).contains(n) else { return nil }
        var outs = [TxOut]()
        for _ in 0..<n {
            guard k + 9 <= b.count, b[k + 8] <= 34, k + 9 + Int(b[k + 8]) <= b.count else { return nil }
            outs.append(TxOut(value: u64(k), script: Data(b[k + 9..<k + 9 + Int(b[k + 8])]))); k += 9 + Int(b[k + 8])
        }
        var left = amount
        for o in outs { guard o.value <= left else { return nil }; left -= o.value }
        guard k == b.count else { return nil }
        return VaultSpend(lock: lock, prev: prev, vout: vout, amount: amount, outputs: outs)
    }

    /// The computer's answer ("FVSR" v1, 35 bytes) for this spend at its sequence and locktime (here for the tests).
    ///   "FVSR" | 1 | program, first 4 bytes | sequence u32 LE | locktime u32 LE | H x (entry u8 | sign u8: 0 is +, 1 is -)
    /// H is 9 for V1 (35 bytes) and 8 for V2 (33 bytes). It carries no tags: the phone finds them again from the entries.
    public func searchAnswer(_ sol: [Pick]) -> Data {
        var b = Data("FVSR".utf8) + Data([1]) + lock.program.prefix(4) + VaultSpend.le32(sequence) + VaultSpend.le32(locktime)
        for p in sol { b.append(UInt8(p.entry)); b.append(p.sign == 1 ? 0 : 1) }
        return b
    }

    /// A computer's answer, checked against this phone's own payment before any request is made. Nothing in it is
    /// trusted: it must be for this vault, of the kind the KEY signs (no time lock), and this phone's own exact
    /// check at that sequence and locktime must give a solution that is exactly the answer's picks.
    /// Returns this spend at the answer's sequence and locktime, with the picks.
    public func taking(searchAnswer: Data) throws -> (spend: VaultSpend, picks: [Pick]) {
        let b = [UInt8](searchAnswer), H = lock.h
        guard b.count == 17 + 2 * H, Array(b[0..<4]) == Array("FVSR".utf8) else { throw Problem.notASearchAnswer }
        guard b[4] == 1 else { throw Problem.newerSearchAnswer }
        guard Data(b[5..<9]) == lock.program.prefix(4) else { throw Problem.otherVault }
        func u32(_ k: Int) -> UInt32 { var v: UInt32 = 0; for n in 0..<4 { v |= UInt32(b[k + n]) << UInt32(8 * n) }; return v }
        var s = self
        s.sequence = u32(9); s.locktime = u32(13)
        guard s.isTimely else { throw Problem.timeLocked }
        var sol = [Pick]()
        for i in 0..<H {
            let entry = Int(b[17 + 2 * i]), sign = b[18 + 2 * i]
            guard entry < lock.n, sign <= 1 else { throw Problem.notASearchAnswer }
            sol.append(Pick(entry: entry, sign: sign == 0 ? 1 : -1))
        }
        guard let mine = s.solve() else { throw Problem.doesNotOpen }
        guard mine == sol else { throw Problem.otherPicks }
        return (s, sol)
    }

    /// The spend's size in virtual bytes for these outputs (the co-signature taken at its longest), for the fee.
    public static func vsize(lock: VaultLock, outputs: [TxOut]) -> Int {
        // By the outputs: a V2 spend is about 1,180 vB with one P2WPKH output and about 1,211 with two.
        let layout = lock.layout
        let base = 4 + 1 + 41 + 1 + outputs.reduce(0) { $0 + 9 + $1.script.count } + 4
        var witness = 2 + 1 + (1 + 73) + (3 + lock.script.count)
        if lock.tagged { witness += VaultLock.tagGroups * 33 }                 // V2: one tag a group
        for (i, D) in layout.enumerated() { witness += (1 + D) + 34 + 61 + 34 + 2 + (!lock.tagged && i < VaultLock.pinned ? 33 : 0) }
        return (base * 4 + witness + 3) / 4
    }
}
