import CryptoKit
import Foundation
import SwiftUI
import UIKit

// The sealed folder's files on this iPhone (3 Dec 2026, firmware issue #111).
// Everything on disk is sealed (Shared/SealedFolder.swift): the folder key is
// here only while the folder is open, and only in memory. Opening asks the KEY
// (AccountsModel.folderAnswers); locking drops the key, the list and any plain
// copy made for an export.
//
// On disk, under Application Support/SealedFolder (in the iPhone's backup, by
// the owner's ruling: the files are useless without the KEY):
//   folder.key     the wrapped folder key and its challenge
//   files/<id>     one sealed file each; the name is inside, sealed
@MainActor
final class FolderStore: ObservableObject {
    static let shared = FolderStore()

    struct Item: Identifiable, Hashable {
        let id: String              // the file's id in hex: its name on disk
        var name: String
        var size: UInt64
        var added: Date
        var ext: String { (name as NSString).pathExtension.lowercased() }
        var kind: Kind {
            switch ext {
            case "pdf": return .pdf
            case "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp": return .image
            case "txt", "md", "csv", "json", "log", "xml", "yaml", "yml": return .text
            default: return .other
            }
        }
    }
    enum Kind { case pdf, image, text, other }

    enum Phase: Equatable {
        case absent     // no folder on this iPhone yet
        case locked
        case open
    }

    @Published private(set) var phase: Phase = .absent
    @Published private(set) var items: [Item] = []
    @Published private(set) var working = ""            // "Sealing Deed.pdf (2 of 5)"
    @Published var note = ""
    @Published var refused = false
    /// The KEY that answered does not open this folder (another KEY, or this one set up again).
    @Published private(set) var foreign = false
    /// What can be told without the key: how many sealed files, and their size on disk.
    @Published private(set) var sealedCount = 0
    @Published private(set) var sealedBytes: UInt64 = 0

    static let idleSeconds: TimeInterval = 300
    /// The most that is opened into memory to be shown. Larger files are exported.
    static let showLimit = 200 * 1024 * 1024

    private var key: SymmetricKey?
    private var lastUse = Date()
    private let dir: URL
    private var filesDir: URL { dir.appendingPathComponent("files", isDirectory: true) }
    private var wrapURL: URL { dir.appendingPathComponent("folder.key") }
    private static var exportDir: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SealedExport", isDirectory: true) }

