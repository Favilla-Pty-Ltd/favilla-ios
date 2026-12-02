// Hashes.swift - the hashes Bitcoin uses. SHA-256 and HMAC-SHA512 come from
// the system (CryptoKit on iPhone, swift-crypto on Linux); RIPEMD-160 is
// written out here because neither has it.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public enum Hash {
    public static func sha256(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }
    public static func sha256d(_ d: Data) -> Data { sha256(sha256(d)) }
    public static func hash160(_ d: Data) -> Data { ripemd160(sha256(d)) }
    public static func hmacSHA512(key: Data, _ d: Data) -> Data { Data(HMAC<SHA512>.authenticationCode(for: d, using: SymmetricKey(data: key))) }

    public static func ripemd160(_ message: Data) -> Data {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        let r1: [Int] = [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15, 7,4,13,1,10,6,15,3,12,0,9,5,2,14,11,8, 3,10,14,4,9,15,8,1,2,7,0,6,13,11,5,12, 1,9,11,10,0,8,12,4,13,3,7,15,14,5,6,2, 4,0,5,9,7,12,2,10,14,1,3,8,11,6,15,13]
        let r2: [Int] = [5,14,7,0,9,2,11,4,13,6,15,8,1,10,3,12, 6,11,3,7,0,13,5,10,14,15,8,12,4,9,1,2, 15,5,1,3,7,14,6,9,11,8,12,2,10,0,4,13, 8,6,4,1,3,11,15,0,5,12,2,13,9,7,10,14, 12,15,10,4,1,5,8,7,6,2,13,14,0,3,9,11]
        let s1: [UInt32] = [11,14,15,12,5,8,7,9,11,13,14,15,6,7,9,8, 7,6,8,13,11,9,7,15,7,12,15,9,11,7,13,12, 11,13,6,7,14,9,13,15,14,8,13,6,5,12,7,5, 11,12,14,15,14,15,9,8,9,14,5,6,8,6,5,12, 9,15,5,11,6,8,13,12,5,12,13,14,11,8,5,6]
        let s2: [UInt32] = [8,9,9,11,13,15,15,5,7,7,8,11,14,14,12,6, 9,13,15,7,12,8,9,11,7,7,12,7,6,15,13,11, 9,7,15,11,8,6,6,14,12,13,5,14,13,13,7,5, 15,5,8,11,14,14,6,14,6,9,12,9,12,5,15,8, 8,5,12,9,12,5,14,6,8,13,6,5,15,13,11,11]
        let k1: [UInt32] = [0x00000000, 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xA953FD4E]
        let k2: [UInt32] = [0x50A28BE6, 0x5C4DD124, 0x6D703EF3, 0x7A6D76E9, 0x00000000]
        func f(_ j: Int, _ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
            switch j / 16 {
            case 0: return x ^ y ^ z
            case 1: return (x & y) | (~x & z)
            case 2: return (x | ~y) ^ z
            case 3: return (x & z) | (y & ~z)
            default: return x ^ (y | ~z)
            }
        }
        func rol(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        var m = [UInt8](message)
        let bits = UInt64(m.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in 0..<8 { m.append(UInt8((bits >> (8 * UInt64(i))) & 0xFF)) }
        for block in stride(from: 0, to: m.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                x[i] = UInt32(m[block + 4 * i]) | UInt32(m[block + 4 * i + 1]) << 8 | UInt32(m[block + 4 * i + 2]) << 16 | UInt32(m[block + 4 * i + 3]) << 24
            }
            var (a1, b1, c1, d1, e1) = (h[0], h[1], h[2], h[3], h[4])
            var (a2, b2, c2, d2, e2) = (h[0], h[1], h[2], h[3], h[4])
            for j in 0..<80 {
                var t = rol(a1 &+ f(j, b1, c1, d1) &+ x[r1[j]] &+ k1[j / 16], s1[j]) &+ e1
                a1 = e1; e1 = d1; d1 = rol(c1, 10); c1 = b1; b1 = t
                t = rol(a2 &+ f(79 - j, b2, c2, d2) &+ x[r2[j]] &+ k2[j / 16], s2[j]) &+ e2
                a2 = e2; e2 = d2; d2 = rol(c2, 10); c2 = b2; b2 = t
            }
            let t = h[1] &+ c1 &+ d2
            h[1] = h[2] &+ d1 &+ e2; h[2] = h[3] &+ e1 &+ a2; h[3] = h[4] &+ a1 &+ b2; h[4] = h[0] &+ b1 &+ c2; h[0] = t
        }
        var out = Data()
        for v in h { for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
        return out
    }
}

public extension Data {
    init?(hex: String) {
        let c = Array(hex.utf8)
        guard c.count % 2 == 0 else { return nil }
        func v(_ x: UInt8) -> UInt8? {
            switch x { case 0x30...0x39: return x - 0x30; case 0x41...0x46: return x - 0x41 + 10; case 0x61...0x66: return x - 0x61 + 10; default: return nil }
        }
        var out = [UInt8](); out.reserveCapacity(c.count / 2)
        var i = 0
        while i < c.count { guard let a = v(c[i]), let b = v(c[i + 1]) else { return nil }; out.append(a << 4 | b); i += 2 }
        self.init(out)
    }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
