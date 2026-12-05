// PSBT.swift - a Partially Signed Bitcoin Transaction (BIP-174, version 0):
// what the wallet hands the KEY to sign and what comes back. The wallet makes
// it, merges what each signer returns, checks every signature, and finishes it
// into a transaction to broadcast.
//
// What the Favilla KEY needs in it (favilla-key-firmware src/psbt.h): each
// input's witness UTXO, its BIP-32 derivations (one per cosigner), the witness
// script for multisig, and the previous transaction when there is room, which
// lets the KEY prove the amount it shows. At most 8 inputs and 8 outputs.
import Foundation

public struct PSBT: Equatable {
    public struct Derivation: Equatable { public var pub: Data; public var fingerprint: Data; public var path: [UInt32] }

    public struct Input: Equatable {
        public var witnessUtxo: TxOut?
        public var previousTx: Data?
        public var witnessScript: Data?
        public var derivations: [Derivation] = []
        public var partialSigs: [(pub: Data, sig: Data)] = []      // sig = DER plus the sighash byte
        public var finalWitness: [Data]?
        var unknown: [(Data, Data)] = []
        public static func == (a: Input, b: Input) -> Bool { a.serialized == b.serialized }
    }

    public struct Output: Equatable {
        public var witnessScript: Data?
        public var derivations: [Derivation] = []
        var unknown: [(Data, Data)] = []
        public static func == (a: Output, b: Output) -> Bool { a.serialized == b.serialized }
    }

    public var tx: BitcoinTx            // unsigned: no scriptSigs, no witnesses
    public var inputs: [Input]
    public var outputs: [Output]
    var globalUnknown: [(Data, Data)] = []

    public static let limitInputs = 8, limitOutputs = 8

    public static func == (a: PSBT, b: PSBT) -> Bool { a.serialized == b.serialized }

    public init(tx: BitcoinTx) {
        var t = tx
        for i in 0..<t.inputs.count { t.inputs[i].scriptSig = Data(); t.inputs[i].witness = [] }
        self.tx = t
        inputs = Array(repeating: Input(), count: t.inputs.count)
        outputs = Array(repeating: Output(), count: t.outputs.count)
    }

    // MARK: Writing

    static func pair(_ key: Data, _ value: Data) -> Data { var d = Data(); d.appendVarbytes(key); d.appendVarbytes(value); return d }
    static func derivationValue(_ d: Derivation) -> Data { var v = d.fingerprint; for p in d.path { v.appendLE(UInt64(p), 4) }; return v }
    static func witnessStack(_ w: [Data]) -> Data { var d = Data(); d.appendVarint(UInt64(w.count)); for i in w { d.appendVarbytes(i) }; return d }

    public var serialized: Data {
        var d = Data([0x70, 0x73, 0x62, 0x74, 0xFF])
        d.append(PSBT.pair(Data([0x00]), tx.serialized(witness: false)))
        for (k, v) in globalUnknown { d.append(PSBT.pair(k, v)) }
        d.append(0x00)
        for i in inputs { d.append(i.serialized) }
        for o in outputs { d.append(o.serialized) }
        return d
    }
    public var base64: String { serialized.base64EncodedString() }
}

extension PSBT.Input {
    var serialized: Data {
        var d = Data()
        if let p = previousTx { d.append(PSBT.pair(Data([0x00]), p)) }
        if let u = witnessUtxo { d.append(PSBT.pair(Data([0x01]), u.serialized)) }
        for s in partialSigs.sorted(by: { $0.pub.lexicographicallyPrecedes($1.pub) }) { d.append(PSBT.pair(Data([0x02]) + s.pub, s.sig)) }
        if let w = witnessScript { d.append(PSBT.pair(Data([0x05]), w)) }
        for x in derivations.sorted(by: { $0.pub.lexicographicallyPrecedes($1.pub) }) { d.append(PSBT.pair(Data([0x06]) + x.pub, PSBT.derivationValue(x))) }
        if let f = finalWitness { d.append(PSBT.pair(Data([0x08]), PSBT.witnessStack(f))) }
        for (k, v) in unknown { d.append(PSBT.pair(k, v)) }
        d.append(0x00)
        return d
    }
}

extension PSBT.Output {
    var serialized: Data {
        var d = Data()
        if let w = witnessScript { d.append(PSBT.pair(Data([0x01]), w)) }
        for x in derivations.sorted(by: { $0.pub.lexicographicallyPrecedes($1.pub) }) { d.append(PSBT.pair(Data([0x02]) + x.pub, PSBT.derivationValue(x))) }
        for (k, v) in unknown { d.append(PSBT.pair(k, v)) }
        d.append(0x00)
        return d
    }
}

