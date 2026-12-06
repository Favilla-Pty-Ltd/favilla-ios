// Spend.swift - making a payment: which coins to spend, what it costs, and the
// PSBT for the signer. Coins are chosen by the owner (coin control) or by the
// wallet (largest first, as few inputs as possible: the KEY takes 8 at most).
import Foundation

/// A coin the wallet can spend.
public struct Coin: Equatable {
    public var txid: String            // as people read it
    public var vout: UInt32
    public var value: UInt64
    public var change: Bool
    public var index: UInt32
    public var height: Int             // 0 while unconfirmed
    public var previousTx: Data?       // the whole transaction that made it, when the wallet has it
    /// The coin sits on an address the wallet has already spent from, so the
    /// public key behind it (every cosigner's, in a multisig) is on the chain.
    /// Set by WalletView; a hand-made coin is not marked.
    public var exposed = false
    public init(txid: String, vout: UInt32, value: UInt64, change: Bool, index: UInt32, height: Int = 0, previousTx: Data? = nil) {
        self.txid = txid; self.vout = vout; self.value = value; self.change = change; self.index = index; self.height = height; self.previousTx = previousTx
    }
    public var id: String { "\(txid):\(vout)" }
}

public enum SpendProblem: Error, Equatable {
    case badAddress, nothingToSend, dust, notEnough(short: UInt64), tooManyInputs, tooManyOutputs, feeTooHigh
    /// An address-only wallet has no unused change address left on this phone.
    case needAddresses
    /// A replacement must pay a higher rate than the transaction it replaces (and at least 1 sat/vB more in all).
    case bumpTooLow(atLeast: Int)
    public var text: String {
        switch self {
        case .badAddress: return "That isn't a Bitcoin address this wallet can pay."
        case .nothingToSend: return "Enter an amount."
        case .dust: return "That amount is too small to send (under 546 sats)."
        case .notEnough(let s): return "Not enough in the chosen coins: \(s) sats short with the fee."
        case .tooManyInputs: return "This payment needs more than 8 coins, and the KEY signs 8 at most. Send a smaller amount first, or pick larger coins."
        case .tooManyOutputs: return "The KEY signs 8 outputs at most."
        case .feeTooHigh: return "The fee would be more than a tenth of the payment. Lower the fee rate, or tick the box to allow it."
        case .bumpTooLow(let r): return "A replacement has to pay more than the one it replaces. Choose \(r) sat/vB or more."
        case .needAddresses: return "This iPhone has no unused change address left for this wallet. Fetch the next batch of addresses from the KEY, then send again."
        }
    }
}

public struct Spend {
    public struct Payment: Equatable { public var address: String; public var amount: UInt64; public init(address: String, amount: UInt64) { self.address = address; self.amount = amount } }

    public var psbt: PSBT
    public var fee: UInt64
    public var vsize: Int
    public var inputs: [Coin]
    public var changeValue: UInt64        // 0 when there is no change output
    public var changeIndex: UInt32?

    public static let dust: UInt64 = 546

    /// Virtual size of one input and one output of this wallet, and of a payment output, for the fee.
    static func inputVsize(_ d: Descriptor) -> Double {
        switch d.kind {
        case .wpkh, .addressOnly: return 68
        case .vault: return 1020          // the openings and the script; a vault is spent by its own flow, not this one
        case .wshSortedMulti(let m):
            // 41 non-witness bytes; witness: count, empty, m signatures (73 each), the script (1 + 34n + 2 with its length prefix)
            let n = d.keys.count
            let witness = 1 + 1 + m * 73 + (3 + 34 * n + 3)
            return 41 + Double(witness) / 4
        }
    }
    static func outputVsize(_ script: Data) -> Double { Double(8 + 1 + script.count) }

