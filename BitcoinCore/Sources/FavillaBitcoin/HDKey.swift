// HDKey.swift - extended public keys (BIP-32) and the networks they belong to.
// Public derivation only: the private keys never leave the KEY.
import Foundation

public enum BitcoinNetwork: String, Codable {
    case mainnet, testnet
    public var hrp: String { self == .mainnet ? "bc" : "tb" }
    var p2pkh: UInt8 { self == .mainnet ? 0x00 : 0x6F }
    var p2sh: UInt8 { self == .mainnet ? 0x05 : 0xC4 }
    var xpubVersion: UInt32 { self == .mainnet ? 0x0488B21E : 0x043587CF }
    var coin: UInt32 { self == .mainnet ? 0 : 1 }
}

public struct HDKey: Equatable {
    public var depth: UInt8
    public var parentFingerprint: Data   // 4 bytes
    public var childNumber: UInt32
    public var chainCode: Data           // 32 bytes
    public var publicKey: Data           // 33 bytes, compressed
    public var network: BitcoinNetwork

    /// The version bytes wallets use for an extended PUBLIC key, with what they imply:
    /// xpub/tpub plain, ypub/upub p2sh-p2wpkh, zpub/vpub p2wpkh, Ypub/Upub p2sh-p2wsh, Zpub/Vpub p2wsh.
    static let versions: [UInt32: BitcoinNetwork] = [
        0x0488B21E: .mainnet, 0x049D7CB2: .mainnet, 0x04B24746: .mainnet, 0x0295B43F: .mainnet, 0x02AA7ED3: .mainnet,
        0x043587CF: .testnet, 0x044A5262: .testnet, 0x045F1CF6: .testnet, 0x024289EF: .testnet, 0x02575483: .testnet,
    ]

    public init(depth: UInt8, parentFingerprint: Data, childNumber: UInt32, chainCode: Data, publicKey: Data, network: BitcoinNetwork) {
        self.depth = depth; self.parentFingerprint = parentFingerprint; self.childNumber = childNumber
        self.chainCode = chainCode; self.publicKey = publicKey; self.network = network
    }

    /// Any of the xpub spellings (xpub, zpub, Zpub, tpub...). The key bytes are the same whichever prefix it wears.
    public init?(base58 s: String) {
        guard let d = Base58.checkDecode(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.count == 78 else { return nil }
        let b = [UInt8](d)
        let v = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
        guard let net = HDKey.versions[v], Secp256k1.isValidPublicKey(Data(b[45..<78])) else { return nil }
        depth = b[4]; parentFingerprint = Data(b[5..<9])
        childNumber = UInt32(b[9]) << 24 | UInt32(b[10]) << 16 | UInt32(b[11]) << 8 | UInt32(b[12])
        chainCode = Data(b[13..<45]); publicKey = Data(b[45..<78]); network = net
    }

    /// The standard spelling: xpub on mainnet, tpub on testnet.
    public var base58: String {
        var d = Data()
        let v = network.xpubVersion
        d.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF), depth])
        d.append(parentFingerprint)
        d.append(contentsOf: [UInt8(childNumber >> 24), UInt8((childNumber >> 16) & 0xFF), UInt8((childNumber >> 8) & 0xFF), UInt8(childNumber & 0xFF)])
        d.append(chainCode); d.append(publicKey)
        return Base58.checkEncode(d)
    }

    /// The first four bytes of hash160 of the key: what a child records as its parent, and what names a master key.
    public var fingerprint: Data { Data(Hash.hash160(publicKey).prefix(4)) }

    /// Public child derivation (not hardened). nil for a hardened index or the one-in-2^127 invalid child.
    public func child(_ i: UInt32) -> HDKey? {
        guard i < 0x8000_0000 else { return nil }
        let I = Hash.hmacSHA512(key: chainCode, publicKey + Data([UInt8(i >> 24), UInt8((i >> 16) & 0xFF), UInt8((i >> 8) & 0xFF), UInt8(i & 0xFF)]))
        guard let pub = Secp256k1.tweakAdd(publicKey, Data(I.prefix(32))) else { return nil }
        return HDKey(depth: depth &+ 1, parentFingerprint: fingerprint, childNumber: i, chainCode: Data(I.suffix(32)), publicKey: pub, network: network)
    }

    public func derive(_ path: [UInt32]) -> HDKey? {
        var k: HDKey? = self
        for i in path { k = k?.child(i) }
        return k
    }
}

/// A derivation path such as m/84'/0'/0', hardened steps with the top bit set.
public enum BIP32Path {
    public static let hardened: UInt32 = 0x8000_0000

    /// "84h/0h/0h", "m/48'/0'/0'/2'", "84H/0H/0H" all read the same.
    public static func parse(_ s: String) -> [UInt32]? {
        var out = [UInt32]()
        for part in s.split(separator: "/") where part != "m" && part != "M" {
            var p = String(part), hard = false
            if let l = p.last, "'hH".contains(l) { hard = true; p.removeLast() }
            guard let v = UInt32(p), v < hardened else { return nil }
            out.append(hard ? v | hardened : v)
        }
        return out
    }

    /// The descriptor spelling: 84h/0h/0h.
    public static func text(_ path: [UInt32]) -> String {
        path.map { $0 >= hardened ? "\($0 - hardened)h" : "\($0)" }.joined(separator: "/")
    }
}
