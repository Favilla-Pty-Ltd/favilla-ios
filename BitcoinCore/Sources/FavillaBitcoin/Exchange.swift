// Exchange.swift - what crosses between the wallet and a signer as QR codes:
//  - from the KEY: its key as UR crypto-account (BCR-2020-015), a Coldcard-style
//    JSON, or a text descriptor (the KEY's Export pages show all three)
//  - to the KEY: a multisig wallet to register, as the Coldcard text config in
//    ur:bytes (what Sparrow's "Keystone Multisig" export shows)
//  - both ways: a PSBT as ur:crypto-psbt
// Built against favilla-key-firmware src/multisig.h and src/ur_psbt.h.
import Foundation

public enum Exchange {
    // MARK: PSBT

    /// An animated QR of a PSBT. 150 bytes a frame makes a version-10 code in upper case, the size the KEY itself shows
    /// and its camera reads well; the KEY's reader takes up to 32 frames.
    public static func psbtEncoder(_ p: PSBT, maxFragment: Int = 150) -> UREncoder {
        UREncoder(type: "crypto-psbt", cbor: URCBOR.bytes(p.serialized).encoded(), maxFragment: maxFragment)
    }

    /// The PSBT in a finished UR of type crypto-psbt (or psbt, the newer name for the same thing).
    public static func psbt(type: String, cbor: Data) -> PSBT? {
        guard type == "crypto-psbt" || type == "psbt", let d = URCBOR.decode(cbor)?.data else { return nil }
        return PSBT(d)
    }

    // MARK: Keys from a signer

    /// One key a signer offers, and the script type it is offered for.
    public struct OfferedKey: Equatable {
        public var key: DescriptorKey
        public var multisig: Bool          // wsh (a cosigner key) or wpkh (a single-sig account)
    }

    /// Reads whatever a signer's export QR holds: a finished UR (crypto-account, or bytes holding text) or plain text
    /// (a descriptor, a Coldcard-style JSON, or "[fp/path]xpub").
    public static func keys(type: String?, payload: Data) -> [OfferedKey] {
        if type == "crypto-account", let c = URCBOR.decode(payload) { return account(c) }
        if type == "crypto-hdkey", let c = URCBOR.decode(payload), let k = hdkey(c, masterFp: nil) { return [OfferedKey(key: k, multisig: k.path.first == (48 | BIP32Path.hardened))] }
        if type == "bytes", let d = URCBOR.decode(payload)?.data { return keys(text: String(decoding: d, as: UTF8.self)) }
        return type == nil ? keys(text: String(decoding: payload, as: UTF8.self)) : []
    }

