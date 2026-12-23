// VaultViews.swift - spending a quantum-safe vault (6 Dec 2026, firmware issues #115 and #116 stage 3). A TEST.
//
// One coin in, one or two outputs out. The iPhone searches for a version of the payment the vault's secrets
// line up with (VaultSearch), shows the KEY the request with the deposit transaction as a moving code ("FVPS" v2), scans the KEY's openings
// ("FVPW"), proves every one of them against the lock and the exact payment (VaultSpend.checked), and only
// then offers to send it. The request is kept as soon as it is found: a vault opens once, so the same request
// is shown again and no other is searched for while it stands.
//
// The search, and only the search, can be handed to the owner's computer (7 Dec 2026, firmware issue #120): the
// job ("FVSJ": the public lock and this payment) is shown as a moving code, the computer's small answer ("FVSR")
// is scanned and checked against this iPhone's own payment (VaultSpend.taking), and the request is then made here
// exactly as after the iPhone's own search. The computer never sees an opening.
//
// FIND THE SPEND is two equal choices (7 Dec 2026, the owner, as the vault page): LOCAL (this iPhone) and REMOTE
// (the owner's computer). REMOTE asks first how the job goes: the NOSTR LINK (VaultNostr: sent sealed to the
// linked computer, the answer comes back by itself) or a QR CODE (the moving code, then SCAN THE COMPUTER'S ANSWER).
import SwiftUI

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
/// One of two equal choices side by side (FIND THE SPEND: LOCAL or REMOTE; SEND THE JOB: NOSTR LINK or QR CODE).
private struct Choice: View {
    let title: String
    let line: String
    var filled = true
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(title).font(Brand.button).tracking(2)
                Text(line).font(Brand.font(12)).opacity(0.85).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 66)
            .foregroundStyle(filled ? Brand.onBrass : Brand.brass)
            .background(filled ? Brand.brassFill : Brand.card)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(filled ? Color.clear : Brand.brass, lineWidth: 1.5))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .opacity(enabled ? 1 : 0.35)
        }.buttonStyle(.plain)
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
    @ObservedObject private var nostr = VaultNostr.shared
    @State private var scanningLink = false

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
    @State private var scanningComputer = false
    @State private var sending = false
    @State private var sentId: String?
    @State private var sureDiscard = false
    @State private var stop = StopFlag()
    @State private var measuring = false
    @State private var estimate: Estimate?            // a long search waits for the owner's START
    struct Estimate { var spend: VaultSpend; var deposit: Data; var rate: Double }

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
        Group { content }.onAppear { nostr.resume() }
    }

    @ViewBuilder private var content: some View {
        if let id = sentId { sent(id) }
        else if let raw = wallet.vaultTx, let req = wallet.vaultRequest, let kept = VaultSpend.read(lock: lock, request: req) { ready(kept.spend, raw) }
        else if let req = wallet.vaultRequest, let kept = VaultSpend.read(lock: lock, request: req) { show(kept.spend, whole(req, kept)) }
        else if searching { progress }
        else if let e = estimate { confirm(e) }
        else if measuring { Card { caps("Checking this iPhone"); ProgressView().tint(Brand.brass); small("Testing the graphics chip against the processor and timing it. A few seconds.") } }
        else if let save = wallet.vaultSearch, let sp = save.spend(lock) {
            if save.computer == true { computer(save, sp) } else { resume(save, sp) }
        }
        else if let coin = view.coins.max(by: { $0.value < $1.value }) {
            if view.coins.count > 1 {
                Card {
                    HStack(spacing: 8) { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.danger); strong("This vault holds \(view.coins.count) coins") }
                    small("The KEY can only ever open a vault once, and that spends one coin. Whichever coin is spent, the others can never be spent through the KEY. This spends the largest, \(btc(coin.value)). Think before going on.")
                }
            }
            form(coin)
        } else {
            Card { strong(view.rows.isEmpty ? "Nothing to spend yet" : "This vault has been opened"); small(view.rows.isEmpty ? "Pay into the vault first (Receive). It takes one deposit." : "Its coin has been spent. A vault opens once: do not pay into it again.") }
        }
    }

    /// The deposit transaction as this iPhone holds it (read from the server and checked against its id).
    private func deposit(_ txid: String) -> Data? { wallet.data.txs[txid.lowercased()].flatMap { Data(hex: $0.raw) } }

    /// The request to show: with its deposit (FVPS v2). One kept by an older build without it is completed here;
    /// the KEY's record is of the first part, which does not change.
    private func whole(_ req: Data, _ kept: (spend: VaultSpend, picks: [VaultSpend.Pick], deposit: Data?)) -> Data? {
        if kept.deposit != nil { return req }
        guard let dep = deposit(Data(kept.spend.prev.reversed()).hex) else { return nil }
        return try? kept.spend.request(kept.picks, deposit: dep)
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
        caps("Find the spend")
        HStack(spacing: 10) {
            Choice(title: "LOCAL", line: "On this iPhone") { begin(coin) }
            Choice(title: "REMOTE", line: "On my computer", filled: false) { if let got = prepare(coin) { hand(got.spend, place: VaultSearch.Place()) } }
        }.disabled(made == nil || coin.height == 0)
        if lock.tagged {
            // V2 (firmware issue #122): about 20 times fewer tries than V1 at the same level. No time is promised: it is measured first.
            small("About \(Int(lock.expectedTries / 1_000_000)) million tries for a V2 vault at level \(lock.level). This iPhone is timed first and you are told before a long search starts. Either way the KEY then checks the spend and you approve it there.")
        } else {
        small(lock.level >= 88 ? "Level 88 is 256 times a level 80 search: most of a day on an iPhone (it is timed first, and you are told before it starts), under an hour on a computer's graphics card. Either way the KEY then checks the spend and you approve it there."
              : "About four thousand million tries: a few minutes on a recent iPhone, less on a computer's graphics card. Either way the KEY then checks the spend and you approve it there.")
        }
    }

    /// The payment from the form, and its deposit, checked as the KEY will check them, before any search here or elsewhere.
    private func prepare(_ coin: Coin) -> (spend: VaultSpend, deposit: Data)? {
        guard let made = outputs(coin), let prev = Data(hex: coin.txid).map({ Data($0.reversed()) }),
              let sp = VaultSpend(lock: lock, prev: prev, vout: coin.vout, amount: coin.value, outputs: made.outs) else { problem = "That payment can't be made. Check the address and the amount."; return nil }
        // The KEY proves the amount from the deposit transaction, sent with the request. Check it now, before the long search.
        guard let dep = deposit(coin.txid) else { problem = "This iPhone does not hold the deposit transaction yet. Read from the server again (the round arrow), then try again."; return nil }
        do { _ = try sp.request(Array(repeating: VaultSpend.Pick(entry: 0, sign: 1), count: lock.h), deposit: dep) }
        catch VaultSpend.Problem.tooBig { problem = "The deposit transaction is too big for the KEY to read (\(dep.count) bytes; about 3,800 is the most). This vault cannot be spent through the KEY as it stands. Nothing was searched."; return nil }
        catch { problem = "The deposit this iPhone holds does not match this coin (\(error)). Read from the server again, then try again. Nothing was searched."; return nil }
        return (sp, dep)
    }

    /// Hand the search for this payment to the owner's computer: the payment is kept, fixed, and its job is shown.
    private func hand(_ sp: VaultSpend, place: VaultSearch.Place) {
        guard wallet.vaultRequest == nil else { return }       // a kept request stands: no other search, here or anywhere
        problem = nil; estimate = nil
        store.setVaultSearch(wallet.id, VaultSearchSave(prev: sp.prev, vout: sp.vout, amount: sp.amount, outputs: sp.outputs.map { .init(value: $0.value, script: $0.script) }, place: place, computer: true))
        Bunker.log("vault \(lock.index) level \(lock.level): the search job is shown for a computer")
    }

    private func begin(_ coin: Coin) {
        guard let got = prepare(coin) else { return }
        let sp = got.spend, dep = got.deposit
        // Time this iPhone first: level 88 is 256 times level 80, and the owner should know before starting.
        problem = nil; measuring = true
        Task.detached(priority: .userInitiated) {
            let got: Result<Double, Error>
            do { got = .success(try VaultSearch.measure(sp)) } catch { got = .failure(error) }
            await MainActor.run {
                measuring = false
                switch got {
                case .success(let rate):
                    let e = Estimate(spend: sp, deposit: dep, rate: rate)
                    if lock.expectedTries / rate < 30 * 60 { start(sp, dep, from: VaultSearch.Place()) } else { estimate = e }
                case .failure(let error): failed(error, number: lock.index)
                }
            }
        }
    }

    private func span(_ seconds: Double) -> String {
        if seconds < 90 { return "about a minute" }
        if seconds < 90 * 60 { return "about \(Int((seconds / 60).rounded())) minutes" }
        let h = seconds / 3600
        return h < 10 ? String(format: "about %.1f hours", h) : "about \(Int(h.rounded())) hours"
    }

    private func failed(_ e: Error, number: UInt32) {
        switch e as? VaultSearch.Failure {
        case .cancelled?: problem = nil
        case .noChip?: problem = "This iPhone's graphics chip could not be used, and the search is far too long without it. What the system said: " + VaultSieve.lastProblem
        case .selfTest(let why)?: problem = "The search was not started: its check on this iPhone failed (" + why + "). Nothing was sent to the KEY."
        case .chipStopped?: problem = "The search stopped because Favilla left the screen or the graphics chip was taken away. Where it had got to is kept: open Send again and tap CARRY ON."
        default: problem = "No spend was found. Try again with a slightly different fee."
        }
        if let p = problem { Bunker.log("vault \(number): search stopped: \(p)") }
    }

    /// A long search: say how long, and what it needs, before it starts.
    @ViewBuilder private func confirm(_ e: Estimate) -> some View {
        let seconds: Double = lock.expectedTries / max(1, e.rate)
        Card {
            caps("\(lock.version) · level \(lock.level) · a long search")
            strong("Expect " + span(seconds) + " on this iPhone")
            small("Measured just now: \(Int(e.rate / 1_000_000)) million tries a second, and a \(lock.version) level \(lock.level) search is about \(Int(lock.expectedTries / 1_000_000_000)) thousand million tries. It can end much sooner or take a few times longer.")
            small("The screen must stay on and Favilla must stay in front the whole time. Plug the iPhone in. If it is interrupted, where it had got to is kept and it carries on from there.")
            if lock.level >= 88 && !lock.tagged { small("A computer's graphics card does a level 88 search in under an hour (Search on my computer, below); this iPhone can do it, slowly.") }
        }
        summary(e.spend)
        BrandButton(title: "START THE SEARCH") { estimate = nil; start(e.spend, e.deposit, from: VaultSearch.Place()) }
        link("Search on my computer instead") { hand(e.spend, place: VaultSearch.Place()) }
        link("Not now") { estimate = nil }
    }

    /// A search that was interrupted: the same payment, carried on from where it stopped.
    @ViewBuilder private func resume(_ save: VaultSearchSave, _ sp: VaultSpend) -> some View {
        let expected: Double = lock.expectedTries
        Card {
            caps("A search is waiting")
            strong("\(save.place.tries) tries done")
            ProgressView(value: min(1, Double(save.place.tries) / expected)).tint(Brand.brass)
            small("It stopped part way. It carries on from there, for the same payment. Keep Favilla on the screen.")
        }
        summary(sp)
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: "CARRY ON") {
            guard let dep = deposit(Data(save.prev.reversed()).hex) else { problem = "This iPhone does not hold the deposit transaction. Read from the server again (the round arrow), then try again."; return }
            start(sp, dep, from: save.place)
        }
        link("Search on my computer instead") { hand(sp, place: save.place) }
        Button(sureDiscard ? "Tap again to throw this search away" : "Throw this search away and choose again") {
            if sureDiscard { store.setVaultSearch(wallet.id, nil); sureDiscard = false; problem = nil } else { sureDiscard = true }
        }.font(Brand.font(15)).foregroundStyle(Brand.danger)
        if sureDiscard { small("Nothing has been shown to the KEY, so this is safe. The tries done so far are lost.") }
    }

    // MARK: Search on my computer

    /// The job for the owner's computer, and its answer. The payment is the kept one; nothing the computer says is trusted.
    @ViewBuilder private func computer(_ save: VaultSearchSave, _ sp: VaultSpend) -> some View {
        // While the vault is parked the Nostr link does not connect: the job goes by QR code.
        if !Parked.quantumVault { remoteQR(save, sp) }
        else if save.via == nil { remoteChoice(save, sp) }
        else if save.via == "nostr" { remoteNostr(save, sp) }
        else { remoteQR(save, sp) }
    }

    /// REMOTE, first: how the job goes to the computer.
    @ViewBuilder private func remoteChoice(_ save: VaultSearchSave, _ sp: VaultSpend) -> some View {
        Card {
            caps("Find the spend · remote · level \(lock.level)")
            small("The computer gets the vault's public lock and this payment, nothing secret. It never sees the openings, and this iPhone checks its answer before the KEY sees anything.")
        }
        caps("Send the job")
        HStack(spacing: 10) {
            Choice(title: "NOSTR LINK", line: nostr.computer.map { "To " + VaultLink.short($0) } ?? "Link the computer first") { via(save, "nostr", sp) }
            Choice(title: "QR CODE", line: "The computer's camera reads it", filled: false) { via(save, "qr", sp) }
        }
        summary(sp)
        remoteExits(save)
    }

    private func via(_ save: VaultSearchSave, _ v: String, _ sp: VaultSpend) {
        var s = save; s.via = v; store.setVaultSearch(wallet.id, s)
        if v == "nostr", nostr.computer != nil, nostr.pending?.wallet != wallet.id { Task { await nostr.send(job: sp.job(), wallet: wallet.id) } }
    }

    /// Search on this iPhone instead, or throw the job away: either way the computer's answer is no longer waited for.
    @ViewBuilder private func remoteExits(_ save: VaultSearchSave) -> some View {
        link("Search on this iPhone instead") { var s = save; s.computer = nil; s.via = nil; problem = nil; nostr.forget(wallet: wallet.id); store.setVaultSearch(wallet.id, s) }
        Button(sureDiscard ? "Tap again to throw this job away" : "Throw this job away and choose again") {
            if sureDiscard { nostr.forget(wallet: wallet.id); store.setVaultSearch(wallet.id, nil); sureDiscard = false; problem = nil } else { sureDiscard = true }
        }.font(Brand.font(15)).foregroundStyle(Brand.danger)
        if sureDiscard { small("Nothing has been shown to the KEY, so this is safe. An answer the computer finds for this job will not fit a different payment.") }
    }

    /// REMOTE over the Nostr link: sent sealed to the linked computer; its status and answer come back by themselves.
    @ViewBuilder private func remoteNostr(_ save: VaultSearchSave, _ sp: VaultSpend) -> some View {
        Card {
            caps("Sent over the Nostr link · level \(lock.level)")
            if let pc = nostr.computer {
                small("To " + VaultLink.short(pc) + ". The computer searches as soon as it arrives and sends the answer back here by itself. Keep Favilla open.")
                if let l = nostr.line[wallet.id] { strong(l) }
                link("Send it again") { Task { await nostr.send(job: sp.job(), wallet: wallet.id) } }
            } else {
                small("Link the computer once: on it, open the Favilla vault page in Chrome and choose This is my computer: search for a phone. Then scan the link code it shows, or paste it.")
                HStack(spacing: 18) {
                    link("Scan its link code") { problem = nil; scanningLink = true }
                        .fullScreenCover(isPresented: $scanningLink) {
                            QRScanner(hint: "Hold the iPhone on the computer's link code.", onResult: { s in
                                scanningLink = false
                                if case .text(let t) = s { linkTo(t, sp) } else { problem = "That is not a link code. Scan the one the computer shows under Link code." }
                            }, onCancel: { scanningLink = false })
                        }
                    link("Paste") { if let s = UIPasteboard.general.string { linkTo(s, sp) } }
                }
            }
            if let me = nostr.me { small("This iPhone is " + VaultLink.short(me) + " (the computer shows it with the job).") }
        }
        if let t = nostr.trouble[wallet.id] { Text(t).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        summary(sp)
        link("Send it by QR code instead") { var s = save; s.via = "qr"; store.setVaultSearch(wallet.id, s) }
        link("Scan the computer's answer") { problem = nil; scanningComputer = true }
            .fullScreenCover(isPresented: $scanningComputer) {
                QRScanner(hint: "Hold the iPhone on the computer's answer code.", onResult: { s in scanningComputer = false; nostr.forget(wallet: wallet.id); computerAnswer(s, sp) }, onCancel: { scanningComputer = false })
            }
        remoteExits(save)
    }

    private func linkTo(_ code: String, _ sp: VaultSpend) {
        if let why = nostr.link(code) { problem = why; return }
        problem = nil
        Task { await nostr.send(job: sp.job(), wallet: wallet.id) }
    }

    /// REMOTE by QR code: the moving code, then the computer's answer scanned.
    @ViewBuilder private func remoteQR(_ save: VaultSearchSave, _ sp: VaultSpend) -> some View {
        let job = sp.job()
        AnimatedQR(make: { n in UREncoder(type: "bytes", cbor: URCBOR.bytes(job).encoded(), maxFragment: n) }, maxFrames: VaultSpend.keyPartsMax, plainOnly: true)
        Card {
            caps("Search on my computer · level \(lock.level)")
            small("1. On the computer, open the Favilla vault page in Chrome and choose This is my computer: search for a phone.")
            small("2. Tap SCAN A PHONE'S JOB there and let its camera read this moving code (or film this screen and give it the video).")
            small("3. The computer searches on its graphics card and then shows one small code: its answer.")
            small("4. Here, tap SCAN THE COMPUTER'S ANSWER.")
        }
        Card {
            caps("What the computer gets")
            small("This job holds the vault's public lock and this payment, nothing secret. The computer learns the vault and where the money goes. It never sees the openings: the KEY gives those only to this iPhone.")
            small("This iPhone checks the computer's answer itself against this exact payment before it makes the request, and the KEY checks it all again. A wrong answer is refused; it cannot change the payment or the fee.")
        }
        summary(sp)
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: "SCAN THE COMPUTER'S ANSWER") { problem = nil; scanningComputer = true }
            .fullScreenCover(isPresented: $scanningComputer) {
                QRScanner(hint: "Hold the iPhone on the computer's answer code.", onResult: { s in scanningComputer = false; computerAnswer(s, sp) }, onCancel: { scanningComputer = false })
            }
        if Parked.quantumVault { link("Send it over Nostr instead") { via(save, "nostr", sp) } }
        remoteExits(save)
    }

    /// The computer's answer: checked before anything else, and only then the request is made and kept, as after a search here.
    private func computerAnswer(_ s: Scanned, _ sp: VaultSpend) {
        guard wallet.vaultRequest == nil else { return }
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data else {
            problem = "That code is not a search answer. On the computer: the Favilla vault page, Search for my phone, and scan the small code it shows when the search ends."; return
        }
        let why: String
        do {
            let got = try sp.taking(searchAnswer: raw)
            guard let dep = deposit(Data(sp.prev.reversed()).hex) else { problem = "This iPhone does not hold the deposit transaction. Read from the server again (the round arrow), then scan the answer again. No request was made."; return }
            let req = try got.spend.request(got.picks, deposit: dep)
            found = "Found by the computer and checked on this iPhone."
            Bunker.log("vault \(lock.index) level \(lock.level): the computer's answer passed this iPhone's check")
            store.setVault(wallet.id, request: req, tx: nil); store.setVaultSearch(wallet.id, nil)
            return
        }
        catch VaultSpend.Problem.notASearchAnswer { why = "That code is not a search answer." }
        catch VaultSpend.Problem.newerSearchAnswer { why = "That answer is of a newer kind than this build of Favilla reads. Update Favilla." }
        catch VaultSpend.Problem.otherVault { why = "That answer is for another vault." }
        catch VaultSpend.Problem.timeLocked { why = "That answer would time-lock the payment. Refused." }
        catch VaultSpend.Problem.doesNotOpen { why = "That answer does not open the vault for this payment. It may be for another payment or fee: the computer must search the job shown here." }
        catch VaultSpend.Problem.otherPicks { why = "That answer's picks are not the ones its own numbers give. Refused." }
        catch { why = "The request could not be made from the deposit (\(error))." }
        problem = why + " No request was made and nothing was shown to the KEY."
        Bunker.log("vault \(lock.index): the computer's answer REFUSED: \(why)")
    }

    final class Clock { var last = Date.distantPast }

    private func start(_ sp: VaultSpend, _ dep: Data, from: VaultSearch.Place) {
        problem = nil; searching = true; tries = from.tries; perSecond = 0; stop.set(false)
        UIApplication.shared.isIdleTimerDisabled = true
        let flag = stop, id = wallet.id, number = lock.index, clock = Clock()
        let save = VaultSearchSave(prev: sp.prev, vout: sp.vout, amount: sp.amount, outputs: sp.outputs.map { .init(value: $0.value, script: $0.script) }, place: from)
        store.setVaultSearch(id, save)
        let kept = save
        Task.detached(priority: .userInitiated) {
            let result: Result<VaultSearch.Found, Error>
            do {
                result = .success(try VaultSearch.run(sp, from: from, allowSlow: Demo.mode != nil, progress: { place, r in
                    Task { @MainActor in
                        tries = place.tries; perSecond = r
                        // Where it has got to is written down every 20 seconds, so an interruption costs little.
                        if Date().timeIntervalSince(clock.last) > 20 { clock.last = Date(); var s = kept; s.place = place; store.setVaultSearch(id, s) }
                    }
                }, cancelled: { flag.isSet }))
            } catch { result = .failure(error) }
            await MainActor.run {
                UIApplication.shared.isIdleTimerDisabled = false
                searching = false
                switch result {
                case .success(let f):
                    found = "Found after \(f.tries) tries; this run took \(Int(f.seconds)) s (\(f.chip))."
                    Bunker.log("vault \(number) level \(lock.level): spend found after \(f.tries) tries, this run \(Int(f.seconds)) s on \(f.chip)")
                    if let req = try? f.spend.request(f.picks, deposit: dep) { store.setVault(id, request: req, tx: nil); store.setVaultSearch(id, nil) }
                    else { problem = "The request could not be made from the deposit. Nothing was sent to the KEY." }
                case .failure(let e): failed(e, number: number)
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        let expected: Double = lock.expectedTries
        let left: Double = perSecond > 0 ? max(0, expected - Double(tries)) / perSecond : 0
        Card {
            caps("Searching · level \(lock.level)")
            strong("\(tries) tries")
            ProgressView(value: min(1, Double(tries) / expected)).tint(Brand.brass)
            small(perSecond > 0 ? "\(Int(perSecond / 1_000_000)) million a second. " + (Double(tries) < expected ? span(left).prefix(1).uppercased() + span(left).dropFirst() + " left if it takes the usual number of tries; it can end sooner or run a few times longer." : "Past the usual number of tries; it can run a few times longer.") : "Starting.")
            small("Keep Favilla on the screen. Where it has got to is kept as it goes. Nothing has been sent to the KEY yet.")
            link("Stop for now") { stop.set(true) }
        }
    }

    // MARK: The request for the KEY, and its answer

    @ViewBuilder private func summary(_ sp: VaultSpend) -> some View {
        let paid: UInt64 = sp.outputs.reduce(0) { $0 + $1.value }
        Card {
            caps("From vault \(lock.index) · level \(lock.level)")
            ForEach(Array(sp.outputs.enumerated()), id: \.offset) { _, o in
                VStack(alignment: .leading, spacing: 2) {
                    strong(btc(o.value))
                    Text(Script.address(o.script, .mainnet) ?? o.script.hex).font(Brand.small).foregroundStyle(Brand.grey).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            small("Fee \(sp.amount >= paid ? sp.amount - paid : 0) sats")
        }
    }

    @ViewBuilder private func show(_ sp: VaultSpend, _ req: Data?) -> some View {
        if let req {
            AnimatedQR(make: { n in UREncoder(type: "bytes", cbor: URCBOR.bytes(req).encoded(), maxFragment: n) }, maxFrames: VaultSpend.keyPartsMax, plainOnly: true)
        } else {
            Card { strong("The deposit transaction is missing"); small("The KEY needs it with the request. Read from the server again (the round arrow under the balance), then come back to Send.") }
        }
        if let f = found { small(f) }
        summary(sp)
        Card {
            caps("On the KEY")
            small("BITCOIN > Wallets > Single-sig > Quantum vault > Sign a vault spend. Hold the KEY on this moving code until it is read. Check the KEY shows FROM VAULT \(lock.index), HOLDS \(sp.amount) sats (proven), and the same address, amounts and fee as here. Press ENTER and enter the spend PIN. The KEY then shows its answer as a moving code.")
        }
        Card {
            caps("Have the next step ready")
            small("The KEY's answer is what opens the vault. From the moment it is on the KEY's screen, scan it and let this iPhone send the payment at once: it does so by itself as soon as the answer passes its checks. Be online before pressing ENTER on the KEY.")
        }
        if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        if let req {
            BrandButton(title: "SCAN THE KEY'S ANSWER") { problem = nil; scanning = true }
                .fullScreenCover(isPresented: $scanning) {
                    QRScanner(hint: "Hold the iPhone on the KEY's moving code until it is read.", onResult: { s in scanning = false; answer(s, sp, req) }, onCancel: { scanning = false })
                }
        }
        small("A vault opens once, for this exact request. If the KEY has already answered it, show the KEY this same code again: it gives the same answer. This iPhone will not look for a different payment for this vault while this one stands.")
        Button(sureDiscard ? "Tap again: only if the KEY has NOT opened this vault" : "Discard this request") {
            if sureDiscard { store.setVault(wallet.id, request: nil, tx: nil); sureDiscard = false; found = nil } else { sureDiscard = true }
        }.font(Brand.font(15)).foregroundStyle(Brand.danger)
        if sureDiscard { small("If the KEY has opened the vault for this request, it refuses every other one, even the same payment at another amount, and only this request can spend the coin. Discard it only if the KEY never answered.") }
    }

    private func answer(_ s: Scanned, _ sp: VaultSpend, _ req: Data) {
        guard case .ur(let type, let cbor) = s, type == "bytes", let raw = URCBOR.decode(cbor)?.data, raw.prefix(4) == Data("FVPW".utf8) else {
            problem = "That code is not the KEY's answer. On the KEY: Quantum vault > Sign a vault spend, scan the request, ENTER, the spend PIN."; return
        }
        do {
            guard let kept = VaultSpend.read(lock: lock, request: req) else { problem = "The kept request could not be read."; return }
            let tx = try sp.checked(answer: raw, solution: kept.picks)
            store.setVault(wallet.id, request: req, tx: tx)
            Bunker.log("vault \(lock.index): the KEY's answer passed every check")
            send(tx)        // at once: the openings are what a forger needs, and they are out now
        } catch {
            problem = "The KEY's answer did not pass this iPhone's checks, so nothing was sent (\(error)). Scan it again from the start. If it fails twice, stop and report it."
            Bunker.log("vault \(lock.index): the KEY's answer FAILED: \(error)")
        }
    }

    /// Send the checked payment. Called by itself the moment the answer passes, and again from the button if that failed.
    private func send(_ raw: Data) {
        guard !sending else { return }
        sending = true; problem = nil
        Task {
            do { let id = try await store.broadcast(raw: raw); Bunker.log("vault \(lock.index): sent \(id)"); sentId = id }
            catch {
                problem = "NOT SENT: " + ((error as? ElectrumFailure)?.text ?? "\(error)") + " The vault's openings are out of the KEY now, so send this as soon as you can. The signed payment is kept here: get online and tap SEND IT NOW."
                Bunker.log("vault \(lock.index): broadcast FAILED: \((error as? ElectrumFailure)?.text ?? "\(error)")")
            }
            sending = false
        }
    }

    @ViewBuilder private func ready(_ sp: VaultSpend, _ raw: Data) -> some View {
        Card {
            strong(sending ? "Sending the payment" : "The payment has not been sent yet")
            small("The KEY's answer passed every check against the vault's lock and this exact payment. The vault is open from the moment the KEY showed its answer, so this must reach the network without delay.")
        }
        summary(sp)
        if let p = problem { Text(p).font(Brand.font(15, .semibold)).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
        BrandButton(title: sending ? "SENDING" : "SEND IT NOW") { send(raw) }.disabled(sending)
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