    /// Build the payment. `coins` are the ones allowed (all of the wallet's, or the owner's pick);
    /// with `sendAll` every one of them is spent and the amount is what is left after the fee.
    public static func make(wallet d: Descriptor, coins: [Coin], payments: [Payment], feeRate: Double, changeIndex: UInt32,
                            sendAll: Bool = false, allowHighFee: Bool = false, includePreviousTx: Bool = true) throws -> Spend {
        guard !payments.isEmpty, !d.isVault else { throw SpendProblem.nothingToSend }      // a vault is not spent with a PSBT
        var outs = [TxOut]()
        for p in payments {
            guard let spk = Script.scriptPubKey(address: p.address, d.network) else { throw SpendProblem.badAddress }
            outs.append(TxOut(value: p.amount, script: spk))
        }
        // With everything sent there is no change, so a wallet that has run out of change addresses can still do that.
        guard let changeScript = d.scriptPubKey(change: true, index: changeIndex) ?? (sendAll ? Data(count: 22) : nil) else {
            throw d.isAddressOnly ? SpendProblem.needAddresses : SpendProblem.badAddress
        }
        let rate = max(1, feeRate)
        let base = 10.5 + outs.reduce(0.0) { $0 + outputVsize($1.script) }
        let inV = inputVsize(d), chV = outputVsize(changeScript)
        func fee(_ n: Int, change: Bool) -> UInt64 { UInt64((rate * (base + Double(n) * inV + (change ? chV : 0))).rounded(.up)) }

        var chosen = [Coin](), change: UInt64 = 0
        if sendAll {
            chosen = coins
            guard !chosen.isEmpty else { throw SpendProblem.notEnough(short: 0) }
            guard chosen.count <= PSBT.limitInputs else { throw SpendProblem.tooManyInputs }
            let total = chosen.reduce(UInt64(0)) { $0 + $1.value }, f = fee(chosen.count, change: false)
            let others = outs.dropLast().reduce(UInt64(0)) { $0 + $1.value }
            guard total > f + others + dust else { throw SpendProblem.notEnough(short: f + others + dust - total) }
            outs[outs.count - 1].value = total - f - others
        } else {
            guard outs.allSatisfy({ $0.value > 0 }) else { throw SpendProblem.nothingToSend }
            guard outs.allSatisfy({ $0.value >= dust }) else { throw SpendProblem.dust }
            let target = outs.reduce(UInt64(0)) { $0 + $1.value }
            var total: UInt64 = 0, done = false
            // Confirmed coins first, largest first: the fewest inputs.
            for c in coins.sorted(by: { ($0.height > 0 ? 1 : 0, $0.value) > ($1.height > 0 ? 1 : 0, $1.value) }) {
                chosen.append(c); total += c.value
                let withChange = fee(chosen.count, change: true), without = fee(chosen.count, change: false)
                if total >= target + withChange + dust { change = total - target - withChange; done = true; break }
                if total >= target + without { change = 0; done = true; break }     // the little left over goes to the fee
            }
            if !done {
                let need = target + fee(max(1, chosen.count), change: false)
                throw SpendProblem.notEnough(short: need > total ? need - total : 0)
            }
            guard chosen.count <= PSBT.limitInputs else { throw SpendProblem.tooManyInputs }
        }
        if change > 0 { outs.append(TxOut(value: change, script: changeScript)) }
        guard outs.count <= PSBT.limitOutputs else { throw SpendProblem.tooManyOutputs }

        // Inputs in a fixed order (BIP-69 style) so the same payment always makes the same transaction.
        chosen.sort { ($0.txid, $0.vout) < ($1.txid, $1.vout) }
        let p = try assemble(wallet: d, inputs: chosen, outputs: outs, changeAt: change > 0 ? outs.count - 1 : nil, changeIndex: changeIndex, includePreviousTx: includePreviousTx)
        let totalIn = chosen.reduce(UInt64(0)) { $0 + $1.value }, totalOut = outs.reduce(UInt64(0)) { $0 + $1.value }
        let paid = totalIn - totalOut
        let sent = totalOut - change
        if !allowHighFee && paid > sent / 10 && paid > 2000 { throw SpendProblem.feeTooHigh }
        let vsize = Int((base + Double(chosen.count) * inV + (change > 0 ? chV : 0)).rounded(.up))
        return Spend(psbt: p, fee: paid, vsize: vsize, inputs: chosen, changeValue: change, changeIndex: change > 0 ? changeIndex : nil)
    }

