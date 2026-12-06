// Sync.swift - what the wallet knows from the network: its transactions, read
// from an Electrum server the way Sparrow reads them, and what follows from
// them (balance, coins, history, the next unused address).
//
// The server is asked about script hashes, never about the xpub. It still
// learns which addresses belong together, which is why the app says so when a
// public server is used and takes the owner's own server in Settings.
// No networking here: the connection is an ElectrumTransport (the app's TLS
// socket, or a pretend server in the tests).
import Foundation

public protocol ElectrumTransport {
    /// One JSON-RPC call; the "result" value, or a thrown ElectrumFailure.
    func call(_ method: String, _ params: [Any]) async throws -> Any
}

public struct ElectrumFailure: Error, Equatable {
    public var text: String
    public init(_ t: String) { text = t }
}

/// What is kept between launches: the wallet's transactions as the server gave them. Public data, kept on this phone only.
public struct WalletData: Codable, Equatable {
    public struct StoredTx: Codable, Equatable {
        public var raw: String; public var height: Int
        public init(raw: String, height: Int) { self.raw = raw; self.height = height }
    }
    public var txs: [String: StoredTx] = [:]      // by txid
    public var times: [Int: Int] = [:]            // block height -> Unix time
    public var tip = 0
    public var receiveUsed = 0                    // one past the highest receive index seen on chain
    public var changeUsed = 0
    public var syncedAt = 0
    /// Each watched script's history as the server last gave it (Electrum script hash -> txid -> height), so a
    /// change to one address is read alone (live updates, firmware issue #118). Nil until the first full read since.
    public var histories: [String: [String: Int]]?
    public init() {}
}

public enum WalletSync {
    public static let gap = 20

    /// The protocol's opening line; a server that does not speak 1.4 is refused.
    public static func handshake(_ t: ElectrumTransport) async throws {
        _ = try await t.call("server.version", ["Favilla", "1.4"])
    }

    /// Read the wallet's history and transactions into `data`. Every transaction is checked against its id.
    public static func sync(_ d: Descriptor, _ data: inout WalletData, _ t: ElectrumTransport, now: Int = Int(Date().timeIntervalSince1970),
                            progress: (String) -> Void = { _ in }) async throws {
        if let h = try await t.call("blockchain.headers.subscribe", []) as? [String: Any], let height = h["height"] as? Int { data.tip = height }
        var histories = [String: [String: Int]]()
        for change in [false, true] {
            var used = 0
            if let set = d.addresses {
                // An address-only wallet (firmware issue #119): every address the phone holds is checked, with no
                // stop after a run of unused ones. The set is small, and any wallet with the key (or this app's own
                // fee bump) may have put change on any of them.
                let held = (change ? set.change : set.receive).keys.sorted()
                var at = 0
                while at < held.count {
                    let part = Array(held[at..<min(at + 24, held.count)])
                    progress("Checking \(change ? "change address" : "address") \(at + part.count) of \(held.count)")
                    let hashes = part.compactMap { d.scriptPubKey(change: change, index: $0).map { Script.electrumHash($0) } }
                    guard hashes.count == part.count else { throw ElectrumFailure("An address couldn't be read.") }
                    let answers = try await many(t, "blockchain.scripthash.get_history", hashes)
                    for (k, answer) in answers.enumerated() {
                        let one = history(answer)
                        if !one.isEmpty { used = max(used, Int(part[k]) + 1); histories[hashes[k]] = one }
                    }
                    at += part.count
                }
            } else {
                var i = 0, quiet = 0
                while quiet < gap && i < 5000 {
                    guard let spk = d.scriptPubKey(change: change, index: UInt32(i)) else {
                        if d.isVault { break }      // a vault has one address
                        throw ElectrumFailure("An address couldn't be derived.")
                    }
                    progress(change ? "Checking change address \(i + 1)" : "Checking address \(i + 1)")
                    let hash = Script.electrumHash(spk)
                    let one = history(try await t.call("blockchain.scripthash.get_history", [hash]))
                    if one.isEmpty { quiet += 1 } else { quiet = 0; used = i + 1; histories[hash] = one }
                    i += 1
                }
            }
            if change { data.changeUsed = max(used, 0) } else { data.receiveUsed = max(used, 0) }
        }
        data.histories = histories
        try await reconcile(&data, t, progress: progress)
        data.syncedAt = now
    }

