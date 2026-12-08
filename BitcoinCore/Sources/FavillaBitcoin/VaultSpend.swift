import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Spending a quantum-safe vault (6 Dec 2026, firmware issue #115; the KEY's harness/pqsb_split/phone.py,
/// whose `Spend` this follows line for line, and g0/src/pqv.c for what the KEY checks and sends back).
///
/// The phone tries versions of the transaction (the locktime, and outside it the sequence number) until nine
/// of the vault's secrets line up, judged on the coarse values alone. It keeps only clear passes: the KEY
/// refuses anything undecided, so its answer never tells the phone anything it did not already know.
/// The KEY then checks with the whole numbers and returns the openings ("FVPW"); `checked` proves every one
/// of them against the lock and the exact transaction before anything is broadcast.
public struct VaultSpend {
    public struct Pick: Equatable {
        public let entry: Int
        public let sign: Int        // +1 or -1
        public init(entry: Int, sign: Int) { self.entry = entry; self.sign = sign }
    }
    public enum Problem: Error, Equatable {
        case notAnAnswer, shape, index(Int), opening(Int), tag(Int), length(Int), signature(Int), cosignature, solution
        /// The deposit transaction sent with the request: not this coin's, not paid to this vault, another amount, or too big for the KEY to read.
        case depositId, depositOutput, depositAmount, tooBig
        /// A computer's search answer ("FVSR"): not one, a newer version, another vault's, one that would time-lock the
        /// payment, one that does not open the vault for this payment, or picks its own nonce does not give.
        case notASearchAnswer, newerSearchAnswer, otherVault, timeLocked, doesNotOpen, otherPicks
    }
    /// The most the KEY reads in one animated code: the whole CBOR message, and the parts it is cut into.
    public static let keyMessageMax = 4095, keyPartsMax = 32

    public static let locktimeStart: UInt32 = 500_000_000        // times from 1985: always in the past
    public static let locktimeCount: UInt32 = 1 << 29
    public static let noRelative: UInt32 = 0x8000_0000
    static let P = 204, cutoff = 120

    public let lock: VaultLock
    public let prev: Data            // the coin's txid, internal byte order
    public let vout: UInt32
    public let amount: UInt64
    public let outputs: [TxOut]
    public var sequence: UInt32 = VaultSpend.noRelative | 1
    public var locktime: UInt32 = VaultSpend.locktimeStart

    private let layout: [Int]
    private let table: [(v: U256, entry: Int, sign: Int)]      // sorted by v: t_lo = d + v for that entry and sign
    private let coarse: [U256]                                  // each coarse value << 204

    public init?(lock: VaultLock, prev: Data, vout: UInt32, amount: UInt64, outputs: [TxOut]) {
        guard prev.count == 32, (1...2).contains(outputs.count), let layout = VaultLock.layouts[lock.levelByte], layout.count == lock.h,
              outputs.allSatisfy({ $0.script.count < 76 }) else { return nil }
        self.lock = lock; self.prev = prev; self.vout = vout; self.amount = amount; self.outputs = outputs; self.layout = layout
        let N = Secp256k1.n, w = U256.subb(VaultSpend.pow2(VaultSpend.P), .one).0
        var tab = [(v: U256, entry: Int, sign: Int)](), tops = [U256]()
        for (j, c) in lock.coarse.enumerated() {
            let top = c.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let slo = U256(l: [0, 0, 0, top << 12])                 // c << 204 (c is 51 bits)
            tops.append(slo)
            tab.append((slo, j, 1))
            tab.append((U256.subb(N, U256.addc(slo, w).0).0, j, -1))
        }
        tab.sort { $0.v < $1.v }
        table = tab; coarse = tops
    }

    static func pow2(_ bit: Int) -> U256 { var l: [UInt64] = [0, 0, 0, 0]; l[bit / 64] = UInt64(1) << UInt64(bit % 64); return U256(l: l) }
    static func lessOrEqual(_ a: U256, _ b: U256) -> Bool { !(b < a) }
    /// The interval a position's t must fall in: [a, L], or its mirror [n - L, n - a].
    static func bounds(_ D: Int) -> (a: U256, L: U256) {
        let b = D - 28
        return (pow2(8 * b - 9), U256.subb(pow2(8 * b - 1), .one).0)
    }

    // MARK: The transaction's digests

    static func varint(_ n: Int) -> Data { n < 0xfd ? Data([UInt8(n)]) : Data([0xfd, UInt8(n & 0xff), UInt8(n >> 8)]) }
    static func le32(_ v: UInt32) -> Data { var d = Data(); for n in 0..<4 { d.append(UInt8((v >> UInt32(8 * n)) & 0xff)) }; return d }
    static func le64(_ v: UInt64) -> Data { var d = Data(); for n in 0..<8 { d.append(UInt8((v >> UInt64(8 * n)) & 0xff)) }; return d }

    var outs: Data { outputs.reduce(Data()) { $0 + VaultSpend.le64($1.value) + VaultSpend.varint($1.script.count) + $1.script } }

    /// The BIP-143 preimage of input 0 up to the locktime, with the script code from `at`.
    func preimageHead(at: Int) -> Data {
        let code = Data(lock.script.dropFirst(at))
        let outpoint = prev + VaultSpend.le32(vout)
        var p = VaultSpend.le32(2) + Hash.sha256d(outpoint) + Hash.sha256d(VaultSpend.le32(sequence)) + outpoint
        p += VaultSpend.varint(code.count) + code + VaultSpend.le64(amount) + VaultSpend.le32(sequence) + Hash.sha256d(outs)
        return p
    }
    var tail: Data { VaultSpend.le32(locktime) + VaultSpend.le32(1) }

    /// The ten digests, one for each place the script separates its code.
    public func digests() -> [Data] { lock.codes.map { Hash.sha256d(preimageHead(at: $0) + tail) } }

    /// d = 2 (z0 - z1) mod n for a position, from its digest (z1) and the next (z0).
    static func difference(z1: Data, z0: Data) -> U256 {
        let N = Secp256k1.N
        let a = N.reduce(U256(be: z1) ?? .zero), b = N.reduce(U256(be: z0) ?? .zero)
        let df = N.sub(b, a)
        return N.add(df, df)
    }

    // MARK: The test on coarse values (the KEY runs the same one)

    /// 1: every value in the coarse interval passes. 0: none does. -1: undecided.
    static func coarseTest(d: U256, sign: Int, slo: U256, D: Int) -> Int {
        let N = Secp256k1.N, n = Secp256k1.n
        let w = U256.subb(pow2(P), .one).0
        let tlo = sign == 1 ? N.add(d, slo) : N.sub(d, U256.addc(slo, w).0)
        let (thi, carry) = U256.addc(tlo, w)
        if carry || !(thi < n) { return 0 }
        let (a, L) = bounds(D)
        let nL = U256.subb(n, L).0, na = U256.subb(n, a).0
        if (lessOrEqual(a, tlo) && lessOrEqual(thi, L)) || (lessOrEqual(nL, tlo) && lessOrEqual(thi, na)) { return 1 }
        if (thi < a || L < tlo) && (thi < nL || na < tlo) { return 0 }
        return -1
    }

    /// The entries and signs that pass on coarse values alone at a position with this d.
    func candidates(d: U256, D: Int) -> [Pick] {
        let N = Secp256k1.N, n = Secp256k1.n
        let (a, L) = VaultSpend.bounds(D)
        let w = VaultSpend.pow2(VaultSpend.P)
        var out = [Pick]()
        let windows = [(U256.subb(a, w).0, L), (U256.subb(U256.subb(n, L).0, w).0, U256.subb(n, a).0)]
        for (lo, hi) in windows {
            let vlo = N.sub(lo, d), vhi = N.sub(hi, d)
            let spans = VaultSpend.lessOrEqual(vlo, vhi) ? [(vlo, vhi)] : [(vlo, U256.subb(n, .one).0), (U256.zero, vhi)]
            for (x, y) in spans {
                var loI = 0, hiI = table.count
                while loI < hiI { let mid = (loI + hiI) / 2; if table[mid].v < x { loI = mid + 1 } else { hiI = mid } }
                var i = loI
                while i < table.count && VaultSpend.lessOrEqual(table[i].v, y) {
                    let t = table[i]
                    if VaultSpend.coarseTest(d: d, sign: t.sign, slo: coarse[t.entry], D: D) == 1 { out.append(Pick(entry: t.entry, sign: t.sign)) }
                    i += 1
                }
            }
        }
        return out
    }

    // MARK: Picks and pins

    /// The index each entry is picked by, and the entries the first four positions pin, as the script counts them.
    static func picks(_ entries: [Int]) -> (idx: [Int], tags: [Int])? {
        var pool = Array(0..<VaultLock.entries), idx = [Int](), tags = [Int]()
        for (i, e) in entries.enumerated() {
            guard let d = pool.firstIndex(of: e) else { return nil }
            pool.remove(at: d); idx.append(d)
            if i < VaultLock.pinned {
                if d + i >= pool.count || entries[(i + 1)...].contains(pool[d + i]) { return nil }
                tags.append(pool.remove(at: d + i))
            }
        }
        return (idx, tags)
    }

    static func arrangements(_ gates: [Int], _ tags: [Int], used: Set<Int> = [], shown: Set<Int> = []) -> Int {
        let i = used.count
        if i == VaultLock.pinned {
            var f = 1
            for x in stride(from: 2, through: VaultLock.positions - VaultLock.pinned, by: 1) { f *= x }
            return f
        }
        let gone = used.union(shown), tagSet = Set(tags).subtracting(shown)
        var total = 0
        for g in Set(gates).subtracting(used) {
            var at = g + 1, skip = i
            while at < VaultLock.entries && (gone.contains(at) || skip > 0) {
                if !gone.contains(at) { skip -= 1 }
                at += 1
            }
            if at < VaultLock.entries && tagSet.contains(at) { total += arrangements(gates, tags, used: used.union([g]), shown: shown.union([at])) }
        }
        return total
    }

    /// One entry for each position, all different, the pins met and few enough arrangements; nil if there is none.
    static func assign(_ cand: [[Pick]]) -> [Pick]? {
        var out = [Pick]()
        func go(_ i: Int) -> Bool {
            if i == VaultLock.positions {
                let entries = out.map { $0.entry }
                guard let got = picks(entries) else { return false }
                return arrangements(entries, got.tags) <= cutoff
            }
            for c in cand[i] where !out.contains(where: { $0.entry == c.entry }) {
                out.append(c)
                if go(i + 1) { return true }
                out.removeLast()
            }
            return false
        }
        return go(0) ? out : nil
    }

    /// The whole check at this sequence and locktime: the picks (nine for V1, eight for V2) if the transaction passes
    /// everywhere. For V2 (firmware issue #122) a pass also needs tags that fit and exactly one arrangement left:
    /// both are sums on the entries alone (VaultTags), and the KEY repeats them.
    public func solve() -> [Pick]? {
        let z = digests()
        var cand = [[Pick]]()
        for i in 0..<lock.h {
            let c = candidates(d: VaultSpend.difference(z1: z[i], z0: z[i + 1]), D: layout[i])
            if c.isEmpty { return nil }
            cand.append(c)
        }
        return lock.tagged ? VaultTags.assign(cand)?.picks : VaultSpend.assign(cand)
    }

    /// The length asked of the strictest position, and the table's top 64 bits in order (for the kernel).
    var strictest: Int { layout[first] }
    var sortedTops: [UInt64] { table.map { $0.v.l[3] } }

    /// The strictest position: the one the search tests first.
    public var first: Int { layout.indices.min(by: { layout[$0] < layout[$1] }) ?? 0 }

    /// Whether this locktime passes at the strictest position (the quick test of the search).
    func quick(_ h1: SHA256, _ h0: SHA256, locktime lt: UInt32) -> Bool {
        let end = VaultSpend.le32(lt) + VaultSpend.le32(1)
        var x = h1, y = h0
        x.update(data: end); y.update(data: end)
        let z1 = Hash.sha256(Data(x.finalize())), z0 = Hash.sha256(Data(y.finalize()))
        return !candidates(d: VaultSpend.difference(z1: z1, z0: z0), D: layout[first]).isEmpty
    }

    /// Search this sequence number's locktimes on the processor (the tests' level 64; a phone at level 80 needs the
    /// graphics kernel). Sets the locktime and returns the picks and how many were tried, or nil.
    public mutating func search(sequence sq: UInt32, limit: UInt32 = VaultSpend.locktimeCount, stop: () -> Bool = { false }) -> (picks: [Pick], tries: Int)? {
        sequence = VaultSpend.noRelative | sq
        let f = first
        var h1 = SHA256(), h0 = SHA256()
        h1.update(data: preimageHead(at: lock.codes[f])); h0.update(data: preimageHead(at: lock.codes[f + 1]))
        var tries = 0
        for k in 0..<limit {
            if k & 0xfff == 0, stop() { return nil }
            tries += 1
            let lt = VaultSpend.locktimeStart + k
            if quick(h1, h0, locktime: lt) {
                locktime = lt
                if let sol = solve() { return (sol, tries) }
            }
        }
        return nil
    }

    // MARK: The request to the KEY, and its answer

    /// Whether the sequence and locktime are the only kind the KEY signs (firmware 87503c3): no relative lock, and a
    /// locktime long past, so the payment can be mined at once.
    public var isTimely: Bool {
        sequence & VaultSpend.noRelative != 0 && locktime >= VaultSpend.locktimeStart && locktime - VaultSpend.locktimeStart < VaultSpend.locktimeCount
    }

    /// "FVPS" v2 (firmware 87503c3): what the KEY scans. The v1 request with version 2, then the deposit transaction
    /// (length u16 LE, raw), so the KEY proves the amount itself. Checked here first, as the KEY will: the deposit's
    /// id is the input's, its output pays this vault, and its value is the amount.
    public func request(_ sol: [Pick], deposit: Data) throws -> Data {
        guard let tx = BitcoinTx(deposit), tx.txidWire == prev else { throw Problem.depositId }
        guard Int(vout) < tx.outputs.count, tx.outputs[Int(vout)].script == lock.scriptPubKey else { throw Problem.depositOutput }
        guard tx.outputs[Int(vout)].value == amount else { throw Problem.depositAmount }
        var b = request(sol)
        b[b.startIndex + 4] = 2
        guard deposit.count <= 0xffff, b.count + 2 + deposit.count + 3 <= VaultSpend.keyMessageMax else { throw Problem.tooBig }
        b.append(UInt8(deposit.count & 0xff)); b.append(UInt8(deposit.count >> 8))
        return b + deposit
    }

    /// "FVPS" v1: what the KEY's signer is handed, and what its never-twice record is the SHA-256 of.
    /// For V2 the three tags' entries (groups A, B, C) follow the positions: found again from the entries, the same
    /// each time, so they are never kept or carried in a search answer.
    public func request(_ sol: [Pick]) -> Data {
        var b = Data("FVPS".utf8) + Data([1, lock.levelByte]) + VaultSpend.le32(lock.index) + lock.program
        b += prev + VaultSpend.le32(vout) + VaultSpend.le64(amount) + VaultSpend.le32(sequence) + VaultSpend.le32(locktime)
        b.append(UInt8(outputs.count))
        for o in outputs { b += VaultSpend.le64(o.value); b.append(UInt8(o.script.count)); b += o.script }
        for p in sol { b.append(UInt8(p.entry)); b.append(p.sign == 1 ? 0 : 1) }
        if lock.tagged, let tags = VaultTags.solve(sol.map { $0.entry }) { for t in tags { b.append(UInt8(t)) } }
        return b
    }

    /// The KEY's "FVPW" answer as witness items, bottom first, without the script.
    public static func items(answer: Data) throws -> [Data] {
        let a = [UInt8](answer)
        guard a.count >= 6, Array(a[0..<4]) == Array("FVPW".utf8), a[4] == 1 else { throw Problem.notAnAnswer }
        var k = 6, items = [Data]()
        for _ in 0..<Int(a[5]) {
            guard k < a.count, k + 1 + Int(a[k]) <= a.count else { throw Problem.shape }
            items.append(Data(a[k + 1..<k + 1 + Int(a[k])])); k += 1 + Int(a[k])
        }
        guard k == a.count else { throw Problem.shape }
        return items
    }

    /// The signed transaction: these items with the script appended as the witness.
    public func transaction(items: [Data]) -> Data {
        let all = items + [lock.script]
        var tx = VaultSpend.le32(2) + Data([0x00, 0x01, 0x01]) + prev + VaultSpend.le32(vout) + Data([0x00])
        tx += VaultSpend.le32(sequence); tx.append(UInt8(outputs.count)); tx += outs
        tx += VaultSpend.varint(all.count)
        for x in all { tx += VaultSpend.varint(x.count) + x }
        return tx + VaultSpend.le32(locktime)
    }

    private static func signatureHolds(_ sig: Data, pub: Data, over z: Data) -> Bool {
        guard sig.last == 0x01, let rs = Secp256k1.parseDER(Data(sig.dropLast())) else { return false }
        return Secp256k1.verify(pub: pub, hash: z, r: rs.0, s: rs.1)
    }

    /// Every check before broadcasting (issue #115 item 7), against this transaction and the picks that were sent.
    /// Returns the signed transaction; throws at the first thing that does not hold.
    public func checked(answer: Data, solution sol: [Pick]) throws -> Data {
        let H = lock.h, K = lock.tagged ? 0 : VaultLock.pinned, G = VaultLock.tagGroups
        let items = try VaultSpend.items(answer: answer)
        guard sol.count == H, isTimely, solve() != nil else { throw Problem.solution }
        let entries = sol.map { $0.entry }
        var numbers = [Int](), pins = [Int]()
        var k = 1
        if lock.tagged {
            // V2: the co-signature, the three tags, then each position. The tags and the numbers are this phone's
            // own, from the entries; the answer must show exactly those.
            guard let tags = VaultTags.solve(entries), let w = VaultTags.run(entries, tags),
                  VaultTags.arrangements(entries, tags) <= VaultTags.cap else { throw Problem.solution }
            guard items.count == 1 + G + H * 5 else { throw Problem.shape }
            for g in 0..<G {
                guard items[k].count == 32, Hash.ripemd160(items[k]) == lock.commitments[tags[g]] else { throw Problem.tag(g) }
                k += 1
            }
            numbers = w
        } else {
            guard let got = VaultSpend.picks(entries) else { throw Problem.solution }
            guard items.count == 1 + H * 5 + K else { throw Problem.shape }
            numbers = got.idx; pins = got.tags
        }
        let z = digests()
        for i in stride(from: H - 1, through: 0, by: -1) {
            var tag: Data?
            if i < K { tag = items[k]; k += 1 }
            let T = items[k], A = items[k + 1], sigma = items[k + 2], B = items[k + 3], idx = items[k + 4]
            k += 5
            guard numbers[i] >= 0, numbers[i] < 128, idx == (numbers[i] == 0 ? Data() : Data([UInt8(numbers[i])])) else { throw Problem.index(i) }
            guard Hash.hash160(sigma) == lock.commitments[sol[i].entry] else { throw Problem.opening(i) }
            if let tag { guard tag.count == 32, Hash.ripemd160(tag) == lock.commitments[pins[i]] else { throw Problem.tag(i) } }
            guard T.count == layout[i] else { throw Problem.length(i) }
            guard A.count == 33, B.count == 33,
                  VaultSpend.signatureHolds(sigma, pub: A, over: z[i]), VaultSpend.signatureHolds(T, pub: B, over: z[i]),
                  VaultSpend.signatureHolds(sigma, pub: B, over: z[i + 1]), VaultSpend.signatureHolds(T, pub: A, over: z[i + 1]) else { throw Problem.signature(i) }
        }
        guard VaultSpend.signatureHolds(items[0], pub: lock.pub, over: z[H]) else { throw Problem.cosignature }
        return transaction(items: items)
    }
}
