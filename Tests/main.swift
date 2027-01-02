// Tests for CBOR.swift, Ctap.swift and KeyApi.swift (no Bluetooth). CI compiles and runs:
//   swiftc Shared/CBOR.swift Shared/Ctap.swift Shared/KeyLink.swift App/KeyApi.swift App/NostrLink.swift App/LinkLog.swift Tests/main.swift -o ctaptests && ./ctaptests

import CryptoKit
import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String, file: String = #file, line: Int = #line) {
    if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) (line \(line))") }
}
func hex(_ s: String) -> Data {
    var d = Data(); var i = s.startIndex
    let t = s.replacingOccurrences(of: " ", with: "")
    i = t.startIndex
    while i < t.endIndex { let j = t.index(i, offsetBy: 2); d.append(UInt8(t[i..<j], radix: 16)!); i = j }
    return d
}
func hx(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

// --- CBOR: RFC 8949 Appendix A vectors -------------------------------------------
let vectors: [(CBOR, String)] = [
    (.int(0), "00"), (.int(23), "17"), (.int(24), "1818"), (.int(100), "1864"), (.int(1000), "1903e8"),
    (.int(1_000_000), "1a000f4240"), (.int(-1), "20"), (.int(-100), "3863"), (.int(-1000), "3903e7"),
    (.text("IETF"), "6449455446"), (.bytes(hex("01020304")), "4401020304"),
    (.array([.int(1), .int(2), .int(3)]), "83010203"),
    (.map([(.text("a"), .int(1)), (.text("b"), .array([.int(2), .int(3)]))]), "a26161016162820203"),
    (.bool(false), "f4"), (.bool(true), "f5"), (.null, "f6"),
]
for (v, h) in vectors {
    check(hx(v.encoded()) == h, "encode \(h)")
    check((try? CBOR.decode(hex(h))) == v, "decode \(h)")
}
// Canonical key order: shorter encoded key first, then byte order.
check(hx(CBOR.map([(.text("type"), .int(1)), (.text("id"), .int(2))]).encoded()) == "a2626964026474797065" + "01", "canonical: id before type")
check(hx(CBOR.map([(.int(5), .int(0)), (.int(1), .int(0))]).encoded()) == "a201000500", "canonical: int keys ascending")
check((try? CBOR.decode(hex("0000"))) == nil, "decode rejects trailing bytes")
check((try? CBOR.decode(hex("5f"))) == nil, "decode rejects indefinite length")
check((try? CBOR.decode(hex("44010203"))) == nil, "decode rejects truncated bytes")

// --- Framing: the protocol doc's examples ---------------------------------------
check(Ctap.frames(cmd: Ctap.cmdMsg, payload: Ctap.getInfo, max: 20).map(hx) == ["83000104"], "frames: getInfo is 83 00 01 04")
check(Ctap.frames(cmd: Ctap.cmdPing, payload: hex("010203"), max: 20).map(hx) == ["810003010203"], "frames: ping 81 00 03 01 02 03")
let big = Data((0..<50).map { UInt8($0) })
let fs = Ctap.frames(cmd: Ctap.cmdMsg, payload: big, max: 20)
check(fs.count == 3 && fs[0].count == 20 && fs[1].count == 20 && fs[2].count == 15, "frames: 50 bytes at 20 per write is 17 + 19 + 14")
check(fs[1].first == 0x00 && fs[2].first == 0x01, "frames: continuation seq from 0")
do {   // round trip through the reassembler
    var r = Ctap.Reassembler(); var got: Ctap.Event?
    for f in fs { got = try r.feed(f) ?? got }
    check(got == Ctap.Event.message(big), "reassemble 3 frames")
} catch { check(false, "reassemble threw \(error)") }
do {
    var r = Ctap.Reassembler()
    check((try r.feed(hex("82000102"))) == Ctap.Event.keepalive(0x02), "keepalive 0x02 (waiting for the user)")
    check((try r.feed(hex("bf000106"))) == Ctap.Event.error(0x06), "framing error 0x06 (busy)")
    _ = try r.feed(hex("83000a0001020304"))
    check((try? r.feed(hex("01ffff"))) == nil, "out-of-order continuation is refused")
} catch { check(false, "events threw \(error)") }

// --- Requests ------------------------------------------------------------------
let cdh = Data(repeating: 0xAB, count: 32)
let ga = Ctap.getAssertion(rpId: "example.com", clientDataHash: cdh, allow: [], uv: true)
check(ga.first == 0x02, "getAssertion command byte")
if let m = try? CBOR.decode(ga.dropFirst()) {
    check(m[1]?.string == "example.com" && m[2]?.data == cdh && m[3] == nil, "getAssertion rpId, clientDataHash, no allowList")
    check(m[5]?["up"] == CBOR.bool(true) && m[5]?["uv"] == CBOR.bool(true), "getAssertion options up+uv")
} else { check(false, "getAssertion decodes") }
let ga2 = Ctap.getAssertion(rpId: "example.com", clientDataHash: cdh, allow: [hex("0102")], uv: false)
if let m = try? CBOR.decode(ga2.dropFirst()), case .array(let a)? = m[3] {
    check(a.count == 1 && a[0]["id"]?.data == hex("0102") && a[0]["type"]?.string == "public-key", "getAssertion allowList")
    check(m[5]?["uv"] == CBOR.bool(false), "getAssertion uv false")
} else { check(false, "getAssertion with allowList decodes") }
let mc = Ctap.makeCredential(rpId: "example.com", clientDataHash: cdh, userHandle: hex("75736572"), userName: "josh", algorithms: [-7, -8])
check(mc.first == 0x01, "makeCredential command byte")
if let m = try? CBOR.decode(mc.dropFirst()), case .array(let algs)? = m[4] {
    check(m[1]?.data == cdh && m[2]?["id"]?.string == "example.com", "makeCredential clientDataHash, rp")
    check(m[3]?["id"]?.data == hex("75736572") && m[3]?["name"]?.string == "josh", "makeCredential user")
    check(algs.count == 2 && algs[0]["alg"] == CBOR.int(-7) && algs[0]["type"]?.string == "public-key", "makeCredential pubKeyCredParams")
    check(m[7]?["rk"] == CBOR.bool(true), "makeCredential rk")
} else { check(false, "makeCredential decodes") }
check(hx(mc) == hx(Ctap.makeCredential(rpId: "example.com", clientDataHash: cdh, userHandle: hex("75736572"), userName: "josh", algorithms: [-7, -8])), "makeCredential deterministic")

// --- Responses -----------------------------------------------------------------
let credId = Data(repeating: 0xC1, count: 16)
var authReg = Data(repeating: 0x11, count: 32)                 // rpIdHash
authReg.append(0x45)                                             // flags UP|UV|AT
authReg.append(contentsOf: [0, 0, 0, 1])                         // signCount
authReg.append(Data(repeating: 0, count: 16))                    // AAGUID
authReg.append(contentsOf: [0x00, UInt8(credId.count)])
authReg.append(credId)
authReg.append(CBOR.map([(.int(1), .int(2))]).encoded())         // a stand-in COSE key
check(Ctap.credentialID(fromAuthData: authReg) == credId, "credential id from authData")
var noAT = authReg; noAT[32] = 0x05
check(Ctap.credentialID(fromAuthData: noAT) == nil, "no credential id without the AT flag")

let att = CBOR.map([(.text("alg"), .int(-7)), (.text("sig"), .bytes(hex("3045")))])
var regResp = Data([0x00])
regResp.append(CBOR.map([(.int(1), .text("packed")), (.int(2), .bytes(authReg)), (.int(3), att)]).encoded())
do {
    let r = try Ctap.parseRegistration(regResp)
    check(r.credentialID == credId && r.fmt == "packed", "registration credential id, KEY's format noted")
    let obj = try CBOR.decode(r.attestationObject)
    check(obj["fmt"]?.string == "none" && obj["authData"]?.data == authReg && obj["attStmt"] == CBOR.map([]), "attestation object is none with empty statement")
    check(hx(r.attestationObject).hasPrefix("a363666d74646e6f6e656761747453746d74a0"), "attestation object canonical: fmt none, attStmt {}")
    let p = try Ctap.parseRegistration(regResp, passAttestation: true)
    let po = try CBOR.decode(p.attestationObject)
    check(po["fmt"]?.string == "packed" && po["attStmt"] == att, "passAttestation keeps the KEY's statement")
} catch { check(false, "parseRegistration threw \(error)") }

let authA = Data(repeating: 0x22, count: 37)
var asResp = Data([0x00])
asResp.append(CBOR.map([
    (.int(1), .map([(.text("id"), .bytes(credId)), (.text("type"), .text("public-key"))])),
    (.int(2), .bytes(authA)), (.int(3), .bytes(hex("304402"))),
    (.int(4), .map([(.text("id"), .bytes(hex("75736572"))), (.text("name"), .text("josh"))])),
]).encoded())
do {
    let a = try Ctap.parseAssertion(asResp)
    check(a.credentialID == credId && a.authenticatorData == authA && a.signature == hex("304402") && a.userHandle == hex("75736572"), "assertion fields")
} catch { check(false, "parseAssertion threw \(error)") }
check((try? Ctap.parseAssertion(Data([0x27]))) == nil, "assertion refused (0x27) throws")
do { _ = try Ctap.parseAssertion(Data([0x2E])); check(false, "0x2E should throw") }
catch Ctap.Failure.status(let s) { check(s == 0x2E, "status 0x2E surfaces as .status") }
catch { check(false, "wrong error \(error)") }

// --- Passwords (9c) -----------------------------------------------------------
do {
    var r = Ctap.Reassembler()
    var ans = Data([0x00, 4]); ans.append(Data("josh".utf8)); ans.append(6); ans.append(Data("s3cr3t".utf8))
    var got: Ctap.Event?
    for f in Ctap.frames(cmd: Ctap.cmdAnswer, payload: ans, max: 8) { got = try r.feed(f) ?? got }
    check(got == Ctap.Event.answer(ans), "answer 0x84 reassembles across frames")
    let l = try Ctap.parseFill(ans)
    check(l.user == "josh" && l.password == "s3cr3t", "parseFill login")
    var noUser = Data([0x00, 0]); noUser.append(3); noUser.append(Data("abc".utf8))
    let l2 = try Ctap.parseFill(noUser)
    check(l2.user == "" && l2.password == "abc", "parseFill empty username")
} catch { check(false, "fill threw \(error)") }
for st: UInt8 in [0x02, 0x03, 0x05] {
    do { _ = try Ctap.parseFill(Data([st])); check(false, "status should throw") }
    catch Ctap.FillFailure.status(let s) { check(s == st, String(format: "fill status 0x%02X", st)) }
    catch { check(false, "wrong error") }
}
check((try? Ctap.parseFill(Data([0x00, 5, 0x61]))) == nil, "parseFill rejects a short body")
check((try? Ctap.parseFill(Data([0x00, 0, 1, 0x61, 0x62]))) == nil, "parseFill rejects trailing bytes")

// --- FILL request bytes (9d) -----------------------------------------------------
check(KeyLink.fillBody(site: "https://GitHub.com/login").map(hx) == "340a6769746875622e636f6d00", "FILL: host from a URL, lower-case, no username")
check(KeyLink.fillBody(site: "github.com", user: "josh").map(hx) == "340a6769746875622e636f6d046a6f7368", "FILL: with username")
check(KeyLink.fillBody(site: "github.com", user: String(repeating: "x", count: 101)).map(hx) == "340a6769746875622e636f6d00", "FILL: over-long username left out")
check(KeyLink.fillBody(site: "My Bank", appName: true).map(hx) == "34074d792042616e6b00", "FILL: app name kept as written")
check(KeyLink.fillBody(site: "bad site") == nil, "FILL: a domain with a space is refused")

// --- Checking authData -------------------------------------------------------
var good = Data(SHA256.hash(data: Data("webauthn.io".utf8)))
good.append(0x45); good.append(contentsOf: [0, 0, 0, 7]); good.append(Data(repeating: 0xAA, count: 16))
if let c = Ctap.check(authData: good, rpId: "webauthn.io") {
    check(c.rpHashMatches && c.up && c.uv && c.at && c.signCount == 7, "check: good authData")
    check(c.problems(uvRequired: true, creating: true).isEmpty, "check: no problems")
} else { check(false, "check: parses") }
if let c = Ctap.check(authData: good, rpId: "example.com") {
    check(!c.rpHashMatches && !c.problems(uvRequired: false, creating: false).isEmpty, "check: wrong site is a problem")
} else { check(false, "check: parses 2") }
var noUV = good; noUV[32] = 0x41
if let c = Ctap.check(authData: noUV, rpId: "webauthn.io") {
    check(c.problems(uvRequired: true, creating: true).count == 1 && c.problems(uvRequired: false, creating: true).isEmpty, "check: UV only matters when required")
} else { check(false, "check: parses 3") }


// --- Nostr over Bluetooth: the API request bytes (KeyApi.swift, ApiWire) ----------
do {
    let r = ApiRequest(method: "POST", host: "localhost", path: "/api/sign",
                       headers: ["x-favilla-session": "ab", "Content-Type": "application/json", "X-Favilla-Ctr": "7"],
                       body: Data("{}".utf8), timeout: 10)
    // 02 | 0900 "/api/sign" | 02 hdrs: 01 0200 "ab", 03 0100 "7" | 0200 "{}"
    check(ApiWire.encode(r).map(hx) == "02" + "0900" + hx(Data("/api/sign".utf8)) + "02" + "010200" + hx(Data("ab".utf8)) + "030100" + hx(Data("7".utf8)) + "0200" + hx(Data("{}".utf8)),
          "API: POST /api/sign with two KEY headers, Content-Type dropped")
    var g = r; g.method = "get"; g.headers = [:]; g.body = Data()
    check(ApiWire.encode(g).map(hx) == "01" + "0900" + hx(Data("/api/sign".utf8)) + "00" + "0000", "API: GET, no headers, empty body")
    var bad = r; bad.path = "/index.html"
    check(ApiWire.encode(bad) == nil, "API: only /api/ paths")
    bad = r; bad.method = "PUT"
    check(ApiWire.encode(bad) == nil, "API: only GET and POST")
    bad = r; bad.body = Data(count: ApiWire.bodyMax + 1)
    check(ApiWire.encode(bad) == nil, "API: body over 32 KB refused")
    let ans = hex("c800" + "01" + "0200") + Data("{}".utf8)
    check(ApiWire.decodeAnswer(ans) == ApiResponse(status: 200, contentType: "application/json", body: Data("{}".utf8)), "API answer: 200 JSON")
    check(ApiWire.decodeAnswer(hex("9101" + "00" + "0000")) == ApiResponse(status: 401, contentType: "", body: Data()), "API answer: 401 empty")
    check(ApiWire.decodeAnswer(hex("c800" + "01" + "0300") + Data("{}".utf8)) == nil, "API answer: length mismatch refused")
    check(ApiWire.decodeAnswer(hex("0000" + "01" + "0000")) == nil, "API answer: status 0 refused")
}
check(WifiTransport.isLocal("192.168.20.24") && WifiTransport.isLocal("favilla-8fc17c68.local") && WifiTransport.isLocal("10.0.0.5:80"), "Wi-Fi: local addresses")
check(WifiTransport.isLocal("172.20.1.1") && !WifiTransport.isLocal("172.32.1.1"), "Wi-Fi: 172.16/12 only")
check(!WifiTransport.isLocal("relay.damus.io") && !WifiTransport.isLocal("8.8.8.8") && !WifiTransport.isLocal("favillakey.io"), "Wi-Fi: internet hosts refused")
UserDefaults.standard.removeObject(forKey: WifiTransport.hostKey)
check(WifiTransport.target(for: "192.168.1.9") == "192.168.1.9" && WifiTransport.target(for: "example.com") == nil, "Wi-Fi: page host used only when local")
UserDefaults.standard.set("192.168.20.24", forKey: WifiTransport.hostKey)
check(WifiTransport.target(for: "key.bluetooth") == "192.168.20.24" && WifiTransport.target(for: "relay.damus.io") == "192.168.20.24", "Wi-Fi: a non-local page host goes to the saved KEY address, never the internet")
UserDefaults.standard.removeObject(forKey: WifiTransport.hostKey)

extension Optional {
    struct Nil: Error {}
    func unwrap() throws -> Wrapped { guard let v = self else { throw Nil() }; return v }
}

// --- App channel (9g-9j): the firmware's tests/app_chan_vector.py and a pairing vector
let chK = Data((0..<32).map { UInt8($0) }), chCid = hex("0102030405060708")
let chCreds = Credentials(key: chK, clientId: chCid)
let chSite = Data("github.com".utf8)
let chFill = AppChannel.request(AppChannel.cFill, chCreds, ctr: 1, body: Data([UInt8(chSite.count)]) + chSite + Data([0]))
check(hx(chFill) == "340102030405060708010000000a6769746875622e636f6d00265b05341089fecfecbf38a64ad8cd9b", "channel: FILL request matches the firmware vector")
let chReps = AppChannel.reports(chFill)
check(chReps.count == 1 && hx(chReps[0]) == "102900340102030405060708010000000a6769746875622e636f6d00265b05341089fecfecbf38a64ad8cd9b0000000000000000000000000000000000000000", "channel: FILL as one 64-byte report")
do {
    let a = try AppChannel.open(hex("b301020304050607080100000028d19f4993eeb43c3a8a7c7b42a0f5460751b18c72ecec29f5e994ab94"), chCreds)
    check(a.rsp == 0xB3 && a.ctr == 1, "channel: login answer type and counter")
    let l = try Ctap.parseFill(a.body)
    check(l.user == "josh" && l.password == "secret", "channel: login answer decrypts to josh / secret")
} catch { check(false, "channel: open threw \(error)") }
var chBad = [UInt8](hex("b301020304050607080100000028d19f4993eeb43c3a8a7c7b42a0f5460751b18c72ecec29f5e994ab94")); chBad[14] ^= 1
check((try? AppChannel.open(Data(chBad), chCreds)) == nil, "channel: a changed answer fails the mac")
do { _ = try AppChannel.open(hex("bf3408"), chCreds); check(false, "unmac'd error should throw") }
catch AppChannel.Failure.unauthenticated(let c, let st) { check(c == 0x34 && st == 0x08, "channel: [0xBF][cmd][status] without a mac") }
catch { check(false, "channel: wrong error \(error)") }
check(hx(AppChannel.request(AppChannel.cTime, chCreds, ctr: 2, body: AppChannel.timeBody(Date(timeIntervalSince1970: 1794000000)))) == "39010203040506070802000000000000006aee4480813ed68562427b5fe1b240e6ed18367a", "channel: TIME request (time big endian)")
check(hx(AppChannel.request(AppChannel.cList, chCreds, ctr: 3, body: AppChannel.listBody(start: 12))) == "37010203040506070803000000000ccdcd0ca6e038e4d7eca92ee3fa998c03", "channel: LIST request (start big endian)")
do {
    let a = try AppChannel.open(hex("b7010203040506070804000000ecc2f50768fb54d5011dbb3f7c5ca3ba09c7144bf9e72eae"), chCreds)
    check(a.rsp == 0xB7 && hx(a.body) == "0006313233343536", "channel: OTP answer decrypts to 123456")
    let b = try AppChannel.open(hex("b6010203040506070805000000388634416e9c9536a3ea657f23b492b99746e0c4a56aee256fe01d61c8d780474c529226d5f4f5d829a7533c035b23cf96bef1437c149f6bb705e9be7ef3e1164ded441738ed50ca4cb3bcf67698baf4d358"), chCreds)
    check(b.body == Data([0x00, 0x40]) + Data((0..<64).map { UInt8($0) }), "channel: a 66-byte answer decrypts across keystream blocks")
} catch { check(false, "channel: OTP/LIST open threw \(error)") }
do {   // a long message: reports and reassembly, several reports per notification
    let long = Data((0..<300).map { UInt8($0 & 0xFF) })
    let rs = AppChannel.reports(long)
    check(rs.count == 5 && rs.allSatisfy { $0.count == 64 } && rs[1][0] == 0x11 && rs[1][1] == 1, "channel: 300 bytes is 5 reports")
    var r = AppChannel.Reassembler()
    var got: [Data] = []
    for w in AppChannel.writes(long, perWrite: 2) { got += try r.feed(w) }
    check(got == [long], "channel: reassembles from multi-report notifications")
    var r2 = AppChannel.Reassembler()
    check((try? r2.feed(rs[0] + rs[2])) == nil, "channel: a skipped report is refused")
} catch { check(false, "channel: reassembly threw \(error)") }
do {   // pairing: fixed keys (scalars 0x11.. and 0x22..), nonce 00..0f; vector from the doc's formulas
    let ext = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
    let keyP = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
    let p = AppChannel.Pairing(priv: ext, nonce: Data((0..<16).map { UInt8($0) }))
    check(hx(p.extPub) == "040217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed194a7debcb97712d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794", "pairing: extPub")
    check(hx(p.commit) == "20" + "37f30e77e7bf6bb078fef09cc2d457eb6fc34ab7183fac0e6762f6d3effb2beb", "pairing: commitment")
    check(p.reveal.count == 1 + 65 + 16 && p.reveal.first == 0x22, "pairing: reveal")
    let a0 = Data([0xA0]) + keyP.publicKey.x963Representation + chCid
    let (c, code) = try p.derive(a0)
    check(hx(c.key) == "123bc42d720cc86a8479e8bd7bbc559bdf29049cf8488b8cc543a6b20de16884" && c.clientId == chCid, "pairing: channel key")
    check(code == "465988" && AppChannel.spaced(code) == "465 988", "pairing: 6-digit code")
} catch { check(false, "pairing threw \(error)") }

do {   // the firmware's own pairing vector (tests/app_pair_vector.py, issue #2, 7 Nov 2026), byte for byte
    let ext = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
    let keyP = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
    let p = AppChannel.Pairing(priv: ext, nonce: Data((0x30..<0x40).map { UInt8($0) }))
    check(hx(p.commit) == "20854b2f2a3661f931f55ebc63ad519fcd2a4da9ab460c1ac5aafa054d2cbcebf5", "pair vector: 1. PAIR_COMMIT")
    let a0 = hex("a004d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf350185e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285a1a2a3a4a5a6a7a8")
    check(a0 == Data([0xA0]) + keyP.publicKey.x963Representation + hex("a1a2a3a4a5a6a7a8"), "pair vector: 2. R_PAIR_KEY is the KEY's public key and client id")
    check(hx(p.reveal) == "22040217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed194a7debcb97712d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794303132333435363738393a3b3c3d3e3f", "pair vector: 3. PAIR_REVEAL")
    let (c, code) = try p.derive(a0)
    check(hx(c.key) == "123bc42d720cc86a8479e8bd7bbc559bdf29049cf8488b8cc543a6b20de16884", "pair vector: K")
    check(hx(c.clientId) == "a1a2a3a4a5a6a7a8", "pair vector: clientId")
    check(AppChannel.spaced(code) == "465 988", "pair vector: code 465 988")
    let done = try AppChannel.open(hex("a1a1a2a3a4a5a6a7a80000000000f25fd59a50bed1987b5e5dd15c8b68d3"), c)
    check(done.rsp == AppChannel.rPairDone && done.ctr == 0 && done.body == Data([0x00]), "pair vector: 4. R_PAIR_DONE paired, mac checks with K")
    check(hx(AppChannel.request(AppChannel.cHello, c, ctr: 1)) == "30a1a2a3a4a5a6a7a8010000007de3085ed4b493e255cfa9a3d2a6090c", "pair vector: 5. HELLO ctr 1")
    var tampered = [UInt8](hex("a1a1a2a3a4a5a6a7a80000000000f25fd59a50bed1987b5e5dd15c8b68d3")); tampered[13] = 0x0B
    check((try? AppChannel.open(Data(tampered), c)) == nil, "pair vector: R_PAIR_DONE with a changed status fails the mac")
} catch { check(false, "pair vector threw \(error)") }

do {   // NOSTR over Bluetooth (9k): the API request and its encrypted answer on the app channel
    let r = ApiRequest(method: "POST", host: "key.bluetooth", path: "/api/sign",
                       headers: ["X-Favilla-Session": "ab", "X-Favilla-Ctr": "7"], body: Data("{}".utf8), timeout: 10)
    let body = try ApiWire.encode(r).unwrap()
    check(hx(AppChannel.request(AppChannel.cApi, chCreds, ctr: 9, body: body)) == "3a0102030405060708090000000209002f6170692f7369676e0201020061620301003702007b7db3a5818f1917445f2fb1a6c10a87a601",
          "API on the channel: 0x3A request with mac (firmware app_chan_vector functions)")
    let a = try AppChannel.open(hex("b80102030405060708090000004304df428bf8220c3b568bdb6a78dd36c4129891e9aefc"), chCreds)
    check(a.rsp == AppChannel.rApi && a.ctr == 9, "API answer: 0xB8, counter echoed")
    check(ApiWire.decodeAnswer(a.body) == ApiResponse(status: 200, contentType: "application/json", body: Data("{}".utf8)), "API answer: decrypts to 200 JSON {}")
    // A 20 KB body: over 255 reports, so the index wraps from 255 to 0.
    var big = r; big.body = Data((0..<20_000).map { UInt8($0 & 0xFF) })
    let msg = AppChannel.request(AppChannel.cApi, chCreds, ctr: 10, body: try ApiWire.encode(big).unwrap())
    let reps = AppChannel.reports(msg, limit: AppChannel.msgMaxApi)
    check(reps.count == 1 + Int((Double(msg.count - 61) / 62).rounded(.up)) && reps[255][1] == 255 && reps[256][1] == 0 && reps[257][1] == 1, "API: report index wraps 255 to 0")
    var ra = AppChannel.Reassembler(limit: AppChannel.msgMaxApi)
    var got: [Data] = []
    for w in AppChannel.writes(msg, perWrite: 8, limit: AppChannel.msgMaxApi) { got += try ra.feed(w) }
    check(got == [msg], "API: 20 KB message reassembles across the wrap")
    var small = AppChannel.Reassembler()
    check((try? small.feed(reps[0])) == nil, "API: the default reassembler still refuses messages over 1088 bytes")
} catch { check(false, "API channel threw \(error)") }

do {   // issue #9: a 1.2 KB answer in three notifications (MTU 527: 8 + 8 + 4 reports), the log, the keystream limit
    let body = Data([0xC8, 0x00, 0x01]) + Data([0x90, 0x04]) + Data(repeating: 0x41, count: 1168)   // 200, JSON, 1168 bytes
    var m = Data([AppChannel.rApi]) + chCreds.clientId + Data([9, 0, 0, 0]) + AppChannel.keystream(body, rsp: AppChannel.rApi, ctr: 9, chCreds)
    m += AppChannel.h(chCreds.key, Data("RSP".utf8) + m).prefix(16)
    check(m.count == 1202, "issue #9: the answer is 1202 bytes, as on the bench")
    let reps = AppChannel.reports(m, limit: AppChannel.msgMaxApi)
    check(reps.count == 20, "issue #9: 20 reports")
    let notes = [Data(reps[0..<8].joined()), Data(reps[8..<16].joined()), Data(reps[16..<20].joined())]
    check(LinkLog.describe(notes[0]) == "start 1202, cont 1-7" && LinkLog.describe(notes[2]) == "cont 16-19", "log: notification report headers")
    var ra = AppChannel.Reassembler(limit: AppChannel.msgMaxApi)
    var got: [Data] = []
    for (i, n) in notes.enumerated() {
        got += try ra.feed(n)
        if i == 0 { check(ra.progress.have == 495 && ra.progress.want == 1202, "log: progress after the first notification") }
    }
    check(got == [m], "issue #9: three notifications reassemble to the answer")
    let a = try AppChannel.open(got[0], chCreds)
    check(a.rsp == AppChannel.rApi && a.ctr == 9 && ApiWire.decodeAnswer(a.body)?.body.count == 1168, "issue #9: opens and decodes to 200 with 1168 bytes")
    // 11ad (issue #20): a 9000-byte body crosses block 255; the first 8160 bytes
    // keep the one-byte index, the rest use [0xFF][i u16 LE]. Same vector as
    // host/chan_enc_test.cpp: K = 00..1F, clientId A0..A7, rsp R_API, ctr 9.
    do {
        let vk = Credentials(key: Data((0..<32).map { UInt8($0) }), clientId: Data((0..<8).map { UInt8(0xA0 + $0) }))
        let long = Data((0..<9000).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) })
        let e = AppChannel.keystream(long, rsp: AppChannel.rApi, ctr: 9, vk)
        let short = AppChannel.keystream(long.prefix(8160), rsp: AppChannel.rApi, ctr: 9, vk)
        check(e.prefix(8160) == short, "11ad: the first 8160 bytes are the old scheme's bytes")
        let ke = AppChannel.h(vk.key, Data("FAVILLA-CHAN-ENC-1".utf8))
        var seed = Data([AppChannel.rApi]) + vk.clientId + Data([9, 0, 0, 0]) + Data([0xFF, 0xFF, 0x00])
        var ks = AppChannel.h(ke, seed)
        check((0..<32).allSatisfy { e[8160 + $0] ^ long[8160 + $0] == ks[$0] }, "11ad: block 255 is H(Ke, ... || FF FF 00)")
        seed = Data([AppChannel.rApi]) + vk.clientId + Data([9, 0, 0, 0]) + Data([0xFF, 0x00, 0x01])
        ks = AppChannel.h(ke, seed)
        check((0..<32).allSatisfy { e[8192 + $0] ^ long[8192 + $0] == ks[$0] }, "11ad: block 256 is H(Ke, ... || FF 00 01)")
        check(AppChannel.keystream(e, rsp: AppChannel.rApi, ctr: 9, vk) == long, "11ad: round-trips")
        var big = Data([AppChannel.rApi]) + vk.clientId + Data([9, 0, 0, 0]) + e
        big += AppChannel.h(vk.key, Data("RSP".utf8) + big).prefix(16)
        check((try? AppChannel.open(big, vk))?.body == long, "11ad: a 9000-byte encrypted answer opens")
    }
    // 11ax (issue #30): PW_SAVE's body crosses encrypted, 0x47 in the answer
    // byte's place. Vector from the doc and tests/pw_save_test.cpp.
    do {
        let vk = Credentials(key: Data((0..<32).map { UInt8($0) }), clientId: Data((0..<8).map { UInt8(0xA0 + $0) }))
        let plain = try AppChannel.pwSaveBody(id: nil, site: "proton.me", user: "favillakey", pass: "hunter2", note: "").get()
        check(hx(plain) == "00000000000000000970726f746f6e2e6d650a666176696c6c616b65790768756e7465723200", "11ax: PW_SAVE body for a new entry")
        let msg = AppChannel.request(AppChannel.cPwSave, vk, ctr: 7, body: plain)
        check(hx(msg.subdata(in: 13..<(msg.count - 16))) == "2ecc7f5386084dacbafe031c7f0a0a26a881f92d9ac2ea98b02fc77c89b62f713c3a64d57f01", "11ax: PW_SAVE body encrypted as the firmware's vector")
        check(msg.suffix(16) == AppChannel.h(vk.key, Data("REQ".utf8) + msg.prefix(msg.count - 16)).prefix(16), "11ax: PW_SAVE mac over the ciphertext")
        let del = AppChannel.request(AppChannel.cPwDelete, vk, ctr: 8, body: AppChannel.pwDeleteBody([Data(repeating: 1, count: 8)])!)
        check(hx(del.subdata(in: 13..<22)) == "010101010101010101", "11ax: PW_DELETE body stays in clear")
        check(AppChannel.pwSaveBody(id: nil, site: "a.com", user: "x", pass: "", note: "") == .failure(.needsPassword), "11ax: a new entry needs a password")
        check(AppChannel.pwSaveBody(id: Data(count: 8), site: "a.com", user: "x\ny", pass: "", note: "") == .failure(.control("username")), "11ax: control characters refused")
        check(AppChannel.pwSaveBody(id: Data(count: 8), site: String(repeating: "a", count: 200), user: "", pass: "", note: "") == .failure(.siteTooLong), "11ax: site over 199 bytes refused")
        check(AppChannel.parsePwResult(Data([1] + [UInt8](repeating: 9, count: 8) + [0])) == AppChannel.PwResult(state: 1, id: Data(repeating: 9, count: 8), reason: 0), "11ax: PW_RESULT parses")
    }
    // Bringing passwords over (firmware issue #177): the hand-over is FIDO CXF 1.0. Held to
    // Tests/cxf_import_vectors.json, the same file as the Android app's.
    do {
        let data = FileManager.default.contents(atPath: "Tests/cxf_import_vectors.json") ?? Data()
        let V = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        check(!V.isEmpty, "cxf: the vector file is read")
        let e = V["expect"] as? [String: Any] ?? [:]
        func n(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? -1 }
        if let got = VaultImport.readCxf(V["export"] as? [String: Any] ?? [:]) {
            check(got.exporter == e["exporter"] as? String && got.passkeys == n(e["passkeys"]) && got.passkeySites == e["passkeySites"] as? [String] ?? ["?"]
                  && got.noPassword == n(e["noPassword"]) && got.other == n(e["other"]), "cxf: what the hand-over held")
            let rows = e["rows"] as? [[String: String]] ?? []
            check(rows.count == got.rows.count && !rows.isEmpty, "cxf: the number of rows")
            for (i, x) in rows.enumerated() where i < got.rows.count {
                let g = got.rows[i]
                check([x["url"], x["name"], x["user"], x["pass"], x["note"], x["otp"]] == [g.url, g.name, g.user, g.pass, g.note, g.otp], "cxf: row \(i)")
            }
            check(!got.rows.contains { $0.name == "Passkey only" || $0.pass.contains("not-a-real-key") || $0.note.contains("not-a-real-key") || $0.otp.contains("not-a-real-key") }, "cxf: a passkey never becomes a row")
            func plan(_ name: String, _ records: Int) {
                let x = e[name] as? [String: Any] ?? [:]
                var on = VaultImport.OnKey()
                for q in (V["onKey"] as? [String: Any])?["pairs"] as? [[String: String]] ?? [] { on.pairs.insert(VaultImport.key(q["site"] ?? "", q["user"] ?? "")) }
                on.records = records
                let p = VaultImport.plan(got.rows, source: got.exporter, onKey: on)
                check(p.items.map { ($0.kind == .code ? "code " : "password ") + $0.label } == x["items"] as? [String] ?? ["?"], "cxf \(name): the items")
                check(p.skipped.map { [$0.label, $0.why] } == x["skipped"] as? [[String]] ?? [["?"]], "cxf \(name): what is skipped and why")
                let c = x["counts"] as? [String: Any] ?? [:], k = p.counts
                check(k == VaultImport.Counts(passwords: n(c["passwords"]), codes: n(c["codes"]), already: n(c["already"]), noFit: n(c["noFit"]), noRoom: n(c["noRoom"]), leftOut: n(c["leftOut"])), "cxf \(name): the numbers")
                if name == "plan" {
                    check(p.items.first { $0.site == "bank.example" }?.note == x["bankNote"] as? String, "cxf: the note")
                    let mc = x["mailCode"] as? [String: Any] ?? [:]
                    let code = p.items.first { $0.kind == .code && $0.site == "mail.example.org" }
                    check(code.map { Int($0.digits) } == n(mc["digits"]) && code.map { Int($0.period) } == n(mc["period"]) && code.map { hx($0.secret) } == mc["secretHex"] as? String, "cxf: a code with no login")
                    check(p.items.filter { $0.site == "github.com" }.map { $0.body.first ?? 0 } == [0x01, 0x02], "cxf: a code goes as IMPORT_ITEM kind 0x02 under its login's site")
                }
            }
            plan("plan", n((V["onKey"] as? [String: Any])?["records"]))
            plan("planFull", n((V["full"] as? [String: Any])?["records"]))
        } else { check(false, "cxf: the hand-over is read") }
        check(VaultImport.readCxf(["hello": 1]) == nil, "cxf: what is not CXF is refused")
        check(VaultImport.readCxf(["accounts": [["items": [7, "x", ["credentials": "no"]]]]])?.rows.count == 0, "cxf: odd shapes give no rows")
        let plain = VaultImport.readCxf(["items": [["title": "Plain", "scope": ["urls": ["https://plain.example"]], "credentials": [["type": "basic-auth", "username": "u", "password": "p"]]]]])
        check(plain?.rows.count == 1 && plain?.rows.first?.user == "u" && plain?.rows.first?.pass == "p", "cxf: one account alone, plain strings")
        // The iPhone hands a code's secret over as bytes: base32 and back.
        check(VaultImport.base32Text(Data("Hello!".utf8) + Data([0xDE, 0xAD, 0xBE, 0xEF])) == "JBSWY3DPEHPK3PXP" && VaultImport.base32Text(Data("1234567890".utf8)) == "GEZDGNBVGY3TQOJQ", "cxf: base32 of a secret")
        check(VaultImport.base32(VaultImport.base32Text(Data([1, 2, 3]))) == Data([1, 2, 3]) && VaultImport.base32(VaultImport.base32Text(Data([0xFF]))) == Data([0xFF]), "cxf: base32 round trip, odd lengths")
    }
    // 11bf (issue #36): IMPORT_ITEM bodies, encrypted with 0x4C (the doc's vectors).
    do {
        let vk = Credentials(key: Data((0..<32).map { UInt8($0) }), clientId: Data((0..<8).map { UInt8(0xA0 + $0) }))
        let pw = VaultImport.Item(kind: .password, site: "github.com", user: "favillakey", pass: "hunter2", note: "from Bitwarden")
        check(hx(pw.body) == "010a6769746875622e636f6d0a666176696c6c616b65790768756e746572320e66726f6d2042697477617264656e", "11bf: password item body")
        let m1 = AppChannel.request(AppChannel.cImportItem, vk, ctr: 9, body: pw.body)
        check(hx(m1.subdata(in: 13..<(m1.count - 16))) == "40eecc09628efbdf463d6975b48102cbd1c7754fff37d52cb738766404b6319f6a18b995bf244df0129fc8e0258c", "11bf: password item encrypted as the firmware's vector")
        let code = VaultImport.Item(kind: .code, site: "github.com", user: "favillakey", digits: 6, period: 30, secret: Data([0x48,0x65,0x6c,0x6c,0x6f,0x21,0xde,0xad,0xbe,0xef]))
        check(hx(code.body) == "020a6769746875622e636f6d0a666176696c6c616b6579061e0a48656c6c6f21deadbeef", "11bf: one-time code item body")
        let m2 = AppChannel.request(AppChannel.cImportItem, vk, ctr: 10, body: code.body)
        check(hx(m2.subdata(in: 13..<(m2.count - 16))) == "22e22922fd54b25add3423b08cd0d9f747adfcc007fc08df82b00f19b05278715a50a708", "11bf: one-time code item encrypted as the firmware's vector")
        // Base32 and otpauth.
        check(VaultImport.base32("JBSWY3DPEHPK3PXP") == Data("Hello!".utf8) + Data([0xDE, 0xAD, 0xBE, 0xEF]), "11bf: base32 decodes")
        check(VaultImport.parseOtp("otpauth://totp/GitHub:favillakey?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&digits=8&period=60")
              == .success(.init(digits: 8, period: 60, secret: Data("Hello!".utf8) + Data([0xDE, 0xAD, 0xBE, 0xEF]), account: "favillakey")), "11bf: otpauth TOTP parses")
        if case .failure = VaultImport.parseOtp("otpauth://hotp/X?secret=JBSWY3DPEHPK3PXP&counter=1") {} else { check(false, "11bf: HOTP skipped") }
        if case .failure = VaultImport.parseOtp("otpauth://totp/X?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256") {} else { check(false, "11bf: SHA256 skipped") }
        // CSV readers and the plan.
        let bw = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n" +
                 ",,login,GitHub,\"two\nlines\",,0,https://www.GitHub.com/login,favillakey,hunter2,JBSWY3DPEHPK3PXP\n" +
                 ",,note,Secret note,hi,,0,,,,\n" +
                 ",,login,Dup,,,0,https://example.com,me,pw,\n" +
                 ",,login,Old bank,,,0,https://bank.com,me,pw2,otpauth://hotp/Bank?secret=JBSWY3DPEHPK3PXP\n"
        let r = VaultImport.rows(csv: bw)
        check(r?.source == "Bitwarden" && r?.rows.count == 3, "11bf: Bitwarden CSV read, notes rows left out")
        var on = VaultImport.OnKey(); on.pairs.insert(VaultImport.key("example.com", "me"))
        let p = VaultImport.plan(r?.rows ?? [], source: "Bitwarden", onKey: on)
        check(p.passwords == 2 && p.codes == 1, "11bf: plan has 2 passwords and 1 code")
        check(p.items.first?.site == "github.com" && p.items.first?.note == "two / lines", "11bf: site normalised, note line break folded")
        check(p.items.contains { $0.kind == .code && $0.site == "github.com" && $0.user == "favillakey" }, "11bf: code saved under the login's site")
        check(p.skipped.contains { $0.why == "already on the KEY" } && p.skipped.contains { $0.why.contains("HOTP") }, "11bf: duplicate and HOTP skipped")
        // 1 Dec: one login listed under several of a site's addresses is one entry.
        let fam = [VaultImport.Row(url: "https://accounts.google.com/signin", user: "me@x.com", pass: "pw1", otp: "JBSWY3DPEHPK3PXP"),
                   VaultImport.Row(url: "https://myaccount.google.com", user: "ME@x.com", pass: "pw1"),
                   VaultImport.Row(url: "https://www.google.com", user: "me@x.com", pass: "other"),
                   VaultImport.Row(url: "https://mail.example.com", user: "me", pass: "pw")]
        var held = VaultImport.OnKey(); held.pairs.insert(VaultImport.key("example.com", "me"))
        let fp = VaultImport.plan(fam, source: "t", onKey: held)
        check(fp.items.filter { $0.kind == .password }.map(\.site) == ["accounts.google.com", "google.com"], "family: the same password twice is one entry; a different password keeps its own")
        check(fp.skipped.contains { $0.why.hasPrefix("same login as") } && fp.skipped.contains { $0.why == "already on the KEY" }, "family: twin skipped, and a login the KEY holds under the main name")
        let fp2 = VaultImport.plan(Array(fam.prefix(2)), source: "t", onKey: VaultImport.OnKey())
        check(fp2.passwords == 1 && fp2.items.first?.site == "google.com", "family: the one entry takes the site's main name")
        check(fp2.items.contains { $0.kind == .code && $0.site == "google.com" }, "family: the code follows its login")
        let apple = VaultImport.rows(csv: "Title,URL,Username,Password,Notes,OTPAuth\r\nX,https://x.com/,a,b,,\r\n")
        check(apple?.source == "Apple Passwords" && apple?.rows.first?.url == "https://x.com/", "11bf: Apple Passwords CSV read")
        let st = VaultImport.parseStatus(Data([2, 0, 3, 0, 1, 0, 0x12]))
        check(st == .init(state: 2, reason: 0, saved: 3, failed: 1, last: 0x12), "11bf: IMPORT_STATUS parses")
        let st2 = VaultImport.parseStatus(Data([2, 0, 5, 0, 2, 0, 0x17, 3, 1, 0, 7, 0, 3, 0x00, 0x17, 0x00]))
        check(st2?.ext == true && st2?.queued == 3 && st2?.kept == 1 && st2?.done == 7 && st2?.results == [0x00, 0x17, 0x00], "11bh: IMPORT_STATUS pipelining bytes parse")
    }
    // 11bi (issue #38): Apple's password rules -> GEN_PW, and its answer.
    do {
        check(NewPassword.genBody(NewPassword.rules(nil), kind: 1).map { $0 } == [0x01, 0x14, 0x14, 0x0F, 0x0F, 0x00], "11bi: GEN_PW with no rules is 01 14 14 0F 0F 00")
        let r = NewPassword.rules("required: lower; required: upper; required: digit; required: [-().&@?'#,/\"+]; minlength: 8; maxlength: 16;")
        check(r.minLen == 8 && r.maxLen == 16 && r.required == 0x0F && r.allowed == 0x0F && r.specials.contains("@") && !r.specials.contains(" "), "11bi: rules with a special set")
        let a = NewPassword.rules("allowed: lower, upper, digit; minlength: 12")
        check(!a.allowsSpecial && a.required & 0x08 == 0 && a.minLen == 12 && a.maxLen == 64, "11bi: letters and digits only")
        for _ in 0..<200 {
            let p = NewPassword.make(r), q = NewPassword.make(NewPassword.Rules(), plain: true)
            check(p.count == 16 && p.contains(where: \.isLowercase) && p.contains(where: \.isUppercase) && p.contains(where: \.isNumber) && p.contains(where: { "-().&@?'#,/\"+".contains($0) }), "made on the iPhone: follows the site's rules")
            check(q.count == 20 && q.allSatisfy { $0.isLetter || $0.isNumber } && zip(q, q.dropFirst()).allSatisfy { $0 != $1 }, "made on the iPhone: letters and digits, none twice in a row")
        }
        check(NewPassword.parseGen(Data([0, 3]) + Data("aB3".utf8)) == .success("aB3"), "11bi: R_GEN_PW parses")
        check(NewPassword.parseGen(Data([0x06, 0])) == .failure(.status(0x06)), "11bi: R_GEN_PW refusal")
        check(NewPassword.parseGen(Data([0x11, 0])) == .failure(.status(0x11)) && NewPassword.parseGen(Data([0x11])) == .failure(.status(0x11)), "11eo: R_GEN_PW S_BUDGET is a refusal, with or without a length byte")
        check(NewPassword.genText(0x11) == "Enter your PIN on the KEY, then try again.", "11eo: S_BUDGET asks for the PIN on the KEY")
        check(AppChannel.pwFailedText(0x11).hasPrefix("The vault limit needs your PIN") && AppChannel.pwFailedText(0x05) == AppChannel.pwStatusText(0x05), "11eo: a save that failed on the limit says so")
        let saveBody = try AppChannel.pwSaveBody(id: Data(count: 8), site: "a.com", user: "u", pass: "p", note: "", flags: 0x01).get()
        check(saveBody.last == 0x01 && saveBody.count == 8 + 6 + 2 + 2 + 1 + 1, "11bi: PW_SAVE carries the flags byte")
        NewPassword.recordFill(site: "a.com", user: "u", password: "p")
        check(NewPassword.justFilled(site: "A.com", user: "U", password: "p") && NewPassword.justFilled(site: "https://www.a.com/login", user: "u", password: "p"), "11bi: a fill is recognised, also when iOS asks twice or names the site with www")
        check(!NewPassword.justFilled(site: "a.com", user: "u", password: "other") && !NewPassword.justFilled(site: "b.com", user: "u", password: "p"), "11bi: another password or site is not")
        check(NewPassword.name("My App", isApp: true) == "My App" && NewPassword.name("https://WWW.Shop.com/a", isApp: false) == "shop.com", "names: an app keeps its name, a site is its host")
        check(NewPassword.same("my app", "My App", isApp: true) && NewPassword.same("www.shop.com", "shop.com", isApp: false) && !NewPassword.same("shop.com.au", "shop.com", isApp: false), "names: matched to the KEY's entries")
    }
    check(LinkLog.path(of: try ApiWire.encode(ApiRequest(method: "GET", host: "", path: "/api/pair/sas?pair_id=7", headers: [:], body: Data(), timeout: 5)).unwrap()) == "GET /api/pair/sas", "log: path without its query")
} catch { check(false, "issue #9 tests threw \(error)") }

