// BitcoinStore.swift - the wallets BITCOIN mode holds and what it knows about
// them. A wallet here is watch-only: a descriptor (public keys) and the
// transactions read from the server. No private key is ever on the iPhone; the
// KEY signs, by QR code, in its BITCOIN door with its radios off.
import Foundation
import SwiftUI

struct BitcoinWallet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var descriptor: String            // with its checksum
    var data = WalletData()
    var registered = false            // multisig: the owner said the KEY has registered it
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

    private func save() {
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
    private func connect() async throws -> ElectrumConnection {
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

    func broadcast(_ tx: BitcoinTx) async throws -> String {
        let c = try await connect()
        defer { c.close() }
        return try await WalletSync.broadcast(tx, c)
    }
}

extension BitcoinStore {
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
    static var wallets: [BitcoinWallet] {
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
