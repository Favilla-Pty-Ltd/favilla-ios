// Tests for the Bitcoin core. Reference values come from embit (Tools/vectors.py)
// and @ngraveio/bc-ur (Vectors/ur.json). Two runs, with embit signing in between
// as the signers (Tools/sign.py):
//   btctests <Vectors dir> <work dir> emit      checks, then writes the PSBTs to sign
//   btctests <Vectors dir> <work dir> finish    merges the signatures, finishes, compares with embit
import Foundation
import FavillaBitcoin

var failures = 0, passed = 0
func check(_ ok: Bool, _ name: String) { if ok { passed += 1 } else { failures += 1; print("FAIL: \(name)") } }

let args = CommandLine.arguments
guard args.count == 4 else { print("usage: btctests <Vectors dir> <work dir> emit|finish"); exit(2) }
func json(_ path: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any] ?? [:] }
let v = json(args[1] + "/btc.json"), u = json(args[1] + "/ur.json")
let work = args[2]
func s(_ k: String) -> String { v[k] as? String ?? "" }
func a(_ k: String) -> [String] { v[k] as? [String] ?? [] }
func read(_ n: String) -> String { ((try? String(contentsOfFile: work + "/" + n, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
func write(_ n: String, _ t: String) { try? t.write(toFile: work + "/" + n, atomically: true, encoding: .utf8) }

guard let single = Descriptor(parse: s("single")), let multi = Descriptor(parse: s("multi")) else { print("FAIL: the reference descriptors do not parse"); exit(1) }
let fund = a("fund").compactMap { Data(hex: $0) }, fundId = a("fund_txid")
let coinsSingle = [Coin(txid: fundId[0], vout: 1, value: 150000, change: false, index: 0, height: 800000, previousTx: fund[0]),
                   Coin(txid: fundId[1], vout: 1, value: 90000, change: false, index: 2, height: 800001, previousTx: fund[1])]
let coinsMulti = [Coin(txid: fundId[2], vout: 1, value: 500000, change: false, index: 1, height: 800002, previousTx: fund[2])]
let payTo = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"       // BIP-173's example address

func units() {
    // Hashes
    check(Hash.ripemd160(Data("abc".utf8)).hex == s("ripemd_abc"), "RIPEMD-160 of abc")
    check(Hash.ripemd160(Data(repeating: 0x61, count: 150)).hex == s("ripemd_long"), "RIPEMD-160 across blocks")
    check(Hash.hash160(Data("abc".utf8)).hex == s("hash160_abc"), "hash160")
    // Keys
    let x = HDKey(base58: s("xpub84")), z = HDKey(base58: s("zpub84"))
    check(x != nil && x == z, "xpub and zpub are the same key")
    check(x?.base58 == s("xpub84"), "xpub writes back the same")
    check(HDKey(base58: s("Zpub48"))?.publicKey == multi.keys.first(where: { $0.fingerprint.hex == s("fp") })?.key.publicKey, "Zpub reads as the cosigner key")
    check(HDKey(base58: String(s("xpub84").dropLast()) + "1") == nil, "a changed xpub fails its checksum")
    check(BIP32Path.parse("m/48'/0'/0'/2'") == BIP32Path.parse("48h/0H/0h/2h") && BIP32Path.text(BIP32Path.parse("m/84'/0'/0'")!) == "84h/0h/0h", "key paths")
    // Descriptors and addresses
    check(single.textWithChecksum == s("single"), "single-sig descriptor writes back with its checksum")
    check(multi.textWithChecksum == s("multi"), "multisig descriptor writes back with its checksum")
    check(Descriptor(parse: String(s("single").dropLast()) + "q") == nil, "a wrong descriptor checksum is refused")
    check((0..<3).map { single.address(change: false, index: UInt32($0)) ?? "" } == a("single_addr"), "single-sig receive addresses (BIP-84)")
    check((0..<2).map { single.address(change: true, index: UInt32($0)) ?? "" } == a("single_change"), "single-sig change addresses")
    check((0..<2).map { multi.address(change: false, index: UInt32($0)) ?? "" } == a("multi_addr"), "multisig receive addresses (BIP-48 sortedmulti)")
    check(multi.address(change: true, index: 0) == a("multi_change").first, "multisig change address")
    check(multi.witnessScript(change: false, index: 0)?.hex == s("multi_ws0"), "multisig witness script, keys sorted")
    check(multi.threshold == 2 && multi.keys.count == 3 && multi.isMultisig && !single.isMultisig, "multisig policy")
    // Addresses in and out
    check(Script.scriptPubKey(address: payTo, .mainnet)?.hex == "0014751e76e8199196d454941c45d1b3a323f1433bd6", "bech32 address to script")
    check(Script.scriptPubKey(address: "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0", .mainnet).flatMap { Script.address($0, .mainnet) } == "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0", "taproot address round trip (bech32m)")
    check(Script.scriptPubKey(address: "1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2", .mainnet)?.hex == "76a91477bff20c60e522dfaa3350c39b030a5d004e839a88ac", "old address to script")
    check(Script.scriptPubKey(address: "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy", .mainnet).flatMap { Script.address($0, .mainnet) } == "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy", "script-hash address round trip")
    check(Script.scriptPubKey(address: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5", .mainnet) == nil, "a mistyped address is refused")
    check(Script.scriptPubKey(address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx", .mainnet) == nil, "a testnet address is refused on mainnet")
    // Transactions
    if let t = BitcoinTx(fund[0]) {
        check(t.txid == fundId[0] && t.serialized() == fund[0], "a transaction reads, writes back and has embit's id")
        check(t.outputs[1].script == single.scriptPubKey(change: false, index: 0), "the funding output is the wallet's first address")
    } else { check(false, "the funding transaction parses") }

    // UR: the same parts bc-ur makes, and a message recovered from mixed parts only
    let msg = Data(hex: u["msg"] as? String ?? "") ?? Data(), parts = u["parts"] as? [String] ?? []
    var enc = UREncoder(type: "crypto-psbt", cbor: URCBOR.bytes(msg).encoded(), maxFragment: 100)
    let mine = (0..<parts.count).map { _ in enc.nextPart() }
    check(enc.seqLen == 8 && mine == parts, "UR parts match bc-ur's, pure and mixed")
    var dec = URDecoder()
    var used = 0
    for p in parts.dropFirst(3) { dec.receive(p.uppercased()); used += 1; if dec.isComplete { break } }
    check(dec.isComplete && dec.type == "crypto-psbt" && dec.result.flatMap { URCBOR.decode($0)?.data } == msg, "a message is recovered with its first three parts never seen (\(used) parts read)")
    var one = URDecoder()
    check(one.receive(u["small"] as? String ?? "") && one.result.flatMap { URCBOR.decode($0)?.data }?.hex == (u["smallMsg"] as? String), "a single-part UR")
    var bad = URDecoder()
    check(!bad.receive("ur:bytes/hddelyuymnrkrkswnsjzimtyolpkmorljtbnaypeghkioeenrhvaaaaaa") && !bad.receive("hello"), "a damaged part and a plain text are not taken")

    // What the KEY's export pages show, read back into keys
    let k0 = single.keys[0], c0 = multi.keys.first { $0.fingerprint == k0.fingerprint }!
    func hd(_ k: DescriptorKey, _ tag: UInt64) -> URCBOR {
        var comps = [URCBOR]()
        for p in k.path { comps.append(.uint(UInt64(p & 0x7FFF_FFFF))); comps.append(.bool(p >= BIP32Path.hardened)) }
        let fp = k.fingerprint.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return .tagged(tag, .tagged(303, .map([(.uint(3), .bytes(k.key.publicKey)), (.uint(4), .bytes(k.key.chainCode)),
            (.uint(6), .tagged(304, .map([(.uint(1), .array(comps)), (.uint(2), .uint(fp)), (.uint(3), .uint(UInt64(k.path.count)))]))),
            (.uint(8), .uint(k.key.parentFingerprint.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }))])))
    }
    let fpInt = k0.fingerprint.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    let acct = URCBOR.map([(.uint(1), .uint(fpInt)), (.uint(2), .array([hd(k0, 404), hd(c0, 401)]))]).encoded()
    let offered = Exchange.keys(type: "crypto-account", payload: acct)
    check(offered.count == 2 && offered[0].key == k0 && !offered[0].multisig && offered[1].key == c0 && offered[1].multisig, "crypto-account, as the KEY builds it, gives the single-sig and the cosigner key")
    check(offered[0].key.key.base58 == s("xpub84"), "the key from crypto-account is the same xpub")
    check(Exchange.keys(text: s("single")).first?.key == k0, "a text descriptor gives the key")
    let cc = "{\"xfp\":\"\(s("fp").uppercased())\",\"p2wsh_deriv\":\"m/48'/0'/0'/2'\",\"p2wsh\":\"\(s("Zpub48"))\"}"
    check(Exchange.keys(text: cc).first.map { $0.multisig && $0.key.path == c0.path && $0.key.key.publicKey == c0.key.publicKey } == true, "the Coldcard-style JSON gives the cosigner key")
    // A multisig wallet for the KEY to register, and back
    if let cfg = Exchange.multisigConfig(name: "Family vault", multi), let back = Exchange.descriptor(multisigConfig: cfg) {
        check(cfg.contains("Policy: 2 of 3") && cfg.contains("Format: P2WSH") && cfg.contains("Derivation: m/48'/0'/0'/2'") && cfg.contains("\(s("fp").uppercased()): xpub"), "multisig config in the Coldcard text format")
        check(back.name == "Family vault" && back.descriptor == multi, "the config reads back as the same wallet")
    } else { check(false, "multisig config") }
}

func makeSpends() -> (Spend, Spend)? {
    do {
        let sp = try Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3)
        let mp = try Spend.make(wallet: multi, coins: coinsMulti, payments: [.init(address: payTo, amount: 120_000)], feeRate: 8, changeIndex: 0)
        return (sp, mp)
    } catch { check(false, "making the payments: \(error)"); return nil }
}

func spendChecks(_ sp: Spend, _ mp: Spend) {
    check(sp.inputs.count == 2 && sp.changeValue > 0 && sp.changeValue == 240_000 - 200_000 - sp.fee, "single-sig payment: two coins, change, fee adds up")
    check(sp.psbt.inputs.allSatisfy { $0.derivations.count == 1 && $0.derivations[0].path.count == 5 && $0.witnessUtxo != nil && $0.previousTx != nil }, "each input carries its UTXO, derivation and previous transaction")
    check(sp.psbt.outputs.last?.derivations.first?.path.suffix(2) == [1, 3], "the change output says it is change address 3")
    check(mp.psbt.inputs[0].derivations.count == 3 && mp.psbt.inputs[0].witnessScript != nil && mp.psbt.outputs.last?.witnessScript != nil, "multisig payment: three derivations and the witness scripts")
    check(PSBT(sp.psbt.serialized) == sp.psbt && PSBT(base64: mp.psbt.base64) == mp.psbt, "a PSBT reads back the same")
    // Fee rate lands where it was asked for (within a sat/vB), judged on the estimated size
    check(abs(Double(sp.fee) / Double(sp.vsize) - 5) < 1 && abs(Double(mp.fee) / Double(mp.vsize) - 8) < 1, "fee rates")
    // Refusals
    func problem(_ f: () throws -> Spend) -> SpendProblem? { do { _ = try f(); return nil } catch { return error as? SpendProblem } }
    check(problem { try Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 240_000)], feeRate: 5, changeIndex: 0) }.map { if case .notEnough = $0 { return true }; return false } == true, "not enough for the amount and the fee")
    check(problem { try Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: "bc1qnotanaddress", amount: 1000)], feeRate: 5, changeIndex: 0) } == .badAddress, "a bad address")
    check(problem { try Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 100)], feeRate: 5, changeIndex: 0) } == .dust, "dust")
    check(problem { try Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 20_000)], feeRate: 400, changeIndex: 0) } == .feeTooHigh, "a fee over a tenth of the payment needs a yes")
    let nine = (0..<9).map { Coin(txid: String(format: "%064x", $0 + 1), vout: 0, value: 10_000, change: false, index: UInt32($0)) }
    check(problem { try Spend.make(wallet: single, coins: nine, payments: [.init(address: payTo, amount: 85_000)], feeRate: 1, changeIndex: 0) } == .tooManyInputs, "more than 8 inputs is refused (the KEY's limit)")
    if let all = try? Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 0)], feeRate: 5, changeIndex: 0, sendAll: true) {
        check(all.changeValue == 0 && all.psbt.tx.outputs.count == 1 && all.psbt.tx.outputs[0].value == 240_000 - all.fee, "send all: one output, everything less the fee")
    } else { check(false, "send all") }
    // The animated QR of a PSBT and back
    var enc = Exchange.psbtEncoder(sp.psbt)
    var dec = URDecoder()
    var n = 0
    while !dec.isComplete && n < 200 { dec.receive(enc.nextPart()); n += 1 }
    check(dec.result.flatMap { Exchange.psbt(type: dec.type ?? "", cbor: $0) } == sp.psbt && enc.seqLen <= 32, "a PSBT crosses as an animated QR (\(enc.seqLen) frames)")
}

/// A pretend Electrum server holding the three funding transactions and, later, a spend of the first.
final class FakeServer: ElectrumTransport, @unchecked Sendable {
    var txs = [String: (Data, Int)]()
    var calls = [String]()
    var sent = [String]()
    private let lock = NSLock()
    private func note(_ m: String) { lock.lock(); calls.append(m); lock.unlock() }      // an address-only read asks 24 at a time
    func call(_ method: String, _ params: [Any]) async throws -> Any {
        note(method)
        switch method {
        case "server.version": return ["Fake 1.0", "1.4"]
        case "blockchain.headers.subscribe": return ["height": 800_010, "hex": ""]
        case "blockchain.scripthash.get_history":
            let want = params[0] as? String ?? ""
            var out = [[String: Any]]()
            for (id, e) in txs {
                guard let t = BitcoinTx(e.0) else { continue }
                var touches = t.outputs.contains { Script.electrumHash($0.script) == want }
                for i in t.inputs { if let p = txs[i.prevTxidHex], let pt = BitcoinTx(p.0), Script.electrumHash(pt.outputs[Int(i.vout)].script) == want { touches = true } }
                if touches { out.append(["tx_hash": id, "height": e.1]) }
            }
            return out
        case "blockchain.transaction.get":
            guard let e = txs[params[0] as? String ?? ""] else { throw ElectrumFailure("no such transaction") }
            return e.0.hex
        case "blockchain.block.header":
            var h = Data(count: 80); let t = 1_790_000_000 + (params[0] as? Int ?? 0)
            for i in 0..<4 { h[68 + i] = UInt8((t >> (8 * i)) & 0xFF) }
            return h.hex
        case "blockchain.estimatefee": return (params[0] as? Int ?? 0) == 1 ? 0.00012 : (params[0] as? Int ?? 0) == 144 ? -1.0 : 0.00003
        case "blockchain.transaction.broadcast": sent.append(params[0] as? String ?? ""); return BitcoinTx(Data(hex: params[0] as? String ?? "") ?? Data())?.txid ?? ""
        default: throw ElectrumFailure("unknown method")
        }
    }
}