do {   // answer bodies: OTP and LIST
    check((try? AppChannel.parseOtp(hex("0006313233343536"))) == "123456", "OTP body: the code")
    check((try? AppChannel.parseOtp(hex("03"))) == nil, "OTP body: no code saved throws")
    check((try? AppChannel.parseOtp(hex("0006313233"))) == nil, "OTP body: short throws")
    var l = hex("00000203")                                   // total 2, count 2
    l += hex("00") + Data([10]) + Data("github.com".utf8) + Data([4]) + Data("josh".utf8)
    l += hex("01") + Data([11]) + Data("webauthn.io".utf8) + Data([2]) + Data("jc".utf8)
    l += hex("22") + Data(repeating: 0xAB, count: 34) + Data([3]) + hex("010203")
    l += hex("00")
    l[3] = 2
    let page = try AppChannel.parseList(l)
    check(page.total == 2 && !page.more && page.entries.count == 2, "LIST body: header and more")
    check(page.entries[0] == AppChannel.ListEntry(passkey: false, site: "github.com", user: "josh"), "LIST body: password entry")
    check(page.entries[1].passkey && page.entries[1].site == "webauthn.io" && page.entries[1].credentialID == Data(repeating: 0xAB, count: 34) && page.entries[1].userHandle == hex("010203"), "LIST body: passkey entry")
    check((try? AppChannel.parseList(l.dropLast())) == nil, "LIST body: missing more byte throws")
    check((try? AppChannel.parseList(hex("02"))) == nil, "LIST body: refused throws")
    check((try? AppChannel.parseList(hex("0000000001"))).map { $0.entries.isEmpty && $0.more } == true, "LIST body: empty page with more")
} catch { check(false, "answer bodies threw \(error)") }


