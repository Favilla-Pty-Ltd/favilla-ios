import Foundation
import CryptoKit

// The sealed folder (the owner's rulings, 3 Dec 2026; firmware issue #111):
// files kept encrypted in the app, opened by a challenge to the KEY instead of
// a key the iPhone keeps.
//
// What is kept on the iPhone:
//   - each file sealed under a key made from the folder key and the file's id
//     (AES-256-GCM in 64 KB chunks), its name sealed in the file's first 1 KB;
//   - the folder key only wrapped: AES-GCM under a key made from the KEY's
//     answer to a random challenge kept beside it.
// The KEY gives that answer only in VAULT, with the VAULT PIN in and ENTER
// pressed on it. At every open the folder key is wrapped again under a fresh
// challenge, so an answer seen once opens nothing later.
//
// Everything here is bytes and files only (no UI, no Bluetooth): tested in
// Tests/main.swift with the vectors the Android app checks too.
enum SealedFolder {
    // MARK: - The KEY's bytes (KEY 11ic with G0 v28; protocol doc, "The sealed folder")

    static let cOpen: UInt8 = 0x5A      // [n][challenge 32 x n], n 1 or 2 -> 0xB1 [status]
    static let cResult: UInt8 = 0x5B    // none -> rResult
    static let rResult: UInt8 = 0xC7    // encrypted: [state], and when done [n][answer 32 x n]

    static func openBody(_ challenges: [Data]) -> Data? {
        guard (1...2).contains(challenges.count), challenges.allSatisfy({ $0.count == 32 }) else { return nil }
        var d = Data([UInt8(challenges.count)])
        for c in challenges { d.append(c) }
        return d
    }

    enum Outcome: Equatable {
        case asking             // the question is still on the KEY
        case done([Data])       // one answer per challenge, given once
        case refused            // BACK on the KEY
        case timedOut
        case nothing            // nothing was asked, or the answers were already collected
    }

    /// nil: not a whole FOLDER_RESULT.
    static func parseResult(_ body: Data) -> Outcome? {
        let b = [UInt8](body)
        guard let state = b.first else { return nil }
        switch state {
        case 0x00: return b.count == 1 ? .asking : nil
        case 0x01:
            guard b.count >= 2 else { return nil }
            let n = Int(b[1])
            guard (1...2).contains(n), b.count == 2 + 32 * n else { return nil }
            return .done((0..<n).map { Data(b[(2 + 32 * $0)..<(34 + 32 * $0)]) })
        case 0x02: return b.count == 1 ? .refused : nil
        case 0x03: return b.count == 1 ? .timedOut : nil
        case 0x04: return b.count == 1 ? .nothing : nil
        default: return nil
        }
    }

    /// What FOLDER_OPEN's status byte means, as a sentence.
    static func openStatusText(_ st: UInt8) -> String {
        switch st {
        case 0x04: return "The KEY is not in VAULT, or its signer chip needs the newer firmware (G0 v28). Restart the KEY and choose VAULT, then open the folder again."
        case 0x05: return "Your KEY is locked. Enter the VAULT PIN on the KEY, then open the folder again."
        case 0x06: return "The KEY is busy with another question or an import. Finish that on the KEY, then try again."
        case 0x07: return "The KEY did not take the request. The sealed folder needs newer KEY firmware."
        default: return String(format: "The KEY refused (status 0x%02X).", st)
        }
    }

    // MARK: - By QR code (the owner, 3 Dec 2026: the folder opens over Bluetooth or by QR)
    //
    // For a KEY with its radios off, or a phone that is not paired. The iPhone
    // shows   FVFOLDER1:<hex of [n][challenge 32 x n][iPhone key 65]>
    // the KEY scans it, asks for ENTER, and shows
    //         FVFOLDERA1:<hex of [KEY key 65][nonce 12][sealed answers 32 x n][tag 16]>
    // The two keys are P-256 points made for this one exchange (uncompressed, as
    // in the app pairing). The answers are sealed with AES-256-GCM under
    // HKDF-SHA256(the shared x, salt: iPhone key || KEY key, "FAVILLA-FOLDER-QR-v1"),
    // with the whole request authenticated: a photo of the KEY's screen opens
    // nothing, and an answer made for another request is refused.

    static let qrAskPrefix = "FVFOLDER1:"
    static let qrAnswerPrefix = "FVFOLDERA1:"