    public static func keys(text: String) -> [OfferedKey] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = Descriptor(parse: t) { return d.keys.map { OfferedKey(key: $0, multisig: d.isMultisig) } }
        if t.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] { return json(o) }
        if let k = DescriptorKey(parse: t), k.fingerprint != Data([0, 0, 0, 0]) { return [OfferedKey(key: k, multisig: k.path.first == (48 | BIP32Path.hardened))] }
        return []
    }

    /// The Coldcard-style JSON the KEY shows on page 2 of an export:
    /// {"xfp","p2wsh_deriv","p2wsh"} for a cosigner key, {"xfp","bip84":{"deriv","xpub"}} for single-sig.
    static func json(_ o: [String: Any]) -> [OfferedKey] {
        guard let fp = (o["xfp"] as? String).flatMap({ Data(hex: $0) }), fp.count == 4 else { return [] }
        var out = [OfferedKey]()
        if let x = o["p2wsh"] as? String, let d = (o["p2wsh_deriv"] as? String).flatMap(BIP32Path.parse), let k = HDKey(base58: x) {
            out.append(OfferedKey(key: DescriptorKey(fingerprint: fp, path: d, key: k), multisig: true))
        }
        if let b = o["bip84"] as? [String: Any], let x = (b["xpub"] as? String) ?? (b["_pub"] as? String), let d = (b["deriv"] as? String).flatMap(BIP32Path.parse), let k = HDKey(base58: x) {
            out.append(OfferedKey(key: DescriptorKey(fingerprint: fp, path: d, key: k), multisig: false))
        }
        return out
    }

    /// crypto-account: {1: master fingerprint, 2: [404(303{...}) wpkh, 401(303{...}) wsh, ...]}.
    static func account(_ c: URCBOR) -> [OfferedKey] {
        let mfp = c[1]?.uintValue
        var out = [OfferedKey]()
        for item in c[2]?.list ?? [] {
            // Peel script-expression tags down to the hdkey: 404 wpkh, 401 wsh, 400 sh (wrapped segwit, not used here).
            var tags = [UInt64](), v = item
            while let t = v.tag, t != 303 { tags.append(t); v = v.untagged }
            guard let k = hdkey(v, masterFp: mfp) else { continue }
            if tags == [404] { out.append(OfferedKey(key: k, multisig: false)) }
            else if tags == [401] { out.append(OfferedKey(key: k, multisig: true)) }
        }
        return out
    }

    /// crypto-hdkey (tag 303): {3: key, 4: chain code, 6: 304({1: [index, hardened, ...], 2: master fingerprint, 3: depth}), 8: parent fingerprint}.
    static func hdkey(_ c: URCBOR, masterFp: UInt64?) -> DescriptorKey? {
        let m = c.untagged
        guard let pub = m[3]?.data, pub.count == 33, let cc = m[4]?.data, cc.count == 32, Secp256k1.isValidPublicKey(pub) else { return nil }
        var path = [UInt32]()
        let origin = m[6]?.untagged
        let comps = origin?[1]?.list ?? []
        var i = 0
        while i + 1 < comps.count {
            guard let idx = comps[i].uintValue, idx < UInt64(BIP32Path.hardened) else { return nil }
            path.append(UInt32(idx) | (comps[i + 1] == .bool(true) ? BIP32Path.hardened : 0))
            i += 2
        }
        guard let fpv = origin?[2]?.uintValue ?? masterFp else { return nil }
        let be = { (v: UInt64) in Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
        let net: BitcoinNetwork = m[5]?.untagged[2]?.uintValue == 1 ? .testnet : .mainnet
        let key = HDKey(depth: UInt8(truncatingIfNeeded: origin?[3]?.uintValue ?? UInt64(path.count)), parentFingerprint: be(m[8]?.uintValue ?? 0),
                        childNumber: path.last ?? 0, chainCode: cc, publicKey: pub, network: net)
        return DescriptorKey(fingerprint: be(fpv), path: path, key: key)
    }

    // MARK: A multisig wallet for a signer to register

    /// The Coldcard text config: the KEY registers a wallet from this (BTC door > Wallets > Import multisig).
    public static func multisigConfig(name: String, _ d: Descriptor) -> String? {
        guard case .wshSortedMulti(let m) = d.kind else { return nil }
        let clean = String(name.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }.map(Character.init)).prefix(20)
        var s = "Name: \(clean.isEmpty ? "Multisig" : String(clean))\nPolicy: \(m) of \(d.keys.count)\nFormat: P2WSH\n"
        for k in d.keys {
            s += "\nDerivation: m/" + k.path.map { $0 >= BIP32Path.hardened ? "\($0 - BIP32Path.hardened)'" : "\($0)" }.joined(separator: "/")
            s += "\n\(k.fingerprint.hex.uppercased()): \(k.key.base58)\n"
        }
        return s
    }

    public static func multisigConfigEncoder(name: String, _ d: Descriptor, maxFragment: Int = 150) -> UREncoder? {
        multisigConfig(name: name, d).map { UREncoder(type: "bytes", cbor: URCBOR.bytes(Data($0.utf8)).encoded(), maxFragment: maxFragment) }
    }

    /// Reads a Coldcard text config back into a descriptor (to import a wallet made in Sparrow or another coordinator).
    public static func descriptor(multisigConfig text: String) -> (name: String, descriptor: Descriptor)? {
        var name = "Multisig", m = 0, global: [UInt32]?, current: [UInt32]?, keys = [DescriptorKey]()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces), v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch k.lowercased() {
            case "name": name = v
            case "policy": m = Int(v.split(separator: " ").first ?? "") ?? 0
            case "format": if v.uppercased() != "P2WSH" { return nil }
            case "derivation":
                guard let p = BIP32Path.parse(v) else { return nil }
                if keys.isEmpty && global == nil && current == nil { global = p }
                current = p
            default:
                guard let fp = Data(hex: k), fp.count == 4, let x = HDKey(base58: v), let p = current ?? global else { return nil }
                keys.append(DescriptorKey(fingerprint: fp, path: p, key: x))
            }
        }
        guard keys.count >= 2, (1...keys.count).contains(m), Set(keys.map { $0.key.publicKey }).count == keys.count else { return nil }
        return (name, Descriptor(kind: .wshSortedMulti(m), keys: keys))
    }
}