    /// The same call for several parameters at once on the one connection, answers in the order asked.
    static func many(_ t: ElectrumTransport, _ method: String, _ params: [String]) async throws -> [Any] {
        struct Loose: @unchecked Sendable { let v: Any }
        struct Line: @unchecked Sendable { let t: ElectrumTransport }
        let line = Line(t: t)
        return try await withThrowingTaskGroup(of: (Int, Loose).self) { group in
            for (n, p) in params.enumerated() { group.addTask { (n, Loose(v: try await line.t.call(method, [p]))) } }
            var out = [Any](repeating: NSNull(), count: params.count)
            for try await (n, r) in group { out[n] = r.v }
            return out
        }
    }

    /// The addresses the wallet counts as its own on a chain, by number. An address-only wallet: every one the
    /// phone holds (firmware issue #119). Any other: the used ones and the gap past them.
    public static func indices(_ d: Descriptor, _ data: WalletData, change: Bool) -> [UInt32] {
        if let set = d.addresses { return (change ? set.change : set.receive).keys.sorted() }
        return (0..<UInt32((change ? data.changeUsed : data.receiveUsed) + gap)).map { $0 }
    }

    /// A server's history answer as txid -> height (0 while not in a block).
    static func history(_ answer: Any) -> [String: Int] {
        var one = [String: Int]()
        for e in answer as? [[String: Any]] ?? [] { if let id = e["tx_hash"] as? String { one[id.lowercased()] = max(0, e["height"] as? Int ?? 0) } }
        return one
    }

    /// Bring the kept transactions in line with the histories: read the new ones (each checked against its id),
    /// take the heights, drop what no history lists any more (replaced, or gone from the mempool), and the block times.
    static func reconcile(_ data: inout WalletData, _ t: ElectrumTransport, progress: (String) -> Void = { _ in }) async throws {
        var seen = [String: Int]()
        for (_, one) in data.histories ?? [:] { for (id, height) in one { seen[id] = max(seen[id] ?? 0, height) } }
        for (id, height) in seen {
            if var have = data.txs[id] { if have.height != height { have.height = height; data.txs[id] = have }; continue }
            progress("Reading transaction \(id.prefix(8))")
            guard let hex = try await t.call("blockchain.transaction.get", [id]) as? String, let raw = Data(hex: hex), BitcoinTx(raw)?.txid == id else {
                throw ElectrumFailure("The server sent a transaction that doesn't match its id. Nothing from it was kept.")
            }
            data.txs[id] = WalletData.StoredTx(raw: hex, height: height)
        }
        for id in data.txs.keys where seen[id] == nil { data.txs[id] = nil }
        for height in Set(data.txs.values.map { $0.height }) where height > 0 && data.times[height] == nil {
            if let hex = try await t.call("blockchain.block.header", [height]) as? String, let h = Data(hex: hex), h.count == 80 {
                data.times[height] = Int(h[68]) | Int(h[69]) << 8 | Int(h[70]) << 16 | Int(h[71]) << 24
            }
        }
    }

    // MARK: Live updates (firmware issue #118): the server says when a watched address changes

    /// Every script the wallet watches, as Electrum script hashes with where each sits: used addresses and the
    /// gap past them on both chains (what the phone holds, for an address-only wallet; a vault's one script).
    public static func watched(_ d: Descriptor, _ data: WalletData) -> [(hash: String, change: Bool, index: Int)] {
        var out = [(hash: String, change: Bool, index: Int)]()
        for change in [false, true] {
            for i in indices(d, data, change: change) {
                guard let spk = d.scriptPubKey(change: change, index: i) else { break }
                out.append((Script.electrumHash(spk), change, Int(i)))
            }
        }
        return out
    }

    /// Ask the server to say when any watched script changes. Returns each script's status now ("" for none):
    /// one that differs from the status after the last read means something happened in between.
    public static func subscribe(_ d: Descriptor, _ data: WalletData, _ t: ElectrumTransport) async throws -> [String: String] {
        var status = [String: String]()
        let hashes = watched(d, data).map { $0.hash }
        var at = 0
        while at < hashes.count {
            let part = Array(hashes[at..<min(at + 24, hashes.count)])
            let answers = try await many(t, "blockchain.scripthash.subscribe", part)
            for (k, answer) in answers.enumerated() { status[part[k]] = answer as? String ?? "" }
            at += part.count
        }
        return status
    }