    struct QRAsk {
        let key: P256.KeyAgreement.PrivateKey   // lives only while the code is on the screen
        let request: Data                       // [n][challenge 32 x n][iPhone key 65]
        var text: String { SealedFolder.qrAskPrefix + SealedFolder.upperHex(request) }
    }

    private static func upperHex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }

    private static func unhex(_ s: Substring) -> Data? {
        let c = Array(s.utf8)
        guard c.count % 2 == 0 else { return nil }
        func v(_ x: UInt8) -> UInt8? {
            switch x {
            case 48...57: return x - 48
            case 65...70: return x - 55
            case 97...102: return x - 87
            default: return nil
            }
        }
        var out = Data(capacity: c.count / 2)
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let h = v(c[i]), let l = v(c[i + 1]) else { return nil }
            out.append(h << 4 | l)
        }
        return out
    }

    private static func qrKey(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: P256.KeyAgreement.PublicKey, appKey: Data, keyKey: Data) -> SymmetricKey? {
        guard let shared = try? mine.sharedSecretFromKeyAgreement(with: theirs) else { return nil }
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: appKey + keyKey, sharedInfo: Data("FAVILLA-FOLDER-QR-v1".utf8), outputByteCount: 32)
    }

    /// The code the iPhone shows. `key` is for the tests only.
    static func qrAsk(_ challenges: [Data], key: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) -> QRAsk? {
        guard let body = openBody(challenges) else { return nil }
        return QRAsk(key: key, request: body + key.publicKey.x963Representation)
    }

    /// The answers in the code the KEY shows; nil when it is not an answer to this request.
    static func qrOpen(_ text: String, ask: QRAsk) -> [Data]? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.uppercased().hasPrefix(qrAnswerPrefix), let b = unhex(t.dropFirst(qrAnswerPrefix.count)), let n = ask.request.first.map(Int.init),
              b.count == 65 + 12 + 32 * n + tagSize,
              let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: b.prefix(65)),
              let k = qrKey(ask.key, theirs, appKey: ask.key.publicKey.x963Representation, keyKey: Data(b.prefix(65))),
              let box = try? AES.GCM.SealedBox(combined: Data(b.dropFirst(65))),
              let plain = try? AES.GCM.open(box, using: k, authenticating: ask.request), plain.count == 32 * n else { return nil }
        let p = [UInt8](plain)
        return (0..<n).map { Data(p[(32 * $0)..<(32 * $0 + 32)]) }
    }

    /// What the KEY does with a scanned request (here for the tests and the sample run).
    static func qrAnswer(to askText: String, key: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(), nonce n: Data? = nil, answer: (Data) -> Data) -> String? {
        let t = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.uppercased().hasPrefix(qrAskPrefix), let req = unhex(t.dropFirst(qrAskPrefix.count)), let count = req.first.map(Int.init),
              (1...2).contains(count), req.count == 1 + 32 * count + 65,
              let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: req.suffix(65)),
              let k = qrKey(key, theirs, appKey: Data(req.suffix(65)), keyKey: key.publicKey.x963Representation), let n = nonce(n) else { return nil }
        let r = [UInt8](req)
        var plain = Data()
        for i in 0..<count { plain.append(answer(Data(r[(1 + 32 * i)..<(33 + 32 * i)]))) }
        guard plain.count == 32 * count, let box = try? AES.GCM.seal(plain, using: k, nonce: n, authenticating: req).combined else { return nil }
        return qrAnswerPrefix + upperHex(key.publicKey.x963Representation + box)
    }

    // MARK: - The folder key, wrapped

    struct Wrap: Codable, Equatable {
        var v = 1
        var challenge: Data     // 32 random bytes
        var wrap: Data          // the folder key: nonce 12, sealed key 32, tag 16
    }

    private static func derive(_ secret: SymmetricKey, salt: Data, _ label: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt, info: Data(label.utf8), outputByteCount: 32)
    }

    private static func nonce(_ d: Data?) -> AES.GCM.Nonce? {
        guard let d else { return AES.GCM.Nonce() }
        return try? AES.GCM.Nonce(data: d)
    }

    static func newChallenge() -> Data { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }

    /// The folder key under the KEY's answer to this challenge. `nonce` is for the tests only.
    static func seal(key: SymmetricKey, challenge: Data, answer: Data, nonce n: Data? = nil) -> Wrap? {
        guard challenge.count == 32, answer.count == 32, key.bitCount == 256, let n = nonce(n) else { return nil }
        let raw = key.withUnsafeBytes { Data($0) }
        let wk = derive(SymmetricKey(data: answer), salt: challenge, "FAVILLA-FOLDER-WRAP-v1")
        guard let box = try? AES.GCM.seal(raw, using: wk, nonce: n, authenticating: challenge).combined else { return nil }
        return Wrap(challenge: challenge, wrap: box)
    }

    /// nil when the answer does not open the wrap: another KEY, or this KEY set up again.
    static func open(_ w: Wrap, answer: Data) -> SymmetricKey? {
        guard w.challenge.count == 32, answer.count == 32, let box = try? AES.GCM.SealedBox(combined: w.wrap) else { return nil }
        let wk = derive(SymmetricKey(data: answer), salt: w.challenge, "FAVILLA-FOLDER-WRAP-v1")
        guard let raw = try? AES.GCM.open(box, using: wk, authenticating: w.challenge), raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }

    // MARK: - One sealed file
    //
    // [ "FVF1" ][ file id 16 ][ meta length u16 BE ][ sealed meta ][ zeros to 1024 ]
    // then chunks of up to 65536 bytes, each followed by its 16-byte tag. A chunk
    // shorter than 65536 (it may be empty) is the last, and says so in its nonce,
    // so a file cut short does not open.
    //
    // sealed meta: nonce 12, then [0x01][size u64 BE][added u32 BE][name length u16 BE][name],
    // then tag 16; key HKDF(folder key, file id, "FAVILLA-FOLDER-META-v1"), the 20 header
    // bytes authenticated.
    // chunk i: key HKDF(folder key, file id, "FAVILLA-FOLDER-FILE-v1"), nonce
    // [0 x 7][last 1][i u32 BE], the file id authenticated.

    static let magic = Data("FVF1".utf8)
    static let headerSize = 1024
    static let chunkSize = 65536
    static let tagSize = 16

    struct Meta: Equatable {
        var name: String
        var size: UInt64
        var added: UInt32       // unix time
    }

    struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ s: String) { description = s }
    }

    /// A name that fits the header: at most 255 bytes, cut at a whole character.
    static func fitName(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if out.isEmpty { out = "File" }
        while out.utf8.count > 255 { out.removeLast() }
        return out
    }

    static func newFileId() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    static func fileKey(_ folderKey: SymmetricKey, fileId: Data) -> SymmetricKey { derive(folderKey, salt: fileId, "FAVILLA-FOLDER-FILE-v1") }
    private static func metaKey(_ folderKey: SymmetricKey, fileId: Data) -> SymmetricKey { derive(folderKey, salt: fileId, "FAVILLA-FOLDER-META-v1") }

    private static func be(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * (n - 1 - $0))) } }

    /// The file's first 1024 bytes. `nonce` is for the tests only.
    static func header(key: SymmetricKey, fileId: Data, meta: Meta, nonce n: Data? = nil) -> Data? {
        let name = Data(fitName(meta.name).utf8)
        guard fileId.count == 16, let n = nonce(n) else { return nil }
        var plain = Data([0x01])
        plain.append(contentsOf: be(meta.size, 8)); plain.append(contentsOf: be(UInt64(meta.added), 4)); plain.append(contentsOf: be(UInt64(name.count), 2))
        plain.append(name)
        let aad = magic + fileId
        guard let box = try? AES.GCM.seal(plain, using: metaKey(key, fileId: fileId), nonce: n, authenticating: aad).combined else { return nil }
        var out = aad
        out.append(contentsOf: be(UInt64(box.count), 2)); out.append(box)
        guard out.count <= headerSize else { return nil }
        out.append(Data(count: headerSize - out.count))
        return out
    }

    /// nil: not a sealed file, or not one this folder key opens.
    static func readHeader(_ h: Data, key: SymmetricKey) -> (fileId: Data, meta: Meta)? {
        let b = [UInt8](h)
        guard b.count >= headerSize, Data(b[0..<4]) == magic else { return nil }
        let fileId = Data(b[4..<20])
        let len = Int(b[20]) << 8 | Int(b[21])
        guard len >= 12 + tagSize, 22 + len <= headerSize, let box = try? AES.GCM.SealedBox(combined: Data(b[22..<(22 + len)])),
              let plain = try? AES.GCM.open(box, using: metaKey(key, fileId: fileId), authenticating: Data(b[0..<20])) else { return nil }
        let p = [UInt8](plain)
        guard p.count >= 15, p[0] == 0x01 else { return nil }
        let size = p[1..<9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let added = p[9..<13].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let nameLen = Int(p[13]) << 8 | Int(p[14])
        guard p.count == 15 + nameLen, let name = String(data: Data(p[15...]), encoding: .utf8) else { return nil }
        return (fileId, Meta(name: name, size: size, added: added))
    }

    private static func chunkNonce(_ index: UInt32, last: Bool) -> AES.GCM.Nonce? {
        var n = [UInt8](repeating: 0, count: 7)
        n.append(last ? 1 : 0)
        n.append(contentsOf: be(UInt64(index), 4))
        return try? AES.GCM.Nonce(data: Data(n))
    }

    /// One chunk and its tag. `fileKey` is fileKey(folder key, file id).
    static func sealChunk(_ plain: Data, fileKey: SymmetricKey, fileId: Data, index: UInt32, last: Bool) -> Data? {
        guard plain.count <= chunkSize, last || plain.count == chunkSize, let n = chunkNonce(index, last: last),
              let box = try? AES.GCM.seal(plain, using: fileKey, nonce: n, authenticating: fileId) else { return nil }
        return box.ciphertext + box.tag
    }

    static func openChunk(_ sealed: Data, fileKey: SymmetricKey, fileId: Data, index: UInt32, last: Bool) -> Data? {
        guard sealed.count >= tagSize, let n = chunkNonce(index, last: last) else { return nil }
        let cut = sealed.count - tagSize
        let s = Data(sealed)
        guard let box = try? AES.GCM.SealedBox(nonce: n, ciphertext: s.prefix(cut), tag: s.suffix(tagSize)) else { return nil }
        return try? AES.GCM.open(box, using: fileKey, authenticating: fileId)
    }

    // MARK: - Whole files, chunk by chunk (a large file never sits in memory whole)

    /// Seal what `read` gives (up to `chunkSize` bytes a call; fewer means the end) into `out`.
    /// Returns the number of plain bytes sealed.
    @discardableResult
    static func sealStream(key: SymmetricKey, fileId: Data, name: String, size: UInt64, added: UInt32, metaNonce: Data? = nil,
                           read: () throws -> Data, write: (Data) throws -> Void) throws -> UInt64 {
        guard let h = header(key: key, fileId: fileId, meta: Meta(name: name, size: size, added: added), nonce: metaNonce) else { throw Problem("The file's name could not be sealed.") }
        try write(h)
        let fk = fileKey(key, fileId: fileId)
        var index: UInt32 = 0, total: UInt64 = 0
        while true {
            let part = try read()
            let last = part.count < chunkSize
            guard let sealed = sealChunk(part, fileKey: fk, fileId: fileId, index: index, last: last) else { throw Problem("A part of the file could not be sealed.") }
            try write(sealed)
            total += UInt64(part.count)
            if last { return total }
            guard index < UInt32.max else { throw Problem("The file is too large.") }
            index += 1
        }
    }

    /// Open what `read` gives (it is asked for exact byte counts; fewer means the end) into `write`.
    static func openStream(key: SymmetricKey, read: (Int) throws -> Data, write: (Data) throws -> Void) throws -> Meta {
        guard let (fileId, meta) = readHeader(try read(headerSize), key: key) else { throw Problem("This KEY's folder key does not open this file.") }
        let fk = fileKey(key, fileId: fileId)
        var index: UInt32 = 0
        while true {
            let part = try read(chunkSize + tagSize)
            let last = part.count < chunkSize + tagSize
            guard let plain = openChunk(part, fileKey: fk, fileId: fileId, index: index, last: last) else { throw Problem("The file is damaged or was cut short.") }
            try write(plain)
            if last { return meta }
            index += 1
        }
    }

    /// A whole file from memory (small files, and the tests).
    static func sealData(_ plain: Data, key: SymmetricKey, fileId: Data, name: String, added: UInt32, metaNonce: Data? = nil) -> Data? {
        var out = Data(), at = 0
        let p = Data(plain)
        do {
            try sealStream(key: key, fileId: fileId, name: name, size: UInt64(p.count), added: added, metaNonce: metaNonce,
                           read: { let part = p.subdata(in: at..<min(p.count, at + chunkSize)); at += part.count; return part },
                           write: { out.append($0) })
        } catch { return nil }
        return out
    }

    static func openData(_ sealed: Data, key: SymmetricKey) -> (meta: Meta, plain: Data)? {
        var out = Data(), at = 0
        let s = Data(sealed)
        guard let meta = try? openStream(key: key,
                                         read: { n in let part = s.subdata(in: at..<min(s.count, at + n)); at += part.count; return part },
                                         write: { out.append($0) }) else { return nil }
        return (meta, out)
    }

    /// File to file. `from` is read and `to` written in chunks.
    static func sealFile(from: URL, to: URL, key: SymmetricKey, fileId: Data, name: String, added: UInt32) throws -> UInt64 {
        let size = UInt64((try? from.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let input = try FileHandle(forReadingFrom: from)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw Problem("The sealed file could not be written.") }
        let output = try FileHandle(forWritingTo: to)
        defer { try? output.close() }
        let total = try sealStream(key: key, fileId: fileId, name: name, size: size, added: added,
                                   read: { try input.read(upToCount: chunkSize) ?? Data() },
                                   write: { try output.write(contentsOf: $0) })
        if total != size {
            // The size was not known beforehand (or changed): the header is written again with what was read.
            guard let h = header(key: key, fileId: fileId, meta: Meta(name: name, size: total, added: added)) else { throw Problem("The file's name could not be sealed.") }
            try output.seek(toOffset: 0)
            try output.write(contentsOf: h)
        }
        return total
    }

    /// The plain file written to `to`; with `to` nil it is returned in memory, up to `limit` bytes.
    @discardableResult
    static func openFile(from: URL, to: URL?, key: SymmetricKey, limit: Int = .max) throws -> (meta: Meta, plain: Data) {
        let input = try FileHandle(forReadingFrom: from)
        defer { try? input.close() }
        var output: FileHandle?
        if let to {
            guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw Problem("The copy could not be written.") }
            output = try FileHandle(forWritingTo: to)
        }
        defer { try? output?.close() }
        var mem = Data()
        let meta = try openStream(key: key,
                                  read: { n in try input.read(upToCount: n) ?? Data() },
                                  write: { part in
                                      if let output { try output.write(contentsOf: part) }
                                      else {
                                          guard mem.count + part.count <= limit else { throw Problem("The file is too large to show here. Export it to open it elsewhere.") }
                                          mem.append(part)
                                      }
                                  })
        return (meta, mem)
    }

    /// Only the name, size and date: the first 1 KB.
    static func readMeta(_ url: URL, key: SymmetricKey) -> (fileId: Data, meta: Meta)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: headerSize), head.count == headerSize else { return nil }
        return readHeader(head, key: key)
    }

    /// A new name: the first 1 KB is written again, the file's contents are untouched.
    static func rename(_ url: URL, key: SymmetricKey, to name: String) throws {
        guard let (fileId, meta) = readMeta(url, key: key),
              let h = header(key: key, fileId: fileId, meta: Meta(name: name, size: meta.size, added: meta.added)) else { throw Problem("The file could not be renamed.") }
        let out = try FileHandle(forUpdating: url)
        defer { try? out.close() }
        try out.seek(toOffset: 0)
        try out.write(contentsOf: h)
    }

    // MARK: - The way in while the folder is locked (3 Dec 2026)
    //
    // A file sent to Favilla from another app (an email attachment, a download)
    // is sealed the moment it arrives, with no KEY at hand. The folder has a
    // P-256 key of its own for this: the public half is kept plain, the private
    // half only sealed under the folder key. An arriving file is sealed to the
    // public half (a "drop"), and joins the folder at its next open:
    //
    //   drop = [ "FVD1" ][ a key made for this file, 65 ] then a sealed file as
    //   above, under HKDF(the shared x, salt: that key || the folder's public
    //   key, "FAVILLA-FOLDER-DROP-v1") in the folder key's place.
    //
    // The iPhone can add to a locked folder and read nothing back out of it.

    struct Inbox: Codable, Equatable {
        var v = 1
        var pub: Data           // the folder's public key, 65 bytes, plain
        var sealedKey: Data     // its private half: nonce 12, sealed scalar 32, tag 16
    }

    static let dropMagic = Data("FVD1".utf8)
    static let dropPrefix = 4 + 65

    /// A new way in for this folder. `key` and `nonce` are for the tests only.
    static func makeInbox(folderKey: SymmetricKey, key: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(), nonce n: Data? = nil) -> Inbox? {
        let pub = key.publicKey.x963Representation
        guard let n = nonce(n), let box = try? AES.GCM.seal(key.rawRepresentation, using: derive(folderKey, salt: pub, "FAVILLA-FOLDER-INBOX-v1"), nonce: n, authenticating: pub).combined else { return nil }
        return Inbox(pub: pub, sealedKey: box)
    }

    /// The private half, with the folder open.
    static func inboxKey(_ inbox: Inbox, folderKey: SymmetricKey) -> P256.KeyAgreement.PrivateKey? {
        guard let box = try? AES.GCM.SealedBox(combined: inbox.sealedKey),
              let raw = try? AES.GCM.open(box, using: derive(folderKey, salt: inbox.pub, "FAVILLA-FOLDER-INBOX-v1"), authenticating: inbox.pub),
              let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw), key.publicKey.x963Representation == inbox.pub else { return nil }
        return key
    }

    private static func dropSecret(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data, fileKey: Data, folderPub: Data) -> SymmetricKey? {
        guard let pub = try? P256.KeyAgreement.PublicKey(x963Representation: theirs), let shared = try? mine.sharedSecretFromKeyAgreement(with: pub) else { return nil }
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: fileKey + folderPub, sharedInfo: Data("FAVILLA-FOLDER-DROP-v1".utf8), outputByteCount: 32)
    }

    /// For a file arriving now: the drop's first 69 bytes and the key to seal it under. `key` is for the tests only.
    static func dropStart(to folderPub: Data, key: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) -> (prefix: Data, key: SymmetricKey)? {
        let mine = key.publicKey.x963Representation
        guard folderPub.count == 65, let k = dropSecret(key, folderPub, fileKey: mine, folderPub: folderPub) else { return nil }
        return (dropMagic + mine, k)
    }

    /// With the folder open: the key a drop was sealed under.
    static func dropKey(prefix: Data, inbox: P256.KeyAgreement.PrivateKey) -> SymmetricKey? {
        let p = Data(prefix)
        guard p.count == dropPrefix, p.prefix(4) == dropMagic else { return nil }
        let theirs = Data(p.suffix(65))
        return dropSecret(inbox, theirs, fileKey: theirs, folderPub: inbox.publicKey.x963Representation)
    }

    /// Seal an arriving file as a drop. No folder key is needed, only the folder's public key.
    static func dropFile(from: URL, to: URL, folderPub: Data, name: String, added: UInt32) throws -> UInt64 {
        guard let start = dropStart(to: folderPub) else { throw Problem("The folder's way in is damaged.") }
        let body = to.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: body) }
        let total = try sealFile(from: from, to: body, key: start.key, fileId: newFileId(), name: name, added: added)
        guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw Problem("The sealed file could not be written.") }
        let out = try FileHandle(forWritingTo: to)
        defer { try? out.close() }
        let input = try FileHandle(forReadingFrom: body)
        defer { try? input.close() }
        try out.write(contentsOf: start.prefix)
        while true {
            let part = try input.read(upToCount: 1 << 20) ?? Data()
            if part.isEmpty { break }
            try out.write(contentsOf: part)
        }
        return total
    }

    /// With the folder open: a drop becomes a file of the folder, chunk by chunk
    /// (each is opened and sealed again under the folder key). The plain file never touches the disk.
    static func adoptDrop(from: URL, to: URL, inbox: P256.KeyAgreement.PrivateKey, folderKey: SymmetricKey) throws {
        let input = try FileHandle(forReadingFrom: from)
        defer { try? input.close() }
        guard let prefix = try input.read(upToCount: dropPrefix), let dk = dropKey(prefix: prefix, inbox: inbox),
              let head = try input.read(upToCount: headerSize), let (fileId, meta) = readHeader(head, key: dk),
              let newHead = header(key: folderKey, fileId: fileId, meta: meta) else { throw Problem("This file was not sealed for this folder.") }
        guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw Problem("The sealed file could not be written.") }
        let out = try FileHandle(forWritingTo: to)
        defer { try? out.close() }
        try out.write(contentsOf: newHead)
        let oldKey = fileKey(dk, fileId: fileId), newKey = fileKey(folderKey, fileId: fileId)
        var index: UInt32 = 0
        while true {
            let part = try input.read(upToCount: chunkSize + tagSize) ?? Data()
            let last = part.count < chunkSize + tagSize
            guard let plain = openChunk(part, fileKey: oldKey, fileId: fileId, index: index, last: last),
                  let sealed = sealChunk(plain, fileKey: newKey, fileId: fileId, index: index, last: last) else { throw Problem("The file is damaged or was cut short.") }
            try out.write(contentsOf: sealed)
            if last { return }
            index += 1
        }
    }
}
