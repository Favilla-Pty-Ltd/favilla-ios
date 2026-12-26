// BitcoinStore.swift - the wallets BITCOIN mode holds and what it knows about
// them. A wallet here is watch-only: a descriptor (public keys) and the
// transactions read from the server. No private key is ever on the iPhone; the
// KEY signs, by QR code, in its BITCOIN door with its radios off.
import Foundation
import SwiftUI

/// The payment a vault search is looking for, and the place it has reached.
struct VaultSearchSave: Codable, Equatable {
    var prev: Data, vout: UInt32, amount: UInt64
    var outputs: [Out]
    var place: VaultSearch.Place
    /// The owner chose "Search on my computer" (firmware issue #120): the job for this payment is shown as a code and
    /// the computer's answer is waited for. The payment is fixed here, so the answer is checked against it and no other.
    var computer: Bool?
    /// How the job goes to the computer (7 Dec 2026): "nostr" (the Nostr link, VaultNostr) or "qr" (a moving code); nil until chosen.
    var via: String?
    struct Out: Codable, Equatable { var value: UInt64; var script: Data }
    func spend(_ lock: VaultLock) -> VaultSpend? { VaultSpend(lock: lock, prev: prev, vout: vout, amount: amount, outputs: outputs.map { TxOut(value: $0.value, script: $0.script) }) }
}

struct BitcoinWallet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var descriptor: String            // with its checksum
    var data = WalletData()
    var registered = false            // multisig: the owner said the KEY has registered it
    /// Multisig made by the guided setup (firmware issue #164): false until each KEY has said "It matches"
    /// for address 0 (step 4). Nil for a wallet from before the setup, or one brought in from elsewhere.
    var tested: Bool?
    /// A vault's request to the KEY ("FVPS"), kept from the moment it is found: a vault opens once, so this
    /// same request is shown again and no other is searched for while it stands. And the signed payment, once
    /// the KEY's answer has passed every check.
    var vaultRequest: Data?
    var vaultTx: Data?
    /// A vault search under way or interrupted (7 Dec 2026: level 88 takes most of a day): the payment being
    /// searched for and how far it has got, so it carries on from there and never starts again from nothing.
    var vaultSearch: VaultSearchSave?
    var parsed: Descriptor? { Descriptor(parse: descriptor) }
}

@MainActor
final class BitcoinStore: ObservableObject {
    static let shared = BitcoinStore()

    @Published var wallets: [BitcoinWallet] = []
    @Published var syncing: UUID?
    @Published var progress = ""
    @Published var problem: String?
    @Published var rates: [Double] = [10, 5, 2, 1]
    @Published var server: ElectrumServer
    @Published var usingPublic: Bool
    @Published var connectedTo = ""
    /// Live updates (firmware issue #118): a line to the server is open and every watched address is subscribed to.
    @Published var live = false
    /// What last changed by itself in each wallet, for its page ("A payment arrived at 14:02").
    @Published var liveNote = [UUID: String]()
    /// The owner's currency for showing and entering amounts ("AUD", "USD"...), or "" for none: then no price is ever fetched.
    @Published var currency: String = UserDefaults.standard.string(forKey: "btcCurrency") ?? ""
    /// One bitcoin in that currency, and when it was read.
    @Published var price: Double?
    @Published var priceAt: Date?
    @Published var priceProblem: String?
    /// The currencies mempool.space publishes a price for.
    static let currencies = ["AUD", "USD", "EUR", "GBP", "CAD", "CHF", "JPY"]

    private var views = [UUID: (WalletData, WalletView)]()
    private var viewsOf = [UUID: String]()      // the descriptor each kept view was made from (an address-only wallet's grows)
    private static let serverKey = "btcServer", publicKey = "btcPublicOK"

