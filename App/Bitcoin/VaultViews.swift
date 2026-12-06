// VaultViews.swift - spending a quantum-safe vault (6 Dec 2026, firmware issues #115 and #116 stage 3). A TEST.
//
// One coin in, one or two outputs out. The iPhone searches for a version of the payment the vault's secrets
// line up with (VaultSearch), shows the KEY the request as a QR code ("FVPS"), scans the KEY's openings
// ("FVPW"), proves every one of them against the lock and the exact payment (VaultSpend.checked), and only
// then offers to send it. The request is kept as soon as it is found: a vault opens once, so the same request
// is shown again and no other is searched for while it stands.
import SwiftUI

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
private func caps(_ s: String) -> some View { Text(s.uppercased()).font(Brand.label).tracking(2).foregroundStyle(Brand.grey) }
private func small(_ s: String) -> some View { Text(s).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
private func strong(_ s: String) -> some View { Text(s).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
private func link(_ s: String, _ go: @escaping () -> Void) -> some View { Button(s, action: go).font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
private func btc(_ sats: UInt64) -> String { String(format: "%.8f BTC", Double(sats) / 100_000_000) }

struct VaultSend: View {
    let wallet: BitcoinWallet
    let lock: VaultLock
    let view: WalletView
    var onSent: () -> Void
    @ObservedObject private var store = BitcoinStore.shared

    @State private var address = ""
    @State private var whole = true
    @State private var amount = Demo.mode == "btc-vault-send" ? "0.0006" : ""
    @State private var changeTo: UUID?
    @State private var rate = 1                     // index into the store's fee rates
    @State private var problem: String?
    @State private var searching = false
    @State private var tries: UInt64 = 0
    @State private var perSecond = 0.0
    @State private var found: String?
    @State private var scanning = false
    @State private var sending = false
    @State private var sentId: String?
    @State private var sureDiscard = false
    @State private var stop = StopFlag()

    final class StopFlag { private let lock = NSLock(); private var on = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set(_ v: Bool) { lock.lock(); on = v; lock.unlock() } }

    /// The other wallets here a payment or its change can go to (never a vault: its address takes one deposit).
    private var others: [BitcoinWallet] { store.wallets.filter { $0.id != wallet.id && $0.parsed?.isVault == false } }
    private func nextAddress(_ w: BitcoinWallet, change: Bool) -> String? {
        guard let d = w.parsed, let v = store.view(w) else { return nil }
        return d.address(change: change, index: change ? v.nextChange : v.nextReceive) ?? d.address(change: false, index: v.nextReceive)
    }

    var body: some View {
        if let id = sentId { sent(id) }
        else if let raw = wallet.vaultTx, let req = wallet.vaultRequest, let sp = VaultSpend(lock: lock, request: req) { ready(sp, raw) }
        else if let req = wallet.vaultRequest, let sp = VaultSpend(lock: lock, request: req) { show(sp, req) }
        else if searching { progress }
        else if view.coins.count == 1, let coin = view.coins.first { form(coin) }
        else if view.coins.isEmpty {
            Card { strong(view.rows.isEmpty ? "Nothing to spend yet" : "This vault has been opened"); small(view.rows.isEmpty ? "Pay into the vault first (Receive). It takes one deposit." : "Its coin has been spent. A vault opens once: do not pay into it again.") }
        } else {
            Card { strong("More than one coin is here"); small("The KEY opens a vault once, for one coin, so this build does not spend a vault holding several. Nothing has been lost; ask before doing anything with it.") }
        }
    }

    // MARK: The form

    private func outputs(_ coin: Coin) -> (outs: [TxOut], fee: UInt64)? {
        guard let pay = Script.scriptPubKey(address: address.trimmingCharacters(in: .whitespacesAndNewlines), .mainnet) else { return nil }
        let perVb = UInt64(max(1, store.rates[min(rate, store.rates.count - 1)]))
        if whole {
            let fee = perVb * UInt64(VaultSpend.vsize(lock: lock, outputs: [TxOut(value: 0, script: pay)]))
            guard coin.value > fee + Spend.dust else { return nil }
            return ([TxOut(value: coin.value - fee, script: pay)], fee)
        }
        guard let sats = Double(amount.replacingOccurrences(of: ",", with: ".")).map({ UInt64(($0 * 100_000_000).rounded()) }), sats >= Spend.dust,
              let to = others.first(where: { $0.id == changeTo }), let back = nextAddress(to, change: true).flatMap({ Script.scriptPubKey(address: $0, .mainnet) }) else { return nil }
        let fee = perVb * UInt64(VaultSpend.vsize(lock: lock, outputs: [TxOut(value: 0, script: pay), TxOut(value: 0, script: back)]))
        guard coin.value >= sats + fee + Spend.dust else { return nil }
        return ([TxOut(value: sats, script: pay), TxOut(value: coin.value - sats - fee, script: back)], fee)
    }

    @ViewBuilder private func form(_ coin: Coin) -> some View {
        let made = outputs(coin)
        Card {
            caps("From vault \(lock.index)")
            strong(btc(coin.value))
            if coin.height == 0 { small("Not in a block yet. Wait for it to confirm before spending.") }
        }
        Card {
            caps("Pay to")
            TextField("bc1q...", text: $address, axis: .vertical).font(Brand.body).foregroundStyle(Brand.ink).textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(1...3)
            HStack(spacing: 18) {
                link("Paste") { if let s = UIPasteboard.general.string { address = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "bitcoin:", with: "") } }
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { w in Button(w.name) { if let a = nextAddress(w, change: false) { address = a } } }
                    } label: { Text("My other wallet").font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
                }
            }
        }
        Card {
            Toggle(isOn: $whole) { Text("Send the whole coin").font(Brand.body).foregroundStyle(Brand.ink) }.tint(Brand.brassFill)
            if !whole {
                caps("Amount in BTC")
                TextField("0.00000000", text: $amount).font(Brand.body).foregroundStyle(Brand.ink).keyboardType(.decimalPad)
                caps("The rest goes to")
                if others.isEmpty { small("Add another wallet here first (Single sig), so the rest has an address to go to. A vault cannot take it: the next vault can, once it is added, in a later build.") }
                else {
                    Menu {
                        ForEach(others) { w in Button(w.name) { changeTo = w.id } }
                    } label: { Text(others.first(where: { $0.id == changeTo })?.name ?? "Choose a wallet").font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
                }
            }
        }
        Card {
            caps("Fee")
            Picker("", selection: $rate) {
                Text("Next block").tag(0); Text("Hour").tag(1); Text("Today").tag(2); Text("No hurry").tag(3)
            }.pickerStyle(.segmented)
            if let made { strong("\(made.fee) sats") }
            small("The fee is final. The KEY's openings commit to the whole payment, so it cannot be raised later. Choose it with care.")
        }
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: "FIND THE SPEND") { begin(coin) }.disabled(made == nil || coin.height == 0)
        small("This iPhone then searches for a version of the payment the vault can sign: about four thousand million tries, a few minutes on a recent iPhone. Keep Favilla on the screen while it runs. After that the KEY checks it and you approve it there.")
    }

    private func begin(_ coin: Coin) {
        guard let made = outputs(coin), let prev = Data(hex: coin.txid).map({ Data($0.reversed()) }),
              let sp = VaultSpend(lock: lock, prev: prev, vout: coin.vout, amount: coin.value, outputs: made.outs) else { problem = "That payment can't be made. Check the address and the amount."; return }
        problem = nil; searching = true; tries = 0; perSecond = 0; stop.set(false)
        UIApplication.shared.isIdleTimerDisabled = true
        let flag = stop, id = wallet.id, number = lock.index
        Task.detached(priority: .userInitiated) {
            let result: Result<VaultSearch.Found, Error>
            do {
                result = .success(try VaultSearch.run(sp, allowSlow: Demo.mode != nil,
                    progress: { t, r in Task { @MainActor in tries = t; perSecond = r } }, cancelled: { flag.isSet }))
            } catch { result = .failure(error) }
            await MainActor.run {
                UIApplication.shared.isIdleTimerDisabled = false
                searching = false
                switch result {
                case .success(let f):
                    found = "Found after \(f.tries) tries in \(Int(f.seconds)) s (\(f.chip))."
                    Bunker.log("vault \(number): spend found after \(f.tries) tries in \(Int(f.seconds)) s on \(f.chip)")
                    store.setVault(id, request: f.spend.request(f.picks), tx: nil)
                case .failure(let e):
                    switch e as? VaultSearch.Failure {
                    case .cancelled?: problem = nil
                    case .noChip?: problem = "This iPhone's graphics chip could not be used, and the search is far too long without it."
                    case .selfTest(let why)?: problem = "The search was not started: its check on this iPhone failed (" + why + "). Nothing was sent to the KEY."
                    case .chipStopped?: problem = "The graphics chip stopped part way. Try again with Favilla kept on the screen."
                    default: problem = "No spend was found. Try again with a slightly different fee."
                    }
                    if let p = problem { Bunker.log("vault \(number): search stopped: \(p)") }
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        let expected = 3_700_000_000.0
        Card {
            caps("Searching")
            strong("\(tries) tries")
            ProgressView(value: min(1, Double(tries) / expected)).tint(Brand.brass)
            small(perSecond > 0 ? "\(Int(perSecond / 1_000_000)) million a second. A search usually takes about 3,700 million tries; it can be much shorter or a few times longer." : "Starting.")
            small("Keep Favilla on the screen. Nothing has been sent to the KEY yet.")
            link("Cancel") { stop.set(true) }
        }
    }

    // MARK: The request for the KEY, and its answer

    @ViewBuilder private func summary(_ sp: VaultSpend) -> some View {
        let paid: UInt64 = sp.outputs.reduce(0) { $0 + $1.value }
        Card {
            caps("From vault \(lock.index)")
            ForEach(Array(sp.outputs.enumerated()), id: \.offset) { _, o in
                VStack(alignment: .leading, spacing: 2) {
                    strong(btc(o.value))
                    Text(Script.address(o.script, .mainnet) ?? o.script.hex).font(Brand.small).foregroundStyle(Brand.grey).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            small("Fee \(sp.amount >= paid ? sp.amount - paid : 0) sats")
        }
    }

    /// The request as one QR code: UR `bytes`, a single part (it is about 175 bytes).
    static func code(_ req: Data) -> String {
        var enc = UREncoder(type: "bytes", cbor: URCBOR.bytes(req).encoded(), maxFragment: 400)
        return enc.nextPart().uppercased()
    }

    @ViewBuilder private func show(_ sp: VaultSpend, _ req: Data) -> some View {
        QRCard(text: VaultSend.code(req), inset: 10)
        if let f = found { small(f) }
        summary(sp)
        Card {
            caps("On the KEY")
            small("BITCOIN > Wallets > Single-sig > Quantum vault > Sign a vault spend. Scan this code. Check the KEY shows FROM VAULT \(lock.index) and the same address, amounts and fee as here, press ENTER and enter the spend PIN. The KEY then shows its answer as a moving code.")
        }
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: "SCAN THE KEY'S ANSWER") { problem = nil; scanning = true }
            .fullScreenCover(isPresented: $scanning) {
                QRScanner(hint: "Hold the iPhone on the KEY's moving code until it is read.", onResult: { s in scanning = false; answer(s, sp, req) }, onCancel: { scanning = false })
            }
        small("A vault opens once. If the KEY has already answered this request, show it this same code again: it gives the same answer. This iPhone will not look for a different payment for this vault while this one stands.")
        Button(sureDiscard ? "Tap again: only if the KEY has NOT opened this vault" : "Discard this request") {
            if sureDiscard { store.setVault(wallet.id, request: nil, tx: nil); sureDiscard = false; found = nil } else { sureDiscard = true }
        }.font(Brand.font(15)).foregroundStyle(Brand.danger)
        if sureDiscard { small("If the KEY has opened the vault for this request, it refuses any other, and only this request can spend the coin. Discard it only if the KEY never answered.") }
    }

    private func answer(_ s: Scanned, _ sp: VaultSpend, _ req: Data) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVPW".utf8) else {
            problem = "That code is not the KEY's answer. On the KEY: Quantum vault > Sign a vault spend, scan the request, ENTER, the spend PIN."; return
        }
        do {
            let tx = try sp.checked(answer: raw, solution: VaultSpend.picks(request: req))
            store.setVault(wallet.id, request: req, tx: tx)
            Bunker.log("vault \(lock.index): the KEY's answer passed every check")
        } catch {
            problem = "The KEY's answer did not pass this iPhone's checks, so nothing was sent (\(error)). Scan it again from the start. If it fails twice, stop and report it."
            Bunker.log("vault \(lock.index): the KEY's answer FAILED: \(error)")
        }
    }

    @ViewBuilder private func ready(_ sp: VaultSpend, _ raw: Data) -> some View {
        Card {
            strong("The KEY's answer is good")
            small("Every opening was checked against the vault's lock and this exact payment. It can be sent now.")
        }
        summary(sp)
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: sending ? "SENDING" : "SEND IT") {
            sending = true; problem = nil
            Task {
                do { let id = try await store.broadcast(raw: raw); Bunker.log("vault \(lock.index): sent \(id)"); sentId = id }
                catch { problem = ((error as? ElectrumFailure)?.text ?? "\(error)") + " The signed payment is kept: try again." }
                sending = false
            }
        }.disabled(sending)
    }

    @ViewBuilder private func sent(_ id: String) -> some View {
        Card {
            strong("Sent")
            Text(id).font(Brand.small).foregroundStyle(Brand.grey).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            link("Copy the transaction id") { UIPasteboard.general.string = id }
            small("This vault has now been opened. Do not pay into it again.")
            link("Done") { onSent() }
        }
    }
}