    /// The PSBT for these inputs, in this order, and these outputs: what the KEY needs to know each input and the
    /// change as its own (the script, the keys' paths, or for an address-only wallet the KEY's hint).
    static func assemble(wallet d: Descriptor, inputs chosen: [Coin], outputs outs: [TxOut], changeAt: Int?, changeIndex: UInt32, includePreviousTx: Bool) throws -> PSBT {
        var tx = BitcoinTx()
        for c in chosen {
            guard let id = Data(hex: c.txid), id.count == 32 else { throw SpendProblem.badAddress }
            tx.inputs.append(TxIn(prevTxid: Data(id.reversed()), vout: c.vout))
        }
        tx.outputs = outs
        var p = PSBT(tx: tx)
        func derivations(_ change: Bool, _ index: UInt32) -> [PSBT.Derivation] {
            (d.derived(change: change, index: index) ?? []).map { PSBT.Derivation(pub: $0.pub, fingerprint: $0.from.fingerprint, path: $0.from.path + [change ? 1 : 0, index]) }
        }
        for (k, c) in chosen.enumerated() {
            guard let spk = d.scriptPubKey(change: c.change, index: c.index) else { throw SpendProblem.badAddress }
            p.inputs[k].witnessUtxo = TxOut(value: c.value, script: spk)
            p.inputs[k].witnessScript = d.witnessScript(change: c.change, index: c.index)
            p.inputs[k].derivations = derivations(c.change, c.index)
            // No public key to key a derivation with: the KEY is pointed at the address instead, and derives it itself.
            if d.isAddressOnly { p.inputs[k].hint = PSBT.hintValue(fingerprint: d.fingerprint, change: c.change, index: c.index) }
            if includePreviousTx { p.inputs[k].previousTx = c.previousTx }
        }
        if let at = changeAt {
            p.outputs[at].witnessScript = d.witnessScript(change: true, index: changeIndex)
            p.outputs[at].derivations = derivations(true, changeIndex)
            if d.isAddressOnly { p.outputs[at].hint = PSBT.hintValue(fingerprint: d.fingerprint, change: true, index: changeIndex) }
        }
        return p
    }

    // MARK: Bump fee (replace-by-fee, firmware issue #117)

    /// One of the wallet's own payments still waiting for a block, as a replacement needs to know it.
    public struct Stuck: Equatable {
        public var txid: String
        public var tx: BitcoinTx
        public var inputs: [Coin]           // in the transaction's order
        public var changeAt: Int?           // which output is the wallet's change, if any
        public var changeIndex: UInt32?
        public var fee: UInt64
        public var vsize: Int
        public var rate: Double { Double(fee) / Double(max(1, vsize)) }
    }

    /// The waiting payment `txid`, if it can be replaced: not in a block, every input the wallet's own, replacement
    /// signalled (BIP-125), and nothing of the wallet's spending its outputs yet. Nil otherwise.
    public static func stuck(wallet d: Descriptor, data: WalletData, txid: String) -> Stuck? {
        guard !d.isVault, let st = data.txs[txid], st.height == 0, let raw = Data(hex: st.raw), let tx = BitcoinTx(raw), !tx.inputs.isEmpty,
              tx.inputs.contains(where: { $0.sequence < 0xFFFF_FFFE }) else { return nil }
        var mine = [Data: (Bool, UInt32)]()
        for change in [false, true] {
            let n = (change ? data.changeUsed : data.receiveUsed) + WalletSync.gap
            for i in 0..<n { if let s = d.scriptPubKey(change: change, index: UInt32(i)) { mine[s] = (change, UInt32(i)) } }
        }
        var coins = [Coin](), total: UInt64 = 0
        for i in tx.inputs {
            guard let prev = data.txs[i.prevTxidHex], let praw = Data(hex: prev.raw), let ptx = BitcoinTx(praw), Int(i.vout) < ptx.outputs.count,
                  let (change, index) = mine[ptx.outputs[Int(i.vout)].script] else { return nil }
            let v = ptx.outputs[Int(i.vout)].value
            coins.append(Coin(txid: i.prevTxidHex, vout: i.vout, value: v, change: change, index: index, height: prev.height, previousTx: praw))
            total += v
        }
        // A payment of the wallet's that already spends one of these outputs would be thrown out with it.
        for (id, other) in data.txs where id != txid {
            if let o = Data(hex: other.raw).flatMap({ BitcoinTx($0) }), o.inputs.contains(where: { $0.prevTxidHex == txid }) { return nil }
        }
        let out = tx.outputs.reduce(UInt64(0)) { $0 + $1.value }
        guard total >= out else { return nil }
        var changeAt: Int?, changeIndex: UInt32?
        for (n, o) in tx.outputs.enumerated() { if let (change, index) = mine[o.script], change { changeAt = n; changeIndex = index } }
        return Stuck(txid: txid, tx: tx, inputs: coins, changeAt: changeAt, changeIndex: changeIndex, fee: total - out, vsize: tx.vsize)
    }