// MARK: - Bluetooth bunker (issue #11, proposed bytes)

do {
    let ev1 = Data(#"["EVENT",{"id":"aa","kind":24133}]"#.utf8)
    let ev2 = Data(#"["EVENT",{"id":"bb","kind":24133}]"#.utf8)
    var b = Data([0x01, 0x02])
    b.append(UInt8(ev1.count & 0xFF)); b.append(UInt8(ev1.count >> 8)); b.append(ev1)
    b.append(UInt8(ev2.count & 0xFF)); b.append(UInt8(ev2.count >> 8)); b.append(ev2)
    check(Bunker.decodeReplies(b) == Bunker.Replies(more: true, messages: [ev1, ev2]), "bunker: 0xB9 with two replies and more-to-come")
    check(Bunker.decodeReplies(hex("0000")) == Bunker.Replies(more: false, messages: []), "bunker: 0xB9 empty, nothing more")
    check(Bunker.decodeReplies(b.dropLast()) == nil, "bunker: 0xB9 short reply refused")
    check(Bunker.decodeReplies(b + hex("00")) == nil, "bunker: 0xB9 trailing byte refused")
    check(Bunker.decodeReplies(hex("000100000000")) == nil, "bunker: 0xB9 zero-length reply refused")
    // KEY 11gj, flags bit1: a drops list after the replies (issue #103, bench 3 Dec).
    let dropsVector = hex("0301" + "0400" + "5b22225d" + "02" + "ce311877aabbccdd" + "01" + "0102030405060708" + "05")
    let withDrops = Bunker.decodeReplies(dropsVector)
    check(withDrops == Bunker.Replies(more: true, messages: [Data(#"[""]"#.utf8)], drops: [
        Bunker.Drop(id: hex("ce311877aabbccdd"), reason: 1), Bunker.Drop(id: hex("0102030405060708"), reason: 5)]), "bunker: 0xB9 with a reply and two drops")
    check(withDrops?.drops.map(\.text) == ["unpaired", "throttled"], "bunker: drop reasons in words")
    check(Bunker.decodeReplies(hex("0200" + "00")) == Bunker.Replies(more: false, messages: [], drops: []), "bunker: 0xB9 with an empty drops list")
    check(Bunker.decodeReplies(hex("0200" + "01" + "ce311877aabbccdd" + "03"))?.drops == [Bunker.Drop(id: hex("ce311877aabbccdd"), reason: 3)], "bunker: 0xB9 with drops and no reply")
    check(Bunker.decodeReplies(hex("0200")) == nil && Bunker.decodeReplies(dropsVector.dropLast()) == nil && Bunker.decodeReplies(dropsVector + hex("00")) == nil, "bunker: 0xB9 drops list missing, short or with a trailing byte refused")
    check(Bunker.decodeReplies(hex("0000" + "01" + "ce311877aabbccdd" + "03")) == nil, "bunker: 0xB9 drops without the flag refused")
    check(NewPassword.covering(["telstra.com", "my.telstra.com.au"], website: "signon.telstra.com.au") == "my.telstra.com.au"
          && NewPassword.covering(["telstra.com", "my.telstra.com.au"], website: "https://www.Telstra.com/login") == "telstra.com"
          && NewPassword.covering(["telstra.com", "my.telstra.com.au"], website: "bigpond.com") == nil, "also: the name or website that already covers a new address")
    check(AppChannel.pwAlsoCovered(by: "my.telstra.com.au", domain: "telstra.com.au") == "Already covered: my.telstra.com.au covers every telstra.com.au address.", "also: the already-covered sentence")

    var info = Data(repeating: 0xDC, count: 32) + Data([2])
    for h in ["relay.favillakey.io", "nos.lol"] { info.append(UInt8(h.utf8.count)); info.append(Data(h.utf8)) }
    check(Bunker.decodeInfo(info) == Bunker.Info(pubkey: String(repeating: "dc", count: 32), relays: ["wss://relay.favillakey.io", "wss://nos.lol"]), "bunker: 0xBA pubkey and relays")
    check(Bunker.decodeInfo(Data(repeating: 0xDC, count: 32) + hex("00")) == nil, "bunker: 0xBA with no relays refused")
    var bad = Data(repeating: 0xDC, count: 32) + Data([1]); bad.append(9); bad.append(Data("evil host".utf8))
    check(Bunker.decodeInfo(bad) == nil, "bunker: 0xBA host with a space refused")
    // 11hf (issue #103): [key count][pubkey 32 x n] after the relays.
    check(Bunker.decodeInfo(info + hex("00")) == Bunker.Info(pubkey: String(repeating: "dc", count: 32), relays: ["wss://relay.favillakey.io", "wss://nos.lol"], keys: []), "bunker: 0xBA with no bunker keys")
    let twoKeys = info + hex("02") + Data(repeating: 0xA1, count: 32) + Data(repeating: 0xB2, count: 32)
    check(Bunker.decodeInfo(twoKeys)?.keys == [String(repeating: "a1", count: 32), String(repeating: "b2", count: 32)], "bunker: 0xBA two bunker keys")
    check(Bunker.decodeInfo(twoKeys)?.all.count == 3, "bunker: listens for the Nostr key and both bunker keys")
    check(Bunker.decodeInfo(twoKeys + hex("00")) == nil, "bunker: 0xBA trailing byte after the keys refused")
    check(Bunker.decodeInfo(info + hex("02") + Data(repeating: 0xA1, count: 32)) == nil, "bunker: 0xBA short key list refused")
    check(Bunker.infoWithKeys == hex("01"), "bunker: BUNKER_INFO asks with bit 0")
    // Tidy duplicates (KEY 11hl, issue #107).
    if case .success(let c)? = AppChannel.parseDupCount(hex("00 0300 0100 0c00".replacingOccurrences(of: " ", with: ""))) {
        check(c == AppChannel.DupCount(extras: 3, choices: 1, unknown: 12), "tidy: DUP_COUNT read")
    } else { check(false, "tidy: DUP_COUNT read") }
    if case .failure(.status(0x06))? = AppChannel.parseDupCount(hex("06")) {} else { check(false, "tidy: DUP_COUNT busy") }
    check(AppChannel.parseDupGroups(hex("0001") + hex("02") + Data(repeating: 0xA1, count: 8) + Data(repeating: 0xB2, count: 8)) == [[Data(repeating: 0xA1, count: 8), Data(repeating: 0xB2, count: 8)]], "tidy: DUP_GROUPS one group of two")
    check(AppChannel.parseDupGroups(hex("0001") + hex("02") + Data(repeating: 0xA1, count: 8)) == nil && AppChannel.parseDupGroups(hex("0000")) == [], "tidy: DUP_GROUPS short refused, none is empty")
    check(AppChannel.parsePwResult(hex("01") + Data(repeating: 0, count: 8) + hex("00") + hex("0300"))?.deleted == 3 && AppChannel.parsePwResult(hex("01") + Data(repeating: 0, count: 9))?.deleted == 0, "tidy: PW_RESULT's deleted count, and an older KEY's 10 bytes")
    // 11hq: LIST flags 0x03, a password row with its last-saved time.
    check(AppChannel.listBody(start: 0, health: true, dated: true) == hex("000003") && AppChannel.listBody(start: 0, health: true) == hex("000001"), "list: flags 0x03 asks for dates")
    do {
        let row = hex("03") + hex("01") + Data("a".utf8) + hex("01") + Data("b".utf8) + hex("c7") + Data(repeating: 0x11, count: 8) + hex("4008106b")
        let page = try AppChannel.parseList(hex("00") + hex("0001") + hex("01") + row + hex("00"))
        check(page.entries.first?.updated == 0x6b100840 && page.entries.first?.dated == true && page.entries.first?.id == Data(repeating: 0x11, count: 8), "list: a dated row is read")
        check(page.entries.first?.updatedText == "2 Dec 2026", "list: the date as shown")
    } catch { check(false, "list: a dated row is read") }
    // 11ht (issue #109): LIST flags 0x07, type 0x04 rows with a login's websites.
    check(AppChannel.listBody(start: 0, health: true, dated: true, websites: true) == hex("000007"), "list: flags 0x07 asks for websites")
    do {
        func row(_ tail: Data) -> Data { hex("04") + hex("01") + Data("a".utf8) + hex("01") + Data("b".utf8) + hex("c7") + Data(repeating: 0x11, count: 8) + hex("4008106b") + tail }
        let sites = Data("my.example.com.au example.net".utf8)
        let page = try AppChannel.parseList(hex("00") + hex("0003") + hex("03") + row(Data([UInt8(sites.count)]) + sites) + row(hex("00")) + row(hex("ff")) + hex("00"))
        check(page.entries.map(\.websites) == [["my.example.com.au", "example.net"], [], nil], "list: websites, none, and not learnt yet")
        check(page.entries.allSatisfy { $0.sited && $0.dated && $0.updatedText == "2 Dec 2026" }, "list: a type 0x04 row keeps the date")
    } catch { check(false, "list: type 0x04 rows are read") }
    check(AppChannel.pwAlsoBody(add: true, id: Data(repeating: 1, count: 8), website: " my.example.com ") == hex("01") + Data(repeating: 1, count: 8) + hex("0e") + Data("my.example.com".utf8), "also: PW_ALSO add body")
    check(AppChannel.pwAlsoBody(add: false, id: Data(repeating: 1, count: 8), website: "ab") == nil && AppChannel.encryptedRequests.contains(AppChannel.cPwAlso), "also: too short refused; the body is encrypted")
    check(AppChannel.pwMergeBody(keep: Data(repeating: 1, count: 8), other: Data(repeating: 2, count: 8))?.count == 16 && AppChannel.pwMergeBody(keep: Data(repeating: 1, count: 8), other: Data(repeating: 1, count: 8)) == nil, "merge: PW_MERGE body, never one login with itself")
    do {
        let list = SharedLogins(json: Data(#"{"groups":[["example.com","example.com.au","sample.net"]],"moves":[{"from":["oldshop.com"],"to":["newshop.com"]}]}"#.utf8))
        check(list.joins("my.example.com.au", "www.sample.net") && list.joins("oldshop.com", "newshop.com") && !list.joins("example.com", "other.com") && !list.joins("a.example.com", "b.example.com"), "shared: the list joins its groups and moves, never one family with itself")
        func e(_ site: String, _ user: String, _ id: UInt8, also: [String]? = nil) -> AppChannel.ListEntry {
            AppChannel.ListEntry(passkey: false, site: site, user: user, id: Data(repeating: id, count: 8), websites: also)
        }
        let ps = list.proposals([e("example.com", "Me@x.com", 1), e("sample.net", "me@x.com", 2), e("example.com.au", "other@x.com", 3), e("newshop.com", "me@x.com", 4), e("shop.org", "me@x.com", 5, also: ["oldshop.com"])])
        check(ps.count == 2 && Set(ps.map(\.key)).count == 2, "shared: proposals need the same username, and a website counts as the login's site")
        check(SharedLogins.closeName("telstra.com", "my.telstra.com.au") && !SharedLogins.closeName("telstra.com", "id.telstra.com") && !SharedLogins.closeName("ab.com", "ab.net"), "shared: a close name")
    }
    // One login is one family (1 Dec): the KEY's savedName rule.
    check(NewPassword.family("https://accounts.google.com/signin") == "google.com", "family: accounts.google.com")
    check(NewPassword.family("myaccount.google.com") == "google.com" && NewPassword.family("www.google.com") == "google.com", "family: myaccount and www")
    check(NewPassword.family("www.bbc.co.uk") == "bbc.co.uk" && NewPassword.family("shop.ecocell.com.au") == "ecocell.com.au", "family: two-part endings")
    check(NewPassword.family("192.168.1.20") == "192.168.1.20" && NewPassword.family("localhost") == "localhost", "family: an address and a bare name stay whole")
    check(NewPassword.sameFamily("google.com", "accounts.google.com", isApp: false) && !NewPassword.sameFamily("google.com", "googleusercontent.com", isApp: false), "family: same and not the same")
    check(!NewPassword.sameFamily("github.com", "gitlab.com", isApp: false), "family: github is not gitlab")

    // serve(): two requests, the second needs an approval on the KEY; the poll brings its reply.
    final class FakeKey: ChannelCaller, @unchecked Sendable {
        var sent: [(UInt8, Data)] = []
        var answers: [Data]
        init(_ a: [Data]) { answers = a }
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            sent.append((cmd, body))
            return AppChannel.Answer(rsp: Bunker.rNip46, ctr: 1, body: answers.isEmpty ? hex("0000") : answers.removeFirst())
        }
    }
    func one(_ m: Data, more: Bool) -> Data { var d = Data([more ? 1 : 0, 1, UInt8(m.count & 0xFF), UInt8(m.count >> 8)]); d.append(m); return d }
    let fk = FakeKey([one(ev1, more: false), hex("0100"), hex("0100"), one(ev2, more: false)])
    final class Box: @unchecked Sendable { var o = Bunker.Outcome() }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    Task {
        box.o = await Bunker.serve([("r1", Data("{}".utf8)), ("r2", Data("{}".utf8))], via: fk, relays: [], until: Date().addingTimeInterval(10))
        done.signal()
    }
    done.wait()
    var out = box.o
    check(fk.sent.map { $0.0 } == [Bunker.cNip46, Bunker.cNip46, Bunker.cPoll, Bunker.cPoll], "bunker: serve sends both requests, then polls while more is set")
    check(out.taken == 2 && out.replies == 2 && !out.waiting && out.error == nil, "bunker: serve collects the late reply")
    check(Bunker.seen("r1") && Bunker.seen("r2"), "bunker: served requests are marked seen")

    // 10p vectors (tests/app_chan_vector.py): NIP46_POLL at ctr 3, and the empty answer with more to come.
    check(hx(AppChannel.request(Bunker.cPoll, chCreds, ctr: 3, body: Data())) == "3c01020304050607080300000041748c20e5ed9f20c16e01769edebd5c", "bunker: NIP46_POLL matches the firmware vector")
    if let a = try? AppChannel.open(hex("b90102030405060708030000000100e0a682a02d7adeb6c2d4c79ecb3b7317"), chCreds) {
        check(a.rsp == Bunker.rNip46 && Bunker.decodeReplies(a.body) == Bunker.Replies(more: true, messages: []), "bunker: the firmware's empty 0xB9 reads as more to come")
    } else { check(false, "bunker: the firmware's 0xB9 vector opens") }

    // S_BUSY: the request and the ones after it wait; polling continues; then they go again.
    final class Busy: ChannelCaller, @unchecked Sendable {
        var sent: [UInt8] = []; var n = 0
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            sent.append(cmd); n += 1
            if cmd == Bunker.cNip46 && n == 1 { return AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x06])) }
            return AppChannel.Answer(rsp: Bunker.rNip46, ctr: 1, body: hex("0000"))
        }
    }
    let bz = Busy(), busyDone = DispatchSemaphore(value: 0)
    Task {
        box.o = await Bunker.serve([("b1", Data("{}".utf8)), ("b2", Data("{}".utf8))], via: bz, relays: [], until: Date().addingTimeInterval(10))
        busyDone.signal()
    }
    busyDone.wait()
    check(bz.sent == [Bunker.cNip46, Bunker.cPoll, Bunker.cNip46, Bunker.cNip46] && box.o.taken == 2 && box.o.later.isEmpty, "bunker: S_BUSY waits, polls, then sends both again")

    // 11i vectors: NUDGE_SET every 5 s at ctr 6, and an R_NUDGE (seq 1, nothing waiting) at counter 0.
    check(hx(AppChannel.request(Bunker.cNudgeSet, chCreds, ctr: 6, body: Data([5]))) == "3e01020304050607080600000005a85500f0d9aa5f1c069a2141a6363b06", "nudge: NUDGE_SET matches the firmware vector")
    if let a = try? AppChannel.open(hex("bb0102030405060708000000000100000000477b24094a6a7a3b935234002c0f721f"), chCreds), let d = Bunker.decodeNudge(a.body) {
        check(a.rsp == Bunker.rNudge && a.ctr == 0 && d.seq == 1 && d.waiting == 0, "nudge: R_NUDGE opens (seq 1, 0 waiting, counter 0)")
    } else { check(false, "nudge: the firmware's R_NUDGE vector opens") }

    // KEY 11o (#13): a poll that returns the KEY's own events (a CIPHER run, kind 1888, and its note) is served too.
    let run = Data(#"["EVENT",{"id":"cc","kind":1888}]"#.utf8), note = Data(#"["EVENT",{"id":"dd","kind":1}]"#.utf8)
    check(Bunker.kind(of: run) == 1888 && Bunker.eventId(of: run) == "cc" && Bunker.kind(of: ev1) == 24133, "cipher: kind and id read from a relay message")
    var two = Data([0, 2]); for m in [run, note] { two.append(UInt8(m.count & 0xFF)); two.append(UInt8(m.count >> 8)); two.append(m) }
    let cipherKey = FakeKey([two])
    let cipherDone = DispatchSemaphore(value: 0)
    Task {
        box.o = await Bunker.serve([], via: cipherKey, relays: [], until: Date().addingTimeInterval(5), poll: true)
        cipherDone.signal()
    }
    cipherDone.wait()
    check(cipherKey.sent.map { $0.0 } == [Bunker.cPoll] && box.o.replies == 2 && box.o.sharedRefused && box.o.shared.isEmpty, "cipher: a run with no relay to take it is reported as refused")

    // 11q vectors (ctr 7 to 12): the vault through the phone.
    check(hx(AppChannel.request(Vault.cInfo, chCreds, ctr: 7, body: Data())) == "3f010203040506070807000000e2db528292da662bd7c2e0c612d3ae27", "vault: VAULT_INFO matches the firmware vector")
    if let a = try? AppChannel.open(hex("bc010203040506070807000000004444444444444444444444444444444444444444444444444444444444444444002b11696c0001007661756c742e666176696c6c616b65792e696f1688fa1045838bc1ed5749c086fcc200"), chCreds), let i = Vault.decodeInfo(a.body) {
        check(i.status == 0 && i.pubkey == String(repeating: "44", count: 32) && i.records == 108 && i.dirty && i.asked == 0 && i.host == "vault.favillakey.io" && i.lastBackup == Date(timeIntervalSince1970: 0x69112b00), "vault: 0xBC decodes (108 records, dirty, vault.favillakey.io)")
    } else { check(false, "vault: the 0xBC vector opens") }
    check(hx(AppChannel.request(Vault.cGet, chCreds, ctr: 8, body: Data(Vault.le32(0)))) == "40010203040506070808000000000000008f750b39025c566662c3e871f0b01eb5", "vault: VAULT_GET offset 0 matches")
    check(hx(AppChannel.request(Vault.cGet, chCreds, ctr: 9, body: Data(Vault.le32(40)))) == "4001020304050607080900000028000000295b5c928d5947d9c3121213138dabc2", "vault: VAULT_GET offset 40 matches")
    check(hx(AppChannel.request(Vault.cDone, chCreds, ctr: 10, body: Data([1]))) == "4101020304050607080a0000000152c401ab2f14e89bd0cbac162c8157be", "vault: VAULT_DONE accepted matches")
    let putBody = Data(Vault.le32(47) + Vault.le32(0)) + Data(#"{"kind":30078,"content":"BBBBBBBBBBBBBBBBBBBB"}"#.utf8)
    check(hx(AppChannel.request(Vault.cPut, chCreds, ctr: 11, body: putBody)) == "4201020304050607080b0000002f000000000000007b226b696e64223a33303037382c22636f6e74656e74223a224242424242424242424242424242424242424242227d27ffee42d84e353158b4c68dbe3eae6a", "vault: VAULT_PUT whole event matches")
    check(hx(AppChannel.request(Vault.cPut, chCreds, ctr: 12, body: Data(Vault.le32(0) + Vault.le32(0)))) == "4201020304050607080c00000000000000000000006657af2ca86923317e26ca35f18332f9", "vault: VAULT_PUT with nothing on the relay matches")
    // A whole backup against a fake KEY: PUT merged, GET in two chunks, DONE.
    final class FakeVaultKey: ChannelCaller, @unchecked Sendable {
        var sent: [(UInt8, Data)] = []
        let frame = Data(#"["EVENT",{"kind":30078,"content":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}]"#.utf8)
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            sent.append((cmd, body))
            switch cmd {
            case Vault.cInfo: return AppChannel.Answer(rsp: Vault.rInfo, ctr: 1, body: Data([0]) + Data(repeating: 0x44, count: 32) + Data([0, 0, 0, 0, 5, 0, 1, 0]) + Data("127.0.0.1:1".utf8))
            case Vault.cPut: return AppChannel.Answer(rsp: Vault.rPut, ctr: 1, body: Data([1, 11, 0, 0, 0, 0]))
            case Vault.cGet:
                let off = Int(Vault.u32([UInt8](body), 0)), n = min(40, frame.count - off)
                return AppChannel.Answer(rsp: Vault.rGet, ctr: 1, body: Data([0]) + Data(Vault.le32(frame.count) + Vault.le32(off)) + frame.subdata(in: off..<(off + n)))
            default: return AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0]))
            }
        }
    }
    let fk2 = FakeVaultKey()
    let vaultDone = DispatchSemaphore(value: 0)
    final class OutBox: @unchecked Sendable { var o: Vault.Outcome = .failed("") }
    let ob = OutBox()
    Task { ob.o = await Vault.backup(fk2, log: { _ in }); vaultDone.signal() }
    vaultDone.wait()
    // No relay at 127.0.0.1:1: the fetch fails before the KEY is asked for the copy.
    if case .failed(let why) = ob.o { check(why.contains("relay"), "vault: a relay that can't be reached stops the backup before VAULT_PUT: \(why)") } else { check(false, "vault: unreachable relay must fail") }
    check(fk2.sent.map { $0.0 } == [Vault.cInfo], "vault: nothing sent to the KEY after the relay failed")

    // Firmware issue #137: Bluetooth turned off with a request in flight. iOS
    // sends no disconnect, so the session itself must end the request.
    let offSession = KeySession(chCreds)
    final class WhyBox: @unchecked Sendable { var why = ""; var after = 0.0 }
    let wb = WhyBox(), offDone = DispatchSemaphore(value: 0), offStart = Date()
    Task {
        do { _ = try await offSession.testInFlight(timeout: 30); wb.why = "answered" } catch { wb.why = "\(error)" }
        wb.after = Date().timeIntervalSince(offStart)
        offDone.signal()
    }
    Thread.sleep(forTimeInterval: 0.3)
    offSession.testBluetoothOff()
    let ended = offDone.wait(timeout: .now() + 5) == .success
    check(ended && wb.why == KeySession.bluetoothOff && wb.after < 3, "session: Bluetooth off with a request in flight ends the request (\(ended ? wb.why : "still waiting after 5 s"))")
    // Firmware issue #141: a restore changes the KEY's list many times; the
    // list is read once it has stopped, not at every change.
    var ls = ListSettle()
    let t0 = Date(timeIntervalSince1970: 1_000), sA = Data([1]), sB = Data([2]), sC = Data([3]), sD = Data([4])
    check(!ls.read(sA, known: sA, now: t0) && !ls.waiting, "settle: an unchanged list is not read")
    check(!ls.read(sB, known: sA, now: t0) && ls.waiting, "settle: a first change waits")
    check(!ls.read(sC, known: sA, now: t0 + 3) && !ls.read(sD, known: sA, now: t0 + 6) && ls.waiting, "settle: a list still changing is not read")
    check(ls.read(sD, known: sA, now: t0 + 9) && !ls.waiting, "settle: the same changed state twice running is read, once")
    var ls2 = ListSettle(); var reads = 0
    for i in 0..<20 { if ls2.read(Data([UInt8(10 + i)]), known: sA, now: t0 + Double(i) * 2.5) { reads += 1 } }
    check(reads == 1, "settle: steady change is read once at the limit, not at every change (\(reads))")
    var ls3 = ListSettle()
    _ = ls3.read(sB, known: sA, now: t0)
    check(!ls3.read(sA, known: sA, now: t0 + 3) && !ls3.waiting, "settle: a change that went back needs no read")
    check(Vault.cutShort(KeySession.bluetoothOff, backup: true) == "Bluetooth was turned off before the backup finished. Nothing was lost; back up again." && Vault.cutShort("The KEY didn't answer.", backup: true) == "The KEY didn't answer.", "vault: a backup cut short by Bluetooth going off says so plainly, other failures keep their words")
    check(Vault.objectText(in: #"["EVENT","v",{"id":"a","tags":[["d","x"]],"content":"{"n":1}"}]"#) == #"{"id":"a","tags":[["d","x"]],"content":"{"n":1}"}"#, "vault: the event object is taken out of the frame verbatim")

    // 11s vectors (ctr 13 to 16): SHOW, LIST with health, HEALTH.
    check(hx(AppChannel.request(AppChannel.cShow, chCreds, ctr: 13, body: hex("0102030405060708"))) == "4301020304050607080d00000001020304050607087fc7edcd1b64d83eb12df19289a38938", "health: SHOW matches the firmware vector")
    check(hx(AppChannel.request(AppChannel.cList, chCreds, ctr: 14, body: AppChannel.listBody(start: 0, health: true))) == "3701020304050607080e00000000000167a18219d5da569929d634a52bfbbbe5", "health: LIST with the flags byte matches")
    if let a = try? AppChannel.open(hex("b601020304050607080e00000002b396edf7906b9385a098abb9fff8ee6d72aa0d350883dbfe119f2047a923695504395514f56a9c601d534b67a878"), chCreds), let page = try? AppChannel.parseList(a.body), let e = page.entries.first, let h = e.health {
        check(page.entries.count == 1 && h.raw == 0x47 && h.strength == 3 && h.origin == 1 && !h.reused && !h.breached && h.checked && e.id?.count == 8, "health: a 0x02 entry decodes (health 0x47: strong, made on KEY, checked; site \(e.site), user \(e.user))")
    } else { check(false, "health: the LIST-with-health vector opens") }
    check(hx(AppChannel.request(AppChannel.cHealth, chCreds, ctr: 15, body: Data())) == "4401020304050607080f0000001733c1ddf75832b6f1435b24cbb0e815", "health: HEALTH asking for prefixes matches")
    if let a = try? AppChannel.open(hex("c001020304050607080f000000bf3c14dc19c3a26044a55adfb243e966c5b5884e7b6a10"), chCreds), let hp = try? AppChannel.parseHealth(a.body) {
        check(hp.pending == 2 && hp.prefixes == ["5BAA6"], "health: 0xC0 decodes (2 pending, prefix 5BAA6)")
    } else { check(false, "health: the 0xC0 vector opens") }

    // Firmware issue #81: a paired iPhone stays with its own KEY.
    do {
        let mine = UUID(), other = UUID()
        func v(_ c: UUID, _ t: UUID?, _ paired: Bool, _ waited: TimeInterval, _ rej: Set<UUID> = []) -> KeyTrust.Verdict {
            KeyTrust.verdict(candidate: c, trusted: t, paired: paired, waited: waited, rejected: rej)
        }
        check(v(mine, mine, true, 0) == .mine, "trust: the paired KEY is taken at once")
        check(v(other, mine, true, 0) == .wait && v(other, mine, true, 9.9) == .wait, "trust: another KEY is not taken while the paired one may still answer")
        check(v(other, mine, true, 10) == .wait && v(other, mine, true, 3600) == .wait, "trust: another KEY is never taken, however long the paired one is silent")
        PairingRun.end()
        check(!PairingRun.active, "pairing run: not set to begin with")
        PairingRun.begin(); check(PairingRun.active, "pairing run: set while it runs")
        PairingRun.end(); check(!PairingRun.active, "pairing run: cleared when it ends")
        check(v(other, mine, true, 60, [other]) == .never && v(mine, mine, true, 0, [mine]) == .never, "trust: a KEY let go in this request is not tried again")
        check(v(other, nil, true, 0) == .tryIt, "trust: with no proven KEY yet, any KEY may be tried (and must prove itself)")
        check(v(other, mine, false, 0) == .tryIt, "trust: a pairing run looks at any KEY")
    }

    // Firmware issue #83: the silence clock runs across requests, so a tap
    // that cancels and starts again does not set it back.
    do {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        KeyTrust.heard()
        check(KeyTrust.silentFor(now: t0) == 0, "silence: the first ask starts the clock")
        check(KeyTrust.silentFor(now: t0.addingTimeInterval(6)) == 6, "silence: a second request 6 s later counts from the first")
        check(KeyTrust.silentFor(now: t0.addingTimeInterval(11)) == 11, "silence: 11 s after the first ask another KEY may be tried")
        KeyTrust.heard()
        check(KeyTrust.silentFor(now: t0.addingTimeInterval(12)) == 0, "silence: the paired KEY answered, the clock starts over")
        check(KeyTrust.silentFor(now: t0.addingTimeInterval(50)) == 0, "silence: nothing asked for 30 s, the clock starts over")
        KeyTrust.heard()
    }

    // Firmware issue #83: a new pairing takes the pair id from its own first
    // HELLO. With the old id left on record that HELLO cleared the new pairing.
    do {
        func hello(_ id: UInt8) -> Data { Data([0x00, 0x02] + [UInt8](repeating: 0x31, count: 8) + [UInt8](repeating: id, count: 8)) }
        PairIdentity.forgetId()
        check(PairIdentity.note(helloBody: hello(0xA1)) == false, "pair id: the first one heard is kept, nothing cleared")
        PairIdentity.forgetId()                                   // what a successful pairing now does
        check(PairIdentity.note(helloBody: hello(0xB2)) == false, "pair id: after a new pairing the new wallet's id is taken, nothing cleared")
        check(PairIdentity.note(helloBody: hello(0xB2)) == false, "pair id: the same id again changes nothing")
        PairIdentity.forgetId()
    }

    // Firmware issue #73: Have I Been Pwned ends its lines with CR LF, which is
    // one Character in Swift; the old split found no lines and every bucket was
    // empty. And a bucket under 100 suffixes is never packed for the KEY.
    do {
        let sfx = { (i: Int) in String(format: "%035X", i) }
        let crlf = (1...150).map { sfx($0) + ":" + String($0) }.joined(separator: "\r\n")
        let got = AppChannel.parseHibp(crlf)
        check(got.lines == 150 && got.suffixes.count == 150, "hibp: CR LF lines are read (150 of 150)")
        check(got.suffixes.first == sfx(1) && got.suffixes.last == sfx(150), "hibp: suffixes come through whole")
        check(AppChannel.parseHibp(crlf.replacingOccurrences(of: "\r\n", with: "\n")).suffixes.count == 150, "hibp: LF lines are read too")
        check(AppChannel.parseHibp(sfx(1) + ":0\r\n" + sfx(2) + ":3\r\nnot a line\r\n").suffixes == [sfx(2)], "hibp: padding (count 0) and junk lines are dropped")
        check(AppChannel.parseHibp("").suffixes.isEmpty, "hibp: an empty body gives nothing")
        check(AppChannel.healthParts(prefix: "5BAA6", suffixes: []) == nil, "health: an empty bucket is not packed")
        check(AppChannel.healthParts(prefix: "5BAA6", suffixes: Array(got.suffixes.prefix(99))) == nil, "health: 99 suffixes are not packed")
        check(AppChannel.healthParts(prefix: "5BAA6", suffixes: Array(got.suffixes.prefix(100)))?.count == 1, "health: 100 suffixes go as one part")
        let big = (1...1200).map(sfx)
        let parts = AppChannel.healthParts(prefix: "5BAA6", suffixes: big)
        check(parts?.count == 2 && parts?[0][3] == 0xE8 && parts?[0][4] == 0x83 && parts?[1][3] == 200 && parts?[1][4] == 0, "health: 1,200 go as 1,000 with the more bit, then 200")
    }

    // 11ay (firmware issue #66): ASSESS_ONE's 0xB1 answer is encrypted with 0xB1
    // in the answer byte's place; other 0xB1 answers stay plain.
    do {
        let plain = Data([0x00, 0x02, 0x5B, 0xAA, 0x60])
        let sealed = AppChannel.Answer(rsp: AppChannel.rAck, ctr: 21, body: AppChannel.keystream(plain, rsp: AppChannel.rAck, ctr: 21, chCreds))
        check(sealed.body != plain, "assess one: the body crosses encrypted")
        let open = AppChannel.unsealAck(sealed, for: AppChannel.cAssessOne, chCreds)
        check(AppChannel.parseAssessOne(open.body) == AppChannel.AssessOne(status: 0, state: 2, prefix: "5BAA6"), "assess one: 0xB1 decrypts to state 2, prefix 5BAA6")
        check(AppChannel.unsealAck(sealed, for: AppChannel.cPwSave, chCreds).body == sealed.body, "assess one: another command's 0xB1 is left as it is")
        let refusal = AppChannel.Answer(rsp: AppChannel.rErr, ctr: 21, body: Data([0x02]))
        check(AppChannel.unsealAck(refusal, for: AppChannel.cAssessOne, chCreds) == refusal, "assess one: the KEY's plain refusal is left as it is")
        check(AppChannel.parseAssessOne(Data([0, 2, 0x5B])) == nil, "assess one: a short body is not read")
    }
    let bucket = AppChannel.healthBody(prefix: "5BAA6", suffixes: ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"])
    check(bucket.map(hx) == "5baa6001001e4c9b93f3f0682250b6cf8331b7ee68fd80", "health: one suffix packs as in the vector")
    // 11bc (issue #32): a part with more to follow sets bit 15 of n.
    check(AppChannel.healthBody(prefix: "5BAA6", suffixes: ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"], more: true).map(hx) == "5baa6001801e4c9b93f3f0682250b6cf8331b7ee68fd80", "11bc: a HEALTH part with more to follow sets bit 15")
    check(AppChannel.healthBody(prefix: "5BAA6", suffixes: Array(repeating: "1E4C9B93F3F0682250B6CF8331B7EE68FD8", count: 1001)) == nil, "11bc: over 1,000 lines must go as parts")
    // 11il (firmware issue #143): short lines, bit 14 of n, the first 5 bytes of each.
    check(AppChannel.healthBody(prefix: "5BAA6", suffixes: ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"], short: true).map(hx) == "5baa6001401e4c9b93f3", "11il: a short HEALTH line is its first 5 bytes, bit 14 set")
    check(AppChannel.healthBody(prefix: "5BAA6", suffixes: ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"], more: true, short: true).map(hx) == "5baa6001c01e4c9b93f3", "11il: a short part with more to follow sets bits 14 and 15")
    let shortBig = AppChannel.healthParts(prefix: "5BAA6", suffixes: Array(repeating: "1E4C9B93F3F0682250B6CF8331B7EE68FD8", count: 2100), short: true)
    check(shortBig?.map(\.count) == [3 + 2 + 5000, 3 + 2 + 5000, 3 + 2 + 500] && shortBig?.allSatisfy { $0[4] & 0x40 != 0 } == true && shortBig?.last.map { $0[4] & 0x80 } == 0, "11il: every part of a short bucket is short, bit 15 on all but the last")
    check(AppChannel.healthParts(prefix: "5BAA6", suffixes: Array(repeating: "1E4C9B93F3F0682250B6CF8331B7EE68FD8", count: 99), short: true) == nil, "11il: under 100 lines is never sent, short or not")
    check(AppChannel.healthFallsBack(short: true, part: 0, refused07: true) && !AppChannel.healthFallsBack(short: true, part: 1, refused07: true) && !AppChannel.healthFallsBack(short: false, part: 0, refused07: true), "11il: only 0x07 to the first short part means send it again long")
    check(hx(AppChannel.request(AppChannel.cHealth, chCreds, ctr: 16, body: bucket ?? Data())) == "440102030405060708100000005baa6001001e4c9b93f3f0682250b6cf8331b7ee68fd80ec9607279f59cb15e70810f133159e4e", "health: HEALTH with one bucket matches")

    let refused = DispatchSemaphore(value: 0)
    final class Locked: ChannelCaller {
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer { AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x05])) }
    }
    Task {
        box.o = await Bunker.serve([("r3", Data("{}".utf8))], via: Locked(), relays: [], until: Date().addingTimeInterval(5))
        refused.signal()
    }
    refused.wait()
    out = box.o
    check(out.taken == 0 && out.error?.contains("locked") == true && !Bunker.seen("r3"), "bunker: a locked KEY is reported and the request kept for later")
}

// Vault backup status 19 (KEY 11bd, issue #33)
check(Vault.words(19) == "That backup is older than this KEY's last one. Nothing was imported." && Vault.words(2) == "Backup is in VAULT mode. Restart the KEY and choose VAULT.", "vault: status 19 and status 2 (VAULT mode, issue #131) have their words")
check(Vault.words(3) == "The KEY's signer chip needs its v31 firmware." && Vault.words(4) == "The KEY is locked. Enter the VAULT PIN on the KEY.", "vault: statuses 3 and 4 have issue #131's words")
check(Vault.refusal(AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x04]))) == Vault.vaultModeLine && Vault.refusal(AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x05]))) == "Enter the VAULT PIN on the KEY.", "vault: 0xBF 0x04 and 0xBF 0x05 have issue #131's words")
check(Vault.gate(life: 1) == Vault.pinLine && Vault.gate(life: 3) == Vault.vaultModeLine && Vault.gate(life: 2) == nil && Vault.gate(life: nil) == nil, "vault: only a VAULT session with the PIN in runs the courier")
check(Vault.said(Vault.vaultModeLine, life: 2) == "This needs newer KEY firmware." && Vault.said(Vault.vaultModeLine, life: 3) == Vault.vaultModeLine && Vault.said("x", life: 2) == "x", "vault: 0xBF 0x04 in VAULT mode is older firmware")
// The relay's event reaches the KEY byte for byte (issue #131: a strict scanner reads it): spaces, member order and unicode are kept.
check(Vault.objectText(in: "[\"EVENT\",\"v\", { \"sig\" : \"ab\",\"content\":\"é\" ,\"kind\":30078 } ]") == "{ \"sig\" : \"ab\",\"content\":\"é\" ,\"kind\":30078 }", "vault: the event keeps its spaces and member order")