    private static var file: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("bitcoin-wallets.json")
    }

    init() {
        let d = UserDefaults.standard
        let own = d.data(forKey: BitcoinStore.serverKey).flatMap { try? JSONDecoder().decode(ElectrumServer.self, from: $0) }
        server = own ?? ElectrumServer.publicServers[0]
        usingPublic = own == nil
        if Demo.mode != nil {
            wallets = BitcoinDemo.wallets
            if Demo.mode?.hasPrefix("btc-") == true { currency = "AUD"; price = 152_300 }   // a sample price, not a real one
            return
        }
        if let f = BitcoinStore.file, let raw = try? Data(contentsOf: f), let w = try? JSONDecoder().decode([BitcoinWallet].self, from: raw) { wallets = w }
    }

    func save() {
        guard Demo.mode == nil, let f = BitcoinStore.file, let raw = try? JSONEncoder().encode(wallets) else { return }
        // On this iPhone only: not in backups that leave it, not readable while it is locked after a restart.
        try? raw.write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var u = f; var v = URLResourceValues(); v.isExcludedFromBackup = true; try? u.setResourceValues(v)
    }

    func view(_ w: BitcoinWallet) -> WalletView? {
        if let c = views[w.id], c.0 == w.data, viewsOf[w.id] == w.descriptor { return c.1 }
        viewsOf[w.id] = w.descriptor
        guard let d = w.parsed else { return nil }
        let v = WalletView(d, w.data)
        views[w.id] = (w.data, v)
        return v
    }

    func add(name: String, _ d: Descriptor) -> BitcoinWallet? {
        let text = d.textWithChecksum
        if let have = wallets.first(where: { $0.descriptor == text }) { return have }
        let w = BitcoinWallet(name: name.trimmingCharacters(in: .whitespaces).isEmpty ? (d.isMultisig ? "Multisig" : "Favilla KEY") : name.trimmingCharacters(in: .whitespaces), descriptor: text)
        wallets.append(w); save()
        return w
    }
    /// A batch of addresses scanned from the KEY (the address-only wallet, 5 Dec 2026). The first batch from a
    /// KEY makes its wallet; a later one adds to it. A batch that gives a held number a different address is
    /// refused whole. Returns the wallet, or why not as a sentence.
    func addBatch(_ set: AddressSet) -> (wallet: BitcoinWallet?, problem: String?) {
        if let i = wallets.firstIndex(where: { $0.parsed?.isAddressOnly == true && $0.parsed?.fingerprint == set.fingerprint }), var held = wallets[i].parsed?.addresses {
            do { try held.merge(set) } catch AddressSet.Problem.conflict(let change, let index) {
                return (nil, "This batch gives \(change ? "change address" : "address") \(index + 1) a different address from the one this iPhone already holds for this KEY. Nothing was taken. If the KEY was set up again with new words, remove the old wallet first.")
            } catch { return (nil, "This batch could not be added.") }
            wallets[i].descriptor = Descriptor(addresses: held).textWithChecksum
            views[wallets[i].id] = nil
            save()
            return (wallets[i], nil)
        }
        let w = BitcoinWallet(name: "Favilla KEY", descriptor: Descriptor(addresses: set).textWithChecksum)
        wallets.append(w); save()
        return (w, nil)
    }

    /// A quantum-safe vault's public lock scanned from the KEY (6 Dec 2026). The same vault scanned again is the
    /// wallet already here, not a second one.
    func addVault(_ lock: VaultLock) -> BitcoinWallet? { add(name: "Vault \(lock.index)" + (lock.tagged ? " (V2)" : ""), Descriptor(vault: lock)) }

    /// What a scanned code holds, when it is a vault's lock: UR type "bytes" around the FVPL payload. Level 80 only.
    static func vault(_ s: Scanned) -> (lock: VaultLock?, problem: String?) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVPL".utf8) else {
            return (nil, "That code is not a vault. On the KEY: BITCOIN > Wallets > Single-sig > Quantum vault > Show a vault.")
        }
        // V1 at level 80 or 88, and V2 (the lock with tags, firmware issue #122) at 0xD0 or 0xD8: taken from a KEY
        // since 8 Dec 2026 on the owner's word, for his bench. Never a test level (64, 72) from a KEY.
        do { return (try VaultLock(fvpl: raw, levels: VaultLock.keyLevels.union(VaultLock.keyLevelsV2)), nil) } catch let e as VaultLock.Problem {
            switch e {
            case .version: return (nil, "This vault is in a newer format than this app reads. Update Favilla, then scan it again.")
            case .level: return (nil, "This vault is at a level this app does not take. The KEY makes level 80 and level 88, V1 or V2.")
            case .mismatch: return (nil, "The address does not match the lock the KEY showed, so nothing was taken. Scan it again; if it happens twice, do not use this vault.")
            default: return (nil, "The vault did not arrive whole. Scan it again from the start.")
            }
        } catch { return (nil, "The vault could not be read.") }
    }

    /// A vault's lock pasted as text: every "UR:BYTES/n-m/..." part the KEY or the vault page shows, one a line, in
    /// any order. The same checks as a scanned one.
    static func vault(pasted text: String) -> (lock: VaultLock?, problem: String?)? {
        let lines = text.split(whereSeparator: { $0.isNewline || $0 == " " }).map(String.init).filter { $0.lowercased().hasPrefix("ur:") }
        guard !lines.isEmpty else { return nil }
        var decoder = URDecoder()
        for l in lines { decoder.receive(l) }
        guard let cbor = decoder.result, let type = decoder.type else {
            return (nil, "Those lines are not a whole code: \(lines.count) part\(lines.count == 1 ? "" : "s") arrived" + (decoder.expected > 0 ? " of \(decoder.expected)" : "") + ". Copy every line and paste them together.")
        }
        return vault(.ur(type: type, cbor: cbor))
    }

    /// What a scanned code holds, when it is a batch of addresses: UR type "bytes" around the FVAB payload.
    static func batch(_ s: Scanned) -> (set: AddressSet?, problem: String?) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVAB".utf8) else {
            return (nil, "That code is not a batch of addresses. Try again.")
        }
        do { return (try AddressSet(fvab: raw), nil) } catch let e as AddressSet.Problem {
            switch e {
            case .version: return (nil, "This batch is in a newer format than this app reads. Update Favilla, then scan it again.")
            case .network, .script: return (nil, "This batch is for a kind of wallet this app does not hold as addresses.")
            default: return (nil, "The batch did not arrive whole. Scan it again from the start.")
            }
        } catch { return (nil, "The batch could not be read.") }
    }

    func setVaultSearch(_ id: UUID, _ save: VaultSearchSave?) {
        if let i = wallets.firstIndex(where: { $0.id == id }), wallets[i].vaultSearch != save { wallets[i].vaultSearch = save; self.save() }
    }

    func setVault(_ id: UUID, request: Data?, tx: Data?) {
        if let i = wallets.firstIndex(where: { $0.id == id }) { wallets[i].vaultRequest = request; wallets[i].vaultTx = tx; save() }
    }

    func rename(_ id: UUID, _ name: String) { if let i = wallets.firstIndex(where: { $0.id == id }) { wallets[i].name = name; save() } }
    func setTested(_ id: UUID, _ yes: Bool) { if let i = wallets.firstIndex(where: { $0.id == id }) { wallets[i].tested = yes; save() } }
    func setRegistered(_ id: UUID) { if let i = wallets.firstIndex(where: { $0.id == id }) { wallets[i].registered = true; save() } }
    func remove(_ id: UUID) { wallets.removeAll { $0.id == id }; views[id] = nil; save() }

    func setCurrency(_ c: String) {
        currency = c; price = nil; priceAt = nil; priceProblem = nil
        UserDefaults.standard.set(c, forKey: "btcCurrency")
        if !c.isEmpty { Task { await refreshPrice(force: true) } }
    }

    /// The price from mempool.space's public price list, at most every ten minutes, and only when a currency is chosen.
    /// The request names no wallet and no address: the site sees that this iPhone asked for the price, nothing else.
    func refreshPrice(force: Bool = false) async {
        guard !currency.isEmpty else { return }
        if Demo.mode != nil && Demo.mode != "btc-live" { price = 152_300; priceAt = Date(timeIntervalSince1970: 1_795_910_000); return }
        if !force, let at = priceAt, Date().timeIntervalSince(at) < 600 { return }
        guard let url = URL(string: "https://mempool.space/api/v1/prices") else { return }
        do {
            var req = URLRequest(url: url); req.timeoutInterval = 10; req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let v = (o[currency] as? NSNumber)?.doubleValue, v > 0 else { priceProblem = "mempool.space gave no \(currency) price."; return }
            price = v; priceAt = Date(); priceProblem = nil
        } catch { priceProblem = "The price couldn't be read: \(error.localizedDescription)" }
    }

    /// "A$1,234.56" for an amount of sats, or nil with no currency or no price yet.
    func fiat(_ sats: UInt64) -> String? {
        guard let p = price, !currency.isEmpty else { return nil }
        let f = NumberFormatter(); f.numberStyle = .currency; f.currencyCode = currency
        f.maximumFractionDigits = currency == "JPY" ? 0 : 2
        return f.string(from: NSNumber(value: Double(sats) / 100_000_000 * p))
    }

    func setServer(_ s: ElectrumServer?) {
        if let s, let raw = try? JSONEncoder().encode(s) { UserDefaults.standard.set(raw, forKey: BitcoinStore.serverKey); server = s; usingPublic = false }
        else { UserDefaults.standard.removeObject(forKey: BitcoinStore.serverKey); server = ElectrumServer.publicServers[0]; usingPublic = true }
    }

    /// Connect: the owner's server, or the public ones in turn until one answers.
    func connect() async throws -> ElectrumConnection {
        var last = "No server answered."
        for s in usingPublic ? ElectrumServer.publicServers : [server] {
            let c = ElectrumConnection(s)
            do { try await c.open(); connectedTo = s.host; Bunker.log("bitcoin: connected to \(s.text)"); return c }
            catch { last = (error as? ElectrumFailure)?.text ?? "\(error)"; Bunker.log("bitcoin: \(s.text): \(last)"); c.close() }
        }
        throw ElectrumFailure(last)
    }

    func sync(_ id: UUID) async {
        guard syncing == nil, Demo.mode == nil, let i = wallets.firstIndex(where: { $0.id == id }), let d = wallets[i].parsed else { return }
        syncing = id; problem = nil; progress = "Connecting"
        defer { syncing = nil; progress = "" }
        do {
            let c = try await connect()
            defer { c.close() }
            var data = wallets[i].data
            try await WalletSync.sync(d, &data, c) { p in Task { @MainActor in self.progress = p } }
            rates = await WalletSync.feeRates(c)
            if let j = wallets.firstIndex(where: { $0.id == id }) { wallets[j].data = data; save() }
        } catch {
            problem = (error as? ElectrumFailure)?.text ?? "\(error)"
        }
    }

    /// Send a finished transaction as the bytes it is (a vault's spend): the server's id must be the transaction's own.
    func broadcast(raw: Data) async throws -> String {
        guard let tx = BitcoinTx(raw) else { throw ElectrumFailure("The transaction could not be read.") }
        let c = try await connect()
        defer { c.close() }
        guard let id = try await c.call("blockchain.transaction.broadcast", [raw.hex]) as? String else { throw ElectrumFailure("The server didn't confirm the transaction.") }
        guard id.lowercased() == tx.txid else { throw ElectrumFailure("The server answered with a different transaction id.") }
        return id
    }

    func broadcast(_ tx: BitcoinTx) async throws -> String {
        let c = try await connect()
        defer { c.close() }
        return try await WalletSync.broadcast(tx, c)
    }
}

