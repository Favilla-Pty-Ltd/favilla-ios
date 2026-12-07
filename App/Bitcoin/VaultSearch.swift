// VaultSearch.swift - the search that opens a quantum-safe vault (6 Dec 2026, firmware issue #115 item 5).
//
// A vault spend is found by trying locktimes (and, outside them, sequence numbers) until nine of the vault's
// secrets line up: about 2^31.8 tries at level 80, far too many for the processor. The graphics chip runs
// the sieve (VaultKernel in the core says exactly what it computes, and the core's Linux tests check those
// sums); the processor then runs the exact test on the few locktimes that come through. Nothing the sieve
// says is trusted: a spend is only ever built from VaultSpend.solve.
//
// Before a search the kernel is run against the processor's own sums on a short stretch of the public test
// vault. If they differ on this iPhone, the search is not started.
import Foundation
import Metal

final class VaultSieve {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    static let maxHits = 1 << 16

    /// Why the last attempt to set the chip up failed, in the system's own words (kept for the page and the log).
    static var lastProblem = ""

    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else {
            VaultSieve.lastProblem = "no graphics device"; Bunker.log("vault search: no graphics device"); return nil
        }
        do {
            let lib = try d.makeLibrary(source: VaultSieve.source, options: nil)
            guard let f = lib.makeFunction(name: "sieve") else {
                VaultSieve.lastProblem = "the kernel has no function named sieve"; Bunker.log("vault search: " + VaultSieve.lastProblem); return nil
            }
            pipeline = try d.makeComputePipelineState(function: f)
        } catch {
            // Never dropped silently: a kernel that does not compile is a fault in the app, and the owner needs the words to report it.
            VaultSieve.lastProblem = String("\(error)".prefix(600))
            Bunker.log("vault search: the kernel did not compile on \(d.name): " + VaultSieve.lastProblem)
            return nil
        }
        device = d; queue = q
    }

    var name: String { device.name }

    /// The locktimes among `count` from `base` that come through the sieve, or nil if the chip did not finish.
    func run(_ k: VaultKernel, base: UInt32, count: Int) -> [UInt32]? {
        var p = [UInt32]()
        for h in [k.z1, k.z0] { p += h.mid; p += h.block; p.append(h.blocks); p.append(h.offset) }
        p += [base, UInt32(count), k.shift, UInt32(k.tableHi.count), UInt32(VaultSieve.maxHits)]
        guard p.count == 89, !k.tableHi.isEmpty, k.tableHi.count == k.tableLo.count,
              let params = device.makeBuffer(bytes: p, length: p.count * 4, options: .storageModeShared),
              let hi = device.makeBuffer(bytes: k.tableHi, length: k.tableHi.count * 4, options: .storageModeShared),
              let lo = device.makeBuffer(bytes: k.tableLo, length: k.tableLo.count * 4, options: .storageModeShared),
              let counter = device.makeBuffer(length: 4, options: .storageModeShared),
              let hits = device.makeBuffer(length: VaultSieve.maxHits * 4, options: .storageModeShared),
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }
        counter.contents().storeBytes(of: 0, as: UInt32.self)
        enc.setComputePipelineState(pipeline)
        enc.setBuffer(params, offset: 0, index: 0); enc.setBuffer(hi, offset: 0, index: 1); enc.setBuffer(lo, offset: 0, index: 2)
        enc.setBuffer(counter, offset: 0, index: 3); enc.setBuffer(hits, offset: 0, index: 4)
        let w = max(1, pipeline.maxTotalThreadsPerThreadgroup)
        enc.dispatchThreadgroups(MTLSize(width: (count + w - 1) / w, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit(); cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }
        let n = Int(counter.contents().load(as: UInt32.self))
        if n > VaultSieve.maxHits {
            // More than the list holds (only at the test level): the two halves in turn.
            guard count > 1, let a = run(k, base: base, count: count / 2), let b = run(k, base: base + UInt32(count / 2), count: count - count / 2) else { return nil }
            return a + b
        }
        let ptr = hits.contents().bindMemory(to: UInt32.self, capacity: VaultSieve.maxHits)
        return Array(UnsafeBufferPointer(start: ptr, count: n)).sorted()
    }

    /// The same sieve on the processor: the check for `run`, and what a machine with no graphics chip uses for the test level.
    static func slow(_ k: VaultKernel, base: UInt32, count: Int) -> [UInt32] {
        (0..<UInt32(count)).compactMap { k.passes(base + $0) ? base + $0 : nil }
    }

    /// The Metal source. It is VaultKernel.passes, step for step (the core's comments say why each step is sound).
    /// Buffer 0: z1's midstate (8), last blocks (32), block count, locktime offset; the same for z0; base, count,
    /// shift, table length, the hit list's size.
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct State { uint s[8]; };
    struct Block { uint w[16]; };

    constant uint K[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2 };

    static inline uint rotr(uint x, uint n) { return (x >> n) | (x << (32u - n)); }

    static State compress(State st, Block b) {
        uint a = st.s[0], bb = st.s[1], c = st.s[2], d = st.s[3], e = st.s[4], f = st.s[5], g = st.s[6], h = st.s[7];
        for (uint i = 0; i < 64; i++) {
            uint wi;
            if (i < 16) { wi = b.w[i]; }
            else {
                uint w15 = b.w[(i + 1) & 15], w2 = b.w[(i + 14) & 15];
                uint s0 = rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3);
                uint s1 = rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10);
                wi = b.w[i & 15] + s0 + b.w[(i + 9) & 15] + s1;
                b.w[i & 15] = wi;
            }
            uint t1 = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + wi;
            uint t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & bb) ^ (a & c) ^ (bb & c));
            h = g; g = f; f = e; e = d + t1; d = c; c = bb; bb = a; a = t1 + t2;
        }
        st.s[0] += a; st.s[1] += bb; st.s[2] += c; st.s[3] += d; st.s[4] += e; st.s[5] += f; st.s[6] += g; st.s[7] += h;
        return st;
    }

    kernel void sieve(const device uint *p [[buffer(0)]], const device uint *tabHi [[buffer(1)]], const device uint *tabLo [[buffer(2)]],
                      device atomic_uint *counter [[buffer(3)]], device uint *hits [[buffer(4)]], uint gid [[thread_position_in_grid]]) {
        uint count = p[85];
        if (gid >= count) return;
        uint lt = p[84] + gid;
        State z[2];
        for (uint side = 0; side < 2; side++) {
            uint o = side * 42;
            State st;
            for (uint i = 0; i < 8; i++) st.s[i] = p[o + i];
            uint blk[32];
            for (uint i = 0; i < 32; i++) blk[i] = p[o + 8 + i];
            uint off = p[o + 41];
            for (uint k = 0; k < 4; k++) {
                uint pos = off + k;
                blk[pos >> 2] |= ((lt >> (8u * k)) & 0xffu) << (24u - 8u * (pos & 3u));
            }
            Block b1, b2;
            for (uint i = 0; i < 16; i++) { b1.w[i] = blk[i]; b2.w[i] = blk[16 + i]; }
            st = compress(st, b1);
            if (p[o + 40] == 2u) st = compress(st, b2);
            Block c;
            for (uint i = 0; i < 8; i++) c.w[i] = st.s[i];
            c.w[8] = 0x80000000u;
            for (uint i = 9; i < 15; i++) c.w[i] = 0u;
            c.w[15] = 256u;
            State iv;
            iv.s[0] = 0x6a09e667u; iv.s[1] = 0xbb67ae85u; iv.s[2] = 0x3c6ef372u; iv.s[3] = 0xa54ff53au;
            iv.s[4] = 0x510e527fu; iv.s[5] = 0x9b05688cu; iv.s[6] = 0x1f83d9abu; iv.s[7] = 0x5be0cd19u;
            z[side] = compress(iv, c);
        }
        // z[1] - z[0] over 256 bits; the top 65 bits are kept
        uint borrow = 0u, df0 = 0u, df1 = 0u, df2 = 0u;
        for (int i = 7; i >= 0; i--) {
            uint x = z[1].s[i], y = z[0].s[i];
            uint d1 = x - y;
            uint d2 = d1 - borrow;
            borrow = (x < y || d1 < borrow) ? 1u : 0u;
            if (i == 0) df0 = d2; else if (i == 1) df1 = d2; else if (i == 2) df2 = d2;
        }
        uint dHi = (df0 << 1) | (df1 >> 31), dLo = (df1 << 1) | (df2 >> 31);
        // x = -d - 2^shift, 64 bits as hi:lo
        uint shift = p[86], n = p[87];
        uint nLo = ~dLo + 1u;
        uint nHi = ~dHi + (nLo == 0u ? 1u : 0u);
        uint sHi = shift >= 32u ? (1u << (shift - 32u)) : 0u;
        uint sLo = shift >= 32u ? 0u : (1u << shift);
        uint xLo = nLo - sLo;
        uint xHi = nHi - sHi - (nLo < sLo ? 1u : 0u);
        uint lo = 0u, hi = n;
        while (lo < hi) {
            uint mid = (lo + hi) >> 1;
            uint vH = tabHi[mid], vL = tabLo[mid];
            if (vH < xHi || (vH == xHi && vL < xLo)) lo = mid + 1u; else hi = mid;
        }
        uint at = lo == n ? 0u : lo;
        uint vH = tabHi[at], vL = tabLo[at];
        uint eLo = vL - xLo;
        uint eHi = vH - xHi - (vL < xLo ? 1u : 0u);
        uint t = shift + 1u;
        uint tHi = t >= 32u ? (1u << (t - 32u)) : 0u;
        uint tLo = t >= 32u ? 0u : (1u << t);
        if (eHi < tHi || (eHi == tHi && eLo < tLo)) {
            uint k = atomic_fetch_add_explicit(counter, 1u, memory_order_relaxed);
            if (k < p[88]) hits[k] = lt;
        }
    }
    """
}

/// One search, off the main thread. `progress` is told the tries so far and the rate; `cancelled` is asked between batches.
enum VaultSearch {
    struct Found { var spend: VaultSpend; var picks: [VaultSpend.Pick]; var tries: UInt64; var seconds: Double; var chip: String }
    enum Failure: Error { case noChip, selfTest(String), chipStopped, cancelled, nothing }

    static let testLocktime: UInt32 = 500097075      // the vector's answer, at sequence 1

    /// The public test vault's spend (the KEY's vector): what the kernel is checked against before a real search.
    static func testSpend() -> VaultSpend? {
        guard let lock = Descriptor(parse: BitcoinDemo.vault)?.vault, let prev = Data(hex: "27cd929c7aecc9ee713f5f0f2d756fedd68c2f8833335efb597ac69f65096cd5"),
              let a = Data(hex: "00149350872d712a127c494d7dc35e46b0bc9e62e288"), let b = Data(hex: "001412ea12eace7d655f471ce55e34f89b1b77a3d9d0") else { return nil }
        return VaultSpend(lock: lock, prev: prev, vout: 1, amount: 100_000, outputs: [TxOut(value: 60_000, script: a), TxOut(value: 38_940, script: b)])
    }

    /// The chip's sieve against the processor's on 8,192 locktimes of the test vault around its known answer.
    static func selfTest(_ sieve: VaultSieve) -> String? {
        guard let s = testSpend() else { return "the test vault did not load" }
        let k = s.kernel, base: UInt32 = VaultSearch.testLocktime - 4_000, count = 8_192
        guard let fast = sieve.run(k, base: base, count: count) else { return "the graphics chip did not finish" }
        let slow = VaultSieve.slow(k, base: base, count: count)
        if fast != slow { return "the graphics chip and the processor disagree (\(fast.count) against \(slow.count))" }
        if !fast.contains(VaultSearch.testLocktime) { return "the known answer did not come through" }
        return nil
    }

    /// Where a search has got to: the sequence number, how far through its locktimes, and the tries so far.
    /// Kept with the wallet so a long search (level 88 is most of a day) carries on after an interruption.
    struct Place: Codable, Equatable { var sequence: UInt32 = 1; var offset: UInt32 = 0; var tries: UInt64 = 0 }

    /// How many tries a second this iPhone's chip does on this spend (after the check against the processor).
    static func measure(_ spend: VaultSpend) throws -> Double {
        guard let sieve = VaultSieve() else { throw Failure.noChip }
        if let wrong = selfTest(sieve) { throw Failure.selfTest(wrong) }
        var s = spend; s.sequence = VaultSpend.noRelative | 1
        let k = s.kernel
        guard sieve.run(k, base: VaultSpend.locktimeStart, count: 1 << 18) != nil else { throw Failure.chipStopped }     // the first run pays for setting up
        let n = 1 << 23, t0 = Date()
        guard sieve.run(k, base: VaultSpend.locktimeStart, count: n) != nil else { throw Failure.chipStopped }
        return Double(n) / max(0.0005, Date().timeIntervalSince(t0))
    }

    /// `progress` is told the place reached and the rate of this run; `cancelled` is asked between batches.
    static func run(_ start: VaultSpend, from: Place = Place(), allowSlow: Bool = false, progress: @escaping (Place, Double) -> Void, cancelled: @escaping () -> Bool) throws -> Found {
        let sieve = VaultSieve()
        if sieve == nil && !allowSlow { throw Failure.noChip }
        if let sieve, let wrong = selfTest(sieve) { throw Failure.selfTest(wrong) }
        let began = Date()
        var tries: UInt64 = from.tries
        var batch = 1 << 20
        var s = start
        for sq in max(1, from.sequence)..<(1 << 31) {
            s.sequence = VaultSpend.noRelative | sq
            let k = s.kernel
            var at: UInt32 = sq == from.sequence ? min(from.offset, VaultSpend.locktimeCount) : 0
            while at < VaultSpend.locktimeCount {
                if cancelled() { throw Failure.cancelled }
                let n = min(batch, Int(VaultSpend.locktimeCount - at))
                let t0 = Date()
                let base = VaultSpend.locktimeStart + at
                let hits: [UInt32]
                if let sieve { guard let h = sieve.run(k, base: base, count: n) else { throw Failure.chipStopped }; hits = h }
                else { hits = VaultSieve.slow(k, base: base, count: min(n, 1 << 14)) }
                let done = sieve == nil ? min(n, 1 << 14) : n
                for lt in hits {
                    s.locktime = lt
                    if let picks = s.solve() {
                        let total = tries + UInt64(lt - base) + 1
                        return Found(spend: s, picks: picks, tries: total, seconds: Date().timeIntervalSince(began), chip: sieve?.name ?? "processor")
                    }
                }
                tries += UInt64(done); at += UInt32(done)
                let took = Date().timeIntervalSince(t0)
                // Aim for about a third of a second a batch, so cancel and the progress line stay quick.
                if sieve != nil { if took < 0.2 && batch < (1 << 24) { batch *= 2 } else if took > 0.6 && batch > (1 << 16) { batch /= 2 } }
                progress(Place(sequence: sq, offset: at, tries: tries), Double(tries - from.tries) / max(0.001, Date().timeIntervalSince(began)))
            }
        }
        throw Failure.nothing
    }
}