// The lock byte on a nudge (KEY 11bx, issue #25)
do {
    let locked = Bunker.decodeNudge(Data([9, 0, 0, 0, 0, 0, 0x02])), unlocked = Bunker.decodeNudge(Data([10, 0, 0, 0, 1, 4, 0x03]))
    check(locked?.lock == 0x02 && locked!.lock! & Bunker.lockChanged != 0 && locked!.lock! & Bunker.lockUnlocked == 0, "nudge: 7 bytes, locked just now")
    check(unlocked?.lock == 0x03 && unlocked?.waiting == 1 && unlocked?.vault == 4 && unlocked?.seq == 10, "nudge: 7 bytes, unlocked just now, the other bytes as before")
    check(Bunker.decodeNudge(Data([1, 0, 0, 0, 0]))?.lock == nil && Bunker.decodeNudge(Data([1, 0, 0, 0, 0, 1]))?.lock == nil && Bunker.decodeNudge(Data([1, 0, 0, 0, 0, 1]))?.vault == 1, "nudge: 5 and 6 bytes read as before, no lock state")
}

// CIPHER's daily block (KEY 11bt, issue #48)
do {
    let hex = String(repeating: "ab", count: 80)
    let b = CipherDay.body("  876960," + hex + "\n")
    check(b == Data(("876960," + hex).utf8) && b?.count == 167, "cipher day: the text goes over unchanged, whitespace around it dropped")
    check(CipherDay.body("") == nil && CipherDay.body(" \n") == nil && CipherDay.body(String(repeating: "x", count: 200)) == nil && CipherDay.body(String(repeating: "x", count: 199)) != nil, "cipher day: 1 to 199 bytes or nothing")
    let ok = CipherDay.parse(Data([0x00, 0xA0, 0x61, 0x0D, 0x00]))
    check(ok?.status == 0 && ok?.height == 876960, "cipher day: S_OK with the height, little endian")
    check(CipherDay.parse(Data([0x07, 0, 0, 0, 0]))?.status == 0x07 && CipherDay.parse(Data([0x00, 1])) == nil, "cipher day: refused, and a short answer is no answer")
    check(NostrLink.ours.contains(CipherDay.cDay) && CipherDay.askBit == 0x04, "cipher day: 0x50 rides the Nostr link, nudge bit2 asks")
}

