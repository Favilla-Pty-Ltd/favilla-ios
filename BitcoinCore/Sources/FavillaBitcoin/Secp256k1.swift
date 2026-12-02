// Secp256k1.swift - the public half of Bitcoin's curve: reading public keys,
// adding a tweak (BIP-32 public derivation) and checking a signature. The
// wallet holds no private key, so nothing here needs to be constant time.
import Foundation

/// A 256-bit number, four 64-bit limbs, least significant first.
struct U256: Equatable {
    var l: [UInt64]   // always 4

    static let zero = U256(l: [0, 0, 0, 0])
    static let one = U256(l: [1, 0, 0, 0])

    init(l: [UInt64]) { self.l = l }
    init(_ v: UInt64) { l = [v, 0, 0, 0] }
    /// 32 bytes, big endian.
    init?(be d: Data) {
        guard d.count == 32 else { return nil }
        let b = [UInt8](d)
        l = (0..<4).map { i in (0..<8).reduce(UInt64(0)) { ($0 << 8) | UInt64(b[(3 - i) * 8 + $1]) } }
    }
    var be: Data {
        var out = Data(capacity: 32)
        for i in (0..<4).reversed() { for s in stride(from: 56, through: 0, by: -8) { out.append(UInt8((l[i] >> UInt64(s)) & 0xFF)) } }
        return out
    }
    var isZero: Bool { l[0] | l[1] | l[2] | l[3] == 0 }
    var isOdd: Bool { l[0] & 1 == 1 }
    func bit(_ i: Int) -> Bool { (l[i / 64] >> UInt64(i % 64)) & 1 == 1 }

    static func < (a: U256, b: U256) -> Bool {
        for i in (0..<4).reversed() { if a.l[i] != b.l[i] { return a.l[i] < b.l[i] } }
        return false
    }
    /// a + b, and whether it carried out of 256 bits.
    static func addc(_ a: U256, _ b: U256) -> (U256, Bool) {
        var r = [UInt64](repeating: 0, count: 4), c = false
        for i in 0..<4 {
            let (s1, o1) = a.l[i].addingReportingOverflow(b.l[i])
            let (s2, o2) = s1.addingReportingOverflow(c ? 1 : 0)
            r[i] = s2; c = o1 || o2
        }
        return (U256(l: r), c)
    }
    /// a - b, and whether it borrowed.
    static func subb(_ a: U256, _ b: U256) -> (U256, Bool) {
        var r = [UInt64](repeating: 0, count: 4), c = false
        for i in 0..<4 {
            let (s1, o1) = a.l[i].subtractingReportingOverflow(b.l[i])
            let (s2, o2) = s1.subtractingReportingOverflow(c ? 1 : 0)
            r[i] = s2; c = o1 || o2
        }
        return (U256(l: r), c)
    }
    /// The full 512-bit product, eight limbs.
    static func mulWide(_ a: U256, _ b: U256) -> [UInt64] {
        var r = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (hi, lo) = a.l[i].multipliedFullWidth(by: b.l[j])
                let (s1, o1) = r[i + j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                r[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            r[i + 4] = carry
        }
        return r
    }
}

/// Arithmetic modulo a 256-bit modulus, by the plain method (shift and subtract
/// for the reduction). Slow next to a tuned library, fast enough for a wallet
/// that derives a few hundred addresses.
struct Mod {
    let m: U256

    func reduce(_ a: U256) -> U256 { a < m ? a : U256.subb(a, m).0 }
    func add(_ a: U256, _ b: U256) -> U256 {
        let (s, c) = U256.addc(a, b)
        return (c || !(s < m)) ? U256.subb(s, m).0 : s
    }
    func sub(_ a: U256, _ b: U256) -> U256 {
        let (d, borrow) = U256.subb(a, b)
        return borrow ? U256.addc(d, m).0 : d
    }
    func neg(_ a: U256) -> U256 { a.isZero ? a : U256.subb(m, a).0 }
    /// (a * b) mod m: the 512-bit product reduced one bit at a time from the top.
    func mul(_ a: U256, _ b: U256) -> U256 {
        let w = U256.mulWide(a, b)
        var r = U256.zero
        for i in (0..<512).reversed() {
            // r = 2r + bit, mod m
            let (d, c) = U256.addc(r, r)
            r = (c || !(d < m)) ? U256.subb(d, m).0 : d
            if (w[i / 64] >> UInt64(i % 64)) & 1 == 1 { r = add(r, U256.one) }
        }
        return r
    }
    func pow(_ a: U256, _ e: U256) -> U256 {
        var r = U256.one, started = false
        for i in (0..<256).reversed() {
            if started { r = mul(r, r) }
            if e.bit(i) { r = started ? mul(r, a) : a; started = true }
        }
        return r
    }
    /// 1/a for a prime modulus.
    func inv(_ a: U256) -> U256 { pow(a, U256.subb(m, U256(2)).0) }
}

public enum Secp256k1 {
    static let p = U256(be: Data(hex: "fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f")!)!
    static let n = U256(be: Data(hex: "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141")!)!
    static let gx = U256(be: Data(hex: "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798")!)!
    static let gy = U256(be: Data(hex: "483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8")!)!
    static let F = FieldP()
    static let N = Mod(m: n)

