// Descriptor.swift - what a wallet is, written as an output descriptor:
// wpkh([fp/84h/0h/0h]xpub/<0;1>/*) for the KEY's single-sig wallet and
// wsh(sortedmulti(m,[fp/48h/0h/0h/2h]xpub/<0;1>/*,...)) for multisig, the two
// shapes the Favilla KEY signs for. Addresses and scripts are derived from it.
import Foundation

public struct DescriptorKey: Equatable {
    public var fingerprint: Data     // the master key's fingerprint, 4 bytes
    public var path: [UInt32]        // from the master key to this account key
    public var key: HDKey

    public init(fingerprint: Data, path: [UInt32], key: HDKey) { self.fingerprint = fingerprint; self.path = path; self.key = key }

    /// [fp/84h/0h/0h]xpub... (no children part).
    public var text: String {
        let o = path.isEmpty ? fingerprint.hex : fingerprint.hex + "/" + BIP32Path.text(path)
        return "[\(o)]\(key.base58)"
    }

    /// "[fp/path]xpub", with or without a children part after it; a bare xpub has no origin (fingerprint 00000000).
    public init?(parse s: String) {
        var t = s.trimmingCharacters(in: .whitespaces)
        var fp = Data([0, 0, 0, 0]), p = [UInt32]()
        if t.hasPrefix("[") {
            guard let close = t.firstIndex(of: "]") else { return nil }
            let origin = t[t.index(after: t.startIndex)..<close]
            let parts = origin.split(separator: "/", maxSplits: 1)
            guard let f = parts.first.flatMap({ Data(hex: String($0)) }), f.count == 4 else { return nil }
            fp = f
            if parts.count == 2 { guard let pp = BIP32Path.parse(String(parts[1])) else { return nil }; p = pp }
            t = String(t[t.index(after: close)...])
        }
        // children: /<0;1>/*, /0/*, /{0,1}/* or nothing. The wallet always uses 0 for receive and 1 for change.
        let keyPart = t.split(separator: "/").first.map(String.init) ?? ""
        guard let k = HDKey(base58: keyPart) else { return nil }
        fingerprint = fp; path = p; key = k
    }
}

/// The receive (0) and change (1) keys under each account key, worked out once: every address needs one.
final class ChainKeys: @unchecked Sendable {
    static let shared = ChainKeys()
    private var cache = [Data: HDKey]()
    private let lock = NSLock()
    func chain(_ account: HDKey, _ change: Bool) -> HDKey? {
        let id = account.publicKey + account.chainCode + Data([change ? 1 : 0])
        lock.lock(); defer { lock.unlock() }
        if let k = cache[id] { return k }
        let k = account.child(change ? 1 : 0)
        cache[id] = k
        return k
    }
}

public struct Descriptor: Equatable {
    /// addressOnly: no keys at all, only numbered addresses from the KEY (AddressOnly.swift).
    /// vault: a quantum-safe vault's one address, proved from the KEY's public lock (Vault.swift).
    public enum Kind: Equatable { case wpkh, wshSortedMulti(Int), addressOnly, vault }
    public var kind: Kind
    public var keys: [DescriptorKey]
    public var addresses: AddressSet?
    public var vault: VaultLock?

    public init(kind: Kind, keys: [DescriptorKey]) { self.kind = kind; self.keys = keys }
    public init(addresses: AddressSet) { kind = .addressOnly; keys = []; self.addresses = addresses }
    public var isAddressOnly: Bool { kind == .addressOnly }
    public init(vault: VaultLock) { kind = .vault; keys = []; self.vault = vault }
    public var isVault: Bool { kind == .vault }
    /// The KEY this wallet belongs to: its master key fingerprint (the first cosigner's, in a multisig).
    public var fingerprint: Data { addresses?.fingerprint ?? keys.first?.fingerprint ?? Data(count: 4) }
    public var network: BitcoinNetwork { keys.first?.key.network ?? .mainnet }
    public var isMultisig: Bool { if case .wshSortedMulti = kind { return true }; return false }
    public var threshold: Int { if case .wshSortedMulti(let m) = kind { return m }; return 1 }

