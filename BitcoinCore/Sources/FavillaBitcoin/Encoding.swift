// Encoding.swift - Base58Check (extended keys, old addresses) and Bech32 /
// Bech32m (segwit addresses, BIP-173 and BIP-350).
import Foundation

public enum Base58 {
    static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

    public static func encode(_ d: Data) -> String {
        var bytes = [UInt8](d)
        var zeros = 0
        while zeros < bytes.count && bytes[zeros] == 0 { zeros += 1 }
        var out = [UInt8]()
        var start = zeros
        while start < bytes.count {
            var rem = 0
            for i in start..<bytes.count {
                let v = rem * 256 + Int(bytes[i])
                bytes[i] = UInt8(v / 58); rem = v % 58
            }
            out.append(alphabet[rem])
            while start < bytes.count && bytes[start] == 0 { start += 1 }
        }
        return String(decoding: [UInt8](repeating: alphabet[0], count: zeros) + out.reversed(), as: UTF8.self)
    }

    public static func decode(_ s: String) -> Data? {
        var num = [UInt8]()       // big-endian base 256
        var zeros = 0, leading = true
        for c in s.utf8 {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            if leading && v == 0 { zeros += 1; continue }
            leading = false
            var carry = v
            for i in (0..<num.count).reversed() {
                let x = Int(num[i]) * 58 + carry
                num[i] = UInt8(x & 0xFF); carry = x >> 8
            }
            while carry > 0 { num.insert(UInt8(carry & 0xFF), at: 0); carry >>= 8 }
        }
        return Data([UInt8](repeating: 0, count: zeros) + num)
    }

    public static func checkEncode(_ payload: Data) -> String { encode(payload + Hash.sha256d(payload).prefix(4)) }

    public static func checkDecode(_ s: String) -> Data? {
        guard let d = decode(s), d.count >= 4 else { return nil }
        let body = d.prefix(d.count - 4)
        return Hash.sha256d(Data(body)).prefix(4) == d.suffix(4) ? Data(body) : nil
    }
}

public enum Bech32 {
    static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    static let gen: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]

    static func polymod(_ v: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for x in v {
            let top = chk >> 25
            chk = (chk & 0x1ffffff) << 5 ^ UInt32(x)
            for i in 0..<5 where (top >> UInt32(i)) & 1 == 1 { chk ^= gen[i] }
        }
        return chk
    }
    static func expand(_ hrp: String) -> [UInt8] { hrp.utf8.map { $0 >> 5 } + [0] + hrp.utf8.map { $0 & 31 } }

    static func convert(_ data: [UInt8], from: Int, to: Int, pad: Bool) -> [UInt8]? {
        var acc = 0, bits = 0, out = [UInt8]()
        let maxv = (1 << to) - 1
        for v in data {
            guard Int(v) >> from == 0 else { return nil }
            acc = (acc << from) | Int(v); bits += from
            while bits >= to { bits -= to; out.append(UInt8((acc >> bits) & maxv)) }
        }
        if pad { if bits > 0 { out.append(UInt8((acc << (to - bits)) & maxv)) } }
        else if bits >= from || ((acc << (to - bits)) & maxv) != 0 { return nil }
        return out
    }

    /// A segwit address: witness version 0 uses Bech32, 1 and up Bech32m.
    public static func address(hrp: String, version: Int, program: Data) -> String? {
        guard (0...16).contains(version), let five = convert([UInt8](program), from: 8, to: 5, pad: true) else { return nil }
        let data = [UInt8(version)] + five
        let const: UInt32 = version == 0 ? 1 : 0x2bc830a3
        let pm = polymod(expand(hrp) + data + [0, 0, 0, 0, 0, 0]) ^ const
        let chk = (0..<6).map { UInt8((pm >> UInt32(5 * (5 - $0))) & 31) }
        return hrp + "1" + String(decoding: (data + chk).map { charset[Int($0)] }, as: UTF8.self)
    }

    /// (witness version, program) of a segwit address for this network prefix; nil when it is not one or its checksum fails.
    public static func decodeAddress(hrp: String, _ addr: String) -> (Int, Data)? {
        guard addr == addr.lowercased() || addr == addr.uppercased() else { return nil }
        let a = addr.lowercased()
        guard a.count <= 90, let pos = a.lastIndex(of: "1") else { return nil }
        let h = String(a[..<pos]), rest = Array(a[a.index(after: pos)...].utf8)
        guard h == hrp, rest.count >= 7 else { return nil }
        var data = [UInt8]()
        for c in rest { guard let i = charset.firstIndex(of: c) else { return nil }; data.append(UInt8(i)) }
        let pm = polymod(expand(h) + data)
        let version = Int(data[0])
        guard pm == (version == 0 ? 1 : 0x2bc830a3), version <= 16,
              let prog = convert(Array(data[1..<data.count - 6]), from: 5, to: 8, pad: false),
              (2...40).contains(prog.count), version != 0 || prog.count == 20 || prog.count == 32 else { return nil }
        return (version, Data(prog))
    }
}