public extension PSBT {
    // MARK: Reading

    private static func map(_ r: inout ByteReader) -> [(Data, Data)]? {
        var out = [(Data, Data)]()
        while true {
            guard let klen = r.varint() else { return nil }
            if klen == 0 { return out }
            guard klen <= UInt64(r.b.count - r.pos), let k = r.take(Int(klen)), let v = r.varbytes() else { return nil }
            out.append((k, v))
        }
    }

    private static func derivation(_ key: Data, _ value: Data) -> Derivation? {
        guard key.count == 34, value.count >= 4, value.count % 4 == 0 else { return nil }
        var r = ByteReader(Data(value.dropFirst(4)))
        var path = [UInt32]()
        while !r.atEnd { guard let v = r.le(4) else { return nil }; path.append(UInt32(v)) }
        return Derivation(pub: Data(key.dropFirst()), fingerprint: Data(value.prefix(4)), path: path)
    }

    init?(_ raw: Data) {
        var r = ByteReader(raw)
        guard r.take(5) == Data([0x70, 0x73, 0x62, 0x74, 0xFF]), let g = PSBT.map(&r) else { return nil }
        var t: BitcoinTx?
        var gu = [(Data, Data)]()
        for (k, v) in g { if k == Data([0x00]) { t = BitcoinTx(v) } else { gu.append((k, v)) } }
        guard let utx = t, !utx.inputs.isEmpty, utx.inputs.allSatisfy({ $0.scriptSig.isEmpty }) else { return nil }
        tx = utx; globalUnknown = gu; inputs = []; outputs = []
        for _ in utx.inputs {
            guard let m = PSBT.map(&r) else { return nil }
            var i = Input()
            for (k, v) in m {
                switch k[k.startIndex] {
                case 0x00 where k.count == 1: i.previousTx = v
                case 0x01 where k.count == 1:
                    var vr = ByteReader(v)
                    guard let val = vr.le(8), let sc = vr.varbytes(), vr.atEnd else { return nil }
                    i.witnessUtxo = TxOut(value: val, script: sc)
                case 0x02 where k.count == 34: i.partialSigs.append((pub: Data(k.dropFirst()), sig: v))
                case 0x05 where k.count == 1: i.witnessScript = v
                case 0x06: guard let d = PSBT.derivation(k, v) else { return nil }; i.derivations.append(d)
                case 0x08 where k.count == 1:
                    var vr = ByteReader(v)
                    guard let n = vr.varint(), n <= 1000 else { return nil }
                    var w = [Data]()
                    for _ in 0..<n { guard let item = vr.varbytes() else { return nil }; w.append(item) }
                    i.finalWitness = w
                default: i.unknown.append((k, v))
                }
            }
            inputs.append(i)
        }
        for _ in utx.outputs {
            guard let m = PSBT.map(&r) else { return nil }
            var o = Output()
            for (k, v) in m {
                switch k[k.startIndex] {
                case 0x01 where k.count == 1: o.witnessScript = v
                case 0x02: guard let d = PSBT.derivation(k, v) else { return nil }; o.derivations.append(d)
                default: o.unknown.append((k, v))
                }
            }
            outputs.append(o)
        }
        guard r.atEnd else { return nil }
    }

    init?(base64 s: String) {
        guard let d = Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(d)
    }

    // MARK: Signatures

    /// What input `k` spends, proven from the previous transaction when it is there.
    func spent(_ k: Int) -> TxOut? {
        if let raw = inputs[k].previousTx, let prev = BitcoinTx(raw), prev.txidWire == tx.inputs[k].prevTxid, Int(tx.inputs[k].vout) < prev.outputs.count {
            return prev.outputs[Int(tx.inputs[k].vout)]
        }
        return inputs[k].witnessUtxo
    }

    /// The script a segwit v0 input's signatures commit to, and what kind of input it is.
    private func scriptCode(_ k: Int) -> (code: Data, multisig: Bool)? {
        guard let spk = spent(k)?.script else { return nil }
        let b = [UInt8](spk)
        if b.count == 22, b[0] == 0, b[1] == 20 { return (Data([0x76, 0xA9, 0x14]) + Data(b[2...]) + Data([0x88, 0xAC]), false) }
        if b.count == 34, b[0] == 0, b[1] == 32, let ws = inputs[k].witnessScript, Hash.sha256(ws) == Data(b[2...]) { return (ws, true) }
        return nil
    }

    /// True when `sig` (DER plus the SIGHASH_ALL byte) is this key's signature for input `k`.
    func verifies(input k: Int, pub: Data, sig: Data) -> Bool {
        guard let sc = scriptCode(k), let value = spent(k)?.value, sig.last == 0x01, let (r, s) = Secp256k1.parseDER(Data(sig.dropLast())) else { return false }
        return Secp256k1.verify(pub: pub, hash: tx.sighashV0(input: k, scriptCode: sc.code, value: value), r: r, s: s)
    }