extension BitcoinStore {
    /// The sample run "btc-vault-search": the real search (the graphics kernel where the machine has one) on the
    /// KEY's public test vault, logged for CI to print (FVLOG). It must find the vector's own request.
    func vaultSearchCheck() async {
        guard let sp = VaultSearch.testSpend() else { Bunker.log("vault search: the test vault did not load"); return }
        let sieve = VaultSieve()
        Bunker.log("vault search: graphics chip " + (sieve.map { $0.name } ?? "NONE (processor only)"))
        if let sieve { Bunker.log("vault search: kernel against the processor: " + (VaultSearch.selfTest(sieve) ?? "the same")) }
        let out = await Task.detached { () -> String in
            do {
                let f = try VaultSearch.run(sp, allowSlow: true, progress: { _, _ in }, cancelled: { false })
                if VaultSieve() != nil, let rate = try? VaultSearch.measure(sp) { Bunker.log("vault search: \(Int(rate / 1_000_000)) million tries a second on this machine") }
                let same = (Data(hex: BitcoinDemo.vaultDeposit).flatMap { try? f.spend.request(f.picks, deposit: $0) })?.hex == BitcoinDemo.vaultRequest
                return "found locktime \(f.spend.locktime) after \(f.tries) tries in \(String(format: "%.1f", f.seconds)) s on \(f.chip); the request is the vector's: \(same ? "yes" : "NO")"
            } catch { return "FAILED \(error)" }
        }.value
        Bunker.log("vault search: " + out)
    }