    /// The field of the curve, with the fast reduction its prime allows: 2^256 = 0x1000003D1 (mod p).
    struct FieldP {
        let m = Mod(m: Secp256k1.p)
        func add(_ a: U256, _ b: U256) -> U256 { m.add(a, b) }
        func sub(_ a: U256, _ b: U256) -> U256 { m.sub(a, b) }
        func neg(_ a: U256) -> U256 { m.neg(a) }
        func mul(_ a: U256, _ b: U256) -> U256 {
            let w = U256.mulWide(a, b)
            // fold the high half down twice: hi * 0x1000003D1 + lo
            var r = [UInt64](repeating: 0, count: 5)
            var carry: UInt64 = 0
            for i in 0..<4 {
                let (hi, lo) = w[i + 4].multipliedFullWidth(by: 0x1000003D1)
                let (s1, o1) = w[i].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                r[i] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            r[4] = carry
            // second fold: r[4] * 0x1000003D1 fits in two limbs
            let (hi, lo) = r[4].multipliedFullWidth(by: 0x1000003D1)
            var out = [UInt64](repeating: 0, count: 4)
            var (s, o) = r[0].addingReportingOverflow(lo)
            out[0] = s
            var c: UInt64 = o ? 1 : 0
            (s, o) = r[1].addingReportingOverflow(hi)
            let (s2, o2) = s.addingReportingOverflow(c)
            out[1] = s2; c = (o ? 1 : 0) + (o2 ? 1 : 0)
            (s, o) = r[2].addingReportingOverflow(c)
            out[2] = s; c = o ? 1 : 0
            (s, o) = r[3].addingReportingOverflow(c)
            out[3] = s
            var v = U256(l: out)
            if o { v = U256.addc(v, U256(0x1000003D1)).0 }   // wrapped past 2^256 once more
            return m.reduce(m.reduce(v))
        }
        func sqr(_ a: U256) -> U256 { mul(a, a) }
        func pow(_ a: U256, _ e: U256) -> U256 {
            var r = U256.one
            for i in (0..<256).reversed() { r = mul(r, r); if e.bit(i) { r = mul(r, a) } }
            return r
        }
        func inv(_ a: U256) -> U256 { pow(a, U256.subb(Secp256k1.p, U256(2)).0) }
        /// A square root, if there is one (p = 3 mod 4).
        func sqrt(_ a: U256) -> U256? {
            let e = U256(be: Data(hex: "3fffffffffffffffffffffffffffffffffffffffffffffffffffffffbfffff0c")!)!   // (p + 1) / 4
            let r = pow(a, e)
            return mul(r, r) == a ? r : nil
        }
    }

    /// A point in Jacobian coordinates; z = 0 is the point at infinity.
    struct Point {
        var x: U256, y: U256, z: U256
        static let infinity = Point(x: .one, y: .one, z: .zero)
        static let g = Point(x: Secp256k1.gx, y: Secp256k1.gy, z: .one)
        var isInfinity: Bool { z.isZero }

        func doubled() -> Point {
            if isInfinity || y.isZero { return .infinity }
            let f = Secp256k1.F
            let a = f.sqr(x), b = f.sqr(y), c = f.sqr(b)
            var d = f.sub(f.sqr(f.add(x, b)), f.add(a, c)); d = f.add(d, d)
            let e = f.add(f.add(a, a), a), ff = f.sqr(e)
            let x3 = f.sub(ff, f.add(d, d))
            var c8 = f.add(c, c); c8 = f.add(c8, c8); c8 = f.add(c8, c8)
            let y3 = f.sub(f.mul(e, f.sub(d, x3)), c8)
            let yz = f.mul(y, z)
            return Point(x: x3, y: y3, z: f.add(yz, yz))
        }