    /// The replacement for a waiting payment at a higher rate: the same inputs and the same payments, the extra
    /// fee taken from the change. If the change would fall under dust it goes to the fee; if it cannot cover the
    /// fee, confirmed coins from `spare` are added (and change made at `newChangeIndex` if there was none).
    /// BIP-125: the new rate is above the old, and the new fee is at least the old fee plus 1 sat/vB of the new size.
    public static func bump(wallet d: Descriptor, _ s: Stuck, spare: [Coin], feeRate: Double, newChangeIndex: UInt32?, includePreviousTx: Bool = true) throws -> (spend: Spend, droppedChange: Bool, added: Int) {
        let floor = Int(s.rate.rounded(.down)) + 1
        guard feeRate > s.rate, feeRate >= 1 else { throw SpendProblem.bumpTooLow(atLeast: max(1, floor)) }
        var payments = [TxOut]()
        for (n, o) in s.tx.outputs.enumerated() where n != s.changeAt { payments.append(o) }
        let target = payments.reduce(UInt64(0)) { $0 + $1.value }
        let changeIndex = s.changeIndex ?? newChangeIndex
        let changeScript = changeIndex.flatMap { d.scriptPubKey(change: true, index: $0) }
        let base = 10.5 + payments.reduce(0.0) { $0 + outputVsize($1.script) }
        let inV = inputVsize(d), chV = changeScript.map { outputVsize($0) } ?? 0
        /// The size with n inputs, and the least fee BIP-125 and the asked rate allow for it.
        func need(_ n: Int, change: Bool) -> (size: Int, fee: UInt64) {
            let size = Int((base + Double(n) * inV + (change ? chV : 0)).rounded(.up))
            return (size, max(UInt64((feeRate * Double(size)).rounded(.up)), s.fee + UInt64(size)))
        }
        var inputs = s.inputs, total = inputs.reduce(UInt64(0)) { $0 + $1.value }
        let used = Set(inputs.map { $0.id })
        var more = spare.filter { $0.height > 0 && !used.contains($0.id) }.sorted { $0.value > $1.value }
        var change: UInt64 = 0, size = 0
        while true {
            if changeScript != nil {
                let w = need(inputs.count, change: true)
                if total >= target + w.fee + dust { change = total - target - w.fee; size = w.size; break }
            }
            let wo = need(inputs.count, change: false)
            if total >= target + wo.fee { change = 0; size = wo.size; break }       // what is left over goes to the fee
            guard !more.isEmpty else { throw SpendProblem.notEnough(short: target + wo.fee - total) }
            let c = more.removeFirst()
            inputs.append(c); total += c.value
            guard inputs.count <= PSBT.limitInputs else { throw SpendProblem.tooManyInputs }
        }
        // The outputs in their old order, the change in its old place (or last, if it is new).
        var outs = [TxOut](), changeAt: Int?
        for (n, o) in s.tx.outputs.enumerated() {
            if n == s.changeAt { if change > 0, let cs = changeScript { changeAt = outs.count; outs.append(TxOut(value: change, script: cs)) } }
            else { outs.append(o) }
        }
        if change > 0, changeAt == nil, let cs = changeScript { changeAt = outs.count; outs.append(TxOut(value: change, script: cs)) }
        guard outs.count <= PSBT.limitOutputs else { throw SpendProblem.tooManyOutputs }
        let p = try assemble(wallet: d, inputs: inputs, outputs: outs, changeAt: changeAt, changeIndex: changeIndex ?? 0, includePreviousTx: includePreviousTx)
        let spend = Spend(psbt: p, fee: total - target - change, vsize: size, inputs: inputs, changeValue: change, changeIndex: change > 0 ? changeIndex : nil)
        return (spend, s.changeAt != nil && change == 0, inputs.count - s.inputs.count)
    }

    /// The KEY's reader takes 32 frames. If the PSBT with the previous transactions in it is too long for that,
    /// they are left out (the KEY then shows the amounts as claimed, not proven).
    public mutating func fitForQR(maxFragment: Int = 150, maxFrames: Int = 32) {
        if psbt.serialized.count + 8 <= maxFragment * maxFrames { return }
        for k in 0..<psbt.inputs.count { psbt.inputs[k].previousTx = nil }
    }
}