    /// The canonical text, without the checksum.
    public var text: String {
        let ks = keys.map { $0.text + "/<0;1>/*" }
        switch kind {
        // Not a descriptor anyone else reads: how this wallet keeps its addresses (the batch format, as hex).
        case .addressOnly: return "fvab(\(addresses?.serialized.hex ?? ""))"
        // Not a descriptor anyone else reads either: the vault's public lock as the KEY showed it, as hex.
        case .vault: return "fvpl(\(vault?.serialized.hex ?? ""))"
        case .wpkh: return "wpkh(\(ks[0]))"
        case .wshSortedMulti(let m): return "wsh(sortedmulti(\(m),\(ks.joined(separator: ","))))"
        }
    }
    public var textWithChecksum: String { let t = text; return t + "#" + (Descriptor.checksum(t) ?? "") }

    /// Reads wpkh(KEY) and wsh(sortedmulti(m,KEY,...)), with or without "#checksum" (checked when present).
    public init?(parse s: String) {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = t.firstIndex(of: "#") {
            let body = String(t[..<hash]), sum = String(t[t.index(after: hash)...])
            guard Descriptor.checksum(body) == sum else { return nil }
            t = body
        }
        t = t.replacingOccurrences(of: " ", with: "")
        if t.hasPrefix("fvpl("), t.hasSuffix(")") {
            guard let raw = Data(hex: String(t.dropFirst(5).dropLast(1))), let lock = try? VaultLock(fvpl: raw, levels: [64, 0xC0, 80, 88]) else { return nil }      // 0xC0: the V2 sample only. V2 from a KEY (0xD0, 0xD8) is added when its bench has passed (firmware #121, #122)
            kind = .vault; keys = []; vault = lock
            return
        }
        if t.hasPrefix("fvab("), t.hasSuffix(")") {
            guard let raw = Data(hex: String(t.dropFirst(5).dropLast(1))), let set = try? AddressSet(fvab: raw) else { return nil }
            kind = .addressOnly; keys = []; addresses = set
        } else if t.hasPrefix("wpkh("), t.hasSuffix(")") {
            guard let k = DescriptorKey(parse: String(t.dropFirst(5).dropLast(1))) else { return nil }
            kind = .wpkh; keys = [k]
        } else if t.hasPrefix("wsh(sortedmulti("), t.hasSuffix("))") {
            let inner = t.dropFirst(16).dropLast(2).split(separator: ",").map(String.init)
            guard inner.count >= 2, let m = Int(inner[0]) else { return nil }
            let ks = inner.dropFirst().compactMap { DescriptorKey(parse: $0) }
            guard ks.count == inner.count - 1, (1...ks.count).contains(m), ks.count <= 15,
                  Set(ks.map { $0.key.network }).count == 1, Set(ks.map { $0.key.publicKey }).count == ks.count else { return nil }
            kind = .wshSortedMulti(m); keys = ks
        } else { return nil }
    }

    // MARK: Scripts and addresses

    /// The public keys at one address, in script order (sorted for multisig), each with the descriptor key it came from.
    public func derived(change: Bool, index: UInt32) -> [(pub: Data, from: DescriptorKey)]? {
        if isAddressOnly || isVault { return nil }      // no public key is known until a coin is spent; a vault has none
        var out = [(Data, DescriptorKey)]()
        for k in keys {
            guard let c = ChainKeys.shared.chain(k.key, change)?.child(index) else { return nil }
            out.append((c.publicKey, k))
        }
        if isMultisig { out.sort { $0.0.lexicographicallyPrecedes($1.0) } }
        return out.map { (pub: $0.0, from: $0.1) }
    }

    /// OP_m <keys> OP_n OP_CHECKMULTISIG for a multisig address; nil for single-sig.
    public func witnessScript(change: Bool, index: UInt32) -> Data? {
        guard case .wshSortedMulti(let m) = kind, let ks = derived(change: change, index: index) else { return nil }
        var s = Data([UInt8(0x50 + m)])
        for k in ks { s.append(33); s.append(k.pub) }
        s.append(UInt8(0x50 + ks.count)); s.append(0xAE)
        return s
    }

    public func scriptPubKey(change: Bool, index: UInt32) -> Data? {
        switch kind {
        case .vault:
            // One address, for one deposit: receive address 0 and nothing else.
            guard !change, index == 0 else { return nil }
            return vault?.scriptPubKey
        case .addressOnly:
            return addresses?.program(change: change, index: index).map { Data([0x00, 0x14]) + $0 }
        case .wpkh:
            guard let k = derived(change: change, index: index)?.first else { return nil }
            return Data([0x00, 0x14]) + Hash.hash160(k.pub)
        case .wshSortedMulti:
            guard let ws = witnessScript(change: change, index: index) else { return nil }
            return Data([0x00, 0x20]) + Hash.sha256(ws)
        }
    }

