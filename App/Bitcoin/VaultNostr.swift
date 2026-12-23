// VaultNostr.swift - a quantum vault's search sent to the owner's computer over Nostr (7 Dec 2026, firmware issue
// #120, the KEY's docs/PQSB_SPLIT.md 4.7). The bytes (BIP-340, NIP-44 v2, NIP-59 gift wraps, the messages) are
// BitcoinCore's VaultLink.swift, held to the vault page's own vectors (Vectors/link_vectors.json). Here: this
// iPhone's link key, the computer it is linked to, the relays, sending the job and listening for the answer.
//
// The link key is this iPhone's own random Nostr key, for this only (not the KEY's Nostr key, not a wallet key),
// kept in the Keychain on this device. It guards a search job (public numbers) and status lines, never money: an
// answer that arrives still goes through VaultSpend.taking(searchAnswer:) like a scanned one, and the KEY checks
// the request again. Only the linked computer is listened to, and only for the job this iPhone sent.

import Foundation
import Security

@MainActor
final class VaultNostr: ObservableObject {
    static let shared = VaultNostr()

    /// The job that was sent and is waiting for its answer: kept, so an answer that comes after Favilla was closed is still taken.
    struct Pending: Codable, Equatable { var id: String; var wallet: UUID; var computer: Data; var at: Date }

    @Published private(set) var computer: Data?
    @Published private(set) var relays: [String]
    @Published private(set) var pending: Pending?
    @Published var line: [UUID: String] = [:]          // what happened last, per wallet ("Sent", the computer's status)
    @Published var trouble: [UUID: String] = [:]       // a problem, per wallet

    private let d = UserDefaults.standard
    private static let computerKey = "vaultLinkComputer", relaysKey = "vaultLinkRelays", pendingKey = "vaultLinkPending"
    private var sockets: [URLSessionWebSocketTask] = []
    private var generation = 0
    private var seen = Set<String>()

    private init() {
        computer = d.string(forKey: Self.computerKey).flatMap { Data(hex: $0) }
        relays = d.stringArray(forKey: Self.relaysKey) ?? VaultLink.defaultRelays
        pending = d.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
        // Sample runs: linked to the test vectors' computer (Vectors/link_vectors.json), nothing sent.
        if Demo.mode == "btc-vault-remote" || Demo.mode == "btc-vault-nostr" { computer = Data(hex: "fa7576d3d7ca7cd796de204f11d8c0b4d08bccd31f53123bfdb1629699fcc79f"); pending = nil }
    }

    // MARK: This iPhone's link key: the Keychain, this device only

    private static let service = "io.favillakey.app.vaultlink", account = "key"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    private lazy var secret: Data? = {
        var q = Self.query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let k = out as? Data, k.count == 32, Secp256k1.xonly(secret: k) != nil { return k }
        for _ in 0..<4 {                                   // none yet: a fresh one (tried again in the one-in-2^128 case it is out of range)
            let k = GiftWrap.systemRandom(32)
            guard Secp256k1.xonly(secret: k) != nil else { continue }
            SecItemDelete(Self.query as CFDictionary)
            var add = Self.query
            add[kSecValueData as String] = k
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
            Bunker.log("vault link: this iPhone's link key made")
            return k
        }
        return nil
    }()
    /// This iPhone's link code (x-only public key), as the computer shows it with a job.
    var me: Data? { secret.flatMap { Secp256k1.xonly(secret: $0) } }

    // MARK: The computer, the relays

    /// Link the computer from its link code ("nostr:npub1...", an npub or 64 hex). The reason, if it is not one.
    func link(_ code: String) -> String? {
        guard let k = VaultLink.parse(code: code) else { return "That is not a link code. On the computer: the Favilla vault page, This is my computer: search for a phone, and the code it shows." }
        if k == me { return "That is this iPhone's own code. Scan the one the computer shows." }
        computer = k
        d.set(k.hex, forKey: Self.computerKey)
        Bunker.log("vault link: linked to \(VaultLink.short(k))")
        return nil
    }
    func unlink() { computer = nil; d.removeObject(forKey: Self.computerKey) }