func syncChecks(_ sp: Spend) async {
    let server = FakeServer()
    server.txs[fundId[0]] = (fund[0], 800_000); server.txs[fundId[1]] = (fund[1], 800_001); server.txs[fundId[2]] = (fund[2], 0)
    var data = WalletData()
    do {
        try await WalletSync.handshake(server)
        try await WalletSync.sync(single, &data, server, now: 1)
    } catch { check(false, "sync threw \(error)"); return }
    var view = WalletView(single, data)
    check(view.balance == 240_000 && view.coins.count == 2 && view.rows.count == 2 && view.unconfirmed == 0, "sync: balance, coins and history from the server's transactions")
    check(view.nextReceive == 3 && view.nextChange == 0 && single.address(change: false, index: view.nextReceive) != nil, "the next unused receive address is past the last used one")
    check(view.rows.first?.confirmations == 10 && view.rows.first?.time == 1_790_800_001 && view.rows.first?.delta == 90_000, "confirmations, time and amount of a received payment")
    check(view.coins.allSatisfy { $0.previousTx != nil }, "each coin carries the transaction that made it, for the PSBT")
    check(server.calls.filter { $0 == "blockchain.scripthash.get_history" }.count == 23 + 20, "the scan stops 20 unused addresses after the last used one")
    // The same coins make the same payment as the hand-built ones
    let again = try? Spend.make(wallet: single, coins: view.coins, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3)
    check(again?.psbt == sp.psbt, "a payment from the synced coins is the same PSBT")
    // A multisig wallet sees only its own (unconfirmed) coin
    var md = WalletData()
    try? await WalletSync.sync(multi, &md, server, now: 1)
    let mv = WalletView(multi, md)
    check(mv.balance == 500_000 && mv.unconfirmed == 500_000 && mv.rows.first?.height == 0 && mv.nextReceive == 2, "multisig wallet: its unconfirmed coin")
    // A server that lies about a transaction is refused
    let liar = FakeServer(); liar.txs[fundId[0]] = (fund[1], 800_000)
    var ld = WalletData()
    var refused = false
    do { try await WalletSync.sync(single, &ld, liar, now: 1) } catch { refused = true }
    check(refused && ld.txs.isEmpty, "a transaction that doesn't match its id is refused")
    // Fee estimates: BTC/kB to sat/vB, gaps filled, never rising with patience
    let rates = await WalletSync.feeRates(server)
    check(rates == [12, 3, 3, 3], "fee estimates as sat/vB")
    // After our payment is in the mempool: the coins are spent, the change is ours, the history shows the amount and the fee
    var spent = sp.psbt.tx
    for k in 0..<spent.inputs.count { spent.inputs[k].witness = [Data([1]), Data([2])] }
    server.txs[spent.txid] = (spent.serialized(), 0)
    try? await WalletSync.sync(single, &data, server, now: 2)
    view = WalletView(single, data)
    check(view.balance == sp.changeValue && view.coins.count == 1 && view.coins[0].change && view.coins[0].index == 3, "after a payment: only the change is left")
    check(view.rows.first?.txid == spent.txid && view.rows.first?.delta == -Int64(200_000 + sp.fee) && view.rows.first?.fee == sp.fee, "the payment in the history, with its fee")
    check(view.nextChange == 4, "the next change address moves on")
    // Exposed keys (5 Dec 2026): the payment spent from receive addresses 0 and 2, so their keys are on the chain.
    check(view.spentFrom == ["0/0", "0/2"] && view.exposedCoins.isEmpty && !view.coins[0].exposed, "after a payment: the spent-from addresses are known, the fresh change is not exposed")
    var late = BitcoinTx()
    late.inputs = [TxIn(prevTxid: Data(repeating: 7, count: 32), vout: 0)]
    late.outputs = [TxOut(value: 70_000, script: single.scriptPubKey(change: false, index: 0)!), TxOut(value: 30_000, script: single.scriptPubKey(change: false, index: 5)!)]
    server.txs[late.txid] = (late.serialized(), 800_005)
    try? await WalletSync.sync(single, &data, server, now: 3)
    view = WalletView(single, data)
    check(view.coins.count == 3 && view.exposedCoins.count == 1 && view.exposedCoins.first?.value == 70_000 && view.exposedCoins.first?.index == 0, "a payment to an address already spent from is an exposed coin")
    check(view.coins.first { $0.index == 5 && !$0.change }?.exposed == false && view.isSpentFrom(change: false, index: 0) && !view.isSpentFrom(change: false, index: 5) && !view.isSpentFrom(change: true, index: 3), "a coin on a fresh address, and the change, are not exposed")
    let sweep = try? Spend.make(wallet: single, coins: view.exposedCoins, payments: [.init(address: single.address(change: false, index: view.nextReceive)!, amount: 0)], feeRate: 2, changeIndex: view.nextChange, sendAll: true)
    check(sweep?.inputs.count == 1 && sweep?.changeValue == 0 && sweep?.psbt.tx.outputs.count == 1 && (sweep?.psbt.tx.outputs.first?.value ?? 0) + (sweep?.fee ?? 0) == 70_000, "the exposed coin moves whole to the next fresh address")
    // Stored and read back
    if let enc = try? JSONEncoder().encode(data), let back = try? JSONDecoder().decode(WalletData.self, from: enc) { check(back == data, "the wallet's data stores and reads back") } else { check(false, "wallet data coding") }
    // Amounts
    check(Amount.btc(150_000) == "0.00150000" && Amount.sats(1_234_567) == "1 234 567" && Amount.sats(999) == "999", "amounts written out")
    check(Amount.parseBTC("0.0015") == 150_000 && Amount.parseBTC("1") == 100_000_000 && Amount.parseBTC("0,5") == 50_000_000 && Amount.parseBTC("0.000000001") == nil && Amount.parseBTC("abc") == nil && Amount.parseBTC(".5") == 50_000_000, "amounts read in")
}

// MARK: The address-only wallet (5 Dec 2026, firmware issue #113, docs/ADDRESS_ONLY_WALLET.md)

/// Batch k as the KEY sends it, made here from the same test wallet's xpub.
func batch(_ d: Descriptor, _ k: UInt32) -> Data {
    var b = Data("FVAB".utf8) + Data([1, 0, 1, 0]) + d.keys[0].fingerprint + Data([2])
    let segments: [(UInt8, UInt32, UInt32)] = [(0, k * 100, 100), (1, k * 20, 20)]
    for (chain, first, count) in segments {
        b.append(chain)
        for s in 0..<4 { b.append(UInt8((first >> UInt32(8 * s)) & 0xFF)) }
        b.append(UInt8(count & 0xFF)); b.append(UInt8(count >> 8))
        for i in 0..<count { b.append(d.scriptPubKey(change: chain == 1, index: first + i)!.dropFirst(2)) }
    }
    return b
}

/// A pretend Electrum server for the live-update checks (firmware issue #118): it answers from what it is told and notes every call.
final class FakeElectrum: ElectrumTransport, @unchecked Sendable {
    var histories = [String: [(String, Int)]]()       // script hash -> (txid, height)
    var raws = [String: String]()                     // txid -> raw hex
    var log = [String]()
    private let lock = NSLock()
    func call(_ method: String, _ params: [Any]) async throws -> Any {
        let p0 = params.first.map { "\($0)" } ?? ""
        note(method + " " + p0)
        switch method {
        case "blockchain.headers.subscribe": return ["height": 800_005]
        case "blockchain.scripthash.get_history": return (histories[p0] ?? []).map { ["tx_hash": $0.0, "height": $0.1] as [String: Any] }
        case "blockchain.scripthash.subscribe":
            let h = histories[p0] ?? []
            return h.isEmpty ? NSNull() as Any : Hash.sha256(Data(h.map { "\($0.0):\($0.1):" }.joined().utf8)).hex
        case "blockchain.transaction.get": if let r = raws[p0] { return r }; throw ElectrumFailure("no such transaction")
        case "blockchain.block.header": var h = Data(count: 80); h[68] = 0x10; h[71] = 0x65; return h.hex
        default: return NSNull()
        }
    }
    private func note(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
    func count(_ prefix: String) -> Int { log.filter { $0.hasPrefix(prefix) }.count }
}

func liveChecks() async {
    func hash(_ index: UInt32) -> String { Script.electrumHash(single.scriptPubKey(change: false, index: index) ?? Data()) }
    func pay(_ index: UInt32, _ value: UInt64, salt: UInt8) -> BitcoinTx {
        var t = BitcoinTx(); t.inputs = [TxIn(prevTxid: Data(repeating: salt, count: 32), vout: 0)]
        t.outputs = [TxOut(value: value, script: single.scriptPubKey(change: false, index: index) ?? Data())]
        return t
    }
    let server = FakeElectrum()
    server.raws[fundId[0]] = fund[0].hex; server.raws[fundId[1]] = fund[1].hex
    server.histories[hash(0)] = [(fundId[0], 800_000)]; server.histories[hash(2)] = [(fundId[1], 800_001)]
    var data = WalletData()
    do {
        try await WalletSync.sync(single, &data, server)
        check(WalletView(single, data).balance == 240_000 && data.receiveUsed == 3 && data.histories?.count == 2, "live: the first read")
        let status = try await WalletSync.subscribe(single, data, server)
        check(status.count == 23 + 20 && server.count("blockchain.scripthash.subscribe") == 43 && status[hash(0)] != "" && status[hash(1)] == "", "live: every watched address is subscribed to, used ones and the gap, both chains")

        // A payment arrives at address 2 (index 1): only that address is read again.
        let incoming = pay(1, 50_000, salt: 0x31)
        server.raws[incoming.txid] = incoming.serialized().hex; server.histories[hash(1)] = [(incoming.txid, 0)]
        server.log = []
        var before = data
        var grew = try await WalletSync.refresh(single, &data, scripthash: hash(1), server)
        check(server.log == ["blockchain.scripthash.get_history " + hash(1), "blockchain.transaction.get " + incoming.txid], "live: one address changed, one history and one transaction read")
        var v = WalletView(single, data)
        check(v.balance == 290_000 && v.unconfirmed == 50_000 && !grew, "live: the balance moves at once")
        var n = WalletSync.news(single, before: before, after: data)
        check(n.arrived == [incoming.txid] && n.confirmed.isEmpty && n.gone.isEmpty, "live: it is told as a payment that arrived")

        // It gets into a block; a later block moves every count.
        server.histories[hash(1)] = [(incoming.txid, 800_010)]
        before = data
        _ = try await WalletSync.refresh(single, &data, scripthash: hash(1), server)
        WalletSync.newTip(&data, height: 800_010)
        n = WalletSync.news(single, before: before, after: data)
        check(n.confirmed == [incoming.txid] && n.arrived.isEmpty && WalletView(single, data).rows.first(where: { $0.txid == incoming.txid })?.confirmations == 1 && data.times[800_010] != nil, "live: its first confirmation is told, with the block's time")
        WalletSync.newTip(&data, height: 800_012)
        check(WalletView(single, data).rows.first(where: { $0.txid == incoming.txid })?.confirmations == 3, "live: a new tip moves the confirmations")
        WalletSync.newTip(&data, height: 800_001)
        check(data.tip == 800_012, "live: an older tip is not taken")

        // A waiting payment is replaced: the old one goes, the new one comes.
        let first = pay(0, 7_000, salt: 0x41), second = pay(0, 6_500, salt: 0x42)
        server.raws[first.txid] = first.serialized().hex; server.raws[second.txid] = second.serialized().hex
        server.histories[hash(0)] = [(fundId[0], 800_000), (first.txid, 0)]
        _ = try await WalletSync.refresh(single, &data, scripthash: hash(0), server)
        before = data
        server.histories[hash(0)] = [(fundId[0], 800_000), (second.txid, 0)]
        _ = try await WalletSync.refresh(single, &data, scripthash: hash(0), server)
        n = WalletSync.news(single, before: before, after: data)
        check(n.gone == [first.txid] && n.arrived == [second.txid] && data.txs[first.txid] == nil && WalletView(single, data).balance == 296_500, "live: a replaced payment goes and its replacement comes")

        // A fresh address is used: the caller is told to widen what it watches.
        let far = pay(5, 1_000, salt: 0x51)
        server.raws[far.txid] = far.serialized().hex; server.histories[hash(5)] = [(far.txid, 0)]
        grew = try await WalletSync.refresh(single, &data, scripthash: hash(5), server)
        check(grew && data.receiveUsed == 6 && WalletSync.watched(single, data).count == 26 + 20, "live: a fresh address used widens the watch")
        check(try await WalletSync.refresh(single, &data, scripthash: "00", server), "live: a script that is not watched asks for a full read")
        var bare = data; bare.histories = nil
        check(try await WalletSync.refresh(single, &bare, scripthash: hash(1), server) && bare.txs == data.txs, "live: without a full read first, nothing is dropped")

        // After a dropped connection: read once, subscribe to everything again.
        let again = FakeElectrum(); again.raws = server.raws; again.histories = server.histories
        var data2 = data
        try await WalletSync.sync(single, &data2, again)
        let st2 = try await WalletSync.subscribe(single, data2, again)
        check(data2.txs == data.txs && st2.count == 46 && again.count("blockchain.scripthash.subscribe") == 46, "live: after a reconnect everything is read once and subscribed to again")
    } catch { check(false, "live: \(error)") }
}

/// An address-only wallet checks every address it holds (firmware issue #119): no stop after 20 unused in a row.
func heldChecks() async {
    guard var set = try? AddressSet(fvab: batch(single, 0)), let more = try? AddressSet(fvab: batch(single, 1)), (try? set.merge(more)) != nil else { check(false, "held: two batches read"); return }
    let aw = Descriptor(addresses: set)
    check(set.receive.count == 200 && set.change.count == 40, "held: 200 receive and 40 change addresses are held")
    func hash(_ change: Bool, _ index: UInt32) -> String { Script.electrumHash(aw.scriptPubKey(change: change, index: index) ?? Data()) }
    func pay(_ outs: [(Bool, UInt32, UInt64)], from: (Data, UInt32)? = nil, salt: UInt8) -> BitcoinTx {
        var t = BitcoinTx(); t.inputs = [TxIn(prevTxid: from?.0 ?? Data(repeating: salt, count: 32), vout: from?.1 ?? 0)]
        t.outputs = outs.map { TxOut(value: $0.2, script: aw.scriptPubKey(change: $0.0, index: $0.1) ?? (Data([0x00, 0x14]) + Data(repeating: salt, count: 20))) }
        return t
    }
    let server = FakeElectrum()
    // A deposit to receive address 1; a payment from it whose change is on change address 24 (index 23), as a fee
    // bump or another wallet may leave it; and a deposit to receive address 151, far past the first used.
    let deposit = pay([(false, 0, 200_000)], salt: 0x61)
    let spend = pay([(false, 999, 138_000), (true, 23, 61_034)], from: (deposit.txidWire, 0), salt: 0x62)        // receive 999 is not held: an outside address
    let far = pay([(false, 150, 7_000)], salt: 0x63)
    for t in [deposit, spend, far] { server.raws[t.txid] = t.serialized().hex }
    server.histories[hash(false, 0)] = [(deposit.txid, 800_000), (spend.txid, 800_002)]
    server.histories[hash(true, 23)] = [(spend.txid, 800_002)]
    server.histories[hash(false, 150)] = [(far.txid, 800_003)]
    var data = WalletData()
    var said = [String]()
    do {
        try await WalletSync.sync(aw, &data, server, progress: { said.append($0) })
        let v = WalletView(aw, data)
        check(server.count("blockchain.scripthash.get_history") == 240, "held: every held address is asked about (240), not the first 20 of each chain")
        check(v.balance == 61_034 + 7_000 && v.coins.contains(where: { $0.change && $0.index == 23 && $0.value == 61_034 }), "held: change on change address 24 of 40 is in the balance")
        check(v.coins.contains(where: { !$0.change && $0.index == 150 && $0.value == 7_000 }), "held: a payment to receive address 151 is in the balance")
        check(data.changeUsed == 24 && data.receiveUsed == 151, "held: the last used address on each chain")
        check(v.rows.first(where: { $0.txid == spend.txid })?.delta == -138_966 && v.rows.first(where: { $0.txid == spend.txid })?.changeNotHeld == false, "held: the payment shows what left the wallet, not its whole input")
        check(said.contains("Checking address 200 of 200") && said.contains("Checking change address 40 of 40"), "held: the progress line counts through all of them")
        let status = try await WalletSync.subscribe(aw, data, server)
        check(status.count == 240 && WalletSync.watched(aw, data).count == 240 && status[hash(true, 39)] == "" && status[hash(true, 23)] != "", "held: live updates watch every held address")
        // A later payment to a held change address past everything used is seen as it happens.
        let late = pay([(true, 37, 3_000)], salt: 0x64)
        server.raws[late.txid] = late.serialized().hex; server.histories[hash(true, 37)] = [(late.txid, 0)]
        let grew = try await WalletSync.refresh(aw, &data, scripthash: hash(true, 37), server)
        check(WalletView(aw, data).balance == 71_034 && data.changeUsed == 38 && !grew, "held: a payment to change address 38 arrives live, with nothing wider to watch")

        // With only the first batch held, the same payment's change (index 23) is on an address the phone does not
        // hold: it is flagged, and the next batch brings it in.
        guard let one = addressWallet() else { check(false, "held: the one-batch wallet"); return }
        var d1 = WalletData()
        try await WalletSync.sync(one, &d1, server)
        let row = WalletView(one, d1).rows.first(where: { $0.txid == spend.txid })
        check(row?.changeNotHeld == true && row?.delta == -200_000, "held: change on an address not held is flagged on the payment")
        check(Spend.stuck(wallet: aw, data: data, txid: late.txid) == nil && WalletSync.indices(single, WalletData(), change: true).count == 20, "held: a wallet with a key still uses the gap of 20")
    } catch { check(false, "held: \(error)") }
}

/// Bump fee (firmware issue #117): a replacement built from a known waiting payment.
func bumpChecks() {
    func problem(_ f: () throws -> Any) -> SpendProblem? { do { _ = try f(); return nil } catch { return error as? SpendProblem } }
    // The wallet as the server would give it: two confirmed deposits, and a payment of 200,000 sent at 1 sat/vB, waiting.
    guard let first = try? Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 1, changeIndex: 3) else { check(false, "bump: the first payment is made"); return }
    var data = WalletData()
    data.txs[fundId[0]] = WalletData.StoredTx(raw: fund[0].hex, height: 800_000); data.txs[fundId[1]] = WalletData.StoredTx(raw: fund[1].hex, height: 800_001)
    data.receiveUsed = 3; data.changeUsed = 4
    let waiting = first.psbt.tx
    data.txs[waiting.txid] = WalletData.StoredTx(raw: waiting.serialized().hex, height: 0)
    guard let s = Spend.stuck(wallet: single, data: data, txid: waiting.txid) else { check(false, "bump: the waiting payment is read"); return }
    check(s.fee == first.fee && s.inputs.count == 2 && s.changeAt == 1 && s.changeIndex == 3, "bump: its fee, inputs and change are found")
    check(Spend.stuck(wallet: single, data: data, txid: fundId[0]) == nil, "bump: a payment in a block cannot be bumped")
    check(Spend.stuck(wallet: multi, data: data, txid: waiting.txid) == nil, "bump: a payment whose inputs are not this wallet's cannot be bumped")
    var final = data; var sealed = waiting; for k in 0..<sealed.inputs.count { sealed.inputs[k].sequence = 0xFFFF_FFFF }
    final.txs[waiting.txid] = nil; final.txs[sealed.txid] = WalletData.StoredTx(raw: sealed.serialized().hex, height: 0)
    check(Spend.stuck(wallet: single, data: final, txid: sealed.txid) == nil, "bump: a payment that did not signal replacement cannot be bumped")

