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
    public var text: String {
        switch self {
        case .badAddress: return "That isn't a Bitcoin address this wallet can pay."
        case .nothingToSend: return "Enter an amount."
        case .dust: return "That amount is too small to send (under 546 sats)."
        case .notEnough(let s): return "Not enough in the chosen coins: \(s) sats short with the fee."
        case .tooManyInputs: return "This payment needs more than 8 coins, and the KEY signs 8 at most. Send a smaller amount first, or pick larger coins."
        case .tooManyOutputs: return "The KEY signs 8 outputs at most."
        case .feeTooHigh: return "The fee would be more than a tenth of the payment. Lower the fee rate, or tick the box to allow it."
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

        var tx = BitcoinTx()
        // Inputs in a fixed order (BIP-69 style) so the same payment always makes the same transaction.
        chosen.sort { ($0.txid, $0.vout) < ($1.txid, $1.vout) }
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
        if change > 0 {
            p.outputs[outs.count - 1].witnessScript = d.witnessScript(change: true, index: changeIndex)
            p.outputs[outs.count - 1].derivations = derivations(true, changeIndex)
            if d.isAddressOnly { p.outputs[outs.count - 1].hint = PSBT.hintValue(fingerprint: d.fingerprint, change: true, index: changeIndex) }
        }
        let totalIn = chosen.reduce(UInt64(0)) { $0 + $1.value }, totalOut = outs.reduce(UInt64(0)) { $0 + $1.value }
        let paid = totalIn - totalOut
        let sent = totalOut - change
        if !allowHighFee && paid > sent / 10 && paid > 2000 { throw SpendProblem.feeTooHigh }
        let vsize = Int((base + Double(chosen.count) * inV + (change > 0 ? chV : 0)).rounded(.up))
        return Spend(psbt: p, fee: paid, vsize: vsize, inputs: chosen, changeValue: change, changeIndex: change > 0 ? changeIndex : nil)
    }

    /// The KEY's reader takes 32 frames. If the PSBT with the previous transactions in it is too long for that,
    /// they are left out (the KEY then shows the amounts as claimed, not proven).
    public mutating func fitForQR(maxFragment: Int = 150, maxFrames: Int = 32) {
        if psbt.serialized.count + 8 <= maxFragment * maxFrames { return }
        for k in 0..<psbt.inputs.count { psbt.inputs[k].previousTx = nil }
    }
}