    public func address(change: Bool, index: UInt32) -> String? {
        scriptPubKey(change: change, index: index).flatMap { Script.address($0, network) }
    }

    // MARK: The checksum (BIP-380)

    static let inputCharset = Array("0123456789()[],'/*abcdefgh@:$%{}IJKLMNOPQRSTUVWXYZ&+-.;<=>?!^_|~ijklmnopqrstuvwxyzABCDEFGH`#\"\\ ".utf8)
    static let checksumCharset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)

    static func descPolymod(_ c: UInt64, _ val: UInt64) -> UInt64 {
        let c0 = c >> 35
        var c = ((c & 0x7ffffffff) << 5) ^ val
        if c0 & 1 != 0 { c ^= 0xf5dee51989 }
        if c0 & 2 != 0 { c ^= 0xa9fdca3312 }
        if c0 & 4 != 0 { c ^= 0x1bab10e32d }
        if c0 & 8 != 0 { c ^= 0x3706b1677a }
        if c0 & 16 != 0 { c ^= 0x644d626ffd }
        return c
    }

    public static func checksum(_ s: String) -> String? {
        var c: UInt64 = 1, cls: UInt64 = 0, clscount = 0
        for ch in s.utf8 {
            guard let pos = inputCharset.firstIndex(of: ch) else { return nil }
            c = descPolymod(c, UInt64(pos & 31))
            cls = cls * 3 + UInt64(pos >> 5)
            clscount += 1
            if clscount == 3 { c = descPolymod(c, cls); cls = 0; clscount = 0 }
        }
        if clscount > 0 { c = descPolymod(c, cls) }
        for _ in 0..<8 { c = descPolymod(c, 0) }
        c ^= 1
        return String(decoding: (0..<8).map { checksumCharset[Int((c >> (5 * UInt64(7 - $0))) & 31)] }, as: UTF8.self)
    }
}

/// Output scripts and the addresses that stand for them.
public enum Script {
    public static func address(_ spk: Data, _ net: BitcoinNetwork) -> String? {
        let b = [UInt8](spk)
        if b.count == 22, b[0] == 0, b[1] == 20 { return Bech32.address(hrp: net.hrp, version: 0, program: Data(b[2...])) }
        if b.count == 34, b[0] == 0, b[1] == 32 { return Bech32.address(hrp: net.hrp, version: 0, program: Data(b[2...])) }
        if b.count == 34, b[0] == 0x51, b[1] == 32 { return Bech32.address(hrp: net.hrp, version: 1, program: Data(b[2...])) }
        if b.count == 25, b[0] == 0x76, b[1] == 0xA9, b[2] == 20, b[23] == 0x88, b[24] == 0xAC { return Base58.checkEncode(Data([net.p2pkh]) + Data(b[3..<23])) }
        if b.count == 23, b[0] == 0xA9, b[1] == 20, b[22] == 0x87 { return Base58.checkEncode(Data([net.p2sh]) + Data(b[2..<22])) }
        return nil
    }

    /// The output script an address pays to, on this network; nil when it is not an address of this network.
    public static func scriptPubKey(address a: String, _ net: BitcoinNetwork) -> Data? {
        let s = a.trimmingCharacters(in: .whitespacesAndNewlines)
        if let (v, prog) = Bech32.decodeAddress(hrp: net.hrp, s) {
            return Data([v == 0 ? 0x00 : UInt8(0x50 + v), UInt8(prog.count)]) + prog
        }
        guard let d = Base58.checkDecode(s), d.count == 21 else { return nil }
        let h = Data(d.dropFirst())
        if d[d.startIndex] == net.p2pkh { return Data([0x76, 0xA9, 20]) + h + Data([0x88, 0xAC]) }
        if d[d.startIndex] == net.p2sh { return Data([0xA9, 20]) + h + Data([0x87]) }
        return nil
    }

    /// The Electrum server's name for a script: sha256 of it, byte-reversed, as hex.
    public static func electrumHash(_ spk: Data) -> String { Data(Hash.sha256(spk).reversed()).hex }
}
