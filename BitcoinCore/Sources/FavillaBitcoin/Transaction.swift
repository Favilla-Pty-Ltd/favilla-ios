// Transaction.swift - a Bitcoin transaction: reading one (from a server or a
// PSBT), writing one (to sign and to broadcast), its id and its size.
import Foundation

struct ByteReader {
    let b: [UInt8]
    var pos = 0
    init(_ d: Data) { b = [UInt8](d) }
    var atEnd: Bool { pos >= b.count }
    mutating func take(_ n: Int) -> Data? {
        guard n >= 0, pos + n <= b.count else { return nil }
        defer { pos += n }
        return Data(b[pos..<pos + n])
    }
    mutating func u8() -> UInt8? { take(1)?.first }
    mutating func le(_ n: Int) -> UInt64? {
        guard let d = take(n) else { return nil }
        return d.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    mutating func varint() -> UInt64? {
        guard let f = u8() else { return nil }
        switch f { case 0xFD: return le(2); case 0xFE: return le(4); case 0xFF: return le(8); default: return UInt64(f) }
    }
    mutating func varbytes() -> Data? {
        guard let n = varint(), n <= UInt64(b.count - pos) else { return nil }
        return take(Int(n))
    }
}

extension Data {
    mutating func appendLE(_ v: UInt64, _ n: Int) { for i in 0..<n { append(UInt8((v >> (8 * UInt64(i))) & 0xFF)) } }
    mutating func appendVarint(_ v: UInt64) {
        if v < 0xFD { append(UInt8(v)) }
        else if v <= 0xFFFF { append(0xFD); appendLE(v, 2) }
        else if v <= 0xFFFF_FFFF { append(0xFE); appendLE(v, 4) }
        else { append(0xFF); appendLE(v, 8) }
    }
    mutating func appendVarbytes(_ d: Data) { appendVarint(UInt64(d.count)); append(d) }
}

public struct TxIn: Equatable {
    public var prevTxid: Data        // as on the wire (the reverse of the hex people read)
    public var vout: UInt32
    public var scriptSig = Data()
    public var sequence: UInt32 = 0xFFFF_FFFD      // signals replace-by-fee, as Sparrow does
    public var witness: [Data] = []
    public init(prevTxid: Data, vout: UInt32, sequence: UInt32 = 0xFFFF_FFFD) { self.prevTxid = prevTxid; self.vout = vout; self.sequence = sequence }
    /// The id as people read it.
    public var prevTxidHex: String { Data(prevTxid.reversed()).hex }
}

public struct TxOut: Equatable {
    public var value: UInt64
    public var script: Data
    public init(value: UInt64, script: Data) { self.value = value; self.script = script }
    var serialized: Data { var d = Data(); d.appendLE(value, 8); d.appendVarbytes(script); return d }
}

public struct Transaction: Equatable {
    public var version: UInt32 = 2
    public var inputs: [TxIn] = []
    public var outputs: [TxOut] = []
    public var locktime: UInt32 = 0
    public init() {}

    public var hasWitness: Bool { inputs.contains { !$0.witness.isEmpty } }

    public func serialized(witness: Bool = true) -> Data {
        let w = witness && hasWitness
        var d = Data()
        d.appendLE(UInt64(version), 4)
        if w { d.append(contentsOf: [0x00, 0x01]) }
        d.appendVarint(UInt64(inputs.count))
        for i in inputs { d.append(i.prevTxid); d.appendLE(UInt64(i.vout), 4); d.appendVarbytes(i.scriptSig); d.appendLE(UInt64(i.sequence), 4) }
        d.appendVarint(UInt64(outputs.count))
        for o in outputs { d.append(o.serialized) }
        if w { for i in inputs { d.appendVarint(UInt64(i.witness.count)); for item in i.witness { d.appendVarbytes(item) } } }
        d.appendLE(UInt64(locktime), 4)
        return d
    }

    /// The id as people read it (hex, reversed).
    public var txid: String { Data(Hash.sha256d(serialized(witness: false)).reversed()).hex }
    /// The id as it sits in another transaction's input.
    public var txidWire: Data { Hash.sha256d(serialized(witness: false)) }

    public var weight: Int { serialized(witness: false).count * 3 + serialized(witness: true).count }
    public var vsize: Int { (weight + 3) / 4 }

    public init?(_ raw: Data) {
        var r = ByteReader(raw)
        guard let v = r.le(4) else { return nil }
        version = UInt32(v)
        var segwit = false
        if r.pos + 2 <= r.b.count, r.b[r.pos] == 0x00, r.b[r.pos + 1] == 0x01 { segwit = true; r.pos += 2 }
        guard let nin = r.varint(), nin <= 100_000 else { return nil }
        for _ in 0..<nin {
            guard let id = r.take(32), let vo = r.le(4), let ss = r.varbytes(), let sq = r.le(4) else { return nil }
            var i = TxIn(prevTxid: id, vout: UInt32(vo), sequence: UInt32(sq)); i.scriptSig = ss
            inputs.append(i)
        }
        guard let nout = r.varint(), nout <= 100_000 else { return nil }
        for _ in 0..<nout {
            guard let val = r.le(8), let sc = r.varbytes() else { return nil }
            outputs.append(TxOut(value: val, script: sc))
        }
        if segwit {
            for k in 0..<inputs.count {
                guard let n = r.varint(), n <= 10_000 else { return nil }
                for _ in 0..<n { guard let item = r.varbytes() else { return nil }; inputs[k].witness.append(item) }
            }
        }
        guard let lt = r.le(4), r.atEnd else { return nil }
        locktime = UInt32(lt)
    }

    /// The hash a segwit v0 input's signature covers (BIP-143), for SIGHASH_ALL.
    public func sighashV0(input k: Int, scriptCode: Data, value: UInt64) -> Data {
        var prevouts = Data(), seqs = Data(), outs = Data()
        for i in inputs { prevouts.append(i.prevTxid); prevouts.appendLE(UInt64(i.vout), 4); seqs.appendLE(UInt64(i.sequence), 4) }
        for o in outputs { outs.append(o.serialized) }
        var d = Data()
        d.appendLE(UInt64(version), 4)
        d.append(Hash.sha256d(prevouts)); d.append(Hash.sha256d(seqs))
        d.append(inputs[k].prevTxid); d.appendLE(UInt64(inputs[k].vout), 4)
        d.appendVarbytes(scriptCode)
        d.appendLE(value, 8); d.appendLE(UInt64(inputs[k].sequence), 4)
        d.append(Hash.sha256d(outs))
        d.appendLE(UInt64(locktime), 4); d.appendLE(1, 4)
        return Hash.sha256d(d)
    }
}