    /// The public keys of a multisig witness script, in script order, and how many must sign.
    static func multisigKeys(_ ws: Data) -> (m: Int, keys: [Data])? {
        let b = [UInt8](ws)
        guard b.count >= 37, b.last == 0xAE, (0x51...0x60).contains(b[0]) else { return nil }
        var keys = [Data](), p = 1
        while p < b.count - 2 { guard b[p] == 33, p + 34 <= b.count - 2 else { return nil }; keys.append(Data(b[p + 1..<p + 34])); p += 34 }
        let n = Int(b[b.count - 2]) - 0x50, m = Int(b[0]) - 0x50
        return n == keys.count && m >= 1 && m <= n ? (m, keys) : nil
    }

    enum MergeProblem: Error, Equatable { case differentTransaction, badSignature(input: Int) }

    /// Take the signatures a signer returned. It must be the same transaction (same
    /// inputs and outputs, to the byte), and every signature in it must verify, or
    /// nothing is taken. Returns how many new signatures came in.
    @discardableResult
    mutating func merge(_ signed: PSBT) throws -> Int {
        guard signed.tx.serialized(witness: false) == tx.serialized(witness: false), signed.inputs.count == inputs.count else { throw MergeProblem.differentTransaction }
        var add = [(Int, Data, Data)]()
        for k in 0..<inputs.count {
            var sigs = signed.inputs[k].partialSigs
            // A finalized single-sig input (the KEY finalizes on the device): its witness is [signature, public key].
            if let w = signed.inputs[k].finalWitness, w.count == 2, w[1].count == 33 { sigs.append((pub: w[1], sig: w[0])) }
            // A finalized multisig input: [empty, signatures..., witness script]; match each signature to its key.
            if let w = signed.inputs[k].finalWitness, w.count >= 3, let ws = inputs[k].witnessScript, w.last == ws, let ms = PSBT.multisigKeys(ws) {
                for s in w.dropFirst().dropLast() { if let key = ms.keys.first(where: { verifies(input: k, pub: $0, sig: s) }) { sigs.append((pub: key, sig: s)) } }
            }
            for s in sigs where !inputs[k].partialSigs.contains(where: { $0.pub == s.pub }) {
                // A single-key input: the key must be the one the address is made from. (An address-only
                // wallet first learns the key here, so this is its only check of whose key it is.)
                if let spk = spent(k)?.script, spk.count == 22, spk.first == 0x00, Hash.hash160(s.pub) != Data(spk.dropFirst(2)) { throw MergeProblem.badSignature(input: k) }
                guard verifies(input: k, pub: s.pub, sig: s.sig) else { throw MergeProblem.badSignature(input: k) }
                add.append((k, s.pub, s.sig))
            }
        }
        for (k, pub, sig) in add where !inputs[k].partialSigs.contains(where: { $0.pub == pub }) { inputs[k].partialSigs.append((pub: pub, sig: sig)) }
        return add.count
    }

    /// Signatures in hand and signatures needed, for input `k`.
    func signatureCount(_ k: Int) -> (have: Int, need: Int) {
        guard let sc = scriptCode(k) else { return (0, 1) }
        if sc.multisig, let ms = PSBT.multisigKeys(sc.code) { return (inputs[k].partialSigs.filter { s in ms.keys.contains(s.pub) }.count, ms.m) }
        return (inputs[k].partialSigs.isEmpty ? 0 : 1, 1)
    }

    var isFullySigned: Bool { (0..<inputs.count).allSatisfy { let c = signatureCount($0); return c.have >= c.need } }

    /// The finished transaction, ready to broadcast; nil until every input has the signatures it needs.
    func finalized() -> BitcoinTx? {
        var t = tx
        for k in 0..<inputs.count {
            guard let sc = scriptCode(k) else { return nil }
            if sc.multisig {
                guard let ms = PSBT.multisigKeys(sc.code) else { return nil }
                let sigs = ms.keys.compactMap { key in inputs[k].partialSigs.first(where: { $0.pub == key })?.sig }
                guard sigs.count >= ms.m else { return nil }
                t.inputs[k].witness = [Data()] + Array(sigs.prefix(ms.m)) + [sc.code]
            } else {
                guard let s = inputs[k].partialSigs.first, Hash.hash160(s.pub) == Data(sc.code[sc.code.startIndex + 3..<sc.code.startIndex + 23]) else { return nil }
                t.inputs[k].witness = [s.sig, s.pub]
            }
        }
        return t
    }
}