    /// One watched script changed: read its history alone and bring the wallet in line. Returns true when the
    /// wallet now has addresses to watch that it did not before (a fresh address was used), or has never had a
    /// full read: the caller then reads the whole wallet and subscribes again.
    public static func refresh(_ d: Descriptor, _ data: inout WalletData, scripthash: String, _ t: ElectrumTransport) async throws -> Bool {
        guard data.histories != nil, let at = watched(d, data).first(where: { $0.hash == scripthash }) else { return true }
        let one = history(try await t.call("blockchain.scripthash.get_history", [scripthash]))
        data.histories?[scripthash] = one.isEmpty ? nil : one
        try await reconcile(&data, t)
        var grew = false
        if !one.isEmpty {
            if at.change { if at.index + 1 > data.changeUsed { data.changeUsed = at.index + 1; grew = true } }
            else if at.index + 1 > data.receiveUsed { data.receiveUsed = at.index + 1; grew = true }
        }
        // An address-only wallet already watches every address it holds: there is nothing wider to watch.
        return grew && d.addresses == nil
    }

    /// A new block: the tip moves, so every confirmation count does.
    public static func newTip(_ data: inout WalletData, height: Int) { if height > data.tip { data.tip = height } }

    /// What changed between two states of a wallet, for the page and the notification: payments that arrived,
    /// transactions that got their first confirmation, and waiting ones that are gone (replaced or dropped).
    public static func news(_ d: Descriptor, before: WalletData, after: WalletData) -> (arrived: [String], confirmed: [String], gone: [String]) {
        let a = WalletView(d, before), b = WalletView(d, after)
        let was = Dictionary(uniqueKeysWithValues: a.rows.map { ($0.txid, $0) })
        let now = Dictionary(uniqueKeysWithValues: b.rows.map { ($0.txid, $0) })
        let arrived = b.rows.filter { was[$0.txid] == nil && $0.delta > 0 }.map { $0.txid }
        let confirmed = b.rows.filter { $0.height > 0 && was[$0.txid]?.height == 0 }.map { $0.txid }
        let gone = a.rows.filter { $0.height == 0 && now[$0.txid] == nil }.map { $0.txid }
        return (arrived, confirmed, gone)
    }

    /// Fee rates in sat/vB for "next block", "within the hour", "today", "no hurry", from the server's estimates. Never under 1.
    public static func feeRates(_ t: ElectrumTransport) async -> [Double] {
        var out = [Double]()
        for blocks in [1, 6, 36, 144] {
            let v = (try? await t.call("blockchain.estimatefee", [blocks])) as? Double ?? -1
            // BTC per kB -> sat per vB, rounded up (after trimming the float noise a decimal like 0.00012 carries)
            out.append(v > 0 ? max(1, ((v * 100_000 * 1000).rounded() / 1000).rounded(.up)) : -1)
        }
        // A server with no estimate for a target: use the nearest faster one that has it, else the nearest slower, else 1.
        for i in 0..<out.count where out[i] < 0 { out[i] = i > 0 ? out[i - 1] : (out.first(where: { $0 > 0 }) ?? 1) }
        for i in 1..<out.count where out[i] > out[i - 1] { out[i] = out[i - 1] }
        return out
    }

    /// Send a finished transaction. Returns its id; the server's refusal is thrown in its own words.
    public static func broadcast(_ tx: BitcoinTx, _ t: ElectrumTransport) async throws -> String {
        guard let id = try await t.call("blockchain.transaction.broadcast", [tx.serialized().hex]) as? String else { throw ElectrumFailure("The server didn't confirm the transaction.") }
        guard id.lowercased() == tx.txid else { throw ElectrumFailure("The server answered with a different transaction id.") }
        return id
    }
}

/// The wallet as the screens show it, worked out from the descriptor and the stored transactions.
public struct WalletView {
    public struct Row: Equatable {
        public var txid: String
        public var delta: Int64            // sats in (+) or out (-), the fee included when the wallet paid it
        public var fee: UInt64?            // known when every input is the wallet's
        public var height: Int             // 0 while unconfirmed
        public var time: Int?
        public var confirmations: Int
        /// An address-only wallet's own payment with two or more outputs and none of them to an address the phone
        /// holds: its change most likely went to an address in a batch not fetched yet (firmware issue #119).
        public var changeNotHeld = false
    }

    public var rows: [Row] = []            // newest first
    public var coins: [Coin] = []
    public var balance: UInt64 = 0
    public var unconfirmed: Int64 = 0      // the part of the balance not in a block yet (can be negative while a spend is pending)
    public var nextReceive: UInt32 = 0
    public var nextChange: UInt32 = 0
    /// The wallet's addresses that have been spent from ("0/7" receive 7, "1/2" change 2):
    /// a spend shows the public key, so anything paid there since sits behind a known key.
    public var spentFrom: Set<String> = []

    /// Coins on such an address (5 Dec 2026).
    public var exposedCoins: [Coin] { coins.filter { $0.exposed } }
    public static func addressKey(change: Bool, index: UInt32) -> String { "\(change ? 1 : 0)/\(index)" }
    public func isSpentFrom(change: Bool, index: UInt32) -> Bool { spentFrom.contains(WalletView.addressKey(change: change, index: index)) }