// The nudge that a reply is ready ends the poll wait (KEY 11gl, issue #52)
do {
    check(Bunker.replyReady() == false, "nudge 11gl: with nothing polling, the nudge is not taken (the old path runs)")
    // A wait of 5 s that the nudge ends in a fraction of that.
    let woke = DispatchSemaphore(value: 0)
    final class T: @unchecked Sendable { var s = 9.0 }
    let t = T()
    Bunker.pollBegan()
    Task { let t0 = Date(); await Bunker.waitForReply(5); t.s = Date().timeIntervalSince(t0); woke.signal() }
    Thread.sleep(forTimeInterval: 0.2)
    check(Bunker.replyReady() == true, "nudge 11gl: a polling request takes the nudge")
    woke.wait()
    check(t.s < 1.5, "nudge 11gl: the wait ends at once on the nudge, not after its interval")
    // A nudge while the poll is in flight is kept for the next wait.
    check(Bunker.replyReady() == true, "nudge 11gl: taken while the poll is in flight")
    let kept = DispatchSemaphore(value: 0)
    Task { let t0 = Date(); await Bunker.waitForReply(5); t.s = Date().timeIntervalSince(t0); kept.signal() }
    kept.wait()
    check(t.s < 1.0, "nudge 11gl: the next wait returns straight away")
    Bunker.pollEnded()
    // Without a nudge the wait still runs its interval.
    let plain = DispatchSemaphore(value: 0)
    Bunker.pollBegan()
    Task { let t0 = Date(); await Bunker.waitForReply(0.25); t.s = Date().timeIntervalSince(t0); plain.signal() }
    plain.wait()
    Bunker.pollEnded()
    check(t.s >= 0.2 && t.s < 2 && Bunker.replyReady() == false, "nudge 11gl: no nudge, the 250 ms wait as before; nothing polling afterwards")
}

// The account list cache (KEY 11gm, issue #93)
do {
    let page1 = Data([0x00, 0x00, 0x02, 0x01, 0x02, 3] + Array("a.b".utf8) + [2] + Array("me".utf8) + [0x43] + [1, 2, 3, 4, 5, 6, 7, 8] + [1])
    let page2 = Data([0x00, 0x00, 0x02, 0x01, 0x02, 3] + Array("c.d".utf8) + [0] + [0x03] + [8, 7, 6, 5, 4, 3, 2, 1] + [0])
    let state = Data(repeating: 0x11, count: 16), c1 = Data(repeating: 0xC1, count: 32), a1 = Data(repeating: 0xA1, count: 32)
    check(ListCache.unpack(ListCache.pack([page1, page2])) == [page1, page2] && ListCache.unpack(ListCache.pack([])) == [] && ListCache.unpack(Data([0, 9, 1])) == nil, "list cache: pages pack and unpack; a cut copy is refused")
    let made = ListCache.make(pages: [page1, page2], state: state, challenge: c1, answer: a1)
    check(made != nil && made!.state == state && made!.challenge == c1, "list cache: made with its state and challenge")
    let opened = made.flatMap { ListCache.open($0, answer: a1) }
    let es = ListCache.entries(opened?.pages ?? [])
    check(es.count == 2 && es[0].site == "a.b" && es[0].user == "me" && es[0].id == Data([1, 2, 3, 4, 5, 6, 7, 8]) && es[1].site == "c.d", "list cache: the KEY's answer opens it, the entries come back")
    check(made.flatMap { ListCache.open($0, answer: Data(repeating: 0xA2, count: 32)) } == nil, "list cache: another answer (a restore, another KEY) does not open it")
    if let m = made, let o = opened {
        let plain = ListCache.pack([page1, page2])
        check(m.box.range(of: Data("a.b".utf8)) == nil && m.box.count > plain.count && m.wrap.count == 32 + 28, "list cache: no site in the clear on disk; the cache key is kept only wrapped")
        var moved = m; moved.state = Data(repeating: 0x22, count: 16)
        check(ListCache.open(moved, answer: a1) == nil, "list cache: the pages are bound to the state they were read at")
        let c2 = Data(repeating: 0xC2, count: 32), a2 = Data(repeating: 0xB2, count: 32)
        let next = ListCache.rewrapped(m, key: o.key, challenge: c2, answer: a2)
        check(next != nil && next!.box == m.box && next!.wrap != m.wrap && ListCache.open(next!, answer: a2)?.pages == [page1, page2] && ListCache.open(next!, answer: a1) == nil, "list cache: re-wrapped under a fresh challenge, the old answer no longer opens it")
    }
    check(ListCache.newChallenge().count == 32 && ListCache.newChallenge() != ListCache.newChallenge(), "list cache: challenges are 32 random bytes")
    let find = Data([0x00, 0x01, 0x02, 0x02, 8] + Array("Forge PC".utf8) + [0] + [0x03] + [9, 9, 9, 9, 9, 9, 9, 9] + [3] + [0x02, 5] + Array("forge".utf8) + [2] + Array("me".utf8) + [0x00] + [1, 1, 1, 1, 1, 1, 1, 1] + [1])
    let fp = try? AppChannel.parseFind(find)
    check(fp?.hits.count == 2 && fp?.scores == [3, 1] && fp?.loading == true && fp?.more == false && fp?.hits[0].site == "Forge PC" && fp?.hits[1].user == "me" && fp?.hits[1].id == Data(repeating: 1, count: 8), "FIND: flags, entries and scores")
    check((try? AppChannel.parseFind(Data([0x00, 0x00, 0x00])))?.hits.isEmpty == true && (try? AppChannel.parseFind(Data([0x00, 0x00, 0x01, 0x02, 9]))) == nil, "FIND: nothing found, and a cut answer is refused")
    var locked = false
    do { _ = try AppChannel.parseFind(Data([0x05])) } catch AppChannel.BodyFailure.status(let st) { locked = st == 0x05 } catch {}
    check(locked && AppChannel.encrypted.isSuperset(of: [AppChannel.rFind, AppChannel.rListState, AppChannel.rListAnswer]) && AppChannel.cListState == 0x52 && AppChannel.cFind == 0x53 && AppChannel.cListAnswer == 0x54, "FIND: locked is a status; the three answers are encrypted")
}