    /// The sample run "btc-live": the real line to a real server, with the public test wallet, logged for CI to print (FVLOG).
    /// It proves the Electrum connection (TLS, the certificate rule, JSON-RPC) on a machine with no KEY.
    func liveCheck() async {
        guard let d = Descriptor(parse: BitcoinDemo.single) else { return }
        do {
            let c = try await connect()
            defer { c.close() }
            Bunker.log("bitcoin live: \(c.server.text), certificate \(c.pinned ? "its own, remembered" : "trusted by the iPhone")")
            // One address only: the public test wallet has years of strangers' transactions on it.
            let tip = (try await c.call("blockchain.headers.subscribe", []) as? [String: Any])?["height"] as? Int ?? 0
            let spk = d.scriptPubKey(change: false, index: 0) ?? Data()
            let hist = try await c.call("blockchain.scripthash.get_history", [Script.electrumHash(spk)]) as? [[String: Any]] ?? []
            var checked = "none to check"
            if let id = hist.first?["tx_hash"] as? String, let hex = try await c.call("blockchain.transaction.get", [id]) as? String, let raw = Data(hex: hex) {
                checked = BitcoinTx(raw)?.txid == id ? "first one matches its id" : "FIRST ONE DOES NOT MATCH ITS ID"
            }
            let r = await WalletSync.feeRates(c)
            currency = "AUD"; await refreshPrice(force: true)
            Bunker.log("bitcoin live: price \(price.map { "\(Int($0)) AUD per BTC" } ?? "NOT READ: \(priceProblem ?? "?")")")
            Bunker.log("bitcoin live: tip \(tip), the test wallet's first address has \(hist.count) transactions (\(checked)), fee rates \(r.map { Int($0) }) sat/vB")
        } catch {
            Bunker.log("bitcoin live: FAILED \((error as? ElectrumFailure)?.text ?? "\(error)")")
        }
    }
}