    // 1. The usual case: the extra fee comes out of the change.
    guard let b = try? Spend.bump(wallet: single, s, spare: [], feeRate: 12, newChangeIndex: 4) else { check(false, "bump: the replacement is made"); return }
    let old = waiting, new = b.spend.psbt.tx
    check(new.inputs.map { $0.prevTxidHex + ":\($0.vout)" } == old.inputs.map { $0.prevTxidHex + ":\($0.vout)" }, "bump: the same inputs")
    check(new.outputs.count == 2 && new.outputs[0] == old.outputs[0], "bump: the payment is unchanged")
    check(new.outputs[1].script == old.outputs[1].script && old.outputs[1].value - new.outputs[1].value == b.spend.fee - s.fee, "bump: the change is less by exactly the extra fee")
    check(b.spend.fee >= s.fee + UInt64(b.spend.vsize), "bump: BIP-125 rule 4, the new fee pays for its own size on top of the old fee")
    check(b.spend.fee > s.fee && Double(b.spend.fee) / Double(b.spend.vsize) > s.rate, "bump: BIP-125 rule 3 and a higher rate")
    check(new.inputs.allSatisfy { $0.sequence == 0xFFFF_FFFD } && !b.droppedChange && b.added == 0, "bump: still replaceable, nothing added or dropped")
    check(b.spend.psbt.inputs.allSatisfy { $0.witnessUtxo != nil && !$0.derivations.isEmpty } && !b.spend.psbt.outputs[1].derivations.isEmpty, "bump: the KEY is told each input and the change")
    check(new.txid != old.txid, "bump: the replacement has a new id")
    // 2. A rate no higher than the old one is refused, with the least that would do.
    check(problem { try Spend.bump(wallet: single, s, spare: [], feeRate: 1, newChangeIndex: 4) } == .bumpTooLow(atLeast: Int(s.rate.rounded(.down)) + 1), "bump: the old rate again is refused")
    // 3. Change that would fall under dust goes to the fee.
    let nearAll = (try? Spend.make(wallet: single, coins: [coinsSingle[0]], payments: [.init(address: payTo, amount: 149_000)], feeRate: 1, changeIndex: 3)).map { $0.psbt.tx }
    if let nearAll {
        var d2 = data; d2.txs[waiting.txid] = nil; d2.txs[nearAll.txid] = WalletData.StoredTx(raw: nearAll.serialized().hex, height: 0)
        if let s2 = Spend.stuck(wallet: single, data: d2, txid: nearAll.txid), let b2 = try? Spend.bump(wallet: single, s2, spare: [], feeRate: 4, newChangeIndex: 4) {
            check(s2.changeAt != nil && b2.droppedChange && b2.spend.psbt.tx.outputs.count == 1 && b2.spend.psbt.tx.outputs[0] == nearAll.outputs[0] && b2.spend.fee == 1000, "bump: change under dust goes to the fee, the payment unchanged")
            // 4. When even that is not enough, another confirmed coin is added and change made.
            if let b3 = try? Spend.bump(wallet: single, s2, spare: coinsSingle, feeRate: 20, newChangeIndex: 4) {
                let t3 = b3.spend.psbt.tx
                check(b3.added == 1 && t3.inputs.count == 2 && t3.inputs[0].prevTxidHex == nearAll.inputs[0].prevTxidHex && t3.outputs.contains(nearAll.outputs[0]), "bump: a coin is added when the change cannot cover it")
                check(b3.spend.changeValue == 150_000 + 90_000 - 149_000 - b3.spend.fee && b3.spend.fee >= s2.fee + UInt64(b3.spend.vsize) && b3.spend.changeValue >= Spend.dust, "bump: the sums with the added coin")
            } else { check(false, "bump: the replacement with an added coin is made") }
            check(problem { try Spend.bump(wallet: single, s2, spare: [], feeRate: 20, newChangeIndex: 4) }.map { if case .notEnough = $0 { return true }; return false } == true, "bump: with no coin to add it says what is short")
            var unconfirmed = coinsSingle[1]; unconfirmed.height = 0
            check(problem { try Spend.bump(wallet: single, s2, spare: [unconfirmed], feeRate: 20, newChangeIndex: 4) } != nil, "bump: a coin not yet in a block is never added (BIP-125 rule 2)")
        } else { check(false, "bump: the near-everything payment is read and bumped") }
    }
}
bumpChecks()

/// The quantum-safe vault's public lock (firmware issue #116 stage 1): the KEY's own vector, Vectors/pqsb.json.
func vaultChecks() {
    let q = json(args[1] + "/pqsb.json")
    guard let raw = Data(hex: q["fvpl_hex"] as? String ?? ""), raw.count == VaultLock.length else { check(false, "vault: the vector is there"); return }
    func refused(_ d: Data, _ levels: Set<UInt8> = [64, 80]) -> VaultLock.Problem? { do { _ = try VaultLock(fvpl: d, levels: levels); return nil } catch { return error as? VaultLock.Problem } }
    guard let lock = try? VaultLock(fvpl: raw, levels: [64]) else { check(false, "vault: the lock reads"); return }
    check(lock.level == 64 && lock.index == UInt32(q["lock_number"] as? Int ?? -1), "vault: level and number")
    check(lock.script.hex == q["script_hex"] as? String && lock.script.count == 1985, "vault: the script is rebuilt byte for byte")
    check(lock.program.hex == q["program_hex"] as? String, "vault: the program")
    check(lock.codes == q["script_code_offsets"] as? [Int] ?? [], "vault: where each script code starts")
    let d = Descriptor(vault: lock)
    check(d.address(change: false, index: 0) == q["address"] as? String, "vault: the address")
    check(d.scriptPubKey(change: false, index: 1) == nil && d.scriptPubKey(change: true, index: 0) == nil, "vault: one address only")
    check(Descriptor(parse: d.textWithChecksum) == d && d.isVault && !d.isAddressOnly && !d.isMultisig, "vault: kept and read back the same")
    check(refused(raw, VaultLock.keyLevels) == .level && (try? VaultLock(fvpl: raw)) == nil, "vault: the test level is refused where only a KEY's levels (80, 88) are taken")
    // Level 88 (firmware 7d098c9): the same lock at 88 has its own script (the first length is 55) and so its own address.
    for level in [UInt8(80), 88] {
        var at = [UInt8](raw); at[5] = level
        check(refused(Data(at), VaultLock.keyLevels) == .mismatch, "vault: level \(level) with level 64's program is refused")
        let made = VaultLock.script(commitments: lock.commitments, pub: lock.pub, layout: VaultLock.layouts[level] ?? [])
        at.replaceSubrange(10..<42, with: [UInt8](Hash.sha256(made.script)))
        let l2 = try? VaultLock(fvpl: Data(at))
        check(l2?.level == level && l2?.script.count == lock.script.count && l2?.program != lock.program && l2?.codes == lock.codes, "vault: a level \(level) lock is taken from a KEY, with its own address")
        if let l2, let d2 = Descriptor(parse: Descriptor(vault: l2).textWithChecksum), let sp2 = VaultSpend(lock: l2, prev: Data(repeating: 1, count: 32), vout: 0, amount: 50_000, outputs: [TxOut(value: 48_000, script: Data([0x00, 0x14]) + Data(repeating: 2, count: 20))]) {
            check(d2.vault?.level == level && sp2.kernel.shift == UInt32(level == 80 ? 32 : 24), "vault: a level \(level) vault is kept, and its sieve is set for its first length")
        } else { check(false, "vault: a level \(level) vault is kept and searched") }
    }
    check(abs(VaultLock.expectedTries(level: 80) - 3.71e9) < 0.05e9 && abs(VaultLock.expectedTries(level: 88) / VaultLock.expectedTries(level: 80) - 256) < 0.001, "vault: the expected tries at 80 and 88")
    check(refused(raw.dropLast()) == .length && refused(raw + Data([0])) == .length, "vault: a short or long lock is refused")
    var b = [UInt8](raw); b[4] = 2
    check(refused(Data(b)) == .version, "vault: another version is refused")
    b = [UInt8](raw); b[75] = 78
    check(refused(Data(b)) == .count, "vault: another count is refused")
    b = [UInt8](raw); b[100] ^= 1
    check(refused(Data(b)) == .mismatch, "vault: a changed commitment is refused")
    b = [UInt8](raw); b[50] ^= 1
    check(refused(Data(b)) == .mismatch, "vault: a changed key is refused")
    b = [UInt8](raw); b[20] ^= 1
    check(refused(Data(b)) == .mismatch, "vault: a changed program is refused")
    b = [UInt8](raw); b[0] = 0x41
    check(refused(Data(b)) == .notALock, "vault: other bytes are not a lock")
}
vaultChecks()

/// The vault's spend (firmware issue #115): the KEY's vector reproduced byte for byte, search included.
func vaultSpendChecks() {
    let q = json(args[1] + "/pqsb.json")
    guard let lock = (Data(hex: q["fvpl_hex"] as? String ?? "")).flatMap({ try? VaultLock(fvpl: $0, levels: [64]) }),
          let f = q["funding"] as? [String: Any], let prev = Data(hex: f["txid_internal_hex"] as? String ?? ""),
          let outs = q["outputs"] as? [[String: Any]] else { check(false, "vault spend: the vector is there"); return }
    let outputs = outs.map { TxOut(value: UInt64($0["value"] as? Int ?? 0), script: Data(hex: $0["spk_hex"] as? String ?? "") ?? Data()) }
    guard var sp = VaultSpend(lock: lock, prev: prev, vout: UInt32(f["vout"] as? Int ?? 0), amount: UInt64(f["amount"] as? Int ?? 0), outputs: outputs) else { check(false, "vault spend: it is made"); return }
    let want = (q["solution"] as? [[String: Int]] ?? []).map { VaultSpend.Pick(entry: $0["entry"] ?? -1, sign: $0["sign"] ?? 0) }
    let found = sp.search(sequence: 1, limit: 120_000)
    check(found?.tries == q["search_tries"] as? Int, "vault spend: the search stops at the vector's try (\(found?.tries ?? -1))")
    check(sp.sequence == UInt32(q["sequence"] as? Int ?? 0) && sp.locktime == UInt32(q["locktime"] as? Int ?? 0), "vault spend: sequence and locktime")
    check(found?.picks == want && want.count == 9, "vault spend: the nine picks")
    check(sp.digests().map { $0.hex } == q["digests_hex"] as? [String] ?? [], "vault spend: all ten digests")
    check(sp.request(want).hex == q["fvps_v1_hex"] as? String, "vault spend: the v1 request, what the KEY's signer gets")
    check(Hash.sha256(sp.request(want)).hex == q["record_sha256_hex"] as? String, "vault spend: the KEY's never-twice record")
    let deposit = Data(hex: f["tx_hex"] as? String ?? "") ?? Data()
    let v2 = try? sp.request(want, deposit: deposit)
    check(v2?.hex == q["fvps_hex"] as? String && sp.isTimely, "vault spend: the request with its deposit (FVPS v2)")
    func depositRefused(_ s: VaultSpend, _ d: Data) -> VaultSpend.Problem? { do { _ = try s.request(want, deposit: d); return nil } catch { return error as? VaultSpend.Problem } }
    var dep = [UInt8](deposit); dep[4 + 2 + 1 + 5] ^= 1                    // an input's outpoint: another transaction id
    check(depositRefused(sp, Data(dep)) == .depositId, "vault spend: another transaction as the deposit is refused")
    if let other = VaultSpend(lock: lock, prev: prev, vout: 0, amount: 5000, outputs: outputs) { check(depositRefused(other, deposit) == .depositOutput, "vault spend: an output that does not pay the vault is refused") }
    if let other = VaultSpend(lock: lock, prev: prev, vout: 1, amount: 100_001, outputs: outputs) { check(depositRefused(other, deposit) == .depositAmount, "vault spend: another amount than the deposit's is refused") }
    if let v2 {
        let parts = UREncoder(type: "bytes", cbor: URCBOR.bytes(v2).encoded(), maxFragment: 150)
        check(parts.seqLen == 3 && URCBOR.bytes(v2).encoded().count <= VaultSpend.keyMessageMax, "vault spend: the request is three parts for the KEY")
    }
    guard let answer = Data(hex: q["fvpw_hex"] as? String ?? ""), let items = try? VaultSpend.items(answer: answer) else { check(false, "vault spend: the answer reads"); return }
    check((items + [lock.script]).map { $0.hex } == q["witness_hex"] as? [String] ?? [], "vault spend: the witness")
    check(sp.transaction(items: items).hex == q["tx_hex"] as? String, "vault spend: the transaction, byte for byte")
    // The kept request reads back as the same spend; one the KEY would refuse as time-locked does not.
    let kept = v2.flatMap { VaultSpend.read(lock: lock, request: $0) }
    check(kept?.spend.request(want) == sp.request(want) && kept?.spend.digests() == sp.digests() && kept?.picks == want && kept?.deposit == deposit, "vault spend: a kept request reads back the same")
    var late = [UInt8](sp.request(want)); late[89] &= 0x7f               // sequence bit 31 cleared
    check(VaultSpend.read(lock: lock, request: Data(late)) == nil, "vault spend: a request without sequence bit 31 is not taken")
    late = [UInt8](sp.request(want)); late[93] = 0x7f                    // a locktime far in the future
    check(VaultSpend.read(lock: lock, request: Data(late)) == nil, "vault spend: a request with a far locktime is not taken")
    let weight = 4 * (sp.transaction(items: []).count - 2 - 2 - lock.script.count - 3) + 2 + (Data(hex: q["tx_hex"] as? String ?? "")?.count ?? 0) - (sp.transaction(items: []).count - 2 - 2 - lock.script.count - 3)
    let real = (weight + 3) / 4, guess = VaultSpend.vsize(lock: lock, outputs: outputs)
    check(guess >= real && guess - real <= 2, "vault spend: the size for the fee (\(guess) for \(real))")
    // The kernel's sieve, on the processor: it lets through every locktime the exact test passes, and few others.
    var seq1 = sp; seq1.sequence = VaultSpend.noRelative | 1
    let kernel = seq1.kernel
    var exact = 0, sieve = 0, missed = 0
    let around: UInt32 = sp.locktime - VaultSpend.locktimeStart > 30_000 ? sp.locktime - VaultSpend.locktimeStart - 30_000 : 0
    for k in around..<(around + 40_000) {
        let lt = VaultSpend.locktimeStart + k
        let e = k % 16 == 0 || lt == sp.locktime ? seq1.passesExactly(lt) : false, s = kernel.passes(lt)
        if e { exact += 1; if !s { missed += 1 } }
        if s { sieve += 1 }
    }
    check(kernel.passes(sp.locktime) && seq1.passesExactly(sp.locktime), "vault kernel: the vector's locktime comes through")
    check(missed == 0 && exact > 0, "vault kernel: nothing the exact test passes is lost (\(exact) checked)")
    check(sieve > 0 && sieve < 2_000, "vault kernel: the sieve is tight (\(sieve) of 40000)")
    print("vault kernel: z1 blocks \(kernel.z1.blocks) offset \(kernel.z1.offset), z0 blocks \(kernel.z0.blocks) offset \(kernel.z0.offset), shift \(kernel.shift), sieve \(sieve), exact (1 in 16) \(exact)")
    var problem: VaultSpend.Problem?
    func run(_ a: Data, _ s: [VaultSpend.Pick]) -> Data? { problem = nil; do { return try sp.checked(answer: a, solution: s) } catch { problem = error as? VaultSpend.Problem; return nil } }
    check(run(answer, want)?.hex == q["tx_hex"] as? String, "vault spend: every check passes on the KEY's answer (\(String(describing: problem)))")
    // Each kind of wrong answer is caught. Offsets: "FVPW" 1 count, then the co-signature (len 71), then position 8's T.
    var b = [UInt8](answer); b[6 + 1 + 40] ^= 1
    check(run(Data(b), want) == nil && problem == .cosignature, "vault spend: a changed co-signature is refused")
    b = [UInt8](answer); b[6 + 72 + 1 + 30] ^= 1
    check(run(Data(b), want) == nil && problem == .signature(8), "vault spend: a changed T is refused")
    b = [UInt8](answer); b[6 + 72 + 60 + 34 + 1 + 20] ^= 1
    check(run(Data(b), want) == nil && problem == .opening(8), "vault spend: a changed opening is refused")
    check(run(answer.dropLast(), want) == nil && problem == .shape, "vault spend: a short answer is refused")
    var other = want; other.swapAt(0, 1)
    check(run(answer, other) == nil, "vault spend: the answer does not pass for other picks")
    var moved = sp; moved.locktime += 1
    check((try? moved.checked(answer: answer, solution: want)) == nil, "vault spend: the answer does not pass for another transaction")
    // Search on another computer (firmware issue #120): the job reads back, and the computer's answer, through the
    // phone's own check, makes the vector's request byte for byte. As the KEY's test.js.
    guard let fresh = VaultSpend(lock: lock, prev: prev, vout: sp.vout, amount: sp.amount, outputs: outputs) else { check(false, "vault job: the spend is made"); return }
    let job = fresh.job()
    let back = VaultSpend.read(job: job, levels: [64])
    let sameLock: Bool = back?.lock.serialized.hex == (q["fvpl_hex"] as? String)
    let sameCoin: Bool = back?.prev == prev && back?.vout == sp.vout && back?.amount == sp.amount
    let sameOuts: Bool = back?.outputs.map({ $0.script }) == outputs.map({ $0.script }) && back?.outputs.map({ $0.value }) == outputs.map({ $0.value })
    check(job.prefix(4) == Data("FVSJ".utf8) && sameLock && sameCoin && sameOuts, "vault job: the search job reads back (\(job.count) bytes)")
    check(VaultSpend.read(job: job) == nil, "vault job: a level 64 job is not read as a KEY's")
    check(VaultSpend.read(job: job.dropLast(), levels: [64]) == nil, "vault job: a cut job is refused")
    var theirs = back ?? fresh; theirs.sequence = sp.sequence; theirs.locktime = sp.locktime
    let reply = theirs.searchAnswer(want)
    check(reply.count == 35, "vault job: the answer is 35 bytes")
    let took = try? fresh.taking(searchAnswer: reply)
    let tookNonce: Bool = took?.spend.sequence == sp.sequence && took?.spend.locktime == sp.locktime
    check(took?.picks == want && tookNonce, "vault job: the phone's check takes the computer's answer")
    let fundingTx: Data = Data(hex: f["tx_hex"] as? String ?? "") ?? Data()
    var made: Data?
    if let t = took { made = try? t.spend.request(t.picks, deposit: fundingTx) }
    check(made != nil && made?.hex == (q["fvps_hex"] as? String), "vault job: the request made from it is the vector's FVPS v2 byte for byte")
    func refused(_ what: String, _ why: VaultSpend.Problem, on s: VaultSpend? = nil, _ change: (inout [UInt8]) -> Void) {
        var r = [UInt8](reply); change(&r)
        var got: VaultSpend.Problem?
        do { _ = try (s ?? fresh).taking(searchAnswer: Data(r)) } catch { got = error as? VaultSpend.Problem }
        check(got == why, "vault job: \(what) is refused (\(String(describing: got)))")
    }
    refused("a changed pick", .otherPicks) { $0[17] = ($0[17] + 1) % 79 }
    refused("a changed sign", .otherPicks) { $0[18] ^= 1 }
    refused("another nonce", .doesNotOpen) { $0[13] ^= 1 }
    refused("another vault", .otherVault) { $0[5] ^= 1 }
    refused("a time-locked nonce", .timeLocked) { $0[12] &= 0x7f }
    refused("a locktime before the range", .timeLocked) { $0[13] = 0; $0[14] = 0; $0[15] = 0; $0[16] = 0 }
    refused("a newer version", .newerSearchAnswer) { $0[4] = 2 }
    refused("a short answer", .notASearchAnswer) { $0.removeLast() }
    refused("a sign that is neither", .notASearchAnswer) { $0[18] = 2 }
    let shifted = [TxOut(value: outputs[0].value - 1, script: outputs[0].script), TxOut(value: outputs[1].value + 1, script: outputs[1].script)]
    refused("an answer for another payment", .doesNotOpen, on: VaultSpend(lock: lock, prev: prev, vout: sp.vout, amount: sp.amount, outputs: shifted)) { _ in }
}