    private init() {
        let fm = FileManager.default
        if Demo.mode != nil {
            dir = fm.temporaryDirectory.appendingPathComponent("SealedFolderSample", isDirectory: true)
            try? fm.removeItem(at: dir)
        } else {
            dir = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory).appendingPathComponent("SealedFolder", isDirectory: true)
        }
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        Self.cleanExports()
        if Demo.mode?.hasPrefix("vault-folder") == true, Demo.mode != "vault-folder-new" { seedSample() }
        phase = loadWrap() == nil ? .absent : .locked
        count()
    }

    // MARK: - The wrap

    private func loadWrap() -> SealedFolder.Wrap? {
        guard let d = try? Data(contentsOf: wrapURL) else { return nil }
        return try? JSONDecoder().decode(SealedFolder.Wrap.self, from: d)
    }

    private func saveWrap(_ w: SealedFolder.Wrap) -> Bool {
        guard let d = try? JSONEncoder().encode(w) else { return false }
        return (try? d.write(to: wrapURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }

    private func say(_ s: String, refused r: Bool = false) { note = s; refused = r }
    func touch() { lastUse = Date() }

    private func count() {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(at: filesDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        sealedCount = all.count
        sealedBytes = all.reduce(UInt64(0)) { $0 + UInt64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: - Open and lock

    /// What an open needs from the KEY: the stored challenge and a fresh one
    /// (one press covers this open and the next wrap), or one for a new folder.
    struct Pending {
        let wrap: SealedFolder.Wrap?
        let challenges: [Data]
    }

    func begin() -> Pending {
        say(""); foreign = false
        if let w = loadWrap() { return Pending(wrap: w, challenges: [w.challenge, SealedFolder.newChallenge()]) }
        return Pending(wrap: nil, challenges: [SealedFolder.newChallenge()])
    }

    func failed(_ why: String) { say(why, refused: true) }

    /// The KEY's answers, however they came (Bluetooth or QR): open the folder, or make it.
    @discardableResult
    func finish(_ p: Pending, answers a: [Data]) async -> Bool {
        guard a.count == p.challenges.count else { say("The KEY gave no answer.", refused: true); return false }
        if let w = p.wrap {
            guard let k = SealedFolder.open(w, answer: a[0]) else {
                foreign = true
                say("This KEY does not open this folder. It was sealed with another KEY, or with this KEY before it was set up again. Nothing has been deleted.", refused: true)
                return false
            }
            // The same key under the fresh challenge, kept only if it opens again.
            if let fresh = SealedFolder.seal(key: k, challenge: p.challenges[1], answer: a[1]), SealedFolder.open(fresh, answer: a[1]) != nil { _ = saveWrap(fresh) }
            key = k
        } else {
            let k = SymmetricKey(size: .bits256)
            guard let w = SealedFolder.seal(key: k, challenge: p.challenges[0], answer: a[0]), SealedFolder.open(w, answer: a[0]) != nil, saveWrap(w) else {
                say("The folder could not be made on this iPhone.", refused: true)
                return false
            }
            key = k
        }
        phase = .open
        touch()
        await reload()
        return true
    }

    /// Over Bluetooth: ask the KEY (VAULT PIN in, ENTER pressed on it) and open the folder.
    func unlock(_ m: AccountsModel) async {
        let p = begin()
        let r = await m.folderAnswers(p.challenges)
        guard let a = r.answers else { say(r.why ?? "The KEY gave no answer.", refused: true); return }
        await finish(p, answers: a)
    }

    func lock() {
        guard phase == .open else { return }
        key = nil
        items = []
        phase = .locked
        say("")
        Self.cleanExports()
        count()
    }

    func lockIfIdle() {
        if phase == .open, working.isEmpty, Date().timeIntervalSince(lastUse) > Self.idleSeconds { lock() }
    }

    /// The owner's own tap, after a second question: every sealed file and the folder key go.
    func destroy() {
        key = nil; items = []; foreign = false
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        Self.cleanExports()
        phase = .absent
        count()
        say("The folder and its files are deleted from this iPhone.")
    }

    // MARK: - The list

    private func url(_ item: Item) -> URL { filesDir.appendingPathComponent(item.id) }

    private func reload() async {
        guard let key else { return }
        let dir = filesDir
        let found = await Task.detached(priority: .userInitiated) { () -> [Item] in
            let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            return all.compactMap { u -> Item? in
                guard let (_, meta) = SealedFolder.readMeta(u, key: key) else { return nil }
                return Item(id: u.lastPathComponent, name: meta.name, size: meta.size, added: Date(timeIntervalSince1970: TimeInterval(meta.added)))
            }
        }.value
        items = found.sorted { $0.added != $1.added ? $0.added > $1.added : $0.name < $1.name }
        count()
    }

    /// Sealed files this folder key does not open (left by an older folder): counted, never deleted here.
    var strangers: Int { phase == .open ? max(0, sealedCount - items.count) : 0 }

    // MARK: - In

    private static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    /// Seal files picked in Files. The originals stay where they were.
    func add(_ urls: [URL]) async {
        guard let key, !urls.isEmpty else { return }
        touch()
        var done = 0, failed: [String] = []
        for (i, u) in urls.enumerated() {
            let name = SealedFolder.fitName(u.lastPathComponent)
            working = urls.count == 1 ? "Sealing \(name)" : "Sealing \(name) (\(i + 1) of \(urls.count))"
            let fileId = SealedFolder.newFileId()
            let dest = filesDir.appendingPathComponent(Self.hex(fileId))
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                do {
                    _ = try SealedFolder.sealFile(from: u, to: dest, key: key, fileId: fileId, name: name, added: UInt32(Date().timeIntervalSince1970))
                    // Read back before it counts: the sealed copy must open.
                    return SealedFolder.readMeta(dest, key: key) != nil
                } catch {
                    return false
                }
            }.value
            if ok { done += 1 } else { try? FileManager.default.removeItem(at: dest); failed.append(name) }
            touch()
        }
        working = ""
        await reload()
        report(done: done, failed: failed)
    }

    /// Seal something already in memory (a photo from the picker).
    func add(_ data: Data, name: String) async -> Bool {
        guard let key else { return false }
        touch()
        let fileId = SealedFolder.newFileId()
        let dest = filesDir.appendingPathComponent(Self.hex(fileId))
        let fit = SealedFolder.fitName(name)
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let sealed = SealedFolder.sealData(data, key: key, fileId: fileId, name: fit, added: UInt32(Date().timeIntervalSince1970)) else { return false }
            return (try? sealed.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
        }.value
        if !ok { try? FileManager.default.removeItem(at: dest) }
        return ok
    }

    func began(_ what: String) { working = what; touch() }
    func ended(done: Int, failed: [String]) async {
        working = ""
        await reload()
        report(done: done, failed: failed)
    }

    private func report(done: Int, failed: [String]) {
        if failed.isEmpty {
            say(done == 1 ? "1 file sealed. The original is still where it was: delete it there if this should be the only copy."
                          : "\(done) files sealed. The originals are still where they were: delete them there if these should be the only copies.")
        } else {
            say((done > 0 ? "\(done) sealed. " : "") + "Not sealed: " + failed.joined(separator: ", ") + ".", refused: true)
        }
    }

    // MARK: - Out

    /// The plain file in memory, to show it. Nothing is written to disk.
    func plain(_ item: Item) async throws -> Data {
        guard let key else { throw SealedFolder.Problem("The folder is locked.") }
        touch()
        let from = url(item), limit = Self.showLimit
        return try await Task.detached(priority: .userInitiated) { () throws -> Data in
            try SealedFolder.openFile(from: from, to: nil, key: key, limit: limit).plain
        }.value
    }

    /// A plain copy for the share sheet. It is deleted when the sheet closes, at lock and at the next start.
    func export(_ item: Item) async -> URL? {
        guard let key else { return nil }
        touch()
        let from = url(item)
        let folder = Self.exportDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let to = folder.appendingPathComponent(item.name)
        working = "Opening \(item.name)"
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try SealedFolder.openFile(from: from, to: to, key: key)
                return true
            } catch {
                return false
            }
        }.value
        working = ""
        if !ok { try? FileManager.default.removeItem(at: folder); say("\(item.name) could not be opened for export.", refused: true); return nil }
        return to
    }

    nonisolated static func cleanExports() { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("SealedExport", isDirectory: true)) }

    // MARK: - Rename and delete

    func rename(_ item: Item, to name: String) {
        guard let key else { return }
        touch()
        let fit = SealedFolder.fitName(name)
        do {
            try SealedFolder.rename(url(item), key: key, to: fit)
            if let i = items.firstIndex(of: item) { items[i].name = fit }
            say("")
        } catch {
            say("\(item.name) could not be renamed.", refused: true)
        }
    }

    func delete(_ item: Item) {
        touch()
        try? FileManager.default.removeItem(at: url(item))
        items.removeAll { $0.id == item.id }
        count()
        say("\(item.name) is deleted from the folder.")
    }

    // MARK: - Sample run (the simulator's screenshots: no KEY, made-up files)

    private func seedSample() {
        let k = SymmetricKey(size: .bits256)
        let c = SealedFolder.newChallenge()
        guard let w = SealedFolder.seal(key: k, challenge: c, answer: Data(SHA256.hash(data: c))), saveWrap(w) else { return }
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        func pdf(_ title: String, _ lines: [String]) -> Data {
            UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
                ctx.beginPage()
                (title as NSString).draw(at: CGPoint(x: 56, y: 64), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26)])
                for (i, l) in lines.enumerated() {
                    (l as NSString).draw(at: CGPoint(x: 56, y: 124 + CGFloat(i) * 24), withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.darkGray])
                }
            }
        }
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor(red: 0.16, green: 0.20, blue: 0.26, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            UIColor(red: 0.79, green: 0.64, blue: 0.36, alpha: 1).setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 220, y: 120, width: 160, height: 160))
        }
        let day: TimeInterval = 86_400, now = Date().timeIntervalSince1970
        let files: [(String, Data, TimeInterval)] = [
            ("Title deed.pdf", pdf("Sample title deed", ["A made-up document for the sample run.", "Lot 12 on Sample Plan 3456.", "Nothing here is real."]), 0),
            ("Insurance policy.pdf", pdf("Sample policy", ["A made-up document for the sample run."]), 3 * day),
            ("Passport photo page.jpg", photo, 9 * day),
            ("Recovery notes.txt", Data("A made-up note for the sample run.\nNothing here is real.".utf8), 30 * day),
            ("Will 2026.docx", Data(count: 48_200), 44 * day),
        ]
        for (name, data, age) in files {
            let id = SealedFolder.newFileId()
            if let sealed = SealedFolder.sealData(data, key: k, fileId: id, name: name, added: UInt32(now - age)) {
                try? sealed.write(to: filesDir.appendingPathComponent(Self.hex(id)))
            }
        }
    }
}