/// Sample wallets for the screenshots (public BIP-39 test vectors: never fund these).
enum BitcoinDemo {
    /// Three keys for the sample multisig (the public test vector's key under three names): never fund it.
    /// The multisig keys (m/48'/0'/0'/2') of three public BIP-39 test vectors: never fund them.
    static let multisigKeys: [String] = [
        "[73c5da0a/48h/0h/0h/2h]xpub6DkFAXWQ2dHxq2vatrt9qyA3bXYU4ToWQwCHbf5XB2mSTexcHZCeKS1VZYcPoBd5X8yVcbXFHJR9R8UCVpt82VX1VhR28mCyxUFL4r6KFrf",
        "[b8688df1/48h/0h/0h/2h]xpub6FQya7zGhR92kacYsNnjreouvnHJMpXYsUXnW6NJJAJRCKsa26TzDy4LdnGhEurr3d6y1J8PJ7EEMKQp74XTqYvmGJNogYXSKDszYHtF8mX",
        "[3f635a63/48h/0h/0h/2h]xpub6FHZCoNb3tg3o1GAJQxSwgFNF8mLRtTk2GgkF7n5rwzoxBhUEdFWa8cyZRHqytAzKZWsKz8627cQEMCCfR5GDSv6yXegqirpgDUX41Pxybr",
    ]
    /// "My multisig", 2 of 3, as the approved pictures show it under the single-sig wallet.
    static var multisig: BitcoinWallet? {
        let keys: [DescriptorKey] = multisigKeys.compactMap { DescriptorKey(parse: $0) }
        guard keys.count == 3 else { return nil }
        var w = BitcoinWallet(name: "My multisig", descriptor: Descriptor(kind: .wshSortedMulti(2), keys: keys).textWithChecksum)
        w.registered = true
        w.data.syncedAt = 1_795_910_000; w.data.tip = 926_010
        if Demo.mode == "btc-multisig-untested" { w.tested = false }
        return w
    }
    static let single = "wpkh([73c5da0a/84h/0h/0h]xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V/<0;1>/*)"
    /// The KEY's public test vault (favilla-key-firmware harness/pqsb_split/vectors.json, level 64): never fund it.
    static let vault = "fvpl(4656504c01400700000004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2021f6341322c2e51188997af382a180aa83e7857e496c751efeeb9afb428652fa14f060677d8136ac7bf3ca25b0d3c690275b3f3542d21a53c13f6cea794806edab3080cc0799a25851a139def2e3ba1185be990f68e7c9c954460262245769cc975c49a1429e6b4f5f464b0670b73fee833b832df2b7b5f725df1d8bee34218704286029ed8ede0d2107e9ddfc61198464ed217a6fb77a97db63d8ea45c8e91756afa945f12ce5af8f2400f5a2598f16e39fbce923d66b3275a587c0d910de31cb93012f37f82a865ebfe766867e2baa95cb97f862d2ccbaa61f70ddbb37ea5cc17db76d111080ab0840b1e519cd4e9cb25cc568bf1080cd629a020c1c4d4c67140b3693fccfc6ad7047cf0d9bae2065d351ebdadf1d9da2d40f0cbfabc684cbdc3d93bc914909e094eb647cc9f52d7485be74d204317142aa7dc3da348d89eda5304e68498dd4622dd596f1d72d599762f97fc2317e9bc6f9878be06efcac8a3a308ac0ecded319ba8a75d0de70646480a9784e315de153fecbc06e3793f74fbe1fccea1306681365dbd2c7aa7c06971beb4a807928a4a9896bea69c0785000ada43a9c446d31b28cdabdc9b64399e6792f20565a8c0053904d56bc655c40badb7fb4f8a11a94af1c5da425fd09b12ed3faa38403a2f163da7ffe44636a34d097669571d7bcced8a11bb9a74bf71bd45f83901671ccb4fc341e00f34bbc3f00a80bbbfe92dc11f8e322709b9972798f40a7083b4560b4b78648777c621cb0ad3250fd6dcf923cc65a0afbba41284d4c793c9f00392dec308afc4172242f7e20288cc32b622584eea7938c833d59e0e8efddcd4b13941512616ad30bc5b9b095d82ad9ebc3f0e93043467edfea1d912302a9ed3e97ca8ac0e99b8dec1b3eba35fc908898020ec12634889260f2f2ffc747bac0ada59434a9fd007e0fb4a9c7b2ea973a41ccaf9ae16719e889ae5a84550e27b1ff32e5b4ade9d9c7f32532a98df93ab005f1a9e26cf9ec16ece37b104772e473d829ee321d7e33191b9397efb5e55b29767d8dda0cc14bc5196832c749099394a909a456ef0a0cfddb9657dbd319418dad3c3a096cd0cf08255c6bfcaf93219d177413f2c7f2928c23cbbe8bf9a7fd4d09c4069cecba63caadc4963e3f3941b1dd44c73c875ea393feed63a2ae73dea795ffa8b008f524378851565e933f5ceb30eac617401f4cca24ac91a26d6c126edbc19a1c01b32f252a04200ebb80539b3f8e88d8bb495dd093fbccbdd22cf30ff5073852848aa774b7ab4f59435de6b7eaa809930313019ac8cb853593e066fa595740e1797f0681e337d0cee53b2d746341d09bc52f5cbe1edb61dc2e4720ff444d9ff941ae7620dc8d9c9d43de93d3c0b3a5f39cb9f3bb9d19b555a1402932f263bc27398d48f4a33b748c54d62f8a61ff5cb698ac9bd0333c43d52b7ef779c56a5c0242129bd6343f066d8098832c96fc43270ddbe54348402350001dc73bb1138044996e5caf922ac8bca81504b0b79f90f5fb5c1220c9209a5953552bd395dffa2b9dad2a5c69cc7386de4a270b623185c116f4782e303ef861d2731a6db9d68adf7a14d6a239e224dce5f056c3d84900b301ac637862daf27a6c31e19e1b0e39638dbee394218d4344b832f5f84d117da5479cb7da2881307a204bf497f1e816470c52216b09af5c333c31f7b459a184466621a8fc979883c483a447656aeaf9a970d7836c73675a42357b935fd9210e12c1d531a413a6155b49bdf481055d52a0940039443e9e4d3bb1a4c6a676ab95978a80780469e0fbe9e3e94cf834be0bc9e72622658dfaa5f98a90f2708b4e11f4f852cf615babefbf8c1a83256c0c1ae47db154ff604985429786c67a40adf3450201f86c4093c2c2675344fd533f0bf4987ba72c3eb06e419fc303d7210ac6500a82e6925afedba6dba59cb6407076378b90c1b44b7817246585f32e7a652e79b65f183a67a415e55c3d34beddcb8a31150a970c7a75f9e18d5ae88aa00253533eb4a59a3d5499438b17af39d35a8da6a8ae5720348bd7402ebfc98d3cffe84b367f6fcebee1d7ab99352ed26cd8ac39aee46d7532e7615b9230c820c316d385c110144155560a72d2ef8538bb98777888c058033bb50ff9a498d7fc27ff0c4efb0908d3b3e3131a2c5b097b6004c7bca876c3a357ed87f6f5c45a29ea1083fc187f4f2adca94ec39e27df841b6633c9422449a81a490f82e4d92ab866898d7054d1d2c2fd9f071f420d0e4d0b0e3396593a1ddcd2fd702949902c8423206a9f098418f4c0271d152e29e2301dfccba56e6d40192d3878955040110d6df4dfbce03921f958d0cb706fe0f219cf25405faf466f35fd7072f3730fb86e404415b1637376b07997e7a074c7603dda8ff10b21206615086ba935d00dbc2a94e2ed2013e44d6a0ae9e032d4bdb836ee005132bd435d58b07e49cc90e433d077aa6e4545a0300a410f8e5cc5601f84d06ffee160055ac490778c801737180b7b9f80359fe39c9775003c64c4a275e1504e3246fc495e104f6e4279a8e5e06e4aafcb7029e06435fdfb329b6049224d534bfdb02f621f4e372ef0314df77f8bb4e06162be91457a902dee090471ef701a887de77c7c604ad457549ed730410608b6870c905de26692afbf9055d65c4384af3075eac0ccb48b4020bc99a6f2345074ba91d92a1ad046301c98150990478ff430bbe6301299a74044ecf03ad10519c6d5b0008fc2322270f04c217fa2d4330022bc9c405f01107ad2df1de152f02a550464a332b0578ba1273941c0542cd207d9f01071226b11af15303f42e7fa51743052ac3ae0d00ee0088aba67f442607c89cbf6202c7062a2fd7000b5f05ab7835d47a0d01c5de37971cba015c73c7e0aa210592b2889c4624003c6ee1a3cb3800f5eaf84251e9042e12ddee71250693ae5e1b2df6024212dc09c87f034004e3d5090305c339098903a80023b226ca398902c039aaffa5a80678b5311db06806c65aa5593aca00c1bee4112e9d0258c7e4203a44037993947bd90800765c00660e65)"
    /// The KEY's public V2 test vault (harness/pqsb_split/vectors_tags.json, level 64, level byte 0xC0) and its deposit: never fund it.
    static let vaultV2 = "fvpl(4656504c01c0070000007fad45fa28262770e17f3e096623cb85c07a4dce9eb58a8641a7f48e8671b9ed02fb3162db2293f143d84e0457a66c876023e3f8e306a5d89a6135dd9a666deae6714c3d6c1a3d96ba7b8f86ead7d697d9cfc68a4d7340ffc4f6e956f21d0d30b501018c0ef80260d829d9fc7e1135c2eaf997f85ab9085a7bf8985a76188efb3fccaebb29a0a3393b6ef44480074889caa3a7fa680c777be4e50020492362e1215c206f95bd23ca0a2d56309c27cd450458cf2919cad2d55f2edcf1fae902490edee435eadac997017a4cf77ded4175318ab37de3d466f24a54467a89ff99a5d1f79873279adcdce60e0eb0c35df49a28dd58ada67dd9cc5afa231100ef5d7d465e1702b4043dee947e7194a059aec3cb57614b93c9f07cc8279aebe77db960f54f2897cd69f436602f3b065f89638deb2ccea2a0366511d70e07b0ab944188e69bc14acdd72e23426339d58dcbb8470c51b04e99bfc3798bd40d351b08b8c4f549031bee2b54352c3c32fe2a60255cdc8a59b94ea7ec43cf72fa46ca086858e316bfe299ae792f3fe961163fd5fe7a7fc868dba9f2e5f27cb1c698d6f3a4f1d123e707661eaf7bb57fcf22bec92d420610693939a89f8f62a79e7410f645503b5908d06133d3fbc96a00ce44e025acdea86bc54e3c8ec8b861f5df28b729cb29ff11dd998d774d4121bcfe779db7c6774e201d2a51cb133bae1c1eda93f18048fe091cf0c18dc263e6240367f5bb13ebeda9f83955cabb83358c2583d66bf9db8c32e4a5e03c1a7e3f4dcc6277b455e40f65e236eec8be259490e611773ade658575d77b3b7464b81e0fc31c965258db517b62f54753044601a51eadd5264c8c100ae64ec6052e3ee2450367802a58f9a7bf263ada0759d26175175816bd6ec7703ac41e5fc02dfd35d44f186e06df9df36b2aa8d7da591b86712464e0f6a93f12b78fe8f1500f2a2eb7f026b60bca34e3fd7ca3bef39aeaacc164351b2a7c067c54994b005c1538017724aea47aeff95926ac68938df5ef6cf504106fbd70baacf4c31882de9d62b1f32efa735113ac40b15f925a71b745f61391288b515e3142c2a8300426d0bfb43471876072f81bbc7a9ed60ffea63bcad3549c9b2ed95d71971c0b9ebc8220c47007ec830e127e7f1d47441518eb76204d2077fe3ff9e022ea8a53a7596db0b972f03f6bd57e84ba63f9496232761c4821ae44a86a3e29dea0be26041a5171a02e2bd6837f0d4ec892237d6b17ad87b1e4c44ca27c53d04f79ec780e232e30ca482287d2f26e7553f912a578b01f3a884a11cf7c37b7b2cf581144bcd9bbaf66a6e6513111282912d1ef68cdeb655933376a728db5bb4ab892ffdde042207666afb577bfede0daf66f1c227fa55bf28d14348beb13b63f75bed23d1fbfad4005c038dd5d4c5c92c95c6a0a2136458a4cd2e37bf8b5069e5fbe540e63d2d9cfd0c01022080caed7619652b0d22c43983a3a1a299d3300eb9a62b0842edc566c4ac53fedf74017dedf242306e3ca385319119fc666f20e5cd2f1f30cf58cae4597817860e39549c89bb0f420403ad78d085fb7dc9312c560efe7d6b893a0c15b3cd7e7d950b340f40ca294bb76295e480a7c60ccf081f5611d78e674c27a23b0fe85ae54c576643e84fe64f24c48c34186f824441cb2a291b75e820639a7eb25f9353983d776edad1955f063ca79af34b18927cd5ddf8b4319f6d692d779536b4550bce92a98135cbf781a771dc79b647789421d8fa5002a745ab77f9f59012e0a34d2bae3292f2d27506281f18d9a4a6b77245095b9642dce97d1bfef09aaea683f2523508d470cf4f07ee3f6703cf8b109c7e08c37ac60af333b228b10b47857dfb1b29efb1ef4695b22569bce756a38fd2a203b0db5584529d0863db677604f09114c1ce4c4bd443c7eef981435bc1928420d01e2fea4b8e84252b0812f1b63b6a220895434382d6fdfcefd29b4e69a262d41e44476d923bd1c074ea4fe2671be9ab593fd36a31f22ab05ef0cd08c7ec851e4f3fb8b2b44fd452697c239ba274eccfe66376beb63d5a2ec912993bc35a3bc5527d5d4da4986b5a6975f3cd46b76c78778afda5b3ad5b1b2be360cd75635bc3a2db56c17dd0b722eebe2392184cef33a7a5ee44b20c3d4d2c955fcbf117df6b281ee6dbfb6dcd8c0c9245c826ea8f7dcd2382c04aba6b9436f87b9ef0a5a6c4bfb0acf89f78c0d64fe69893f30b55d2a62dd75c76b68627ee292c438f591bfb1ff43f5a57c366554870c073dec1c7a5dba07264a8d97834d6bcddfe66389cfb7a92218a8a0c4c93d87438a25efa4b4240041ee5736b236c0f9fceebe57003a2a7cac515ff8eb52290abf14c12f327bae985e8166128260ab0314686349cac52e1c2d635e64ad72ed20229882cd2a4f68ce76f8fc4ae9435ed89f46abef244f41094ffa4564de144a031ea875d4b29d281e7d6e16bd5a60c403f74da38df4046d0081854e5a7c86ec72c58c078e67d8068bb41095085f187615b3bb39043d88206a7c1d26cf4e47f295ea213d02c20de9f5bd34505454ee07abf97781df42a4ebe64cf03714160a0e71debdb691af48aa9aff3fb594332a289ad5cc231df9040cfabf1a3d231870380fa419926ff87331f27cae1213932f3e2cce5b936448d0f324f19a29a4e6d939e55d4c7f2fdcc94db39d39bc351acd0169a583b21a82631a52567f6166d3fcf35233fd471ec281ed68e7361f329a099d61cbbd0c4f4305963445505d70d167e7b5341719b2e993818aabfe0d238e6892d8efc3bdadcb0194ddd0ed00c9f72a92cbb044f3134fe39d3744eed5e56b74e7fd589dd95867ba152748f720cea07a96cb8091c7827983d496ff9cc5e1bb298ea0be5e169213b582536e57c7bcbb5389637d0464809b45b4b7d1b2572a9aa6be95a234ce2c432d2a78cf0ecba956790a85b149df33f929554adb3f544c90ab77a79016936e1254f4407b20918630f569d7d319bd64e26e02494416073dfdfb1cf6a2012f2af878b355205bbf8aa57a229beba918dad952c47dcbd3c3fdb7b407fa2274842e6f3b25c3ed2e369553f45a49ec131dbd7b92cea92aa04fb19e83a22ec5bf2caf4abc5490ff2f7cf53b15600185211c09e3d1845a9b66a33f1e5d7e683585c6dec9bcd747084e78a82502db63088dc21dba39678d5a22365a6a87acf6529479f3f357e7338b5d98359c5f1c4fecff8263c0fb68a29107fe5c1144badf8d4f6365a4fcfbdb7e4b52834dc5f3eee8718cd24b8c8b8009244da4a6e002db03d4847ef32e10011688e9b41681049a8fb52de8a303f8e8b9a689d5063746aa864483078cb1204f94c8030e56fd5600c606c7d078d505f502c6a64ded690105189b531d8f6b07e7de57fdc8af0368bf10b54df406eada96eeae5c0595130865060905718a1d5dad1103c16ae391337f0529a833eb5bae070f0506aef0230692029ec2e7fc055eac9edb7c1e05052921aee559013ad616e8cb9501945041105dd801cb4f4d90c75607d538d2b8e9810624fafb5770f906b55c8e0c4b8c03af67184290a8015ec6a478d4f605cc5373db4d640290979a896fc003441aa0a3854b039eda49c840a4014d2648b52964066dc6053073230062fad1c8d92804aca7257a769602b44bf3403c12001a4a7127ff8002eb0e8bd3914806131f2a2f064000e088c5d2dfc8054d05ce54e12f02136eb7ba164100cf8d5371571e0104b3c66f335a00a9e5e37f5d9502fc55a0f114a007b0176ebffe7a05ef76189475ae079eab57a7970100bca031542cb401a5a28a139c6d0355330b72e25e05a88c780371b30769b7fac5927e047525508df9b704cf055264277e01b877f096112a04e118efeb6549037a6dfb443b8e067f597f7a2ee60332f789c30dfb041bbc8ae9f5c000741de800d07300873d0c9ad02705dcccd9b3f816072139788e5c4501dc7b04cb919d00508ee8f2501204f3ee8a0fa5a201ee43e3f6002c06a3aaedd287600744a17879a101023617a2e04fca07c32eb4cd361e025a20202d34e207341fc25858a9065bb519825eb2012924880c9c440248a545f1a926060126c0ac8cdf027e9315ded376077bb6dc414b3704bd11a85fcfc10009e457c77353032007094383d1040a34e414b1fa002c15982395a305b8c101d1a83304520e6a8aeb5e0099794b8e0da70223ebc7f8d59b053bc971c9527306fdcec9f48f1602002d18c2686c048747d7b9b91d042e4f8fc5061c02a2282234b03200f2716221de1203e5254ec2888f02d76be1509c79003e17269b0aec0440636efe72a806d97a79023f35064a483eb3f0fc0182079ee21044026c735ec90fba04632e390924130756e0185abac5058383063fc34c038c5b7a6e204801709de247f77e)"
    static let vaultV2Deposit = "020000000001016be0b6613c71a74a1738d0ecbb9834a9b516b91c51b685a5beb08e91a69b1eb70100000000fdffffff028813000000000000160014ef44d74f506a73faad1122727b817e17404c2aa6a0860100000000002200207fad45fa28262770e17f3e096623cb85c07a4dce9eb58a8641a7f48e8671b9ed024700000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000"
    /// The vector's request (FVPS v2) and the deposit transaction it carries.
    static let vaultRequest = "4656505302400700000004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d227cd929c7aecc9ee713f5f0f2d756fedd68c2f8833335efb597ac69f65096cd501000000a0860100000000000100008033e0ce1d0260ea0000000000001600149350872d712a127c494d7dc35e46b0bc9e62e2881c9800000000000016001412ea12eace7d655f471ce55e34f89b1b77a3d9d042010000160039002500480031012a010100ea00020000000001016be0b6613c71a74a1738d0ecbb9834a9b516b91c51b685a5beb08e91a69b1eb70100000000fdffffff028813000000000000160014ef44d74f506a73faad1122727b817e17404c2aa6a08601000000000022002004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2024700000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000"
    static let vaultDeposit = "020000000001016be0b6613c71a74a1738d0ecbb9834a9b516b91c51b685a5beb08e91a69b1eb70100000000fdffffff028813000000000000160014ef44d74f506a73faad1122727b817e17404c2aa6a08601000000000022002004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2024700000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000"
    static var wallets: [BitcoinWallet] {
        let isV2 = Demo.mode == "btc-vault-v2"
        let vaultDeposit: String = isV2 ? BitcoinDemo.vaultV2Deposit : BitcoinDemo.vaultDeposit
        if Demo.mode?.hasPrefix("btc-vault") == true, let v = Descriptor(parse: isV2 ? vaultV2 : vault) {
            var w = BitcoinWallet(name: "Vault 7", descriptor: v.textWithChecksum)
            guard Demo.mode != "btc-vault" else { return [w] }
            if Demo.mode == "btc-vault-cards", let dep = Data(hex: vaultDeposit).flatMap({ BitcoinTx($0) }) {
                // The three states a vault's card shows: never paid into, holding its coin, spent.
                var ready = BitcoinWallet(name: "Vault 2", descriptor: v.textWithChecksum); ready.data.syncedAt = 1_795_910_000; ready.data.tip = 926_010
                var loaded = BitcoinWallet(name: "Vault 1", descriptor: v.textWithChecksum); loaded.data = ready.data
                loaded.data.txs[dep.txid] = WalletData.StoredTx(raw: vaultDeposit, height: 926_000); loaded.data.receiveUsed = 1
                var spent = BitcoinWallet(name: "Vault 0", descriptor: v.textWithChecksum); spent.data = loaded.data
                var out = BitcoinTx(); out.inputs = [TxIn(prevTxid: dep.txidWire, vout: 1)]
                out.outputs = [TxOut(value: 98_940, script: Data([0x00, 0x14]) + Data(repeating: 0x5a, count: 20))]
                spent.data.txs[out.txid] = WalletData.StoredTx(raw: out.serialized().hex, height: 926_004)
                return [spent, loaded, ready]
            }
            // Paid once: the vector's own deposit (100,000 sats at output 1), and a second wallet for the payment to go to.
            if let t = Data(hex: vaultDeposit).flatMap({ BitcoinTx($0) }) {
                w.data.tip = 926_010; w.data.txs[t.txid] = WalletData.StoredTx(raw: vaultDeposit, height: 926_000); w.data.times[926_000] = 1_795_840_000
            }
            w.data.receiveUsed = 1; w.data.syncedAt = 1_795_910_000
            if Demo.mode == "btc-vault-sign" { w.vaultRequest = Data(hex: vaultRequest) }
            if ["btc-vault-job", "btc-vault-remote", "btc-vault-nostr"].contains(Demo.mode ?? ""), let l = v.vault, let k = Data(hex: vaultRequest).flatMap({ VaultSpend.read(lock: l, request: $0) }) {
                w.vaultSearch = VaultSearchSave(prev: k.spend.prev, vout: k.spend.vout, amount: k.spend.amount, outputs: k.spend.outputs.map { .init(value: $0.value, script: $0.script) }, place: VaultSearch.Place(), computer: true)
                // The three REMOTE pages: the choice of how the job goes, sent over the Nostr link, and the moving code.
                w.vaultSearch?.via = Demo.mode == "btc-vault-job" ? "qr" : Demo.mode == "btc-vault-nostr" ? "nostr" : nil
            }
            return [w] + (Descriptor(parse: single).map { [BitcoinWallet(name: "Favilla KEY", descriptor: $0.textWithChecksum)] } ?? [])
        }
        guard let d = Descriptor(parse: single) else { return [] }
        var data = WalletData()
        data.tip = 926_010
        @discardableResult
        func fund(_ index: UInt32, _ value: UInt64, _ height: Int, _ salt: UInt8) -> Data {
            var t = BitcoinTx()
            t.inputs = [TxIn(prevTxid: Data(repeating: salt, count: 32), vout: 0)]
            t.outputs = [TxOut(value: value, script: d.scriptPubKey(change: false, index: index) ?? Data())]
            data.txs[t.txid] = WalletData.StoredTx(raw: t.serialized().hex, height: height)
            if height > 0 { data.times[height] = 1_795_300_000 + (height - 925_000) * 600 }
            return t.txidWire
        }
        fund(0, 1_250_000, 925_100, 1); fund(1, 310_000, 925_640, 2); fund(2, 84_000, 926_004, 3); fund(3, 42_000, 0, 4)
        // Address 5 was paid, spent from, then paid again: that last coin sits behind a public key the chain has seen.
        let first = fund(4, 200_000, 925_200, 5)
        var out = BitcoinTx()
        out.inputs = [TxIn(prevTxid: first, vout: 0)]
        out.outputs = [TxOut(value: 199_000, script: Data([0x00, 0x14]) + Data(repeating: 0x5a, count: 20))]
        data.txs[out.txid] = WalletData.StoredTx(raw: out.serialized().hex, height: 925_300)
        data.times[925_300] = 1_795_300_000 + 300 * 600
        fund(4, 95_000, 925_900, 6)
        data.receiveUsed = 5
        if Demo.mode == "btc-send-bump" {
            // A payment sent at about 1 sat/vB and still waiting, with change: what Bump fee is for.
            let dep = fund(5, 400_000, 925_950, 11)
            var pay = BitcoinTx()
            pay.inputs = [TxIn(prevTxid: dep, vout: 0)]
            pay.outputs = [TxOut(value: 250_000, script: Data([0x00, 0x14]) + Data(repeating: 0x5a, count: 20)), TxOut(value: 149_859, script: d.scriptPubKey(change: true, index: 0) ?? Data())]
            data.txs[pay.txid] = WalletData.StoredTx(raw: pay.serialized().hex, height: 0)
            data.receiveUsed = 6; data.changeUsed = 1
        }
        data.syncedAt = 1_795_910_000
        if Demo.mode == "btc-only-wallet" || Demo.mode == "btc-only-info" {
            // The same wallet held as addresses only: batch 0 (100 receive, 20 change), with 88 receive addresses used.
            var set = AddressSet(fingerprint: d.fingerprint)
            for i in 0..<AddressSet.receivePerBatch { set.receive[i] = d.scriptPubKey(change: false, index: i).map { Data($0.dropFirst(2)) } }
            for i in 0..<AddressSet.changePerBatch { set.change[i] = d.scriptPubKey(change: true, index: i).map { Data($0.dropFirst(2)) } }
            fund(87, 60_000, 926_006, 9)
            data.receiveUsed = 88
            return [BitcoinWallet(name: "Favilla KEY", descriptor: Descriptor(addresses: set).textWithChecksum, data: data)]
        }
        let single = BitcoinWallet(name: "Favilla KEY", descriptor: d.textWithChecksum, data: data)
        // The multisig first where the sample run is about it (the wallet page opens the first wallet).
        if Demo.mode == "btc-multisig-untested", let m = multisig { return [m, single] }
        // "My multisig" only where the pictures have it: working out its addresses makes a sample run slow to
        // start on the CI machine, and a screenshot taken before the page is up shows Home instead.
        let wanted: Bool = Demo.mode == "btc-home" || Demo.mode?.hasPrefix("btc-multisig") == true
        return [single] + (wanted ? (multisig.map { [$0] } ?? []) : [])
    }
}