/// The browser link (firmware issue #136): the extension's own vectors, Vectors/browser_link_vectors.json (the
/// firmware's extension/link_vectors.json, made by extension/tests/link_test.mjs). Test keys only. The Android
/// app's BrowserLinkTest is the same checks.
/// Page by page (op 4, firmware issue #145): browser_link_pages_vectors.json is the firmware's
/// extension/link_pages_vectors.json, ten steps in order. Never change it to fit the code.
/// The KEY's menu names the app sends people to (firmware issue #164). The titles are the
/// KEY's own rows in src/multisig_ui.inc: with #163 (branch bitcoin-menus, 741a5b39) and before it.
func keyMenuChecks() {
    // Settings (firmware issue #180): the same words in both apps.
    do {
        typealias S = KeyMenu.Settings
        check(S.title == "Settings" && S.done == "Done" && S.keyName == "Favilla KEY" && S.paired == "Paired with this phone" && S.noKey == "No KEY yet" && S.noKeyLine == "Pair one to get started" && S.pair == "PAIR MY KEY", "settings: the KEY card")
        check([S.passwords, S.nostr, S.help] == ["PASSWORDS", "NOSTR", "HELP"] && [S.autofill, S.backup, S.computers, S.connection, S.connectApps, S.ring, S.guide, S.troubleshooting, S.privacy] == ["AutoFill", "Vault backup", "Computers", "Connection", "Connect apps", "Ring for calls", "Setup guide", "Troubleshooting", "Privacy policy"], "settings: the rows")
        check(S.guideUrl == "https://favillakey.io/start/" && [S.on, S.off, S.turnOn, S.never, S.none] == ["On", "Off", "Turn on", "Never", "None"] && S.computers(0) == "None" && S.computers(2) == "2", "settings: the states")
        check(S.yourKey == "Your KEY" && S.find == "Find my KEY" && S.switchMode == "Switch mode" && S.lockedLink == "Everything goes over the app's own locked link. Other apps on this phone can't ask your KEY for anything." && S.forget == "Forget this KEY" && S.forgetLine == "Your logins stay on the KEY. You can pair it again any time.", "settings: Your KEY")
        check(S.forgetAsk == "Forget this KEY?" && S.forgetAskLine == "This phone will no longer reach your KEY until you pair it again." && S.forgetAgain == "Tap again to forget", "settings: forgetting is asked twice")
        check(S.troubleLine == "If something isn't working, send these to support. They never hold a password or a message." && S.logs == "LOGS" && [S.lastSignIn, S.bluetoothLog, S.appsLog, S.chatLog] == ["Last sign-in", "Bluetooth", "Connect apps and calls", "Secure chat"], "settings: Troubleshooting")
        check(S.copyAll == "COPY ALL LOGS" && S.copied == "COPIED" && S.email == "EMAIL SUPPORT" && S.support == "support@favillakey.io" && S.emailLine == "The logs are not put in the email. To send them, copy them first and paste them in." && S.emailSubject == "Favilla app: help", "settings: support")
    }
    // The connection (firmware issue #180): the same words in both apps, and what counts as the KEY answering on Wi-Fi.
    check(KeyMenu.Connection.bluetooth == "Bluetooth" && KeyMenu.Connection.wifi == "Wi-Fi" && KeyMenu.Connection.onWifi == "Your KEY is on Wi-Fi." && KeyMenu.Connection.maybeWifi == "Not found over Bluetooth. Is your KEY on Wi-Fi?" && KeyMenu.Connection.useWifi == "USE WI-FI", "connection: the words")
    check(KeyMenu.Connection.isKey(status: 200, body: "{\"ok\":true,\"unlocked\":false}") && KeyMenu.Connection.isKey(status: 200, body: "{\"ok\":true,\"unlocked\":true,\"x\":1}"), "connection: the KEY's heartbeat is the KEY")
    check(!KeyMenu.Connection.isKey(status: 404, body: "{\"ok\":true,\"unlocked\":false}") && !KeyMenu.Connection.isKey(status: 200, body: "<html>router</html>") && !KeyMenu.Connection.isKey(status: 200, body: "{\"ok\":true}") && !KeyMenu.Connection.isKey(status: 200, body: "{\"ok\":true,\"unlocked\":false}" + String(repeating: " ", count: 400)), "connection: anything else is not")
    // Bringing passwords over (firmware issue #177): the same words in both apps.
    do {
        typealias I = KeyMenu.Import
        check(I.title == "Bring your passwords" && I.line == "Straight from the password app you use now. No files." && I.notNow == "Not now" && I.fromApp == "From another app" && I.fromFile == "From a file" && I.fileLine == "A CSV export from the other app", "import: the page")
        check(I.needVault == "First put your KEY in VAULT, with its PIN in." && I.passkeys == "Passkeys do not come across. Your KEY makes its own: sign in with the password, then add a new passkey on the site.", "import: said first")
        check(I.stillThere == "Your passwords are still in the old app. Check a few on your KEY and make a vault backup before you delete them there." && I.fileStill == "The file still has every password in it. Delete it." && I.noApp == "No app on this phone offers its passwords this way. Use a file instead.", "import: the end")
        check(I.iphoneSteps == ["Open Passwords", "Tap the three dots", "Export Data to Another App", "Choose Favilla"] && I.iphoneOthers == "1Password, Bitwarden and Chrome have their own export: look for Export in their settings.", "import: the iPhone's steps")
        check(I.appLine(android: true) == "Pick the app and approve. Your KEY asks for its PIN once." && I.appLine(android: false) == "The old app hands them to Favilla. Your KEY asks for its PIN once.", "import: the line under the button")
        check(I.summary(passwords: 1, codes: 0, already: 0, noFit: 0, noRoom: 0) == "1 login to bring." && I.summary(passwords: 2, codes: 1, already: 3, noFit: 2, noRoom: 0) == "2 logins and 1 sign-in code to bring. 3 already on your KEY. 2 do not fit.", "import: the numbers")
        check(I.summary(passwords: 2, codes: 2, already: 1, noFit: 1, noRoom: 1) == "2 logins and 2 sign-in codes to bring. 1 already on your KEY. 1 does not fit. No room for 1: your KEY holds 400.", "import: no room")
        check(I.passkeySites(1) == "1 site had a passkey" && I.passkeySites(4) == "4 sites had a passkey", "import: passkey sites")
    }
    // Asking to turn AutoFill on (firmware issue #176): the same words in both apps.
    check(KeyMenu.AutoFill.title == "Let Favilla fill passwords" && KeyMenu.AutoFill.line == "A sign-in box then offers Favilla, and a press on your KEY fills it." && KeyMenu.AutoFill.turnOn == "TURN ON" && KeyMenu.AutoFill.notNow == "Not now", "autofill ask: the page")
    check(KeyMenu.AutoFill.rowTitle == "AutoFill is off" && KeyMenu.AutoFill.rowHide == "Don't show this again" && KeyMenu.AutoFill.done(android: false) == "Favilla fills passwords on this iPhone." && KeyMenu.AutoFill.done(android: true) == "Favilla fills passwords on this phone.", "autofill ask: the row and the end")
    check(KeyMenu.AutoFill.items(android: true).map { $0.title } == ["Password boxes", "Passkeys", "Chrome"] && KeyMenu.AutoFill.items(android: true).map { $0.line } == ["In apps and browsers", "Sign in without a password", "Autofill using another service"] && KeyMenu.AutoFill.items(android: false).map { $0.title } == ["Passwords and passkeys"], "autofill ask: what there is to turn on")
    // KEY drop 11iu (firmware issue #168): the table in the issue, row for row. Off until the owner has flashed it.
    func iuNames(_ r: KeyMenu.Route, _ iu: Bool, guided: Bool = true) -> [String] { KeyMenu.steps(r, guided: guided, connect: iu).map { $0.name } }
    func iuIcons(_ r: KeyMenu.Route) -> [String] { KeyMenu.steps(r, guided: true, connect: true).map { $0.icon } }
    check(KeyMenu.connect == true, "11iu: on since the owner flashed it (29 Dec 2026)")
    check(iuNames(.scanPrivate, true) == ["Bitcoin", "Wallets", "Connect the app", "Addresses only"] && iuIcons(.scanPrivate) == ["bitcoin", "wallets", "phone", "keyshield"], "11iu: addresses only")
    check(iuNames(.scanXpub, true) == ["Bitcoin", "Wallets", "Connect the app", "Watch-only key"] && iuIcons(.scanXpub) == ["bitcoin", "wallets", "phone", "eye"], "11iu: watch-only key")
    check(iuNames(.receiveMultisig, true) == ["Bitcoin", "Receive", "Check an address"] && iuIcons(.receiveMultisig) == ["bitcoin", "receive", "verify"] && iuNames(.receiveSingle, true) == iuNames(.receiveMultisig, true), "11iu: check an address, for single-sig too")
    check(KeyMenu.then(.receiveSingle, receive: 5, connect: true) == "scan this address" && KeyMenu.then(.receiveSingle, receive: 5, connect: false) == "find Receive #5 and compare", "11iu: the KEY scans a single-sig address")
    check(iuNames(.multiShare, true) == iuNames(.multiShare, false) && iuNames(.multiCheck, true) == iuNames(.multiCheck, false) && iuNames(.multiCheck, true, guided: false) == ["Bitcoin", "Receive", "Check an address"], "11iu: set up multisig is unchanged")
    check(iuNames(.scanPrivate, false) == ["Bitcoin", "Wallets", "Single-sig", "Send addresses"] && iuNames(.receiveSingle, false) == ["Bitcoin", "Receive"], "11iu: before it nothing moves")
    check(KeyMenu.sendAddresses(connect: true) == "Bitcoin > Wallets > Connect the app > Addresses only" && KeyMenu.sendAddresses(connect: false) == "Bitcoin > Wallets > Single-sig > Send addresses", "11iu: send addresses, as a path")
    let iuLine = "Before a large payment, check this address on your KEY. On the KEY: Bitcoin > Receive > Check an address, then scan this code. The KEY should show It matches and receive address #5 of this wallet. If it shows Not found, do not send to it."
    check(KeyMenu.receiveCheck(multisig: false, index: 5, connect: true) == iuLine && KeyMenu.receiveCheck(multisig: true, index: 5, connect: true) == iuLine && KeyMenu.receiveCheck(multisig: false, index: 1000, connect: true) == nil && KeyMenu.lastReceive(connect: true) == 999 && KeyMenu.lastReceive(connect: false) == 99, "11iu: the receive line, and how far the KEY looks")
    check(KeyMenu.spoken(.receiveSingle, receive: 5, connect: true) == "On your KEY: Bitcoin, then Receive, then Check an address. Then scan this address.", "11iu: read as one sentence")
    check(KeyMenu.watchOnlyKey == "Bitcoin > Wallets > Connect the app > Watch-only key" && KeyMenu.steps(.receiveSingle).map { $0.name } == ["Bitcoin", "Receive", "Check an address"], "11iu: what this build says")
    // A login's page (firmware issue #167).
    // The old password's three answers (firmware issue #184): the same words as the Android app's KeyMenuTest.
    check(KeyMenu.OldCopy.cardTitle(1) == "DID THE NEW PASSWORD WORK?" && KeyMenu.OldCopy.cardTitle(2) == "DID THE NEW PASSWORDS WORK?", "old copy: the card's title")
    check([KeyMenu.OldCopy.test, KeyMenu.OldCopy.no, KeyMenu.OldCopy.works] == ["Test it", "No", "It works"], "old copy: the three answers")
    check(KeyMenu.OldCopy.hint == "Test it first. If the site takes the new password, tap It works. If not, tap No and the old one goes back.", "old copy: the hint")
    check(KeyMenu.OldCopy.askBack == "Go back to the old password?" && KeyMenu.OldCopy.askBackMore == "The new one is removed from the KEY.", "old copy: No asks once")
    check(KeyMenu.OldCopy.needsUpdate == "Update your KEY to do this from the phone. On the KEY: open the old login in PASSWORDS, press DOWN for MORE, then PUT THIS ONE BACK.", "old copy: a KEY before 11jk")
    check(KeyMenu.OldCopy.onlyOne == "This is the only password left for this site." && KeyMenu.OldCopy.putItBack == "PUT IT BACK" && KeyMenu.OldCopy.deleteKeepsOld == "The old password stays on the KEY, marked old.", "old copy: the only password left")
    check(KeyMenu.OldCopy.siteOf("example.com (old)") == "example.com" && KeyMenu.OldCopy.siteOf("example.com") == "example.com", "old copy: the site less the tag")
    check(KeyMenu.Login.addCodePath == ["Vault", "Codes", "Add a code", "Scan QR"] && KeyMenu.Login.addCodeSpoken == "On your KEY: Vault, then Codes, then Add a code, then Scan QR.", "login page: where the KEY scans a code")
    check(KeyMenu.Login.changeSteps(android: false) == ["Sign in on the site and open its change password page.", "Tap the new password box. Choose Favilla, then New password for this site.", "Hold ENTER on your KEY. It makes the new password and saves it."], "login page: change password, iPhone")
    check(KeyMenu.Login.changeSteps(android: true) == ["Sign in on the site and open its change password page.", "Come back to Favilla and choose Make the new password. Hold ENTER on your KEY: it makes the new password and saves it.", "Paste it into the site's new password box. Favilla copies it for 2 minutes."], "login page: change password, Android's way in")
    check(KeyMenu.Login.passwordState(breached: true, reused: true, strength: 1) == ("Seen in a breach", true) && KeyMenu.Login.passwordState(breached: false, reused: true, strength: 3) == ("Reused on another login", true) && KeyMenu.Login.passwordState(breached: false, reused: false, strength: 1) == ("Weak", true), "login page: what is wrong with the password")
    check(KeyMenu.Login.passwordState(breached: false, reused: false, strength: 3) == ("Strong", false) && KeyMenu.Login.passwordState(breached: false, reused: false, strength: 2) == ("Fair", false) && KeyMenu.Login.passwordState(breached: false, reused: false, strength: 0) == ("Not scored", false), "login page: how good the password is")
    check(KeyMenu.Login.breachState(breached: true, checked: true) == "Seen in one" && KeyMenu.Login.breachState(breached: false, checked: true) == "None found" && KeyMenu.Login.breachState(breached: false, checked: false) == "Not checked", "login page: breaches")
    check(KeyMenu.Login.websitesState(site: "example.com", websites: 1, passkeys: 0) == "Only example.com" && KeyMenu.Login.websitesState(site: "example.com", websites: 2, passkeys: 1) == "2 websites, 1 passkey" && KeyMenu.Login.websitesState(site: "example.com", websites: 1, passkeys: 2) == "1 website, 2 passkeys" && KeyMenu.Login.websitesState(site: "example.com", websites: 3, passkeys: 0) == "3 websites", "login page: websites")
    check(KeyMenu.ChangeLink.host("Example.com") == "example.com" && KeyMenu.ChangeLink.host("https://www.example.com/login?x=1") == "www.example.com" && KeyMenu.ChangeLink.host("Forge PC") == nil && KeyMenu.ChangeLink.host("localhost") == nil && KeyMenu.ChangeLink.host("a.com/../b") == "a.com" && KeyMenu.ChangeLink.host("user@evil.com@a.com") == "a.com", "change link: the host")
    check(KeyMenu.ChangeLink.wellKnown("example.com") == "https://example.com/.well-known/change-password" && KeyMenu.ChangeLink.site("example.com") == "https://example.com/" && KeyMenu.ChangeLink.madeUp("example.com") == "https://example.com/.well-known/resource-that-should-not-exist-whose-status-code-should-not-be-200", "change link: the addresses")
    check(KeyMenu.ChangeLink.served(wellKnown: 200, madeUp: 404) && !KeyMenu.ChangeLink.served(wellKnown: 200, madeUp: 200) && !KeyMenu.ChangeLink.served(wellKnown: 404, madeUp: 404) && !KeyMenu.ChangeLink.served(wellKnown: 200, madeUp: nil) && !KeyMenu.ChangeLink.served(wellKnown: nil, madeUp: 404), "change link: a site that says found to anything is not believed")
    // VAULT's strips (firmware issue #165): what the KEY shows and the press it waits for.
    check(KeyMenu.steps(.changeEntry).map { $0.name } == ["CHANGE ENTRY", "Hold ENTER"] && KeyMenu.steps(.changeEntry).map { $0.icon } == ["pencil", "enter"], "vault strip: change entry")
    check(KeyMenu.steps(.newEntry).map { $0.name } == ["NEW ENTRY", "Hold ENTER"] && KeyMenu.steps(.newEntry).map { $0.icon } == ["plus", "enter"], "vault strip: new entry")
    check(KeyMenu.steps(.folder).map { $0.name } == ["SEALED FOLDER", "Press ENTER"] && KeyMenu.then(.folder) == nil, "vault strip: sealed folder")
    check(KeyMenu.steps(.backup).map { $0.name } == ["VAULT", "PIN in"] && KeyMenu.label(.backup) == "YOUR KEY NEEDS" && KeyMenu.then(.backup) == nil, "vault strip: backup")
    // VAULT is the Favilla vault symbol, never a padlock (firmware issue #173).
    check(KeyMenu.steps(.folder).map { $0.icon } == ["modevault", "enter"] && KeyMenu.steps(.backup).map { $0.icon } == ["modevault", "pin"], "vault strip: VAULT is the vault symbol")
    check(![KeyMenu.Prompt.changeEntry, .newEntry, .folder, .backup, .computer].contains { KeyMenu.steps($0).contains { $0.icon == "lock" } }, "vault strip: no padlock for a step")
    check(KeyMenu.steps(.computer).map { $0.name } == ["Favilla button", "Its code"] && KeyMenu.label(.computer) == "ON THE COMPUTER", "vault strip: the computer")
    check(KeyMenu.then(.changeEntry, site: "example-bank.com") == "check it shows example-bank.com" && KeyMenu.then(.newEntry) == "check the site it shows", "vault strip: the site is named")
    check(KeyMenu.spoken(.changeEntry, site: "a.com") == "On your KEY: CHANGE ENTRY, then Hold ENTER. Then check it shows a.com.", "vault strip: spoken")
    check(KeyMenu.path(guided: true, .share) == "Bitcoin > Wallets > Set up multisig > 1 Share this KEY", "KEY menu: share this KEY, with #163")
    check(KeyMenu.path(guided: true, .add) == "Bitcoin > Wallets > Set up multisig > 2 Add the wallet", "KEY menu: add the wallet, with #163")
    check(KeyMenu.path(guided: true, .watch) == "Bitcoin > Wallets > Single-sig > Watch-only key", "KEY menu: watch-only key, with #163")
    check(KeyMenu.path(guided: false, .share) == "Bitcoin > Wallets > Join a multisig", "KEY menu: join a multisig, before #163")
    check(KeyMenu.path(guided: false, .add) == "Bitcoin > Wallets > Import multisig", "KEY menu: import multisig, before #163")
    check(KeyMenu.path(guided: false, .watch) == "Bitcoin > Wallets > Single-sig > Export watch-only", "KEY menu: export watch-only, before #163")
    let all = [KeyMenu.shareThisKey, KeyMenu.addTheWallet, KeyMenu.watchOnlyKey, KeyMenu.sendAddresses()]
    check(all.allSatisfy { !$0.lowercased().contains("cosigner") }, "KEY menu: no row is called Export cosigner key")
    check(KeyMenu.guided && KeyMenu.shareThisKey.hasSuffix("1 Share this KEY"), "KEY menu: this build names the #163 menu")
    // From here: the words and strips for a KEY before 11iu (connect: false); the 11iu block above holds the ones in use now.
    // Checking a receive address on the KEY (#164 section 4): the app's Address 6 is the KEY's Receive #5.
    let single = KeyMenu.receiveCheck(multisig: false, index: 5, connect: false) ?? ""
    check(single.contains("Receive #5") && single.contains("Address 6") && !single.contains("Verify address"), "receive check: single-sig compares by the KEY's number, and is not sent to Verify address")
    check(single.contains("On the KEY: Bitcoin > Receive (then Single-sig, if it asks)"), "receive check: single-sig path")
    check((KeyMenu.receiveCheck(multisig: false, index: 0, connect: false) ?? "").contains("Address 1 here is Receive #0 there"), "receive check: the first address is Receive #0")
    check(KeyMenu.receiveCheck(multisig: false, index: 99, connect: false) != nil && KeyMenu.receiveCheck(multisig: false, index: 100, connect: false) == nil, "receive check: not offered past the KEY's Receive #99")
    let multi = KeyMenu.receiveCheck(multisig: true, index: 5, connect: false) ?? ""
    check(multi.contains("On the KEY: Bitcoin > Receive > Verify address, then scan this code") && multi.contains("a tick and receive address #5 of this wallet") && !multi.contains("Yours:"), "receive check: a multisig is scanned at Verify address")
    check(KeyMenu.receiveCheck(multisig: true, index: 250, connect: false) != nil, "receive check: a multisig is offered at any number")
    // The "On your KEY" strip (#164 section 4): the table in the issue, row for row.
    func names(_ r: KeyMenu.Route, _ g: Bool = true) -> String { KeyMenu.steps(r, guided: g, connect: false).map { $0.name }.joined(separator: ">") }
    func icons(_ r: KeyMenu.Route, _ g: Bool = true) -> String { KeyMenu.steps(r, guided: g, connect: false).map { $0.icon }.joined(separator: ",") }
    check(names(.scanPrivate) == "Bitcoin>Wallets>Single-sig>Send addresses" && icons(.scanPrivate) == "bitcoin,wallets,key,keyshield", "strip: scan, private")
    check(names(.scanXpub) == "Bitcoin>Wallets>Single-sig>Watch-only key" && icons(.scanXpub) == "bitcoin,wallets,key,eye", "strip: scan, xpub")
    check(names(.multiShare) == "Bitcoin>Wallets>Set up multisig>1 Share this KEY" && icons(.multiShare) == "bitcoin,wallets,setup,qr", "strip: multisig, scan each KEY")
    check(names(.multiAdd) == "Bitcoin>Wallets>Set up multisig>2 Add the wallet" && icons(.multiAdd) == "bitcoin,wallets,setup,scan", "strip: multisig, add to each KEY")
    check(names(.multiCheck) == "Bitcoin>Wallets>Set up multisig>3 Check it" && icons(.multiCheck) == "bitcoin,wallets,setup,verify", "strip: multisig, test it")
    check(names(.receiveMultisig) == "Bitcoin>Receive>Verify address" && icons(.receiveMultisig) == "bitcoin,receive,verify", "strip: receive on a multisig")
    check(names(.receiveSingle) == "Bitcoin>Receive" && icons(.receiveSingle) == "bitcoin,receive", "strip: receive on a single-sig")
    check(names(.sign) == "Bitcoin>Sign" && icons(.sign) == "bitcoin,sign", "strip: sign")
    check(KeyMenu.then(.scanPrivate) == "choose 0 to 99" && KeyMenu.then(.scanPrivate, batch: "100 to 199") == "choose 100 to 199", "strip: then choose the batch")
    check(KeyMenu.then(.receiveSingle, receive: 5, connect: false) == "find Receive #5 and compare" && KeyMenu.then(.receiveMultisig) == "scan this address" && KeyMenu.then(.sign) == "scan this code", "strip: the Then lines")
    check(KeyMenu.then(.scanXpub) == nil && KeyMenu.then(.multiShare) == nil && KeyMenu.then(.multiAdd) == nil && KeyMenu.then(.multiCheck) == nil, "strip: no Then line where the table has none")
    check(names(.multiShare, false) == "Bitcoin>Wallets>Join a multisig" && names(.multiAdd, false) == "Bitcoin>Wallets>Import multisig" && names(.scanXpub, false) == "Bitcoin>Wallets>Single-sig>Export watch-only" && names(.multiCheck, false) == "Bitcoin>Receive>Verify address", "strip: the menu before #163")
    check(KeyMenu.spoken(.receiveSingle, receive: 5, connect: false) == "On your KEY: Bitcoin, then Receive. Then find Receive #5 and compare.", "strip: read as one sentence")
    check(KeyMenu.Route.allCases.allSatisfy { KeyMenu.steps($0).count >= 2 && KeyMenu.steps($0).first?.name == "Bitcoin" }, "strip: every route starts at Bitcoin")
}

