// AddressOnly.swift - a wallet that holds numbered addresses from the KEY
// instead of the account's xpub (5 Dec 2026; favilla-key-firmware
// docs/ADDRESS_ONLY_WALLET.md, issue #113).
//
// A batch gives away only its own addresses: nobody can work out the next
// address, or any public key, from it. A public key first appears when its
// coin is spent, and then it is on the chain anyway. An xpub is one key that
// makes every address: whoever breaks it has the whole account.
//
// The batch (FVAB v1), all integers little-endian:
//   "FVAB" | version 1 | network 0 | script 1 (P2WPKH at m/84'/0'/0') | 0
//   | master fingerprint 4 | segment count 1
//   per segment: chain 1 (0 receive, 1 change) | first index 4 | count 2
//                | count x 20 bytes: HASH160(pubkey), the witness program
// The KEY sends batch k as receive 100k..100k+99 and change 20k..20k+19.
import Foundation

public struct AddressSet: Equatable {
    public var fingerprint: Data                     // the KEY's master key fingerprint, 4 bytes
    public var receive: [UInt32: Data] = [:]         // index -> the 20-byte witness program
    public var change: [UInt32: Data] = [:]

    public static let receivePerBatch: UInt32 = 100, changePerBatch: UInt32 = 20
    /// Fewer unused addresses than this and the owner is asked for the next batch.
    public static let lowReceive = 20, lowChange = 5

    public enum Problem: Error, Equatable {
        case notABatch, version, network, script, cutShort, bytesLeftOver
        case otherKey                                // a batch from another KEY (another fingerprint)
        case conflict(change: Bool, index: UInt32)   // the same number with a different address
    }

    public init(fingerprint: Data) { self.fingerprint = fingerprint }

    /// Read a batch. Anything the format does not allow refuses the whole batch.
    public init(fvab raw: Data) throws {
        var r = ByteReader(Data(raw))
        guard r.take(4) == Data("FVAB".utf8) else { throw Problem.notABatch }
        guard let head = r.take(4), head.count == 4 else { throw Problem.cutShort }
        let h = [UInt8](head)
        guard h[0] == 1 else { throw Problem.version }
        guard h[1] == 0 else { throw Problem.network }
        guard h[2] == 1 else { throw Problem.script }
        guard let fp = r.take(4), fp.count == 4, let segments = r.le(1) else { throw Problem.cutShort }
        fingerprint = fp
        for _ in 0..<segments {
            guard let chain = r.le(1), let first = r.le(4), let count = r.le(2) else { throw Problem.cutShort }
            guard chain <= 1 else { throw Problem.notABatch }
            guard first + count <= 0x8000_0000 else { throw Problem.notABatch }
            for n in 0..<count {
                guard let program = r.take(20), program.count == 20 else { throw Problem.cutShort }
                let index = UInt32(first + n)
                let had = chain == 1 ? change[index] : receive[index]
                if let had, had != program { throw Problem.conflict(change: chain == 1, index: index) }
                if chain == 1 { change[index] = program } else { receive[index] = program }
            }
        }
        guard r.atEnd else { throw Problem.bytesLeftOver }
    }

    /// Take in a later batch from the same KEY. The same number with a different
    /// address refuses the whole batch: nothing is taken.
    public mutating func merge(_ other: AddressSet) throws {
        guard other.fingerprint == fingerprint else { throw Problem.otherKey }
        for (i, p) in other.receive { if let had = receive[i], had != p { throw Problem.conflict(change: false, index: i) } }
        for (i, p) in other.change { if let had = change[i], had != p { throw Problem.conflict(change: true, index: i) } }
        receive.merge(other.receive) { a, _ in a }
        change.merge(other.change) { a, _ in a }
    }

    public func program(change c: Bool, index: UInt32) -> Data? { c ? change[index] : receive[index] }

    /// The same content as one batch, in order, in runs of consecutive numbers: how the wallet keeps it.
    public var serialized: Data {
        var segments = [Data]()
        for (chain, table) in [(UInt8(0), receive), (UInt8(1), change)] {
            let sorted = table.keys.sorted()
            var k = 0
            while k < sorted.count {
                var end = k
                while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1, end + 1 - k < 0xFFFF { end += 1 }
                var s = Data([chain])
                s.appendLE(UInt64(sorted[k]), 4); s.appendLE(UInt64(end - k + 1), 2)
                for j in k...end { s.append(table[sorted[j]] ?? Data(count: 20)) }
                segments.append(s)
                k = end + 1
            }
        }
        var d = Data("FVAB".utf8) + Data([1, 0, 1, 0]) + fingerprint
        d.append(UInt8(min(segments.count, 255)))
        for s in segments.prefix(255) { d.append(s) }
        return d
    }

    /// The batch to ask the KEY for next: the first one this wallet does not hold whole.
    public var nextBatch: UInt32 {
        var k: UInt32 = 0
        while k < 10_000_000, receive[k * AddressSet.receivePerBatch] != nil, receive[k * AddressSet.receivePerBatch + AddressSet.receivePerBatch - 1] != nil,
              change[k * AddressSet.changePerBatch] != nil, change[k * AddressSet.changePerBatch + AddressSet.changePerBatch - 1] != nil { k += 1 }
        return k
    }

    /// Addresses held from this number on, with no gap: the ones still to hand out.
    public func unused(change c: Bool, from next: UInt32) -> Int {
        let table = c ? change : receive
        var n = 0, i = next
        while table[i] != nil { n += 1; i += 1 }
        return n
    }
}

public extension PSBT {
    /// The KEY's own pointer to an address it should derive itself, for a wallet
    /// with no public keys to put in a BIP32_DERIVATION record: the proprietary
    /// key FC 07 "FAVILLA" 01, value fingerprint | chain u32 LE | index u32 LE.
    /// The KEY signs only if the key it derives there hashes to the script spent.
    static let hintKey = Data([0xFC, 0x07]) + Data("FAVILLA".utf8) + Data([0x01])

    static func hintValue(fingerprint: Data, change: Bool, index: UInt32) -> Data {
        var v = Data(fingerprint)
        v.appendLE(change ? 1 : 0, 4); v.appendLE(UInt64(index), 4)
        return v
    }
}

public extension PSBT.Input {
    /// One hint at most: a second on the same input makes the KEY refuse the PSBT.
    var hint: Data? {
        get { unknown.first { $0.0 == PSBT.hintKey }?.1 }
        set { unknown.removeAll { $0.0 == PSBT.hintKey }; if let v = newValue { unknown.append((PSBT.hintKey, v)) } }
    }
}

public extension PSBT.Output {
    var hint: Data? {
        get { unknown.first { $0.0 == PSBT.hintKey }?.1 }
        set { unknown.removeAll { $0.0 == PSBT.hintKey }; if let v = newValue { unknown.append((PSBT.hintKey, v)) } }
    }
}