    /// The relays from one per line. The reason, if a line is not a relay address.
    func setRelays(_ text: String) -> String? {
        var out: [String] = []
        for r in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) where !out.contains(r) { out.append(r) }
        guard !out.isEmpty, out.allSatisfy({ ($0.hasPrefix("wss://") || $0.hasPrefix("ws://")) && URL(string: $0)?.host != nil }) else { return "Each line is a relay address, wss://..." }
        relays = out
        d.set(out, forKey: Self.relaysKey)
        if pending != nil { listen() }
        return nil
    }
    func defaultRelays() { relays = VaultLink.defaultRelays; d.removeObject(forKey: Self.relaysKey); if pending != nil { listen() } }

    // MARK: The job out, the answer back

    /// Send this vault's job to the linked computer and listen for its answer. How many relays took it.
    @discardableResult
    func send(job: Data, wallet: UUID) async -> Int {
        guard Parked.quantumVault else { trouble[wallet] = "Send it by QR code instead."; return 0 }
        guard let secret, let to = computer else { trouble[wallet] = "Link the computer first."; return 0 }
        let id = VaultLink.newId()
        guard let wrap = VaultLink.jobWrap(id: id, job: job, secret: secret, computer: to, now: Int(Date().timeIntervalSince1970)) else {
            trouble[wallet] = "The job could not be sealed. Send it by QR code instead."; return 0
        }
        setPending(Pending(id: id, wallet: wallet, computer: to, at: Date()))
        trouble[wallet] = nil
        line[wallet] = "Sending..."
        listen()
        let frame = "[\"EVENT\"," + wrap.json + "]"
        var took = 0
        await withTaskGroup(of: Bool.self) { g in
            for r in relays { if let u = URL(string: r) { g.addTask { await Vault.publish(frame: frame, relay: u, timeout: 8)?.ok == true } } }
            for await ok in g where ok { took += 1 }
        }
        if took > 0 { line[wallet] = "Sent (\(took) relay\(took == 1 ? "" : "s")). Waiting for the computer; keep Favilla open." }
        else { line[wallet] = nil; trouble[wallet] = "Not sent: no relay took it. Send it by QR code instead." }
        Bunker.log("vault link: job \(id) to \(VaultLink.short(to)), \(took) of \(relays.count) relays took it")
        return took
    }

    /// The job for this wallet is no longer waited for (searched here instead, thrown away, or answered).
    func forget(wallet: UUID) {
        if pending?.wallet == wallet { setPending(nil) }
        line[wallet] = nil; trouble[wallet] = nil
    }

    /// Listen again for a waiting job (when Favilla or the vault's page comes back on the screen).
    func resume() { seen.removeAll(); if pending != nil { listen() } }

    private func setPending(_ p: Pending?) {
        pending = p
        if let p, let raw = try? JSONEncoder().encode(p) { d.set(raw, forKey: Self.pendingKey) } else { d.removeObject(forKey: Self.pendingKey); stop() }
    }

    private func request() -> String? {
        guard let me else { return nil }
        return "[\"REQ\",\"vl\"," + VaultLink.filter(pub: me, now: Int(Date().timeIntervalSince1970)) + "]"
    }

    /// One line to every relay while a job is waiting, asking for wraps to this iPhone's key.
    private func listen() {
        guard Parked.quantumVault else { return }           // parked: no line to any relay (firmware issue #149)
        guard pending != nil, let req = request() else { return }
        stop()
        let g = generation
        for r in relays {
            guard let u = URL(string: r) else { continue }
            open(u, req, gen: g, tries: 0)
        }
    }
    private func stop() {
        generation += 1
        for s in sockets { s.cancel(with: .goingAway, reason: nil) }
        sockets = []
    }
    private func open(_ relay: URL, _ req: String, gen: Int, tries: Int) {
        let ws = URLSession.shared.webSocketTask(with: relay)
        sockets.append(ws)
        ws.resume()
        ws.send(.string(req)) { _ in }
        receive(ws, relay: relay, gen: gen, tries: tries)
    }
    private func receive(_ ws: URLSessionWebSocketTask, relay: URL, gen: Int, tries: Int) {
        ws.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(.string(let s)): self.frame(s); self.receive(ws, relay: relay, gen: gen, tries: 0)
                case .success: self.receive(ws, relay: relay, gen: gen, tries: 0)
                case .failure:
                    // A dropped line: this relay is dialled again after a pause (2 s doubling to a minute) while the job waits.
                    try? await Task.sleep(nanoseconds: UInt64(min(60, 2 << min(tries, 5))) * 1_000_000_000)
                    guard gen == self.generation, self.pending != nil, let req = self.request() else { return }
                    self.open(relay, req, gen: gen, tries: tries + 1)
                }
            }
        }
    }

    private func frame(_ s: String) {
        guard let p = pending, let secret, let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], j.count >= 3,
              j[0] as? String == "EVENT", let ev = LinkEvent(object: j[2]), ev.kind == GiftWrap.wrapKind, !seen.contains(ev.id) else { return }
        seen.insert(ev.id)
        guard let got = VaultLink.take(wrap: ev, secret: secret, computer: p.computer, id: p.id) else { return }   // not ours, not for this job: ignored
        switch got.message {
        case .status(let t): line[p.wallet] = "Computer: " + t
        case .error(let t): trouble[p.wallet] = "Computer: " + t
        case .answer(let a): answer(a, for: p, wrapId: ev.id)
        }
    }

    /// The computer's answer: checked exactly as a scanned one, then the request is made and kept, as after a search here.
    private func answer(_ raw: Data, for p: Pending, wrapId: String) {
        let store = BitcoinStore.shared
        guard let w = store.wallets.first(where: { $0.id == p.wallet }), let lock = w.parsed?.vault else { setPending(nil); return }
        guard w.vaultRequest == nil, let save = w.vaultSearch, let sp = save.spend(lock) else { setPending(nil); return }   // a request already stands, or the job was thrown away
        do {
            let got = try sp.taking(searchAnswer: raw)
            guard let dep = w.data.txs[Data(sp.prev.reversed()).hex.lowercased()].flatMap({ Data(hex: $0.raw) }) else {
                seen.remove(wrapId)
                trouble[p.wallet] = "The answer passed, but this iPhone does not hold the deposit transaction. Read from the server again (the round arrow), then open Send: the answer is taken from the relay again."
                return
            }
            let req = try got.spend.request(got.picks, deposit: dep)
            store.setVault(p.wallet, request: req, tx: nil)
            store.setVaultSearch(p.wallet, nil)
            setPending(nil)
            trouble[p.wallet] = nil
            line[p.wallet] = "Found by your computer, sent over Nostr and checked on this iPhone."
            Bunker.log("vault \(lock.index) level \(lock.level): the computer's answer over Nostr passed this iPhone's check")
        } catch {
            trouble[p.wallet] = "The computer's answer was refused (\(error)). No request was made and nothing was shown to the KEY."
            Bunker.log("vault link: the computer's answer REFUSED: \(error)")
        }
    }
}