func browserPagesChecks() {
    let P = json(args[1] + "/browser_link_pages_vectors.json")
    guard let keys = P["keys"] as? [String: String], let qr = P["qr"] as? [String: Any], let uri = qr["uri"] as? String, let now = qr["now"] as? Int,
          let st = P["steps"] as? [[String: Any]], st.count == 10,
          let phoneSk = Data(hex: keys["phone"] ?? ""), let sessionSk = Data(hex: keys["session"] ?? ""), let phonePk = Secp256k1.xonly(secret: phoneSk),
          let f = try? BrowserLink.readQr(uri, now: now) else { check(false, "browser pages: the vectors are there and the op 4 QR reads"); return }
    check(f.op == BrowserLink.opPages && f.site == "shop.example" && f.user == "", "browser pages: an op 4 QR reads")
    func ev(_ k: Int) -> LinkEvent? { st[k]["event"].flatMap { LinkEvent(object: $0) } }
    func at(_ k: Int) -> Int { st[k]["created_at"] as? Int ?? 0 }
    func nonce(_ k: Int) -> Data { Data(hex: st[k]["nonce"] as? String ?? "") ?? Data() }
    func same(_ e: LinkEvent?, _ k: Int) -> Bool { e != nil && e?.content == st[k]["content"] as? String && e?.id == st[k]["event_id"] as? String }
    func fromBrowser(_ body: String, _ t: Int, secret: Data? = nil) -> LinkEvent? { BrowserLink.seal(secret: secret ?? sessionSk, to: phonePk, body: body, now: t) }
    func fresh() -> BrowserLink.Pages? { BrowserLink.Pages(f, secret: phoneSk) }

    // every kept step opens to its plaintext with the key it is for
    check((0..<10).allSatisfy { k in
        guard let e = ev(k), let o = BrowserLink.open(secret: st[k]["from"] as? String == "phone" ? sessionSk : phoneSk, e) else { return false }
        return (o.body as NSDictionary) == ((try? JSONSerialization.jsonObject(with: Data((st[k]["plaintext"] as? String ?? "").utf8))) as? NSDictionary)
    }, "browser pages: every kept step opens to its plaintext")

    guard let s = fresh(), let e1 = ev(1), let e3 = ev(3), let e4 = ev(4), let e6 = ev(6), let e7 = ev(7), let e9 = ev(9) else { check(false, "browser pages: a session and the kept events"); return }
    check(s.code == P["code"] as? String, "browser pages: the six digits")
    check(same(s.hello(name: "iPhone", now: at(0), nonce: nonce(0)), 0), "browser pages: the hello, byte for byte")
    // page one: the username, and only the username
    check(s.feed(e1, now: at(1)) == .asked(BrowserLink.Ask(i: 1, what: "user", user: nil)), "browser pages: page one asks for the username")
    check(s.feed(e1, now: at(1)) == nil, "browser pages: the same ask again is not taken")
    check(BrowserLink.gotBody(i: 1, what: "user", user: "me@example.com") == st[2]["plaintext"] as? String, "browser pages: the username answer's body")
    check(same(s.got(1, BrowserLink.gotBody(i: 1, what: "user", user: "me@example.com") ?? "", now: at(2), nonce: nonce(2)), 2), "browser pages: the username answer, byte for byte")
    check(s.got(1, BrowserLink.gotBody(i: 1, what: "user", user: "me@example.com") ?? "", now: at(2)) == nil, "browser pages: an ask is answered once")
    check(s.feed(e3, now: at(3)) == .done(i: 1, filled: 1) && s.feed(e3, now: at(3)) == nil, "browser pages: the browser says it filled page one, once")
    // page two: the password, for the username the page shows
    check(s.feed(e4, now: at(4)) == .asked(BrowserLink.Ask(i: 2, what: "login", user: "me@example.com")), "browser pages: page two asks for the login, with the username it shows")
    check(same(s.got(2, BrowserLink.gotBody(i: 2, what: "login", password: "Corr3ct-Horse!battery") ?? "", now: at(5), nonce: nonce(5)), 5), "browser pages: the password answer, byte for byte")
    check(s.feed(e6, now: at(6)) == .done(i: 2, filled: 1), "browser pages: page two filled")
    // page three: a code the KEY does not have; the session stays open
    check(s.feed(e7, now: at(7)) == .asked(BrowserLink.Ask(i: 3, what: "code", user: nil)), "browser pages: page three asks for a code")
    check(same(s.got(3, BrowserLink.gotFailed(i: 3, "no-login"), now: at(8), nonce: nonce(8)), 8), "browser pages: a refusal, byte for byte")
    check(!s.over, "browser pages: a refusal leaves the session open")
    check(s.feed(e9, now: at(9)) == .end && s.over, "browser pages: the browser ends it")
    check(fromBrowser("{\"t\":\"ask\",\"i\":4,\"w\":\"user\"}", f.t + 50).flatMap { s.feed($0, now: f.t + 50) } == nil && s.end(now: f.t + 51) == nil, "browser pages: nothing after end")

    // each ask once, in order, one at a time
    let t = f.t
    func ask(_ i: Int, _ w: String = "user", _ extra: String = "") -> LinkEvent? { fromBrowser("{\"t\":\"ask\",\"i\":\(i),\"w\":\"\(w)\"\(extra)}", t + 10) }
    func fed(_ p: BrowserLink.Pages, _ e: LinkEvent?, _ now: Int) -> BrowserLink.Pages.Step? { e.flatMap { p.feed($0, now: now) } }
    if let p = fresh() {
        check(fed(p, ask(2), t + 10) == nil && fed(p, ask(0), t + 10) == nil, "browser pages: an ask out of order is not taken")
        check(fed(p, ask(1, "other"), t + 10) == nil && fed(p, ask(1, "new"), t + 10) == nil, "browser pages: an unknown ask, and a new login with no username, are not taken")
        check(fed(p, ask(1, "login", ",\"u\":\"" + String(repeating: "x", count: 101) + "\""), t + 10) == nil, "browser pages: an over-long username is not taken")
        check(fed(p, fromBrowser("{\"t\":\"ask\",\"i\":1,\"w\":\"user\"}", t + 10, secret: Data(repeating: 0, count: 31) + Data([8])), t + 10) == nil, "browser pages: an ask from another key is not taken")
        check(fed(p, ask(1, "new", ",\"u\":\"me@example.com\""), t + 10) == .asked(BrowserLink.Ask(i: 1, what: "new", user: "me@example.com")), "browser pages: a new login with its username is taken")
        check(fed(p, ask(2), t + 11) == nil, "browser pages: one ask at a time")
        check(p.got(2, BrowserLink.gotFailed(i: 2, "timeout"), now: t + 12) == nil && p.got(1, BrowserLink.gotFailed(i: 1, "timeout"), now: t + 12) != nil, "browser pages: only the open ask is answered")
        check(fed(p, fromBrowser("{\"t\":\"done\",\"i\":2,\"filled\":1}", t + 13), t + 13) == nil, "browser pages: a done for an ask not answered is ignored")
        check(fed(p, ask(2), t + 14) != nil, "browser pages: after a refusal the next ask is taken")
    }
    if let p = fresh() {
        var n = 0
        for i in 1...12 where fed(p, ask(i), t + 10) != nil { n += 1; _ = p.got(i, BrowserLink.gotFailed(i: i, "timeout"), now: t + 11) }
        check(n == BrowserLink.maxAsks, "browser pages: 8 asks at most (\(n))")
    }
    if let p = fresh() {
        check(fed(p, ask(1), t + 301) == nil && p.late(t + 301) && !p.late(t + 300), "browser pages: nothing after 5 minutes")
        let end = p.end(now: t + 20)
        check(end.flatMap { BrowserLink.open(secret: sessionSk, $0) }?.body["t"] as? String == "end" && p.over && fed(p, ask(1), t + 21) == nil && p.end(now: t + 22) == nil, "browser pages: the phone's own end, once, and nothing after it")
    }

    // an answer carries what its page asked for and nothing more
    check(BrowserLink.gotBody(i: 1, what: "user", user: "me@example.com", password: "secret") == nil && BrowserLink.gotBody(i: 1, what: "user") == nil, "browser pages: never a password on a username page")
    check(BrowserLink.gotBody(i: 2, what: "login", user: "me", password: "pw") == "{\"t\":\"got\",\"i\":2,\"ok\":true,\"p\":\"pw\",\"u\":\"me\"}", "browser pages: a login answer with its username")
    check(BrowserLink.gotBody(i: 2, what: "login", password: String(repeating: "x", count: 201)) == nil && BrowserLink.gotBody(i: 2, what: "login", password: "pw", current: "old") == nil, "browser pages: a login answer's limits")
    check(BrowserLink.gotBody(i: 3, what: "code", code: "492039") == "{\"t\":\"got\",\"i\":3,\"ok\":true,\"o\":\"492039\"}", "browser pages: a code answer")
    check(BrowserLink.gotBody(i: 3, what: "code", code: "12a456") == nil && BrowserLink.gotBody(i: 3, what: "code", code: "12345") == nil && BrowserLink.gotBody(i: 3, what: "code", password: "pw", code: "492039") == nil, "browser pages: a code is 6 to 8 digits and nothing else")
    check(BrowserLink.gotBody(i: 4, what: "new", password: "pw") == "{\"t\":\"got\",\"i\":4,\"ok\":true,\"p\":\"pw\"}" && BrowserLink.gotBody(i: 4, what: "new", user: "me", password: "pw") == nil, "browser pages: a new password answer")
    check(BrowserLink.gotBody(i: 5, what: "change", user: "me", password: "new", current: "old") == "{\"t\":\"got\",\"i\":5,\"ok\":true,\"p\":\"new\",\"c\":\"old\",\"u\":\"me\"}" && BrowserLink.gotBody(i: 5, what: "change", password: "new") == nil, "browser pages: a change answer")
    check(BrowserLink.gotFailed(i: 6, "something else") == "{\"t\":\"got\",\"i\":6,\"ok\":false,\"why\":\"error\"}", "browser pages: an unknown reason goes as error")
    // op 4 can ask for a saved login, so its trust is op 3's: never the easy pairing page
    check(BrowserLink.trust(f, paired: []) == .unknown && BrowserLink.trust(f, paired: [BrowserLink.Browser(key: f.b.hex, name: "Chrome", pairedAt: 1)]) == .known, "browser pages: trust as op 3")
}