// Voice sign-in: the spoken name and TYPE_LOGIN's answers (KEY 11gk, issue #90)
do {
    check(AppChannel.spokenName("Log into Forge PC") == "Forge PC" && AppChannel.spokenName("log in to the Forge P.C.") == "Forge PC", "voice: the leading words, 'the' and the dots in spoken letters come off")
    check(AppChannel.spokenName("Sign into my bank") == "bank" && AppChannel.spokenName("sign in to GitHub") == "GitHub" && AppChannel.spokenName("login to Forge PC.") == "Forge PC", "voice: sign into, my, login to, and a full stop at the end")
    check(AppChannel.spokenName("Open amazon.com") == "amazon.com" && AppChannel.spokenName("Opening night") == "Opening night" && AppChannel.spokenName("The Guardian") == "Guardian", "voice: open is a whole word, a site keeps its dot")
    check(AppChannel.spokenName("log into") == nil && AppChannel.spokenName("  ") == nil && AppChannel.spokenName("log into the") == nil, "voice: nothing left is no name")
    check(AppChannel.spokenName("Log into caf\u{E9} \u{2019}s P.C.") == "caf 's PC", "voice: only printable ASCII goes to the KEY")
    check((AppChannel.spokenName("open " + String(repeating: "a", count: 150))?.utf8.count ?? 0) == 100, "voice: at most 100 bytes")
    check(AppChannel.cTypeLogin == 0x51 && KeyLink.fillBody(site: "Forge PC", appName: true)?.dropFirst() == Data([8] + Array("Forge PC".utf8) + [0]), "voice: 0x51 carries [sLen][site][uLen 0], as FILL")
    check(AppChannel.typeLoginText(0x01, name: "Forge PC") == "Typed on the computer." && AppChannel.typeLoginText(0x02, name: "x") == "Cancelled on the KEY." && AppChannel.typeLoginText(0x03, name: "Forge PC") == "No saved login called Forge PC.", "voice: typed, cancelled, no saved login")
    check(AppChannel.typeLoginText(0x05, name: "x") == "Enter the VAULT PIN on the KEY first." && AppChannel.typeLoginText(0x18, name: "x") == "Plug the KEY into the computer by USB, then try again." && AppChannel.typeLoginAck(0x04).contains("VAULT mode"), "voice: locked, no computer, not in VAULT mode")
}

// The sealed folder (firmware issue #111, 3 Dec 2026). The same vectors as the
// Android app (protocol/src/test FolderTest.kt), made with an independent
// implementation (HKDF and AES-GCM from Python's cryptography).
do {
    let key = SymmetricKey(data: Data(0..<32))
    let challenge = Data(0xa0..<0xc0)
    let answer = hex("6d5b3ca4fbfae5c23e9ae2ccfa3f7a5d9624fa84427699c27f80274bfa080b9e")   // HMAC(00..1f, "FAVILLA-FOLDER-ANSWER-v1\0" || challenge)
    check(Data(HMAC<SHA256>.authenticationCode(for: Data("FAVILLA-FOLDER-ANSWER-v1\u{0}".utf8) + challenge, using: key)) == answer, "folder: the KEY's answer as issue #111 asks for it")
    check(SealedFolder.openBody([challenge]) == Data([1]) + challenge && SealedFolder.openBody([challenge, answer]) == Data([2]) + challenge + answer, "folder: FOLDER_OPEN with one and two challenges")
    check(SealedFolder.openBody([]) == nil && SealedFolder.openBody([challenge, challenge, challenge]) == nil && SealedFolder.openBody([challenge.dropLast()]) == nil, "folder: FOLDER_OPEN refuses none, three, or a short challenge")
    check(SealedFolder.parseResult(Data([0])) == .asking && SealedFolder.parseResult(Data([2])) == .refused && SealedFolder.parseResult(Data([3])) == .timedOut && SealedFolder.parseResult(Data([4])) == .nothing, "folder: FOLDER_RESULT states")
    check(SealedFolder.parseResult(Data([1, 1]) + answer) == .done([answer]) && SealedFolder.parseResult(Data([1, 2]) + answer + challenge) == .done([answer, challenge]), "folder: FOLDER_RESULT with one and two answers")
    check(SealedFolder.parseResult(Data()) == nil && SealedFolder.parseResult(Data([1, 2]) + answer) == nil && SealedFolder.parseResult(Data([1, 1]) + answer + Data([0])) == nil
          && SealedFolder.parseResult(Data([1, 3]) + answer + answer + answer) == nil && SealedFolder.parseResult(Data([0, 0])) == nil && SealedFolder.parseResult(Data([9])) == nil, "folder: FOLDER_RESULT short, long or unknown refused")
    check(AppChannel.encrypted.contains(SealedFolder.rResult), "folder: the answers cross encrypted")
    // The KEY's own vectors (protocol doc, "The sealed folder", KEY 11ic).
    let keyA1 = hex("063986177fd00c81e5877c15d1e29f8bc8b777dc3f0d8876fc10862b007a6d91"), keyA2 = hex("d1729ecc1e1bc55dc31130f79abe7eba71cb641ee4aba22091e687135baf5aef")
    check(Data(HMAC<SHA256>.authenticationCode(for: Data("FAVILLA-FOLDER-ANSWER-v1\u{0}".utf8) + Data(0x20..<0x40), using: key)) == keyA1, "folder: the KEY's answer vector")
    let folderCreds = Credentials(key: Data(0..<32), clientId: hex("a0a1a2a3a4a5a6a7"))
    let folderAnswer = try? AppChannel.open(hex("c7a0a1a2a3a4a5a6a707000000e4a81a6a5580e63f16add24498bb9a2d106f73383f535f5184f986d8e4070d9f53a00108920ddbb0e63277737237623bd6e12af5fd3a5102ba2ed4130d422ecd9b3446b5c91f1d20283aa3d5ba8e4857dce8"), folderCreds)
    check(folderAnswer?.rsp == 0xC7 && folderAnswer?.ctr == 7 && folderAnswer.flatMap { SealedFolder.parseResult($0.body) } == .done([keyA1, keyA2]), "folder: the KEY's 0xC7 message opens to both answers")

    let wrap = SealedFolder.seal(key: key, challenge: challenge, answer: answer, nonce: Data(0..<12))
    check(wrap?.wrap == hex("000102030405060708090a0b7588dd0bcedf6074b51344856f13974b376a7d5957aab9be6591f8741ad1ecdd3206dc01403d85101adbdebb480c39d8"), "folder: the wrapped folder key, byte for byte")
    check(wrap.flatMap { SealedFolder.open($0, answer: answer) }?.withUnsafeBytes { Data($0) } == Data(0..<32), "folder: the answer opens the wrap")
    var wrong = answer; wrong[0] ^= 1
    check(wrap.flatMap { SealedFolder.open($0, answer: wrong) } == nil, "folder: another KEY's answer does not open it")
    var moved = wrap; moved?.challenge[0] ^= 1
    check(moved.flatMap { SealedFolder.open($0, answer: answer) } == nil, "folder: a wrap under another challenge does not open")
    let fresh = SealedFolder.seal(key: key, challenge: answer, answer: challenge)
    check(fresh != nil && fresh?.wrap != wrap?.wrap && fresh.flatMap { SealedFolder.open($0, answer: challenge) } != nil, "folder: wrapped again under a fresh challenge")

    // By QR code: the same exchange with the answers sealed to a key made for it.
    let challenge2 = Data(0x40..<0x60), answer2 = hex("d1729ecc1e1bc55dc31130f79abe7eba71cb641ee4aba22091e687135baf5aef")
    let appKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
    let keyKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
    let ask = SealedFolder.qrAsk([challenge, challenge2], key: appKey)
    let askText = "FVFOLDER1:02A0A1A2A3A4A5A6A7A8A9AAABACADAEAFB0B1B2B3B4B5B6B7B8B9BABBBCBDBEBF404142434445464748494A4B4C4D4E4F505152535455565758595A5B5C5D5E5F040217E617F0B6443928278F96999E69A23A4F2C152BDF6D6CDF66E5B80282D4ED194A7DEBCB97712D2DDA3CA85AA8765A56F45FC758599652F2897C65306E5794"
    let answerText = "FVFOLDERA1:04D65A93977CAA3D1B081852FF57A79E465F1660577304BAEAD505DD3A48589CF350185E895372DF6221EA3A137557E473FDDB6755F05BD507C3C533FCE9C91285505152535455565758595A5B3BD35271D7F231CC605DED80F83C0A00FF90EBC094906EAB8E3D0F7F3D546E7314BD9839A8BD93E1DA0B0243642E39BE954B4F04E8832CF173C179E2489145B4B2D639B213E735B19B5599DFDCA5945E"
    check(ask?.text == askText, "folder QR: the code the iPhone shows, byte for byte")
    check(ask.flatMap { SealedFolder.qrOpen(answerText, ask: $0) } == [answer, answer2], "folder QR: the KEY's code opens to both answers")
    check(ask.flatMap { SealedFolder.qrOpen("  " + answerText.lowercased() + "\n", ask: $0) } == [answer, answer2], "folder QR: lower case and spaces around it are taken")
    let folderKey = SymmetricKey(data: Data(0..<32))
    let made = SealedFolder.qrAnswer(to: askText, key: keyKey, nonce: Data(0x50..<0x5c)) { c in Data(HMAC<SHA256>.authenticationCode(for: Data("FAVILLA-FOLDER-ANSWER-v1\u{0}".utf8) + c, using: folderKey)) }
    check(made == answerText, "folder QR: the KEY's side makes the same code")
    let otherAsk = SealedFolder.qrAsk([challenge, challenge2])
    check(otherAsk.flatMap { SealedFolder.qrOpen(answerText, ask: $0) } == nil, "folder QR: an answer sealed to another iPhone key is refused")
    let moved2 = SealedFolder.qrAsk([challenge2, challenge], key: appKey)
    check(moved2.flatMap { SealedFolder.qrOpen(answerText, ask: $0) } == nil, "folder QR: an answer to another request is refused")
    var bent = Array(answerText); bent[200] = bent[200] == "0" ? "1" : "0"
    check(ask.flatMap { SealedFolder.qrOpen(String(bent), ask: $0) } == nil && ask.flatMap { SealedFolder.qrOpen(askText, ask: $0) } == nil && ask.flatMap { SealedFolder.qrOpen(String(answerText.dropLast(2)), ask: $0) } == nil, "folder QR: a changed, wrong or short code is refused")
    check(SealedFolder.qrAnswer(to: answerText) { $0 } == nil && SealedFolder.qrAsk([]) == nil, "folder QR: only a request is answered")

    let fileId = Data(0x10..<0x20), added: UInt32 = 1_796_256_000
    let plain = Data("sealed folder test".utf8)
    let sealed = SealedFolder.sealData(plain, key: key, fileId: fileId, name: "Deed.pdf", added: added, metaNonce: Data(0x30..<0x3c))
    check(sealed?.count == 1024 + 18 + 16 && sealed?.prefix(73) == hex("46564631101112131415161718191a1b1c1d1e1f0033303132333435363738393a3bff897bc0f8ff225af3a32992bb1da9dde089c04ddf60d78d6fb0802fa0530a0f3b76e915ca4cf1"), "folder: a file's header, byte for byte")
    check(sealed?.suffix(34) == hex("f43b2f7cddad81d09649ab112d4bb8766a959bce958a15ffd39945859cd4cfa5f531"), "folder: a file's one chunk, byte for byte")
    check(sealed.map { Data(SHA256.hash(data: $0)) } == hex("a576abf5b2c27503e05886bd3276405ed0190f92e288f9f4085df19ea7ef91da"), "folder: the whole sealed file")
    let opened = sealed.flatMap { SealedFolder.openData($0, key: key) }
    check(opened?.plain == plain && opened?.meta == SealedFolder.Meta(name: "Deed.pdf", size: 18, added: added), "folder: the file opens with its name, size and date")
    check(sealed.flatMap { SealedFolder.openData($0, key: SymmetricKey(data: Data(1..<33))) } == nil, "folder: another folder key opens nothing")
    check(sealed.flatMap { SealedFolder.openData($0.dropLast(), key: key) } == nil && sealed.flatMap { SealedFolder.openData($0.prefix(1024), key: key) } == nil, "folder: a file cut short does not open")
    var flipped = sealed; flipped?[1030] ^= 1
    check(flipped.flatMap { SealedFolder.openData($0, key: key) } == nil, "folder: a changed byte does not open")
    var swapped = sealed; swapped?[5] ^= 1
    check(swapped.flatMap { SealedFolder.openData($0, key: key) } == nil, "folder: a changed file id does not open")

    let big = Data((0..<65536).map { UInt8($0 % 251) })
    let sealedBig = SealedFolder.sealData(big, key: key, fileId: fileId, name: "Deed.pdf", added: added, metaNonce: Data(0x30..<0x3c))
    check(sealedBig?.count == 66592 && sealedBig.map { Data(SHA256.hash(data: $0)) } == hex("25cd26591e3210393163f5b392487d09f3ad7507b2ee6de5ad1ec350fca2a098"), "folder: a file of exactly one chunk ends with an empty last chunk")
    check(sealedBig.flatMap { SealedFolder.openData($0, key: key) }?.plain == big, "folder: the one-chunk file opens")
    check(sealedBig.flatMap { SealedFolder.openData($0.dropLast(16), key: key) } == nil, "folder: the one-chunk file without its last chunk does not open")
    let three = Data((0..<150_000).map { UInt8(($0 * 7) % 256) })
    check(SealedFolder.sealData(three, key: key, fileId: fileId, name: "a", added: 1).flatMap { SealedFolder.openData($0, key: key) }?.plain == three, "folder: three chunks, there and back")
    check(SealedFolder.sealData(Data(), key: key, fileId: fileId, name: "", added: 1).flatMap { SealedFolder.openData($0, key: key) }?.meta == SealedFolder.Meta(name: "File", size: 0, added: 1), "folder: an empty file with no name")
    check(SealedFolder.fitName(String(repeating: "\u{E9}", count: 200)).utf8.count == 254 && SealedFolder.fitName(" a/b.pdf\n") == "a-b.pdf", "folder: a name fits 255 bytes at a whole character, no slash")

    // File to file, as the app does it, and a rename in place.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("favilla-folder-test-\(UInt32.random(in: 0...UInt32.max))")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let src = dir.appendingPathComponent("in.bin"), box = dir.appendingPathComponent("box"), back = dir.appendingPathComponent("out.bin")
    try? three.write(to: src)
    let wrote = try? SealedFolder.sealFile(from: src, to: box, key: key, fileId: fileId, name: "in.bin", added: added)
    check(wrote == 150_000 && SealedFolder.readMeta(box, key: key)?.meta == SealedFolder.Meta(name: "in.bin", size: 150_000, added: added), "folder: a file sealed from disk, its name read from the first 1 KB")
    check((try? SealedFolder.openFile(from: box, to: nil, key: key))?.plain == three, "folder: the sealed file opened into memory")
    check((try? SealedFolder.openFile(from: box, to: nil, key: key, limit: 100_000)) == nil, "folder: a file over the limit is not loaded into memory")
    _ = try? SealedFolder.openFile(from: box, to: back, key: key)
    check((try? Data(contentsOf: back)) == three, "folder: the sealed file opened to disk")
    try? SealedFolder.rename(box, key: key, to: "Title deed.bin")
    check(SealedFolder.readMeta(box, key: key)?.meta.name == "Title deed.bin" && (try? SealedFolder.openFile(from: box, to: nil, key: key))?.plain == three, "folder: renamed in place, the contents untouched")

    // The way in while locked: a file sealed to the folder's public key, taken in at the next open.
    let inboxScalar = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x44, count: 32))
    let fileScalar = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x33, count: 32))
    let inbox = SealedFolder.makeInbox(folderKey: key, key: inboxScalar, nonce: Data(0x60..<0x6c))
    check(inbox?.pub == hex("045b36890dacbd7c9a96bb74a1ee28b3d2d75b72e09a20ef25cf8e6fd8a9f0350d0e14bed8d4682a34d83538bdff5b96e89a6666ec0db5745d02fa1210072df75a") && inbox?.sealedKey == hex("606162636465666768696a6b49eda687c87311428d86f52abf752aaa3d4518cb0e065938f7b985cfa06090eb255ab978f48157b8651538f565e81635"), "folder inbox: the folder's public key and its sealed private half, byte for byte")
    check(inbox.flatMap { SealedFolder.inboxKey($0, folderKey: key) }?.rawRepresentation == Data(repeating: 0x44, count: 32), "folder inbox: the folder key opens the private half")
    check(inbox.flatMap { SealedFolder.inboxKey($0, folderKey: SymmetricKey(data: Data(1..<33))) } == nil, "folder inbox: another folder key does not")
    let start = inbox.flatMap { SealedFolder.dropStart(to: $0.pub, key: fileScalar) }
    check(start?.prefix == Data("FVD1".utf8) + hex("0451a7580833898ea1b183cbd7350a4099078c6ef1c1e18e970cd7683035f25e7d0110522712b0b5a7cff081685486984a94e6831edac46e7360fa9d834a7a81a1") && start?.key.withUnsafeBytes { Data($0) } == hex("2b471a9ff212f5cb9db32ed1d982bcd2ba9d5419cc32e6fb6dc6d112baa1910b"), "folder inbox: the drop's prefix and key, byte for byte")
    check(start.flatMap { SealedFolder.dropKey(prefix: $0.prefix, inbox: inboxScalar) }?.withUnsafeBytes { Data($0) } == hex("2b471a9ff212f5cb9db32ed1d982bcd2ba9d5419cc32e6fb6dc6d112baa1910b"), "folder inbox: the open folder finds the same key")
    check(SealedFolder.dropKey(prefix: Data("FVD2".utf8) + hex("0451a7580833898ea1b183cbd7350a4099078c6ef1c1e18e970cd7683035f25e7d0110522712b0b5a7cff081685486984a94e6831edac46e7360fa9d834a7a81a1"), inbox: inboxScalar) == nil && SealedFolder.dropStart(to: Data(count: 65)) == nil, "folder inbox: a wrong prefix or a bad point is refused")
    let drop = dir.appendingPathComponent("drop"), adopted = dir.appendingPathComponent("adopted")
    let dropped = inbox.flatMap { try? SealedFolder.dropFile(from: src, to: drop, folderPub: $0.pub, name: "Mail attachment.pdf", added: added) }
    check(dropped == 150_000 && SealedFolder.readMeta(drop, key: key) == nil, "folder inbox: a file sealed with no folder key at hand")
    try? SealedFolder.adoptDrop(from: drop, to: adopted, inbox: inboxScalar, folderKey: key)
    check(SealedFolder.readMeta(adopted, key: key)?.meta == SealedFolder.Meta(name: "Mail attachment.pdf", size: 150_000, added: added) && (try? SealedFolder.openFile(from: adopted, to: nil, key: key))?.plain == three, "folder inbox: taken into the folder at the next open, whole")
    check((try? SealedFolder.adoptDrop(from: drop, to: dir.appendingPathComponent("x"), inbox: fileScalar, folderKey: key)) == nil, "folder inbox: another folder's key takes nothing in")
    try? FileManager.default.removeItem(at: dir)
}