        func adding(_ q: Point) -> Point {
            if isInfinity { return q }
            if q.isInfinity { return self }
            let f = Secp256k1.F
            let z1z1 = f.sqr(z), z2z2 = f.sqr(q.z)
            let u1 = f.mul(x, z2z2), u2 = f.mul(q.x, z1z1)
            let s1 = f.mul(y, f.mul(q.z, z2z2)), s2 = f.mul(q.y, f.mul(z, z1z1))
            if u1 == u2 { return s1 == s2 ? doubled() : .infinity }
            let h = f.sub(u2, u1), r = f.sub(s2, s1)
            let h2 = f.sqr(h), h3 = f.mul(h, h2), v = f.mul(u1, h2)
            let x3 = f.sub(f.sub(f.sqr(r), h3), f.add(v, v))
            let y3 = f.sub(f.mul(r, f.sub(v, x3)), f.mul(s1, h3))
            return Point(x: x3, y: y3, z: f.mul(h, f.mul(z, q.z)))
        }

        func multiplied(by k: U256) -> Point {
            var r = Point.infinity
            for i in (0..<256).reversed() { r = r.doubled(); if k.bit(i) { r = r.adding(self) } }
            return r
        }

        /// (x, y) in the plain coordinates, nil at infinity.
        var affine: (U256, U256)? {
            if isInfinity { return nil }
            let f = Secp256k1.F
            let zi = f.inv(z), zi2 = f.sqr(zi)
            return (f.mul(x, zi2), f.mul(y, f.mul(zi, zi2)))
        }
    }

    /// A compressed public key (33 bytes) as a point; nil when it is not on the curve.
    static func point(_ pub: Data) -> Point? {
        let b = [UInt8](pub)
        guard b.count == 33, b[0] == 2 || b[0] == 3, let x = U256(be: Data(b[1...])), x < p else { return nil }
        let f = F
        guard var y = f.sqrt(f.add(f.mul(f.sqr(x), x), U256(7))) else { return nil }
        if y.isOdd != (b[0] == 3) { y = f.neg(y) }
        return Point(x: x, y: y, z: .one)
    }

    static func compressed(_ pt: Point) -> Data? {
        guard let (x, y) = pt.affine else { return nil }
        return Data([y.isOdd ? 3 : 2]) + x.be
    }

    public static func isValidPublicKey(_ pub: Data) -> Bool { point(pub) != nil }

    /// pub + tweak*G: the child key of BIP-32 public derivation. nil when the tweak is out of range or the sum is infinity.
    public static func tweakAdd(_ pub: Data, _ tweak: Data) -> Data? {
        guard let pt = point(pub), let t = U256(be: tweak), t < n else { return nil }
        return compressed(Point.g.multiplied(by: t).adding(pt))
    }

    /// Check an ECDSA signature (r and s as 32 bytes each) over a 32-byte hash.
    public static func verify(pub: Data, hash: Data, r: Data, s: Data) -> Bool {
        guard let q = point(pub), let z = U256(be: hash), let rr = U256(be: r), let ss = U256(be: s),
              !rr.isZero, !ss.isZero, rr < n, ss < n else { return false }
        let w = N.inv(ss)
        let u1 = N.mul(N.reduce(z), w), u2 = N.mul(rr, w)
        guard let (x, _) = Point.g.multiplied(by: u1).adding(q.multiplied(by: u2)).affine else { return false }
        return N.reduce(x) == rr
    }

    /// A DER signature (as in a PSBT, without the sighash byte) as (r, s), each 32 bytes.
    public static func parseDER(_ der: Data) -> (Data, Data)? {
        let b = [UInt8](der)
        guard b.count >= 8, b[0] == 0x30, Int(b[1]) == b.count - 2, b[2] == 0x02 else { return nil }
        let rl = Int(b[3])
        guard 4 + rl + 2 <= b.count, b[4 + rl] == 0x02 else { return nil }
        let sl = Int(b[5 + rl])
        guard 6 + rl + sl == b.count else { return nil }
        func pad(_ v: ArraySlice<UInt8>) -> Data? {
            let t = Array(v.drop(while: { $0 == 0 }))
            return t.count <= 32 ? Data([UInt8](repeating: 0, count: 32 - t.count) + t) : nil
        }
        guard let r = pad(b[4..<4 + rl]), let s = pad(b[6 + rl..<6 + rl + sl]) else { return nil }
        return (r, s)
    }
}