func browserLinkChecks() {
    let V = json(args[1] + "/browser_link_vectors.json")
    guard let keys = V["keys"] as? [String: String], let qr = V["qr"] as? [String: Any], let uri = qr["uri"] as? String, let now = qr["now"] as? Int,
          let want = qr["fields"] as? [String: Any], let phoneSk = Data(hex: keys["phone_sk"] ?? ""), let sessionSk = Data(hex: keys["session_sk"] ?? ""),
          let browserSk = Data(hex: keys["browser_sk"] ?? ""), let phonePk = Data(hex: keys["phone_pk"] ?? "") else { check(false, "browser link: the vectors are there"); return }
    func refusal(_ u: String, _ at: Int) -> String? { do { _ = try BrowserLink.readQr(u, now: at); return nil } catch { return (error as? BrowserLink.Refused)?.why ?? "?" } }
    func event(_ k: String) -> LinkEvent? { ((V[k] as? [String: Any])?["event"]).flatMap { LinkEvent(object: $0) } }
    func text(_ k: String, _ f: String) -> String { (V[k] as? [String: Any])?[f] as? String ?? "" }

    for who in ["browser", "session", "phone"] {
        check(Data(hex: keys[who + "_sk"] ?? "").flatMap { Secp256k1.xonly(secret: $0) }?.hex == keys[who + "_pk"], "browser link: the \(who) public key from its secret")
    }

    // 1. read and check the QR
    guard let f = try? BrowserLink.readQr(uri, now: now) else { check(false, "browser link: the QR reads"); return }
    check(f.op == want["op"] as? Int && f.b.hex == want["b"] as? String && f.e.hex == want["e"] as? String && f.t == want["t"] as? Int, "browser link: the QR's op, keys and time")
    check(f.relays == (want["relays"] as? [String] ?? []) && f.name == want["name"] as? String && f.site == want["site"] as? String && f.user == want["user"] as? String, "browser link: the QR's relays, name, site and username")
    check(BrowserLink.digest(f).hex == qr["digest"] as? String, "browser link: the digest the browser key signs")
    check(f.relayURLs == ["wss://nos.lol", "wss://relay.damus.io"], "browser link: the relays as addresses")
    if let g = uri.components(separatedBy: "&g=").last.flatMap({ BrowserLink.unb64url($0) }), let aux = Data(hex: qr["sign_aux"] as? String ?? "") {
        check(Secp256k1.schnorrSign(secret: browserSk, message: BrowserLink.digest(f), aux: aux) == g, "browser link: the QR's signature is the browser key's, byte for byte")
    } else { check(false, "browser link: the QR's signature reads") }
    check(refusal(uri, f.t + 120) == nil && refusal(uri, f.t - 30) == nil && refusal(uri, f.t + 121) == "expired" && refusal(uri, f.t - 31) == "from the future", "browser link: a QR lasts 2 minutes and may be 30 s ahead")

    // The camera form (firmware issue #144): the same fields behind the web prefix, and no other address.
    let web = BrowserLink.webPrefix + uri.dropFirst(BrowserLink.prefix.count)
    check((try? BrowserLink.readQr(web, now: now)) == f, "browser link: the camera form reads to the same fields")
    let others = ["http://favillakey.io/link/#", "https://www.favillakey.io/link/#", "https://favillakey.io.evil.example/link/#", "https://favillakey.io/link/?", "https://favillakey.io/link#", " https://favillakey.io/link/#", "HTTPS://favillakey.io/link/#", "https://favillakey.io/link/?x=1#"]
    check(others.allSatisfy { refusal($0 + uri.dropFirst(BrowserLink.prefix.count), now) == "not a link QR" }, "browser link: no other address is taken as the camera form")
    check((V["qr_refused"] as? [[Any]] ?? []).allSatisfy { row in
        guard let u = row[1] as? String, let at = row[2] as? Int, u.hasPrefix(BrowserLink.prefix) else { return true }
        return refusal(BrowserLink.webPrefix + u.dropFirst(BrowserLink.prefix.count), at) == refusal(u, at) && refusal(u, at) != nil
    }, "browser link: every kept bad QR is refused in the camera form too, for the same reason")

    // every bad QR in the vectors is refused, each for its own reason
    let bad = V["qr_refused"] as? [[Any]] ?? []
    check(bad.count >= 5, "browser link: the refused QRs are there")
    var by: [String: String] = [:]
    for row in bad {
        guard row.count == 3, let name = row[0] as? String, let u = row[1] as? String, let at = row[2] as? Int else { check(false, "browser link: a refused QR reads"); continue }
        let why = refusal(u, at)
        check(why != nil, "browser link: refused: \(name)")
        by[name] = why
    }
    check(by["expired"] == "expired" && by["changed site"] == "bad signature" && by["changed op"] == "bad signature" && by["field twice"] == "field twice" && by["unknown field"] == "unknown field", "browser link: each bad QR is refused for its own reason")

    // what the forms forbid
    func swap(_ a: String, _ b: String) -> String { let o = uri.replacingOccurrences(of: a, with: b); if o == uri { check(false, "browser link: the swap of \(a) changed nothing") }; return o }
    let forbidden: [(String, String)] = [
        ("another kind of code", "https://example.com/?v=1"), ("version 2", swap("v=1&", "v=2&")), ("op 5", swap("&o=1", "&o=5")),
        ("a 9-digit time", swap("&t=1798000000", "&t=179800000")), ("a relay with wss://", swap("&r=nos.lol,relay.damus.io", "&r=wss://nos.lol")),
        ("a relay in capitals", swap("&r=nos.lol,relay.damus.io", "&r=NOS.lol")), ("five relays", swap("&r=nos.lol,relay.damus.io", "&r=a,b,c,d,e")),
        ("a line break in the site", swap("&s=eessplatform.eess.gov.au", "&s=%0Aevil")), ("a bad percent", swap("&s=eessplatform.eess.gov.au", "&s=%zz")),
        ("a blank site", swap("&s=eessplatform.eess.gov.au", "&s=%20")), ("no site", swap("&s=eessplatform.eess.gov.au", "")),
        ("another browser key", swap("&b=eb5m", "&b=eb5n")), ("a cut signature", String(uri.dropLast())), ("a trailing &", uri + "&"),
        ("over 1,200 characters", uri + String(repeating: "x", count: 1200)),
    ]
    for (name, u) in forbidden { check(refusal(u, now) != nil, "browser link: refused: \(name)") }
    check(refusal(swap("&u=accounts%40example.com", ""), now) == "bad signature", "browser link: a QR with its username taken out is not the one that was signed")

    // the code
    check(BrowserLink.code(b: f.b, e: f.e, p: phonePk) == V["code"] as? String, "browser link: the six digits")
    guard let session = BrowserLink.Session(f, secret: phoneSk) else { check(false, "browser link: a session from the phone's key"); return }
    check(session.code == V["code"] as? String && session.pub == phonePk, "browser link: a session reaches the same code")

    // 2. the hello, byte for byte
    let h = V["hello"] as? [String: Any] ?? [:]
    check(BrowserLink.helloBody(name: "iPhone") == h["plaintext"] as? String, "browser link: the hello's body")
    check(Nip44.conversationKey(secret: phoneSk, pub: f.e)?.hex == h["conversation_key"] as? String, "browser link: the conversation key")
    if let at = h["created_at"] as? Int, let nonce = Data(hex: h["nonce"] as? String ?? ""), let ev = session.hello(name: "iPhone", now: at, nonce: nonce, aux: Data(repeating: 0, count: 32)), let w = event("hello") {
        check(ev.content == h["content"] as? String, "browser link: the hello's content, byte for byte")
        check(ev.id == h["event_id"] as? String, "browser link: the hello's event id")
        check(ev.pubkey == w.pubkey && ev.kind == w.kind && ev.tags == w.tags && ev.createdAt == w.createdAt && ev.signatureHolds, "browser link: the hello's event, signed by the phone's key")
    } else { check(false, "browser link: the hello is made") }

    // 3. all three events open, for the right key only
    for (name, sk, other, from) in [("hello", sessionSk, phoneSk, "phone_pk"), ("result", sessionSk, phoneSk, "phone_pk"), ("done", phoneSk, sessionSk, "session_pk")] {
        guard let ev = event(name) else { check(false, "browser link: the \(name) event reads"); continue }
        check(ev.signatureHolds, "browser link: \(name): its id and signature hold")
        let o = BrowserLink.open(secret: sk, ev)
        let wantBody = (try? JSONSerialization.jsonObject(with: Data(text(name, "plaintext").utf8))) as? NSDictionary
        check(o != nil && o?.from == keys[from] && (o?.body as NSDictionary?) == wantBody, "browser link: \(name) opens to its body")
        check(BrowserLink.open(secret: other, ev) == nil, "browser link: \(name) does not open for the other key")
        var changed = ev; changed.createdAt += 1
        check(BrowserLink.open(secret: sk, changed) == nil, "browser link: \(name) with a changed time is refused")
    }
    check(BrowserLink.resultBody(password: "Corr3ct-Horse!battery") == text("result", "plaintext"), "browser link: the result's body, as the extension writes it")
    check(text("done", "plaintext") == "{\"t\":\"done\",\"filled\":2}", "browser link: the done's body")

    // bodies
    check(BrowserLink.resultBody(password: "a\"b\\c", user: "me", current: "old") == "{\"t\":\"result\",\"ok\":true,\"p\":\"a\\\"b\\\\c\",\"u\":\"me\",\"c\":\"old\"}", "browser link: a result with a username and the current password")
    check(BrowserLink.resultBody(password: "p", current: "old") == "{\"t\":\"result\",\"ok\":true,\"p\":\"p\",\"c\":\"old\"}", "browser link: a result with the current password only")
    check(BrowserLink.resultBody(password: "") == nil && BrowserLink.resultBody(password: String(repeating: "x", count: 201)) == nil && BrowserLink.resultBody(password: "p", user: String(repeating: "u", count: 101)) == nil && BrowserLink.resultBody(password: "p", current: "") == nil, "browser link: a result outside the sizes is not made")
    check(BrowserLink.failedBody("no-login") == "{\"t\":\"result\",\"ok\":false,\"why\":\"no-login\"}" && BrowserLink.failedBody("something else") == "{\"t\":\"result\",\"ok\":false,\"why\":\"error\"}", "browser link: a failure names a reason the extension knows")
    check(BrowserLink.helloBody(name: "  Pixel\u{e9} 9\n") == "{\"t\":\"hello\",\"v\":1,\"n\":\"Pixel 9\"}" && BrowserLink.phoneName(String(repeating: "x", count: 60)).count == 40, "browser link: the phone's name is printable ASCII, 40 at most")

    // a session answers once and hears only its browser
    if let done = event("done"), let ok = BrowserLink.resultBody(password: "pw"), let five = Data(hex: "0000000000000000000000000000000000000000000000000000000000000005") {
        check(session.done(done, now: now + 21) == nil, "browser link: no done before the result went out")
        check(session.result(ok, now: now + 20) != nil && session.result(ok, now: now + 21) == nil, "browser link: one result a session")
        let stranger = BrowserLink.seal(secret: five, to: session.pub, body: "{\"t\":\"done\",\"filled\":2}", now: now + 21)
        check(stranger != nil && session.done(stranger!, now: now + 21) == nil, "browser link: a done from another key is not the browser's")
        let notDone = BrowserLink.seal(secret: sessionSk, to: session.pub, body: "{\"t\":\"hello\",\"v\":1}", now: now + 21)
        check(notDone != nil && session.done(notDone!, now: now + 21) == nil, "browser link: another message from the browser is not a done")
        if let late = BrowserLink.Session(f, secret: phoneSk) { _ = late.result(ok, now: now + 20); check(late.done(done, now: now + 361) == nil, "browser link: a done after the session's time is ignored") }
        check(session.done(done, now: now + 21) == 2 && session.done(done, now: now + 22) == nil, "browser link: the done counts once")
        check(session.filter() == "{\"kinds\":[28333],\"#p\":[\"" + (keys["phone_pk"] ?? "") + "\"],\"since\":" + String(now - 60) + "}", "browser link: what the phone asks a relay for")
        check(BrowserLink.Session(f).map { $0.pub != session.pub } == true, "browser link: a fresh session has its own key")
    } else { check(false, "browser link: the done event reads") }

    // paired browsers and trust
    let mine = BrowserLink.Browser(key: f.b.hex, name: f.name, pairedAt: 1798000000), other = BrowserLink.Browser(key: String(repeating: "11", count: 32), name: "Firefox on Linux", pairedAt: 1797000000)
    check(BrowserLink.trust(f, paired: []) == .first && BrowserLink.trust(f, paired: [other, mine]) == .known && BrowserLink.trust(f, paired: [other]) == .unknown, "browser link: first pairing, a known browser, an unknown one")
    var fill = f; fill.op = BrowserLink.opFill
    check(BrowserLink.trust(fill, paired: []) == .unknown && BrowserLink.trust(fill, paired: [mine]) == .known, "browser link: a saved password never goes to an unpaired browser without the warning")
}