    public init(_ d: Descriptor, _ data: WalletData) {
        nextReceive = UInt32(data.receiveUsed); nextChange = UInt32(data.changeUsed)
        var mine = [Data: (Bool, UInt32)]()
        for change in [false, true] {
            for i in WalletSync.indices(d, data, change: change) { if let s = d.scriptPubKey(change: change, index: i) { mine[s] = (change, i) } }
        }
        var txs = [String: (BitcoinTx, Int, Data)]()
        for (id, st) in data.txs { if let raw = Data(hex: st.raw), let t = BitcoinTx(raw) { txs[id] = (t, st.height, raw) } }
        var spent = Set<String>()
        for (_, e) in txs {
            for i in e.0.inputs {
                spent.insert("\(i.prevTxidHex):\(i.vout)")
                // A spend of one of our own outputs, in a block or still waiting: its address's key is public from here on.
                if let prev = txs[i.prevTxidHex], Int(i.vout) < prev.0.outputs.count, let (change, index) = mine[prev.0.outputs[Int(i.vout)].script] {
                    spentFrom.insert(WalletView.addressKey(change: change, index: index))
                }
            }
        }
        for (id, e) in txs {
            var received: UInt64 = 0, sentFromUs: UInt64 = 0, allOurs = true, inputTotal: UInt64 = 0
            for (n, o) in e.0.outputs.enumerated() {
                guard let (change, index) = mine[o.script] else { continue }
                received += o.value
                if !spent.contains("\(id):\(n)") {
                    var coin = Coin(txid: id, vout: UInt32(n), value: o.value, change: change, index: index, height: e.1, previousTx: e.2)
                    coin.exposed = spentFrom.contains(WalletView.addressKey(change: change, index: index))
                    coins.append(coin)
                }
            }
            for i in e.0.inputs {
                if let prev = txs[i.prevTxidHex], Int(i.vout) < prev.0.outputs.count {
                    let o = prev.0.outputs[Int(i.vout)]
                    inputTotal += o.value
                    if mine[o.script] != nil { sentFromUs += o.value } else { allOurs = false }
                } else { allOurs = false }
            }
            let outTotal = e.0.outputs.reduce(UInt64(0)) { $0 + $1.value }
            let fee: UInt64? = allOurs && !e.0.inputs.isEmpty && inputTotal >= outTotal ? inputTotal - outTotal : nil
            var row = Row(txid: id, delta: Int64(received) - Int64(sentFromUs), fee: fee, height: e.1, time: data.times[e.1],
                          confirmations: e.1 > 0 && data.tip >= e.1 ? data.tip - e.1 + 1 : 0)
            row.changeNotHeld = d.isAddressOnly && allOurs && sentFromUs > 0 && received == 0 && e.0.outputs.count >= 2
            rows.append(row)
        }
        rows.sort { a, b in
            if (a.height == 0) != (b.height == 0) { return a.height == 0 }
            return a.height != b.height ? a.height > b.height : a.txid < b.txid
        }
        coins.sort { ($0.height == 0 ? Int.max : $0.height, $0.txid, $0.vout) > ($1.height == 0 ? Int.max : $1.height, $1.txid, $1.vout) }
        balance = coins.reduce(UInt64(0)) { $0 + $1.value }
        unconfirmed = rows.filter { $0.height == 0 }.reduce(Int64(0)) { $0 + $1.delta }
    }
}

/// Amounts as the screens write them.
public enum Amount {
    /// "0.00150000" from 150000.
    public static func btc(_ sats: UInt64) -> String { String(format: "%llu.%08llu", sats / 100_000_000, sats % 100_000_000) }
    /// "150 000" from 150000.
    public static func sats(_ v: UInt64) -> String {
        var s = String(v), out = ""
        while s.count > 3 { out = " " + s.suffix(3) + out; s.removeLast(3) }
        return s + out
    }
    /// Reads "0.0015", "0,0015" (BTC) into sats; nil when it is not an amount or has more than 8 decimals.
    public static func parseBTC(_ text: String) -> UInt64? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !t.isEmpty, let whole = UInt64(parts[0].isEmpty ? "0" : String(parts[0])), whole <= 21_000_000 else { return nil }
        var frac = parts.count == 2 ? String(parts[1]) : ""
        guard frac.count <= 8, frac.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        while frac.count < 8 { frac += "0" }
        guard let f = UInt64(frac) else { return nil }
        return whole * 100_000_000 + f
    }
}
