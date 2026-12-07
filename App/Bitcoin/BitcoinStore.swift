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
            if Demo.mode == "btc-send-fiat" || Demo.mode == "btc-send-review" || Demo.mode == "btc-wallet" { currency = "AUD"; price = 152_300 }   // a sample price, not a real one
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
    func addVault(_ lock: VaultLock) -> BitcoinWallet? { add(name: "Vault \(lock.index)", Descriptor(vault: lock)) }

    /// What a scanned code holds, when it is a vault's lock: UR type "bytes" around the FVPL payload. Level 80 only.
    static func vault(_ s: Scanned) -> (lock: VaultLock?, problem: String?) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVPL".utf8) else {
            return (nil, "That code is not a vault. On the KEY: BITCOIN > Wallets > Single-sig > Quantum vault > Show a vault.")
        }
        do { return (try VaultLock(fvpl: raw), nil) } catch let e as VaultLock.Problem {
            switch e {
            case .version: return (nil, "This vault is in a newer format than this app reads. Update Favilla, then scan it again.")
            case .level: return (nil, "This vault is at a level this app does not take. The KEY makes level 80 and level 88.")
            case .mismatch: return (nil, "The address does not match the lock the KEY showed, so nothing was taken. Scan it again; if it happens twice, do not use this vault.")
            default: return (nil, "The vault did not arrive whole. Scan it again from the start.")
            }
        } catch { return (nil, "The vault could not be read.") }
    }

    /// What a scanned code holds, when it is a batch of addresses: UR type "bytes" around the FVAB payload.
    static func batch(_ s: Scanned) -> (set: AddressSet?, problem: String?) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVAB".utf8) else {
            return (nil, "That code is not a batch of addresses. On the KEY: BITCOIN > Wallets > Single-sig > Send addresses.")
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
    static let single = "wpkh([73c5da0a/84h/0h/0h]xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V/<0;1>/*)"
    /// The KEY's public test vault (favilla-key-firmware harness/pqsb_split/vectors.json, level 64): never fund it.
    static let vault = "fvpl(4656504c01400700000004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2021f6341322c2e51188997af382a180aa83e7857e496c751efeeb9afb428652fa14f060677d8136ac7bf3ca25b0d3c690275b3f3542d21a53c13f6cea794806edab3080cc0799a25851a139def2e3ba1185be990f68e7c9c954460262245769cc975c49a1429e6b4f5f464b0670b73fee833b832df2b7b5f725df1d8bee34218704286029ed8ede0d2107e9ddfc61198464ed217a6fb77a97db63d8ea45c8e91756afa945f12ce5af8f2400f5a2598f16e39fbce923d66b3275a587c0d910de31cb93012f37f82a865ebfe766867e2baa95cb97f862d2ccbaa61f70ddbb37ea5cc17db76d111080ab0840b1e519cd4e9cb25cc568bf1080cd629a020c1c4d4c67140b3693fccfc6ad7047cf0d9bae2065d351ebdadf1d9da2d40f0cbfabc684cbdc3d93bc914909e094eb647cc9f52d7485be74d204317142aa7dc3da348d89eda5304e68498dd4622dd596f1d72d599762f97fc2317e9bc6f9878be06efcac8a3a308ac0ecded319ba8a75d0de70646480a9784e315de153fecbc06e3793f74fbe1fccea1306681365dbd2c7aa7c06971beb4a807928a4a9896bea69c0785000ada43a9c446d31b28cdabdc9b64399e6792f20565a8c0053904d56bc655c40badb7fb4f8a11a94af1c5da425fd09b12ed3faa38403a2f163da7ffe44636a34d097669571d7bcced8a11bb9a74bf71bd45f83901671ccb4fc341e00f34bbc3f00a80bbbfe92dc11f8e322709b9972798f40a7083b4560b4b78648777c621cb0ad3250fd6dcf923cc65a0afbba41284d4c793c9f00392dec308afc4172242f7e20288cc32b622584eea7938c833d59e0e8efddcd4b13941512616ad30bc5b9b095d82ad9ebc3f0e93043467edfea1d912302a9ed3e97ca8ac0e99b8dec1b3eba35fc908898020ec12634889260f2f2ffc747bac0ada59434a9fd007e0fb4a9c7b2ea973a41ccaf9ae16719e889ae5a84550e27b1ff32e5b4ade9d9c7f32532a98df93ab005f1a9e26cf9ec16ece37b104772e473d829ee321d7e33191b9397efb5e55b29767d8dda0cc14bc5196832c749099394a909a456ef0a0cfddb9657dbd319418dad3c3a096cd0cf08255c6bfcaf93219d177413f2c7f2928c23cbbe8bf9a7fd4d09c4069cecba63caadc4963e3f3941b1dd44c73c875ea393feed63a2ae73dea795ffa8b008f524378851565e933f5ceb30eac617401f4cca24ac91a26d6c126edbc19a1c01b32f252a04200ebb80539b3f8e88d8bb495dd093fbccbdd22cf30ff5073852848aa774b7ab4f59435de6b7eaa809930313019ac8cb853593e066fa595740e1797f0681e337d0cee53b2d746341d09bc52f5cbe1edb61dc2e4720ff444d9ff941ae7620dc8d9c9d43de93d3c0b3a5f39cb9f3bb9d19b555a1402932f263bc27398d48f4a33b748c54d62f8a61ff5cb698ac9bd0333c43d52b7ef779c56a5c0242129bd6343f066d8098832c96fc43270ddbe54348402350001dc73bb1138044996e5caf922ac8bca81504b0b79f90f5fb5c1220c9209a5953552bd395dffa2b9dad2a5c69cc7386de4a270b623185c116f4782e303ef861d2731a6db9d68adf7a14d6a239e224dce5f056c3d84900b301ac637862daf27a6c31e19e1b0e39638dbee394218d4344b832f5f84d117da5479cb7da2881307a204bf497f1e816470c52216b09af5c333c31f7b459a184466621a8fc979883c483a447656aeaf9a970d7836c73675a42357b935fd9210e12c1d531a413a6155b49bdf481055d52a0940039443e9e4d3bb1a4c6a676ab95978a80780469e0fbe9e3e94cf834be0bc9e72622658dfaa5f98a90f2708b4e11f4f852cf615babefbf8c1a83256c0c1ae47db154ff604985429786c67a40adf3450201f86c4093c2c2675344fd533f0bf4987ba72c3eb06e419fc303d7210ac6500a82e6925afedba6dba59cb6407076378b90c1b44b7817246585f32e7a652e79b65f183a67a415e55c3d34beddcb8a31150a970c7a75f9e18d5ae88aa00253533eb4a59a3d5499438b17af39d35a8da6a8ae5720348bd7402ebfc98d3cffe84b367f6fcebee1d7ab99352ed26cd8ac39aee46d7532e7615b9230c820c316d385c110144155560a72d2ef8538bb98777888c058033bb50ff9a498d7fc27ff0c4efb0908d3b3e3131a2c5b097b6004c7bca876c3a357ed87f6f5c45a29ea1083fc187f4f2adca94ec39e27df841b6633c9422449a81a490f82e4d92ab866898d7054d1d2c2fd9f071f420d0e4d0b0e3396593a1ddcd2fd702949902c8423206a9f098418f4c0271d152e29e2301dfccba56e6d40192d3878955040110d6df4dfbce03921f958d0cb706fe0f219cf25405faf466f35fd7072f3730fb86e404415b1637376b07997e7a074c7603dda8ff10b21206615086ba935d00dbc2a94e2ed2013e44d6a0ae9e032d4bdb836ee005132bd435d58b07e49cc90e433d077aa6e4545a0300a410f8e5cc5601f84d06ffee160055ac490778c801737180b7b9f80359fe39c9775003c64c4a275e1504e3246fc495e104f6e4279a8e5e06e4aafcb7029e06435fdfb329b6049224d534bfdb02f621f4e372ef0314df77f8bb4e06162be91457a902dee090471ef701a887de77c7c604ad457549ed730410608b6870c905de26692afbf9055d65c4384af3075eac0ccb48b4020bc99a6f2345074ba91d92a1ad046301c98150990478ff430bbe6301299a74044ecf03ad10519c6d5b0008fc2322270f04c217fa2d4330022bc9c405f01107ad2df1de152f02a550464a332b0578ba1273941c0542cd207d9f01071226b11af15303f42e7fa51743052ac3ae0d00ee0088aba67f442607c89cbf6202c7062a2fd7000b5f05ab7835d47a0d01c5de37971cba015c73c7e0aa210592b2889c4624003c6ee1a3cb3800f5eaf84251e9042e12ddee71250693ae5e1b2df6024212dc09c87f034004e3d5090305c339098903a80023b226ca398902c039aaffa5a80678b5311db06806c65aa5593aca00c1bee4112e9d0258c7e4203a44037993947bd90800765c00660e65)"
    /// The vector's request (FVPS v2) and the deposit transaction it carries.
    static let vaultRequest = "4656505302400700000004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d227cd929c7aecc9ee713f5f0f2d756fedd68c2f8833335efb597ac69f65096cd501000000a0860100000000000100008033e0ce1d0260ea0000000000001600149350872d712a127c494d7dc35e46b0bc9e62e2881c9800000000000016001412ea12eace7d655f471ce55e34f89b1b77a3d9d042010000160039002500480031012a010100ea00020000000001016be0b6613c71a74a1738d0ecbb9834a9b516b91c51b685a5beb08e91a69b1eb70100000000fdffffff028813000000000000160014ef44d74f506a73faad1122727b817e17404c2aa6a08601000000000022002004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2024700000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000"
    static let vaultDeposit = "020000000001016be0b6613c71a74a1738d0ecbb9834a9b516b91c51b685a5beb08e91a69b1eb70100000000fdffffff028813000000000000160014ef44d74f506a73faad1122727b817e17404c2aa6a08601000000000022002004debc4ad21dcbbe397615697d360bbdced4e5abb8720a0c35782ad49df990d2024700000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000"
    static var wallets: [BitcoinWallet] {
        if Demo.mode?.hasPrefix("btc-vault") == true, let v = Descriptor(parse: vault) {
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
        return [BitcoinWallet(name: "Favilla KEY", descriptor: d.textWithChecksum, data: data)]
    }
}