/// The vault's Nostr link (firmware issue #120): the vault page's own vectors, Vectors/link_vectors.json (firmware
/// harness/pqsb_split/link_vectors.json, made with nostr-tools 2.26.0 by web/make_link_vectors.js). Test keys only.
func vaultLinkChecks() {
    let L = json(args[1] + "/link_vectors.json")
    guard let keys = L["keys"] as? [String: [String: String]], let phone = keys["phone"], let computer = keys["computer"],
          let phoneSk = Data(hex: phone["sk"] ?? ""), let pcSk = Data(hex: computer["sk"] ?? ""),
          let phonePk = Data(hex: phone["pk"] ?? ""), let pcPk = Data(hex: computer["pk"] ?? "") else { check(false, "link: the vectors are there"); return }
    let pending = (L["rules"] as? [String: Any])?["pending_job_id"] as? String ?? ""

    // keys and link codes
    check(Secp256k1.xonly(secret: phoneSk) == phonePk && Secp256k1.xonly(secret: pcSk) == pcPk, "link: the public keys from the secret keys")
    check(VaultLink.npub(pcPk) == computer["npub"] && VaultLink.npub(phonePk) == phone["npub"], "link: the npubs")
    check(VaultLink.parse(code: "nostr:" + (computer["npub"] ?? "")) == pcPk, "link: a link code read as nostr:npub...")
    check(VaultLink.parse(code: computer["pk"] ?? "") == pcPk, "link: a link code read as 64 hex")
    check(VaultLink.parse(code: "npub1notacode") == nil, "link: a bad link code is refused")

    // BIP-340, with the vectors' aux: exactly the page's signatures
    for (i, s) in (L["bip340"] as? [[String: String]] ?? []).enumerated() {
        guard let sk = Data(hex: s["sk"] ?? ""), let pk = Data(hex: s["pk"] ?? ""), let msg = Data(hex: s["msg"] ?? ""),
              let aux = Data(hex: s["aux"] ?? ""), let sig = Data(hex: s["sig"] ?? "") else { check(false, "link: BIP-340 vector \(i) reads"); continue }
        check(Secp256k1.xonly(secret: sk) == pk, "link: BIP-340 \(i): the public key")
        check(Secp256k1.schnorrSign(secret: sk, message: msg, aux: aux) == sig, "link: BIP-340 \(i): the signature, byte for byte")
        check(Secp256k1.schnorrVerify(pub: pk, message: msg, sig: sig), "link: BIP-340 \(i): it verifies")
        var bad = [UInt8](sig); bad[63] ^= 1
        check(!Secp256k1.schnorrVerify(pub: pk, message: msg, sig: Data(bad)), "link: BIP-340 \(i): a changed signature is refused")
    }

    // NIP-44 v2, with the vectors' nonces: exactly the page's payloads
    let n44 = L["nip44"] as? [String: Any] ?? [:]
    let ck = Data(hex: n44["conversation_key_phone_computer"] as? String ?? "")
    check(ck != nil && Nip44.conversationKey(secret: phoneSk, pub: pcPk) == ck && Nip44.conversationKey(secret: pcSk, pub: phonePk) == ck,
          "link: NIP-44: the conversation key, the same from both sides")
    let payloads = n44["payloads"] as? [[String: String]] ?? []
    for p in payloads {
        let name = p["name"] ?? "?"
        guard let key = ck, let nonce = Data(hex: p["nonce"] ?? ""), let pt = p["plaintext"], let payload = p["payload"] else { check(false, "link: NIP-44 vector reads (\(name))"); continue }
        check((try? Nip44.encrypt(pt, conversationKey: key, nonce: nonce)) == payload, "link: NIP-44 \(name): encrypts byte for byte (\(pt.utf8.count) bytes)")
        check((try? Nip44.decrypt(payload, conversationKey: key)) == pt, "link: NIP-44 \(name): decrypts")
        var cut = payload; cut.removeLast(4)
        check((try? Nip44.decrypt(cut, conversationKey: key)) == nil, "link: NIP-44 \(name): a cut payload is refused")
    }

    // the frozen gift wraps: what each side takes, and what it refuses or ignores
    for g in L["gift_wraps"] as? [[String: Any]] ?? [] {
        let name = g["name"] as? String ?? "?"
        guard let ev = g["event"].flatMap({ LinkEvent(object: $0) }), let to = g["recipient"] as? String, let take = g["take"] as? Bool else { check(false, "link: wrap vector reads (\(name))"); continue }
        check(ev.idHolds && ev.signatureHolds, "link: the wrap's own id and signature hold (\(name))")
        if to == "phone" {
            let got = VaultLink.take(wrap: ev, secret: phoneSk, computer: pcPk, id: pending)
            check((got != nil) == take, "link: the phone \(take ? "takes" : "does not take") it (\(name))")
            if take, let want = g["content"] as? String {
                let opened = GiftWrap.unwrap(ev, secret: phoneSk)
                check(opened?.rumor.content == want && opened?.sender == pcPk.hex, "link: its content and its sender (\(name))")
            }
        } else {
            let opened = GiftWrap.unwrap(ev, secret: pcSk)
            let fromPhone: Bool = opened?.sender == phonePk.hex && opened?.rumor.kind == VaultLink.kind
            check(fromPhone == take, "link: the computer opens it (\(name))")
            if take, let want = g["content"] as? String { check(opened?.rumor.content == want, "link: its content (\(name))") }
        }
    }

    // the vault: the job message is the page's byte for byte, and the answer over Nostr makes the vector's request
    let q = json(args[1] + "/pqsb.json")
    guard let lock = Data(hex: q["fvpl_hex"] as? String ?? "").flatMap({ try? VaultLock(fvpl: $0, levels: [64]) }), let f = q["funding"] as? [String: Any],
          let prev = Data(hex: f["txid_internal_hex"] as? String ?? ""), let outs = q["outputs"] as? [[String: Any]] else { check(false, "link: pqsb.json is there"); return }
    let outputs = outs.map { TxOut(value: UInt64($0["value"] as? Int ?? 0), script: Data(hex: $0["spk_hex"] as? String ?? "") ?? Data()) }
    guard let sp = VaultSpend(lock: lock, prev: prev, vout: UInt32(f["vout"] as? Int ?? 0), amount: UInt64(f["amount"] as? Int ?? 0), outputs: outputs) else { check(false, "link: the spend is made"); return }
    let jobText = payloads.first(where: { $0["name"] == "job" })?["plaintext"]
    check(VaultLink.jobContent(id: pending, job: sp.job()) == jobText, "link: the job message is the page's, byte for byte")
    guard let at = payloads.first(where: { $0["name"] == "answer" })?["plaintext"],
          let o = (try? JSONSerialization.jsonObject(with: Data(at.utf8))) as? [String: Any], let ans = Data(hex: o["ans"] as? String ?? "") else { check(false, "link: the answer vector reads"); return }
    var made: Data?
    if let t = try? sp.taking(searchAnswer: ans) { made = try? t.spend.request(t.picks, deposit: Data(hex: f["tx_hex"] as? String ?? "") ?? Data()) }
    check(made != nil && made?.hex == (q["fvps_hex"] as? String), "link: the answer over Nostr makes the vector's FVPS v2 byte for byte")

    // a wrap made here opens with the computer's key, and only with it
    if let w = VaultLink.jobWrap(id: pending, job: sp.job(), secret: phoneSk, computer: pcPk, now: 1_765_000_000) {
        let opened = GiftWrap.unwrap(w, secret: pcSk)
        check(opened?.sender == phonePk.hex && opened?.rumor.kind == VaultLink.kind && opened?.rumor.content == jobText, "link: a job wrapped here opens with the computer's key")
        check(GiftWrap.unwrap(w, secret: phoneSk) == nil, "link: and not with the phone's own key")
        check(w.idHolds && w.signatureHolds && w.tags == [["p", pcPk.hex]] && w.kind == GiftWrap.wrapKind, "link: the wrap is signed and addressed to the computer")
    } else { check(false, "link: a job is wrapped here") }
}
vaultSpendChecks()

/// V2, the lock with tags over groups (firmware issue #122, the KEY's docs/PQSB_SPLIT.md section 12): the KEY's
/// vector Vectors/pqsb_tags.json (firmware harness/pqsb_split/vectors_tags.json, level 64, level byte 0xC0),
/// reproduced byte for byte: the lock, the search, the tags, the request, the KEY's answer and the transaction.
func vaultTagChecks() {
    let q = json(args[1] + "/pqsb_tags.json")
    let testLevel: Set<UInt8> = [0xC0]
    guard let raw = Data(hex: q["fvpl_hex"] as? String ?? ""), raw.count == VaultLock.tagLength else { check(false, "vault V2: the vector is there"); return }
    guard let lock = try? VaultLock(fvpl: raw, levels: testLevel) else { check(false, "vault V2: the lock reads"); return }
    check(lock.tagged && lock.version == "V2" && lock.level == 64 && lock.levelByte == 0xC0 && lock.n == 113 && lock.h == 8, "vault V2: the level byte, 113 entries, eight positions")
    check(lock.index == UInt32(q["lock_number"] as? Int ?? -1), "vault V2: the number")
    check(lock.script.hex == q["script_hex"] as? String && lock.script.count == 2686, "vault V2: the script is rebuilt byte for byte")
    check(lock.program.hex == q["program_hex"] as? String, "vault V2: the program")
    check(lock.codes == q["script_code_offsets"] as? [Int] ?? [] && lock.codes.count == 9, "vault V2: where each script code starts")
    check((try? VaultLock(fvpl: raw)) == nil && (try? VaultLock(fvpl: raw, levels: [64, 80, 88])) == nil, "vault V2: not taken where only V1 levels are")
    var cut = [UInt8](raw); cut[5] = 64
    check((try? VaultLock(fvpl: Data(cut), levels: [64])) == nil, "vault V2: its bytes with a V1 level byte are refused")
    cut = [UInt8](raw); cut[200] ^= 1
    check((try? VaultLock(fvpl: Data(cut), levels: testLevel)) == nil, "vault V2: a changed commitment is refused")
    let tries80: Double = VaultLock.expectedTries(level: 80, tagged: true), tries88: Double = VaultLock.expectedTries(level: 88, tagged: true)
    check(abs(tries80 / pow(2.0, 27.46) - 1) < 0.001 && abs(tries88 / tries80 - 256) < 0.001, "vault V2: the expected tries at 80 and 88")
    check(abs(VaultLock.expectedTries(level: 80) / tries80 - pow(2.0, 4.33)) < 0.01, "vault V2: about 20 times fewer tries than V1")

    guard let f = q["funding"] as? [String: Any], let prev = Data(hex: f["txid_internal_hex"] as? String ?? ""),
          let outs = q["outputs"] as? [[String: Any]] else { check(false, "vault V2 spend: the vector is there"); return }
    let outputs = outs.map { TxOut(value: UInt64($0["value"] as? Int ?? 0), script: Data(hex: $0["spk_hex"] as? String ?? "") ?? Data()) }
    guard var sp = VaultSpend(lock: lock, prev: prev, vout: UInt32(f["vout"] as? Int ?? 0), amount: UInt64(f["amount"] as? Int ?? 0), outputs: outputs) else { check(false, "vault V2 spend: it is made"); return }
    let want = (q["solution"] as? [[String: Int]] ?? []).map { VaultSpend.Pick(entry: $0["entry"] ?? -1, sign: $0["sign"] ?? 0) }
    let wantTags = q["tags"] as? [Int] ?? []
    let entries = want.map { $0.entry }
    let found = sp.search(sequence: 1, limit: 120_000)
    check(found?.tries == q["search_tries"] as? Int, "vault V2 spend: the search stops at the vector's try (\(found?.tries ?? -1))")
    check(sp.sequence == UInt32(q["sequence"] as? Int ?? 0) && sp.locktime == UInt32(q["locktime"] as? Int ?? 0), "vault V2 spend: sequence and locktime")
    check(found?.picks == want && want.count == 8, "vault V2 spend: the eight picks")
    check(sp.digests().map { $0.hex } == q["digests_hex"] as? [String] ?? [], "vault V2 spend: all nine digests")
    // The tags: found from the entries alone, the numbers they give, and exactly one arrangement left.
    check(VaultTags.solve(entries) == wantTags && wantTags.count == 3, "vault V2 spend: the three tags' entries")
    check(VaultTags.run(entries, wantTags) != nil && VaultTags.arrangements(entries, wantTags) == 1, "vault V2 spend: the tags fit and one arrangement is left")
    var wrongTags = wantTags
    if wrongTags.count == 3 { wrongTags[0] = (0..<113).first { !wantTags.contains($0) && !entries.contains($0) } ?? 0 }
    check(VaultTags.run(entries, wrongTags) == nil, "vault V2 spend: another entry as a tag does not fit")
    check(sp.request(want).hex == q["fvps_v1_hex"] as? String, "vault V2 spend: the v1 request, the tags after the positions")
    check(Hash.sha256(sp.request(want)).hex == q["record_sha256_hex"] as? String, "vault V2 spend: the KEY's never-twice record")
    let deposit = Data(hex: f["tx_hex"] as? String ?? "") ?? Data()
    let v2 = try? sp.request(want, deposit: deposit)
    check(v2?.hex == q["fvps_hex"] as? String && sp.isTimely, "vault V2 spend: the request with its deposit (FVPS v2)")
    guard let answer = Data(hex: q["fvpw_hex"] as? String ?? ""), let items = try? VaultSpend.items(answer: answer) else { check(false, "vault V2 spend: the answer reads"); return }
    check(items.count == 44 && (items + [lock.script]).map { $0.hex } == q["witness_hex"] as? [String] ?? [], "vault V2 spend: the witness, 44 items and the script")
    check(sp.transaction(items: items).hex == q["tx_hex"] as? String, "vault V2 spend: the transaction, byte for byte")
    let kept = v2.flatMap { VaultSpend.read(lock: lock, request: $0) }
    check(kept?.spend.request(want) == sp.request(want) && kept?.picks == want && kept?.deposit == deposit, "vault V2 spend: a kept request reads back the same")
    if let v2 {
        var bad = [UInt8](v2); bad[bad.count - deposit.count - 2 - 3] ^= 1          // the first tag's entry
        check(VaultSpend.read(lock: lock, request: Data(bad)) == nil, "vault V2 spend: a kept request with another tag is not taken")
    }
    let txBytes: Int = Data(hex: q["tx_hex"] as? String ?? "")?.count ?? 0
    let baseBytes: Int = 4 + 1 + 41 + 1 + outputs.reduce(0) { $0 + 9 + $1.script.count } + 4
    let real = (3 * baseBytes + txBytes + 3) / 4, guess = VaultSpend.vsize(lock: lock, outputs: outputs)
    check(guess >= real && guess - real <= 2, "vault V2 spend: the size for the fee (\(guess) for \(real))")
    // The kernel's sieve is the same sums over a longer table: the vector's locktime comes through.
    let kernel2 = sp.kernel
    check(kernel2.passes(sp.locktime) && sp.passesExactly(sp.locktime) && kernel2.tableHi.count > 158, "vault V2 kernel: the vector's locktime comes through (\(kernel2.tableHi.count) table rows)")
    var problem: VaultSpend.Problem?
    func run(_ a: Data, _ s: [VaultSpend.Pick]) -> Data? { problem = nil; do { return try sp.checked(answer: a, solution: s) } catch { problem = error as? VaultSpend.Problem; return nil } }
    check(run(answer, want)?.hex == q["tx_hex"] as? String, "vault V2 spend: every check passes on the KEY's answer (\(String(describing: problem)))")
    // Each kind of wrong answer is caught. "FVPW" 1 count, the co-signature (its length byte first), then the three tags (32 each).
    let a = [UInt8](answer)
    let tag0 = 6 + 1 + Int(a[6]) + 1                       // the first byte of group A's tag
    var b = a; b[6 + 1 + 40] ^= 1
    check(run(Data(b), want) == nil && problem == .cosignature, "vault V2 spend: a changed co-signature is refused")
    b = a; b[tag0 + 5] ^= 1
    check(run(Data(b), want) == nil && problem == .tag(0), "vault V2 spend: a changed tag is refused")
    b = a; b[tag0 + 2 * 33 + 5] ^= 1
    check(run(Data(b), want) == nil && problem == .tag(2), "vault V2 spend: a changed third tag is refused")
    let t7 = tag0 + 3 * 33                                 // position 7's T: its bytes start here (after its length byte, at t7 - 1)
    b = a; b[t7 + 30] ^= 1
    check(run(Data(b), want) == nil && problem == .signature(7), "vault V2 spend: a changed T is refused")
    check(run(answer.dropLast(), want) == nil && problem == .shape, "vault V2 spend: a short answer is refused")
    var other = want; other.swapAt(0, 1)
    check(run(answer, other) == nil, "vault V2 spend: the answer does not pass for other picks")
    var moved = sp; moved.locktime += 1
    check((try? moved.checked(answer: answer, solution: want)) == nil, "vault V2 spend: the answer does not pass for another transaction")
    // Search on another computer: the job reads back, the answer is 33 bytes with no tags, and the request made
    // from it is the vector's.
    guard let fresh = VaultSpend(lock: lock, prev: prev, vout: sp.vout, amount: sp.amount, outputs: outputs) else { check(false, "vault V2 job: the spend is made"); return }
    let job = fresh.job()
    let back = VaultSpend.read(job: job, levels: testLevel)
    check(job.prefix(4) == Data("FVSJ".utf8) && back?.lock.serialized == raw && back?.prev == prev, "vault V2 job: the search job reads back (\(job.count) bytes)")
    check(VaultSpend.read(job: job) == nil, "vault V2 job: not read where only a KEY's V1 levels are taken")
    var theirs = back ?? fresh; theirs.sequence = sp.sequence; theirs.locktime = sp.locktime
    let reply = theirs.searchAnswer(want)
    check(reply.count == 33, "vault V2 job: the answer is 33 bytes")
    let took = try? fresh.taking(searchAnswer: reply)
    let tookNonce: Bool = took?.spend.sequence == sp.sequence && took?.spend.locktime == sp.locktime
    check(took?.picks == want && tookNonce, "vault V2 job: the phone's check takes the computer's answer")
    var made: Data?
    if let t = took { made = try? t.spend.request(t.picks, deposit: deposit) }
    check(made != nil && made?.hex == (q["fvps_hex"] as? String), "vault V2 job: the request made from it is the vector's FVPS v2 byte for byte")
    var r = [UInt8](reply); r[17] = UInt8((Int(r[17]) + 1) % 113)
    var got: VaultSpend.Problem?
    do { _ = try fresh.taking(searchAnswer: Data(r)) } catch { got = error as? VaultSpend.Problem }
    check(got == .otherPicks, "vault V2 job: a changed pick is refused (\(String(describing: got)))")
    r = [UInt8](reply); r.append(0); r.append(0)
    got = nil
    do { _ = try fresh.taking(searchAnswer: Data(r)) } catch { got = error as? VaultSpend.Problem }
    check(got == .notASearchAnswer, "vault V2 job: a V1-sized answer is refused (\(String(describing: got)))")
}
vaultTagChecks()
vaultLinkChecks()
browserLinkChecks()
browserPagesChecks()
keyMenuChecks()