// What is registered with the push bridge (firmware issue #157): nothing for calls while
// "Ring for calls when Favilla is closed" is off, nothing for the bunker unless on and paired.
do {
    let me = String(repeating: "a", count: 64), app1 = String(repeating: "b", count: 64), other = String(repeating: "c", count: 64)
    let client = Bunker.ClientInfo(pubkey: me, relays: ["wss://calls.example"])
    let info = Bunker.Info(pubkey: me, relays: ["wss://bunker.example"], keys: [app1])
    typealias E = Bunker.PushEntry
    check(Bunker.pushPlan(bunkerOn: false, paired: true, calls: true, info: nil, client: client) == [E(pubkey: me, relays: ["wss://calls.example"], ring: true)], "push plan: calls on, no bunker: the client's key with the ring")
    check(Bunker.pushPlan(bunkerOn: false, paired: true, calls: false, info: info, client: client).isEmpty, "push plan: calls off, bunker off: nothing is registered")
    check(Bunker.pushPlan(bunkerOn: false, paired: false, calls: false, info: nil, client: nil).isEmpty && Bunker.pushPlan(bunkerOn: false, paired: true, calls: true, info: info, client: nil).isEmpty, "push plan: nobody known: nothing is registered")
    check(Bunker.pushPlan(bunkerOn: true, paired: true, calls: true, info: info, client: client) == [E(pubkey: me, relays: ["wss://calls.example", "wss://bunker.example"], ring: true), E(pubkey: app1, relays: ["wss://bunker.example"], ring: false)], "push plan: bunker and calls: one entry with the ring, the app keys without")
    let quiet = Bunker.pushPlan(bunkerOn: true, paired: true, calls: false, info: info, client: client)
    check(quiet == [E(pubkey: me, relays: ["wss://bunker.example"], ring: false), E(pubkey: app1, relays: ["wss://bunker.example"], ring: false)], "push plan: calls off, bunker on: the bunker's keys only, no ring token and no call relays")
    check(Bunker.pushPlan(bunkerOn: true, paired: false, calls: true, info: info, client: client) == [E(pubkey: me, relays: ["wss://calls.example"], ring: true)], "push plan: pairing forgotten: the bunker's keys are not registered")
    check(Bunker.pushPlan(bunkerOn: true, paired: false, calls: false, info: info, client: client).isEmpty, "push plan: pairing forgotten and calls off: nothing")
    let two = Bunker.pushPlan(bunkerOn: true, paired: true, calls: true, info: info, client: Bunker.ClientInfo(pubkey: other, relays: []))
    check(two.count == 3 && two[0].ring == false && two[2] == E(pubkey: other, relays: ["wss://relay.favillakey.io"], ring: true), "push plan: a client key that is not the bunker's gets its own entry with the ring")
    check(Bunker.pushPlan(bunkerOn: true, paired: true, calls: false, info: info, client: Bunker.ClientInfo(pubkey: other, relays: [])).allSatisfy { !$0.ring && $0.pubkey != other }, "push plan: calls off: the client's own key is never registered")
}

// Sign in with Favilla (firmware issue #183, KEY 11jh). Held to Tests/sign_in_vectors.json, the same file
// as the Android app's. Not run against a KEY.
do {
    let data = FileManager.default.contents(atPath: "Tests/sign_in_vectors.json") ?? Data()
    let cases = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["cases"] as? [[String: Any]] ?? []
    check(cases.count >= 20, "sign in: the vector file is read")
    for c in cases {
        let note = c["note"] as? String ?? "?"
        let r = SignIn.parse(c["text"] as? String ?? "")
        guard let client = c["client"] as? String else { check(r == nil, "sign in: refused: \(note)"); continue }
        guard let r else { check(false, "sign in: read: \(note)"); continue }
        check(r.client == client && r.relays == c["relays"] as? [String] ?? ["?"] && r.secret == c["secret"] as? String && r.name == c["name"] as? String, "sign in: fields: \(note)")
        check(r.callback == c["callback"] as? String, "sign in: callback: \(note)")
        check(r.label == c["label"] as? String, "sign in: the KEY's name: \(note)")
        check(SignIn.acceptBody(r).map { String(format: "%02x", $0) }.joined() == c["body"] as? String, "sign in: BUNKER_ACCEPT's body: \(note)")
    }
    check(AppChannel.encryptedRequests.contains(SignIn.cAccept) && SignIn.cAccept == 0x5F && AppChannel.encrypted.contains(SignIn.rResult), "sign in: 0x5F crosses encrypted, 0xC8 comes back encrypted")

    check(SignIn.callback("myapp://x") == "myapp://x" && SignIn.callback(" https://example.com/a?b=c ") == "https://example.com/a?b=c", "sign in: a callback is https or an app's own scheme")
    for bad in ["http://example.com", "javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,x", "file:///etc/passwd", "content://x", "intent://x", "tel:123", "https:example.com", "https:///x",
                "noscheme", ":x", "my app://x", "x:" + String(repeating: "a", count: 600), "nostrconnect://x", "", "a\nb://x"] {
        check(SignIn.callback(bad) == nil, "sign in: callback refused: \(bad.prefix(24))")
    }
    check(SignIn.callback(nil) == nil, "sign in: no callback")

    let key = String(repeating: "5a", count: 32), client = String(repeating: "ab", count: 32)
    check(SignIn.parseResult(Data([1] + [UInt8](repeating: 0x5A, count: 32))) == .allowed(bunkerKey: key), "sign in: allowed is the bunker key alone")
    check(SignIn.parseResult(Data([0, 1])) == .asking(shown: true) && SignIn.parseResult(Data([0, 0])) == .asking(shown: false), "sign in: asking, shown or not")
    check(SignIn.parseResult(Data([2])) == .declined && SignIn.parseResult(Data([3])) == .timedOut && SignIn.parseResult(Data([4])) == .nothing, "sign in: declined, timed out, nothing")
    check(SignIn.parseResult(Data()) == nil && SignIn.parseResult(Data([0])) == nil && SignIn.parseResult(Data([1] + [UInt8](repeating: 0x5A, count: 33))) == nil && SignIn.parseResult(Data([2, 0])) == nil && SignIn.parseResult(Data([9])) == nil, "sign in: a result that is not one")

    func answer(from: String = key, to: String = client, kind: Int = 24133) -> Data {
        Data("[\"EVENT\",{\"id\":\"00\",\"pubkey\":\"\(from)\",\"created_at\":1800000000,\"kind\":\(kind),\"tags\":[[\"p\",\"\(to)\"]],\"content\":\"sealed\",\"sig\":\"00\"}]".utf8)
    }
    check(SignIn.isAnswer(answer(), bunkerKey: key, client: client) && SignIn.isAnswer(answer(), bunkerKey: key.uppercased(), client: client.uppercased()), "sign in: the answer is known")
    check(!SignIn.isAnswer(answer(from: client), bunkerKey: key, client: client) && !SignIn.isAnswer(answer(to: key), bunkerKey: key, client: client)
          && !SignIn.isAnswer(answer(kind: 1), bunkerKey: key, client: client) && !SignIn.isAnswer(Data("nothing".utf8), bunkerKey: key, client: client), "sign in: other replies are not the answer")

    let good = "nostrconnect://\(client)?relay=wss%3A%2F%2Frelay.favillakey.io&relay=wss%3A%2F%2Fnos.lol&secret=0123456789abcdef&name=Nostr%20Vault&callback=nostrvault%3A%2F%2Fback"
    if let r = SignIn.parse(good) {
        // accept(): asks, collects, takes the answer, passes another client's reply on.
        final class AcceptKey: ChannelCaller, @unchecked Sendable {
            var sent: [UInt8] = []
            var results = 0, polls = 0
            let key: [UInt8], other: Data, mine: Data
            init(key: [UInt8], other: Data, mine: Data) { self.key = key; self.other = other; self.mine = mine }
            func one(_ m: Data, more: Bool) -> Data { var d = Data([more ? 1 : 0, 1, UInt8(m.count & 0xFF), UInt8(m.count >> 8)]); d.append(m); return d }
            func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
                sent.append(cmd)
                switch cmd {
                case SignIn.cAccept: return AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0]))
                case SignIn.cResult:
                    results += 1
                    return AppChannel.Answer(rsp: SignIn.rResult, ctr: 1, body: results < 3 ? Data([0, results == 1 ? 0 : 1]) : Data([1] + key))
                default:
                    polls += 1
                    return AppChannel.Answer(rsp: Bunker.rNip46, ctr: 1, body: polls == 1 ? one(other, more: true) : one(mine, more: false))
                }
            }
        }
        final class AcceptBox: @unchecked Sendable { var key = ""; var message = Data(); var why = ""; var shown: [Bool] = []; var stray: [Data] = [] }
        let other = answer(to: key)
        let ak = AcceptKey(key: [UInt8](repeating: 0x5A, count: 32), other: other, mine: answer())
        let ab = AcceptBox()
        let acceptDone = DispatchSemaphore(value: 0)
        Task {
            do { let got = try await SignIn.accept(r, via: ak, poll: 0.01, onAsking: { ab.shown.append($0) }, stray: { ab.stray.append($0) }); ab.key = got.bunkerKey; ab.message = got.message }
            catch { ab.why = "\(error)" }
            acceptDone.signal()
        }
        acceptDone.wait()
        check(ab.why.isEmpty && ab.key == key && ab.message == answer(), "sign in: accept returns the bunker key and the answer")
        check(ak.sent == [SignIn.cAccept, SignIn.cResult, SignIn.cResult, SignIn.cResult, Bunker.cPoll, Bunker.cPoll], "sign in: accept asks, collects, then polls")
        check(ab.shown == [true, false, true] && ab.stray == [other], "sign in: shown or not is passed on, and another client's reply is not lost")

        // A KEY before 11jh, and a decline.
        final class OneAnswer: ChannelCaller, @unchecked Sendable {
            let first: AppChannel.Answer, then: AppChannel.Answer
            init(_ f: AppChannel.Answer, _ t: AppChannel.Answer) { first = f; then = t }
            func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer { cmd == SignIn.cAccept ? first : then }
        }
        func fails(_ first: AppChannel.Answer, _ then: AppChannel.Answer = AppChannel.Answer(rsp: SignIn.rResult, ctr: 1, body: Data([4]))) -> String {
            final class W: @unchecked Sendable { var why = "" }
            let w = W(); let s = DispatchSemaphore(value: 0)
            let k = OneAnswer(first, then)
            Task { do { _ = try await SignIn.accept(r, via: k, poll: 0.01) } catch { w.why = "\(error)" }; s.signal() }
            s.wait()
            return w.why
        }
        check(fails(AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x07]))) == SignIn.oldFirmware && fails(AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0x07]))) == SignIn.oldFirmware, "sign in: a KEY before 11jh says so")
        check(fails(AppChannel.Answer(rsp: AppChannel.rErr, ctr: 1, body: Data([0x05]))).contains("locked") && fails(AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0x0C]))).contains("16 apps"), "sign in: locked, and full")
        check(fails(AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0])), AppChannel.Answer(rsp: SignIn.rResult, ctr: 1, body: Data([2]))).contains("DECLINE")
              && fails(AppChannel.Answer(rsp: AppChannel.rAck, ctr: 1, body: Data([0])), AppChannel.Answer(rsp: SignIn.rResult, ctr: 1, body: Data([3]))).contains("in time"), "sign in: declined, and nobody pressed")

        // The same request again within a minute.
        final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_800_000_000) }
        let clock = Clock()
        let kept = SignIn.Kept(now: { clock.t })
        check(kept.get(r) == nil, "sign in: nothing kept at first")
        kept.put(r, Data("answer".utf8))
        clock.t = clock.t.addingTimeInterval(59)
        check(kept.get(r) == Data("answer".utf8), "sign in: the same request within a minute gets the same answer")
        check(SignIn.parse(good.replacingOccurrences(of: "0123456789abcdef", with: "0123456789abcdee")).map { kept.get($0) == nil } == true, "sign in: another secret is another request")
        clock.t = clock.t.addingTimeInterval(1)
        check(kept.get(r) == nil, "sign in: after a minute it is gone")

        // The request's relays, beside the KEY's own.
        let own = ["wss://relay.favillakey.io"]
        var lines = SignIn.withRelays("", r)
        check(lines == "\(client)|wss://relay.favillakey.io,wss://nos.lol" && SignIn.extraRelays(lines, own: own) == ["wss://nos.lol"], "sign in: the request's relays are kept, the KEY's own left out")
        if let r2 = SignIn.parse(good.replacingOccurrences(of: "nos.lol", with: "relay.damus.io")) { lines = SignIn.withRelays(lines, r2) }
        check(SignIn.extraRelays(lines, own: own) == ["wss://relay.damus.io"], "sign in: the same client again replaces its line")
        if let r3 = SignIn.parse(good.replacingOccurrences(of: client, with: String(repeating: "cd", count: 32))) { lines = SignIn.withRelays(lines, r3) }
        check(SignIn.extraRelays(lines, own: own) == ["wss://relay.damus.io", "wss://nos.lol"], "sign in: another client adds a line")
        check(SignIn.extraRelays("junk\n" + client + "|ws://plain.example,javascript:x", own: own).isEmpty && SignIn.extraRelays("", own: own).isEmpty, "sign in: a stored line that is not one is ignored")
    } else { check(false, "sign in: the sample request is read") }
}
// PW_PUT_BACK (firmware issue #184, KEY 11jk).
check(AppChannel.cPwPutBack == 0x60 && AppChannel.pwPutBackBody(Data(repeating: 7, count: 8)) == Data(repeating: 7, count: 8) && AppChannel.pwPutBackBody(Data(repeating: 7, count: 7)) == nil
      && !AppChannel.encryptedRequests.contains(AppChannel.cPwPutBack), "put back: 0x60 carries the old copy's id, not encrypted")

// A code the KEY scanned itself (firmware issue #183, KEY 11js): the firmware's worked example
// (tests/app_chan_vector.py), the same bytes as the Android app's SignInTest. Not run against a KEY.
do {
    let plain = hex("0107436f7261636c65" + String(repeating: "11", count: 32) + String(repeating: "22", count: 32) + "02"
        + "167773733a2f2f72656c61792e6e697034362e636f6d2f" + "1b7773733a2f2f6275636b65742e636f7261636c652e736f6369616c")
    check(hx(AppChannel.request(SignIn.cScanned, chCreds, ctr: 11, body: Data())) == "6201020304050607080b000000799871f3fbb29afd33764ff0e9bcdf09", "scanned: the request matches the firmware vector")
    let coracle = SignIn.Scanned(name: "Coracle", client: String(repeating: "11", count: 32), bunkerKey: String(repeating: "22", count: 32),
                                 relays: ["wss://relay.nip46.com", "wss://bucket.coracle.social"])
    if let a = try? AppChannel.open(hex("ca01020304050607080b0000004c5ad8465559279f54a7055e73431431f5915b7efdfc4a189ecaac141390a54a1ba1590e276757766363185dd9d94385d99d2df8c54596cc43f62f32ebd47a4e3c48e1146a2e768425729cd82262ecf3c3ee01cc298a77d0e6759ae66190f094f62de86ccc88e4d8d95f1d18b6cc7c16150ded5fa276d513b2d74cef7e23eacf04140f7d79822c4c317d2de1ee"), chCreds) {
        check(a.rsp == SignIn.rScanned && a.body == plain, "scanned: the answer opens to the firmware's plain bytes")
        check(SignIn.parseScanned(a.body) == .ready(coracle), "scanned: the answer is read (name, keys, two relays, the slash dropped)")
    } else { check(false, "scanned: the firmware's encrypted answer opens") }
    check(AppChannel.encrypted.contains(SignIn.rScanned) && !AppChannel.encryptedRequests.contains(SignIn.cScanned), "scanned: the answer is encrypted, the request is not")

    check(SignIn.parseScanned(Data([0])) == .notReady && SignIn.parseScanned(Data([4])) == .nothing, "scanned: not ready, and nothing")
    check(SignIn.parseScanned(Data()) == nil && SignIn.parseScanned(Data([0, 0])) == nil && SignIn.parseScanned(Data([9])) == nil, "scanned: an answer that is not one is refused")
    check(SignIn.parseScanned(plain.dropLast()) == nil && SignIn.parseScanned(plain + Data([0])) == nil, "scanned: cut short, or bytes left over")
    let head = hex("0101" + "41" + String(repeating: "11", count: 32) + String(repeating: "22", count: 32))
    check(SignIn.parseScanned(head + Data([0])) == nil && SignIn.parseScanned(head + Data([4])) == nil, "scanned: no relay, or four")
    check(SignIn.parseScanned(head + Data([1, 12]) + Data("ws://a.examp".utf8)) == nil && SignIn.parseScanned(head + Data([1, 15]) + Data("wss://a.example".utf8)) != nil, "scanned: only wss relays")

    // The nudge's third byte, bit3.
    func asks(_ b: [UInt8]) -> Bool { Bunker.decodeNudge(Data(b)).map { $0.vault & SignIn.nudgeScanned != 0 } ?? false }
    check(asks([1, 0, 0, 0, 1, 0x08, 1]) && asks([1, 0, 0, 0, 0, 0x0B]) && !asks([1, 0, 0, 0, 1, 0x07, 1]) && !asks([1, 0, 0, 0, 1]), "scanned: the nudge says when to ask")

    // Asked until the KEY is ready.
    final class ScanKey: ChannelCaller, @unchecked Sendable {
        var n = 0, bad = false
        let answers: [AppChannel.Answer]
        init(_ a: [AppChannel.Answer]) { answers = a }
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            if cmd != 0x62 || !body.isEmpty { bad = true }
            defer { n += 1 }
            return answers[min(n, answers.count - 1)]
        }
    }
    func ask(_ k: ScanKey, tries: Int = 12) -> (app: SignIn.Scanned?, why: String) {
        final class W: @unchecked Sendable { var app: SignIn.Scanned?; var why = "" }
        let w = W(); let s = DispatchSemaphore(value: 0)
        Task { do { w.app = try await SignIn.scanned(via: k, tries: tries, poll: 0.01) } catch { w.why = "\(error)" }; s.signal() }
        s.wait()
        return (w.app, w.why)
    }
    func ans(_ rsp: UInt8, _ b: Data) -> AppChannel.Answer { AppChannel.Answer(rsp: rsp, ctr: 1, body: b) }
    let slow = ScanKey([ans(0xCA, Data([0])), ans(0xCA, Data([0])), ans(0xCA, plain)])
    check(ask(slow).app == coracle && slow.n == 3 && !slow.bad, "scanned: asked again while the KEY is not ready")
    check(ask(ScanKey([ans(0xCA, Data([4]))])) == (nil, "") && ask(ScanKey([ans(0xBF, Data([0x07]))])) == (nil, ""), "scanned: nothing for this install, and a KEY before 11js")
    check(ask(ScanKey([ans(0xCA, Data([0]))]), tries: 3) == (nil, ""), "scanned: never ready ends quietly")
    check(ask(ScanKey([ans(0xBF, Data([0x05]))])).why.contains("locked") && ask(ScanKey([ans(0xCA, Data([1, 2]))])).why.contains("couldn't be read"), "scanned: locked, and an answer that cannot be read")

    // Its relays are kept like a request's.
    let lines = SignIn.withRelays("", client: coracle.client, relays: coracle.relays)
    check(SignIn.extraRelays(lines, own: ["wss://relay.favillakey.io"]) == coracle.relays, "scanned: the app's relays are kept")
    check(SignIn.extraRelays(SignIn.withRelays(lines, client: coracle.client.uppercased(), relays: ["wss://nos.lol"]), own: []) == ["wss://nos.lol"], "scanned: scanned again, its line is replaced")
}