func addressWallet() -> Descriptor? { (try? AddressSet(fvab: batch(single, 0))).map { Descriptor(addresses: $0) } }

func addressOnlyChecks(_ sp: Spend) async -> Spend? {
    let b0 = batch(single, 0)
    check(single.keys[0].fingerprint.hex == "73c5da0a" && b0.count == 2427 && Hash.sha256(b0).hex == "7a113e0de00f3428cda2032a017701fdc6d0bac807eae0addf494fb80c7a9eb5", "address-only: batch 0 is the KEY's test vector, byte for byte")
    guard var set = try? AddressSet(fvab: b0), let aw = addressWallet() else { check(false, "address-only: the batch reads"); return nil }
    check(set.receive.count == 100 && set.change.count == 20 && set.fingerprint.hex == "73c5da0a", "address-only: 100 receive and 20 change addresses")
    check(aw.address(change: false, index: 0) == "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu" && aw.address(change: false, index: 100) == nil, "address-only: receive 1 is BIP-84's published address; nothing past the batch")
    check((0..<100).allSatisfy { aw.scriptPubKey(change: false, index: UInt32($0)) == single.scriptPubKey(change: false, index: UInt32($0)) } && aw.derived(change: false, index: 0) == nil && aw.keys.isEmpty, "address-only: the same addresses as the xpub wallet, with no key in it")
    check(set.serialized == b0 && Descriptor(parse: aw.textWithChecksum) == aw && aw.isAddressOnly && !aw.isMultisig, "address-only: kept and read back the same")
    func refused(_ d: Data) -> AddressSet.Problem? { do { _ = try AddressSet(fvab: d); return nil } catch { return error as? AddressSet.Problem } }
    var bad = b0; bad[0] = 0x58
    var v2 = b0; v2[4] = 2
    var net = b0; net[5] = 1
    var scr = b0; scr[6] = 2
    check(refused(bad) == .notABatch && refused(v2) == .version && refused(net) == .network && refused(scr) == .script, "address-only: a wrong magic, version, network or script is refused")
    check(refused(b0.dropLast()) == .cutShort && refused(b0 + Data([0])) == .bytesLeftOver && refused(Data()) == .notABatch, "address-only: a batch cut short, or with bytes left over, is refused")
    // A later batch adds numbers; the same number with another address refuses the whole batch
    check(set.nextBatch == 1 && set.unused(change: false, from: 85) == 15 && set.unused(change: true, from: 18) == 2, "address-only: what is left, and which batch to fetch next")
    if let b1 = try? AddressSet(fvab: batch(single, 1)) { try? set.merge(b1) }
    check(set.receive.count == 200 && set.change.count == 40 && set.nextBatch == 2 && set.receive[150] != nil, "address-only: batch 1 adds the next hundred")
    check((try? AddressSet(fvab: set.serialized)) == set && set.serialized.count == 13 + 2 * 7 + 240 * 20, "address-only: two batches are kept as two runs")
    var twisted = b0; twisted[20 + 5 * 20] ^= 1
    let before = set
    var threw: AddressSet.Problem?
    if let t = try? AddressSet(fvab: twisted) { do { try set.merge(t) } catch { threw = error as? AddressSet.Problem } }
    check(threw == .conflict(change: false, index: 5) && set == before, "address-only: a batch that changes an address is refused whole")
    var stranger = b0; stranger[8] ^= 1
    var threw2: AddressSet.Problem?
    if let t = try? AddressSet(fvab: stranger) { do { try set.merge(t) } catch { threw2 = error as? AddressSet.Problem } }
    check(threw2 == .otherKey && set == before, "address-only: another KEY's batch is refused")

    // The same payment as the xpub wallet's: the same transaction, pointed at by hints instead of public keys
    guard let ap = try? Spend.make(wallet: aw, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3) else { check(false, "address-only: making the payment"); return nil }
    check(ap.psbt.tx == sp.psbt.tx && ap.fee == sp.fee, "address-only: the payment is the same transaction as the xpub wallet's")
    check(PSBT.hintKey.hex == "fc07464156494c4c4101" && ap.psbt.inputs.allSatisfy { $0.derivations.isEmpty && $0.witnessUtxo != nil && $0.previousTx != nil }, "address-only: no public key leaves the phone in the PSBT")
    check(ap.psbt.inputs[0].hint?.hex == "73c5da0a" + "00000000" + "00000000" && ap.psbt.inputs[1].hint?.hex == "73c5da0a" + "00000000" + "02000000", "address-only: each input points the KEY at its address")
    check(ap.psbt.outputs.last?.hint?.hex == "73c5da0a" + "01000000" + "03000000" && ap.psbt.outputs.first?.hint == nil && ap.psbt.outputs.last?.derivations.isEmpty == true, "address-only: the change output points at change address 4, the payment at nothing")
    check(PSBT(ap.psbt.serialized) == ap.psbt && PSBT(ap.psbt.serialized)?.inputs[1].hint == ap.psbt.inputs[1].hint, "address-only: the PSBT reads back with its hints")
    var twice = ap.psbt; twice.inputs[0].hint = PSBT.hintValue(fingerprint: Data([1, 2, 3, 4]), change: true, index: 9)
    check(twice.inputs[0].hint?.hex == "01020304" + "01000000" + "09000000" && twice.serialized.count == ap.psbt.serialized.count, "address-only: setting a hint again replaces it, never adds a second")
    func problem(_ f: () throws -> Spend) -> SpendProblem? { do { _ = try f(); return nil } catch { return error as? SpendProblem } }
    check(problem { try Spend.make(wallet: aw, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 20) } == .needAddresses, "address-only: no change address left is said plainly")
    let all = try? Spend.make(wallet: aw, coins: coinsSingle, payments: [.init(address: payTo, amount: 0)], feeRate: 5, changeIndex: 20, sendAll: true)
    check(all?.changeValue == 0 && all?.psbt.tx.outputs.count == 1 && all?.psbt.outputs[0].hint == nil, "address-only: everything can still be sent with no change address left")

    // Read from the server: every address held, and none past them
    let server = FakeServer()
    server.txs[fundId[0]] = (fund[0], 800_000); server.txs[fundId[1]] = (fund[1], 800_001)
    var data = WalletData()
    try? await WalletSync.sync(aw, &data, server, now: 1)
    let view = WalletView(aw, data)
    check(view.balance == 240_000 && view.coins.count == 2 && view.nextReceive == 3 && view.nextChange == 0, "address-only: balance and coins from the server")
    check(server.calls.filter { $0 == "blockchain.scripthash.get_history" }.count == 100 + 20, "address-only: the scan asks about every address held (firmware issue #119) and no others")
    var few = AddressSet(fingerprint: set.fingerprint)
    for i in 0..<10 { few.receive[UInt32(i)] = set.receive[UInt32(i)] }
    let quiet = FakeServer(); quiet.txs[fundId[0]] = (fund[0], 800_000); quiet.txs[fundId[1]] = (fund[1], 800_001)
    var fd = WalletData()
    var ok = true
    do { try await WalletSync.sync(Descriptor(addresses: few), &fd, quiet, now: 1) } catch { ok = false }
    check(ok && quiet.calls.filter { $0 == "blockchain.scripthash.get_history" }.count == 10 && fd.receiveUsed == 3, "address-only: with ten addresses held, ten are asked about")
    return ap
}

guard var (sp, mp) = makeSpends() else { exit(1) }
if args[3] == "emit" {
    units()
    let done = DispatchSemaphore(value: 0)
    let spCopy = sp
    Task { await syncChecks(spCopy); done.signal() }
    done.wait()
    spendChecks(sp, mp)
    let addrDone = DispatchSemaphore(value: 0)
    let liveDone = DispatchSemaphore(value: 0)
    Task { await liveChecks(); await heldChecks(); liveDone.signal() }
    liveDone.wait()
    Task { if let ap = await addressOnlyChecks(spCopy) { write("addr.psbt", ap.psbt.base64) }; addrDone.signal() }
    addrDone.wait()
    write("single.psbt", sp.psbt.base64)
    write("multi.psbt", mp.psbt.base64)
} else {
    // The signers have answered (Tools/sign.py).
    guard let signed = PSBT(base64: read("single.signed")), let m1 = PSBT(base64: read("multi.signed1")), let m2 = PSBT(base64: read("multi.signed2")) else { print("FAIL: the signed PSBTs do not parse"); exit(1) }
    check(!sp.psbt.isFullySigned && sp.psbt.finalized() == nil, "nothing to broadcast before signing")
    // The address-only wallet's payment, signed at the hinted addresses (Tools/sign.py, as the KEY does)
    if let aw = addressWallet(), var ap = (try? Spend.make(wallet: aw, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3))?.psbt, let asigned = PSBT(base64: read("addr.signed")) {
        check((try? ap.merge(asigned)) == 2 && ap.isFullySigned, "address-only: the signatures verify and their keys are the addresses' own")
        check(ap.finalized()?.serialized().hex == read("addr.tx") && ap.finalized()?.serialized().hex == read("single.tx"), "address-only: the finished transaction is embit's, and the xpub wallet's")
        // A signature that verifies, but under a key that is not this address's, is refused
        var swapped = asigned
        if swapped.inputs.count == 2, let a = swapped.inputs[0].partialSigs.first, let b = swapped.inputs[1].partialSigs.first { swapped.inputs[0].partialSigs = [b]; swapped.inputs[1].partialSigs = [a] }
        var fresh2 = (try? Spend.make(wallet: aw, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3))!.psbt
        check((try? fresh2.merge(swapped)) == nil && fresh2.inputs.allSatisfy { $0.partialSigs.isEmpty }, "address-only: a signature under another address's key is refused and nothing is taken")
    } else { check(false, "address-only: the signed PSBT does not parse") }
    check((try? sp.psbt.merge(signed)) == 2 && sp.psbt.isFullySigned, "the signer's two signatures verify and are taken")
    check(sp.psbt.finalized()?.serialized().hex == read("single.tx"), "the finished single-sig transaction is byte for byte embit's")
    check(sp.psbt.finalized().map { $0.vsize <= sp.vsize && sp.vsize - $0.vsize <= 4 } == true, "the size estimate was right to a few bytes")
    // Multisig: one signature is not enough; the second finishes it; order does not matter
    check((try? mp.psbt.merge(m1)) == 1 && !mp.psbt.isFullySigned && mp.psbt.signatureCount(0).have == 1 && mp.psbt.signatureCount(0).need == 2, "multisig: one of two signatures in")
    check((try? mp.psbt.merge(m1)) == 0, "the same signature again adds nothing")
    check((try? mp.psbt.merge(m2)) == 1 && mp.psbt.isFullySigned, "multisig: the second signer completes it")
    check(mp.psbt.finalized()?.serialized().hex == read("multi.tx"), "the finished multisig transaction is byte for byte embit's")
    check(mp.psbt.finalized().map { $0.vsize <= mp.vsize && mp.vsize - $0.vsize <= 6 } == true, "the multisig size estimate was right to a few bytes")
    // A signer that answers for another transaction, or with a broken signature, is refused whole
    var other = (try? Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 199_000)], feeRate: 5, changeIndex: 3))!.psbt
    check((try? other.merge(signed)) == nil, "signatures for a different transaction are refused")
    var fresh = (try? Spend.make(wallet: single, coins: coinsSingle, payments: [.init(address: payTo, amount: 200_000)], feeRate: 5, changeIndex: 3))!.psbt
    var broken = signed
    if !broken.inputs[0].partialSigs.isEmpty { var sig = broken.inputs[0].partialSigs[0].sig; sig[10] ^= 1; broken.inputs[0].partialSigs[0].sig = sig }
    check((try? fresh.merge(broken)) == nil && fresh.inputs.allSatisfy { $0.partialSigs.isEmpty }, "a damaged signature is refused and nothing is taken")
    // The KEY finalizes single-sig on the device: its answer holds only the final witnesses
    var keyStyle = PSBT(tx: signed.tx)
    for k in 0..<signed.inputs.count { if let ps = signed.inputs[k].partialSigs.first { keyStyle.inputs[k].finalWitness = [ps.sig, ps.pub] } }
    check((try? fresh.merge(keyStyle)) == 2 && fresh.finalized()?.serialized().hex == read("single.tx"), "the KEY's own answer (final witnesses only) finishes the same transaction")
}
print("\(passed) passed, \(failures) failed (\(args[3]))")
exit(failures == 0 ? 0 : 1)