// The order of work after a sign-in (firmware issue #183, the bench of 1 Jan 2027): a poll that
// fails does not end the run, the page's words, and replies that go to every relay of the app.
do {
    let client = String(repeating: "11", count: 32), bunkerKey = String(repeating: "22", count: 32)
    func relayMessage(_ pubkey: String, to p: String) -> Data {
        Data("[\"EVENT\",{\"id\":\"\(String(repeating: "ab", count: 32))\",\"pubkey\":\"\(pubkey)\",\"kind\":24133,\"tags\":[[\"p\",\"\(p)\"]],\"content\":\"x\",\"created_at\":1,\"sig\":\"00\"}]".utf8)
    }
    func replies(_ ms: [Data]) -> AppChannel.Answer {
        var b = Data([0, UInt8(ms.count)])
        for m in ms { b.append(UInt8(m.count & 0xFF)); b.append(UInt8(m.count >> 8)); b.append(m) }
        return AppChannel.Answer(rsp: 0xB9, ctr: 1, body: b)
    }
    let answer = relayMessage(bunkerKey, to: client), other = relayMessage(String(repeating: "33", count: 32), to: client)
    struct Lost: Error {}
    final class PollKey: ChannelCaller, @unchecked Sendable {
        var n = 0
        let script: [AppChannel.Answer?]            // nil: the request fails (a timeout)
        init(_ s: [AppChannel.Answer?]) { script = s }
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            defer { n += 1 }
            guard let a = script[min(n, script.count - 1)] else { throw Lost() }
            return a
        }
    }
    func collect(_ k: PollKey, seconds: TimeInterval) -> (found: Data?, strays: Int) {
        final class W: @unchecked Sendable { var found: Data?; var strays = 0 }
        let w = W(); let s = DispatchSemaphore(value: 0)
        Task { w.found = await SignIn.collect(bunkerKey: bunkerKey, client: client, via: k, seconds: seconds, pause: 0.01) { _ in w.strays += 1 }; s.signal() }
        s.wait()
        return (w.found, w.strays)
    }
    let busy = AppChannel.Answer(rsp: 0xBF, ctr: 1, body: Data([0x06]))
    // A timeout, the KEY busy, an empty outbox, another app's reply: then the answer.
    let hard = PollKey([nil, busy, replies([]), replies([other]), replies([answer])])
    let got = collect(hard, seconds: 5)
    check(got.found == answer && got.strays == 1 && hard.n == 5, "sign-in: a failed poll does not end the run, and a stray goes its own way")
    let never = PollKey([nil, busy])
    check(collect(never, seconds: 0.2).found == nil && never.n >= 3, "sign-in: it keeps asking until the time is up")

    check(SignIn.Words.waiting("Coracle") == "Sent. Waiting for Coracle. If it is on this phone, go back to it now."
        && SignIn.Words.waitingTitle("") == "Waiting for the app"
        && SignIn.Words.signedIn("Coracle") == "Coracle is signed in. It has asked your KEY its first question."
        && SignIn.Words.silent("Coracle", byKey: true) == "Coracle has not answered. Reload its page and scan the new code with your KEY."
        && SignIn.Words.silent("", byKey: false) == "The app has not answered. Reload its page and scan the new code."
        && SignIn.Words.patience == 25, "sign-in: the page's words, the same as the Android app's")

    // Another poll takes the answer first (the bench of 1 Jan 2027): it is kept for the run.
    func reply(_ id: String) -> Data {
        Data("[\"EVENT\",{\"id\":\"\(String(repeating: id, count: 32))\",\"pubkey\":\"\(bunkerKey)\",\"kind\":24133,\"tags\":[[\"p\",\"\(client)\"]],\"content\":\"y\",\"created_at\":2,\"sig\":\"00\"}]".utf8)
    }
    SignIn.Answers.forgetAll()
    check(SignIn.Answers.sift([answer, other]) == [answer, other], "answers: nothing is expected, so nothing is kept back")
    SignIn.Answers.expect(client: client, bunkerKey: bunkerKey)
    check(SignIn.Answers.sift([other, answer]) == [other], "answers: the expected answer is put aside, the rest goes on")
    let empty = PollKey([replies([])])
    check(collect(empty, seconds: 2).found == answer && empty.n == 0, "answers: the run gets it without asking the KEY")
    check(SignIn.Answers.take(client: client, bunkerKey: bunkerKey) == nil, "answers: given once")
    // The bench of 2 Jan 2027: the app's own replies come from the same bunker key to the same client.
    check(SignIn.Answers.sift([reply("cd"), answer, reply("ef")]) == [reply("cd"), reply("ef")], "answers: a later reply to the app goes on, only the answer itself is held back")
    SignIn.Answers.settle(client: client, bunkerKey: bunkerKey)
    check(SignIn.Answers.sift([answer, reply("cd"), other]) == [reply("cd"), other], "answers: the same after the run is over")
    // The run's own poll finds the answer: the same rule from then on.
    SignIn.Answers.forgetAll()
    SignIn.Answers.expect(client: client, bunkerKey: bunkerKey)
    let direct = PollKey([replies([answer])])
    check(collect(direct, seconds: 2).found == answer && SignIn.Answers.sift([answer, reply("cd")]) == [reply("cd")], "answers: collected by the run itself, a later copy is held back and a reply is not")
    // A run that never saw an answer holds nothing back afterwards.
    SignIn.Answers.forgetAll()
    SignIn.Answers.expect(client: client, bunkerKey: bunkerKey)
    SignIn.Answers.settle(client: client, bunkerKey: bunkerKey)
    check(SignIn.Answers.sift([reply("cd")]) == [reply("cd")], "answers: no answer seen, nothing held back")
    SignIn.Answers.forgetAll()

    let lines = SignIn.withRelays("", client: client, relays: ["wss://relay.nip46.com"])
    check(SignIn.forSignedInApp(answer, lines: lines) && !SignIn.forSignedInApp(relayMessage(bunkerKey, to: String(repeating: "44", count: 32)), lines: lines)
        && !SignIn.forSignedInApp(answer, lines: ""), "sign-in: a reply to an app with relays of its own is told apart")
}

// A bunker:// link from the AutoFill sheet (firmware issue #189). The same checks as the Android
// app's BunkerLinkTest. Not run against a KEY.
do {
    check(BunkerLink.label("https://www.Coracle.social/login?x=1") == "coracle.social" && BunkerLink.label("  ") == "New app"
        && BunkerLink.label("ünï") == "n" && BunkerLink.label("....") == "New app"
        && BunkerLink.label("a-very-long-subdomain.of.example.com") == "a-very-long-subdomain.o", "bunker link: the name the KEY shows")
    check(hx(BunkerLink.mintBody("coracle.social")) == "0e636f7261636c652e736f6369616c", "bunker link: BUNKER_MINT's body")
    let key = String(repeating: "22", count: 32), secret = "0123456789abcdef0123456789abcdef"
    let allowed = Data([1]) + hex(key) + Data(secret.utf8)
    check(BunkerLink.parseResult(allowed) == .allowed(bunkerKey: key, secret: secret)
        && BunkerLink.parseResult(Data([0, 1])) == .asking(shown: true) && BunkerLink.parseResult(Data([0, 0])) == .asking(shown: false)
        && BunkerLink.parseResult(Data([2])) == .declined && BunkerLink.parseResult(Data([3])) == .timedOut && BunkerLink.parseResult(Data([4])) == .nothing, "bunker link: the KEY's answers")
    check(BunkerLink.parseResult(Data()) == nil && BunkerLink.parseResult(allowed.dropLast()) == nil && BunkerLink.parseResult(Data([9])) == nil
        && BunkerLink.parseResult(Data([1]) + hex(key) + Data("0123456789ABCDEF0123456789abcdef".utf8)) == nil
        && BunkerLink.parseResult(Data([1]) + hex(key)) == nil, "bunker link: an answer that is not one is refused (a 33-byte one too: no secret, no link)")
    check(BunkerLink.url(bunkerKey: key, relays: ["wss://relay.favillakey.io", "wss://nos.lol/"], secret: secret)
        == "bunker://" + key + "?relay=wss%3A%2F%2Frelay.favillakey.io&relay=wss%3A%2F%2Fnos.lol%2F&secret=" + secret, "bunker link: the link")
    check(BunkerLink.url(bunkerKey: key, relays: [], secret: secret) == nil && BunkerLink.url(bunkerKey: key, relays: ["ws://a.example"], secret: secret) == nil
        && BunkerLink.url(bunkerKey: "22", relays: ["wss://a.example"], secret: secret) == nil
        && BunkerLink.url(bunkerKey: key, relays: ["wss://a.example"], secret: "x&relay=wss://evil.example") == nil, "bunker link: no relay, a relay that is not wss, a bad key or secret: no link")
    check(AppChannel.encrypted.contains(BunkerLink.rResult), "bunker link: the answer is encrypted")

    // The best three relays: answered and fastest first, then never asked, then failed. Never none.
    let rs = ["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example", "wss://e.example"]
    func ck(_ ms: Int?, _ at: Double = 1000) -> BunkerLink.RelayCheck { BunkerLink.RelayCheck(ms: ms, at: at) }
    check(BunkerLink.pick(rs, checks: ["wss://a.example": ck(900), "wss://b.example": ck(nil), "wss://c.example": ck(120), "wss://d.example": ck(300), "wss://e.example": ck(50)], now: 1000)
        == ["wss://e.example", "wss://c.example", "wss://d.example"], "relays: the three that answered fastest")
    check(BunkerLink.pick(rs, checks: ["wss://a.example": ck(nil), "wss://b.example": ck(nil), "wss://c.example": ck(400)], now: 1000)
        == ["wss://c.example", "wss://d.example", "wss://e.example"], "relays: one that answered, then ones never asked, before ones that failed")
    check(BunkerLink.pick(Array(rs.prefix(2)), checks: ["wss://a.example": ck(nil), "wss://b.example": ck(nil)], now: 1000) == ["wss://a.example", "wss://b.example"]
        && BunkerLink.pick(rs, checks: [:], now: 1000) == Array(rs.prefix(3)), "relays: all failed or none asked: never a link with none")
    check(BunkerLink.pick(rs, checks: ["wss://e.example": ck(50, 1000)], now: 1000 + 7 * 3600) == Array(rs.prefix(3)), "relays: an answer over six hours old is not trusted")
    check(BunkerLink.label("") == "New app" && BunkerLink.label("Amethyst") == "Amethyst" && BunkerLink.label("  Nostr   Vault ") == "Nostr Vault", "bunker link: no name is New app, and a typed name is kept as typed")

    // The run against a pretend KEY: BUNKER_INFO with bit 0 first, then the mint, then the result each second.
    final class MintKey: ChannelCaller, @unchecked Sendable {
        var asked: [UInt8] = [], bodies: [Data] = [], polls = 0
        let results: [Data], mintStatus: UInt8, mintRsp: UInt8
        init(_ results: [Data], mint: UInt8 = 0, rsp: UInt8 = 0xB1) { self.results = results; mintStatus = mint; mintRsp = rsp }
        func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer {
            asked.append(cmd); bodies.append(body)
            switch cmd {
            case 0x3D:
                let host = Data("relay.favillakey.io".utf8)
                return AppChannel.Answer(rsp: 0xBA, ctr: 1, body: hex(String(repeating: "33", count: 32)) + Data([1, UInt8(host.count)]) + host + Data([0]))
            case 0x5C: return AppChannel.Answer(rsp: mintRsp, ctr: 1, body: Data([mintStatus]))
            default: defer { polls += 1 }; return AppChannel.Answer(rsp: 0xC8, ctr: 1, body: results[min(polls, results.count - 1)])
            }
        }
    }
    func mint(_ k: MintKey, seconds: TimeInterval = 5) -> (key: String, secret: String, relays: [String], why: String, menu: Int) {
        final class W: @unchecked Sendable { var key = "", secret = "", relays: [String] = [], why = "", menu = 0 }
        let w = W(); let s = DispatchSemaphore(value: 0)
        Task {
            do { let g = try await BunkerLink.mint(name: "coracle.social", via: k, seconds: seconds, poll: 0.01) { shown in if !shown { w.menu += 1 } }
                 w.key = g.bunkerKey; w.secret = g.secret; w.relays = g.info.relays } catch { w.why = "\(error)" }
            s.signal()
        }
        s.wait()
        return (w.key, w.secret, w.relays, w.why, w.menu)
    }
    let good = MintKey([Data([0, 0]), Data([0, 1]), allowed])
    let g = mint(good)
    check(g.key == key && g.secret == secret && g.menu == 1 && !g.relays.isEmpty && good.asked == [0x3D, 0x5C, 0x5D, 0x5D, 0x5D]
        && good.bodies[0] == Data([1]) && good.bodies[1] == BunkerLink.mintBody("coracle.social"), "bunker link: BUNKER_INFO with bit 0, the mint, then the result until the owner has pressed")
    check(mint(MintKey([Data([2])])).why == BunkerLink.Words.declined && mint(MintKey([Data([3])])).why == BunkerLink.Words.timedOut
        && mint(MintKey([Data([0, 1])]), seconds: 0.1).why == BunkerLink.Words.timedOut, "bunker link: declined, timed out on the KEY, and nobody pressed")
    let vault = MintKey([allowed], mint: 0x04, rsp: 0xBF), old = MintKey([allowed], mint: 0x07), full = MintKey([allowed], mint: 0x0C)
    check(mint(vault).why == BunkerLink.Words.notNostr && vault.polls == 0 && mint(old).why.contains("too old") && mint(full).why.contains("16 apps"), "bunker link: not in NOSTR, old firmware, 16 apps: said plainly, nothing collected")
    check(BunkerLink.Words.openFirst == "Open Favilla, then press Continue" && BunkerLink.Words.row == "Sign-in link for a Nostr app", "bunker link: the words, the same as the Android app's")
}

// A relay that did not answer (firmware issue #183, the bench of 2 Jan 2027): named on the page and in the log.
do {
    let w = SignIn.Words.self
    check(w.host("wss://bucket.coracle.social/") == "bucket.coracle.social" && w.host("wss://relay.example/path") == "relay.example/path", "relay: named without wss and the last slash")
    check(w.relaysFailed("noStrudel", relays: ["wss://bucket.coracle.social/"]) == "bucket.coracle.social did not answer. In noStrudel, choose another Connection Relay and scan the new code.", "relay: one relay, the firmware chat's sentence")
    check(w.relaysFailed("", relays: ["wss://a.example", "wss://b.example"]) == "None of the app's relays answered (a.example, b.example). In the app, choose another Connection Relay and scan the new code.", "relay: several relays, and no name")
    check(!w.relaysFailed("X", relays: ["wss://a.example"]).contains("internet"), "relay: the owner is not sent to check the internet")
    check(w.faultLine([(relay: "wss://a.example/", why: "no answer in 6 s"), (relay: "wss://b.example", why: "")]) == "a.example: no answer in 6 s; b.example: no reason", "relay: the log line names each relay and why")
    check(w.holds == 300 && w.retryEvery == 20, "relay: tried again every 20 s for the KEY's 5 minutes")
    check(w.whatItCanDo == "It will be able to ask your KEY to sign as you. It cannot read your messages unless you turn that on." && w.whatItCanDo == BunkerLink.Words.whatItIs, "11kk: the sign-in page's sentence, the same on the link's page")
    // The answer is kept for the 5 minutes, and no longer.
    var t = Date(timeIntervalSince1970: 1000)
    let kept = SignIn.Kept(life: w.holds, now: { t })
    if let r = SignIn.parse("nostrconnect://" + String(repeating: "ab", count: 32) + "?relay=wss%3A%2F%2Fa.example&secret=s") {
        kept.put(r, Data([1]))
        t = t.addingTimeInterval(299); check(kept.get(r) == Data([1]), "relay: the answer is still held at 299 s")
        t = t.addingTimeInterval(2); check(kept.get(r) == nil, "relay: and gone after 5 minutes")
    } else { check(false, "relay: the sample request parses") }
}

// The order keys go to the push bridge (firmware issue #189, the bench of 2 Jan 2027).
do {
    func e(_ k: String, ring: Bool = false) -> Bunker.PushEntry { Bunker.PushEntry(pubkey: k, relays: ["wss://a.example"], ring: ring) }
    let plan = [e("key"), e("app1"), e("app2"), e("app3"), e("client", ring: true)]
    check(Bunker.registerOrder(plan, first: "").map { $0.pubkey } == ["key", "app3", "app2", "app1", "client"], "bridge: the newest app key is registered before the older ones")
    check(Bunker.registerOrder(plan, first: "app2").map { $0.pubkey } == ["app2", "key", "app3", "app1", "client"], "bridge: a key the owner is waiting on goes first of all")
    check(Bunker.registerOrder([], first: "x").isEmpty && Bunker.registerOrder([e("key")], first: "key").map { $0.pubkey } == ["key"], "bridge: an empty plan, and a plan of one")
    check(Bunker.registerOrder(plan, first: "key").map { $0.pubkey } == ["key", "app3", "app2", "app1", "client"], "bridge: waiting on the KEY's own key changes nothing else")
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
