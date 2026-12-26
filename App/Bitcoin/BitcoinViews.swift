// BitcoinViews.swift - BITCOIN mode: a watch-only wallet in the Favilla style
// that the KEY signs for, the way Sparrow works with an air-gapped signer.
// Wallets come in by QR from the KEY's export pages; payments go to the KEY as
// an animated PSBT QR and come back the same way; nothing but public keys and
// transactions is ever on the iPhone.
//
// On the KEY (favilla-key-firmware, the BTC door): SIGN scans a PSBT, WALLETS
// exports the single-sig wallet and the cosigner key and imports a multisig
// wallet, RECEIVE verifies an address.
import SwiftUI

// MARK: - Small parts

private struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private func label(_ s: String) -> some View { Text(s.uppercased()).font(Brand.label).tracking(2).foregroundStyle(Brand.grey) }
private func note(_ s: String) -> some View { Text(s).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }

private func kindText(_ d: Descriptor) -> String {
    if let lock = d.vault { return "Quantum vault \(lock.index) · \(lock.version) · level \(lock.level) · TEST" }
    if d.isAddressOnly { return "Single sig (private) · KEY \(d.fingerprint.hex)" }
    return d.isMultisig ? "\(d.threshold) of \(d.keys.count) multisig" : "Single sig (xpub) · KEY \(d.fingerprint.hex)"
}

/// The wallet kinds' symbols (5 Dec 2026): a key, a key in a shield, keys on a ring.
/// Made by scripts/make_btc_icons.py; the key, shield and history clock are Lucide's (App/lucide-LICENSE.txt).
/// A vault has no key to draw: the Bitcoin B in a shield with an atom's orbits around it (the owner's design, 7 Dec 2026).
private func kindIcon(_ d: Descriptor) -> String { d.isVault ? "BtcVault" : d.isAddressOnly ? "BtcKeyShield" : d.isMultisig ? "BtcKeyRing" : "BtcKey" }

/// Where a quantum vault stands (7 Dec 2026, the owner: the card should show it): never paid into, a deposit on
/// its way, holding its coin, opened by the KEY with the payment not yet sent, or spent.
enum VaultState {
    case ready, arriving, loaded, open, spent

    init?(_ w: BitcoinWallet, _ v: WalletView?) {
        guard w.parsed?.isVault == true, w.data.syncedAt > 0, let v else { return nil }
        if v.rows.isEmpty { self = .ready }
        else if v.coins.isEmpty { self = .spent }
        else if w.vaultTx != nil { self = .open }
        else if v.coins.contains(where: { $0.height == 0 }) { self = .arriving }
        else { self = .loaded }
    }
    var word: String {
        switch self {
        case .ready: return "READY"
        case .arriving: return "ARRIVING"
        case .loaded: return "LOADED"
        case .open: return "OPEN, NOT SENT"
        case .spent: return "SPENT"
        }
    }
    var line: String {
        switch self {
        case .ready: return "Empty. Takes one deposit."
        case .arriving: return "A deposit is waiting for a block."
        case .loaded: return "Holding its coin. Opens once."
        case .open: return "The KEY has opened it. Send the payment now."
        case .spent: return "Opened and spent. Do not pay into it again."
        }
    }
    var tint: Color {
        switch self {
        case .ready, .arriving: return Brand.brass
        case .loaded: return Brand.good
        case .open: return Brand.danger
        case .spent: return Brand.grey
        }
    }
    var filled: Bool { self == .loaded || self == .open }
}

/// The vault's state as a small label: an outline while it is empty, filled once it holds a coin, grey when spent.
struct VaultPill: View {
    let state: VaultState
    var body: some View {
        Text(state.word).font(Brand.font(11, .bold)).tracking(1.4).foregroundStyle(state.tint).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(state.filled ? state.tint.opacity(0.16) : Color.clear).clipShape(Capsule())
            .overlay(Capsule().stroke(state.tint.opacity(state == .spent ? 0.5 : 0.9), lineWidth: 1))
            .accessibilityLabel("Vault " + state.word.lowercased())
    }
}

/// A symbol in its tile: one of the app's own (by asset name) or an SF Symbol.
private struct IconTile: View {
    let name: String
    var system = false
    var size: CGFloat = 48
    var tint: Color = Brand.brass
    var ground: Color = Brand.bg
    var body: some View {
        Group {
            if system { Image(systemName: name).font(.system(size: size * 0.44, weight: .medium)) }
            else { Image(name).resizable().scaledToFit().frame(width: size * (name == "BtcVault" ? 0.76 : 0.62), height: size * (name == "BtcVault" ? 0.76 : 0.62)) }
        }
        .foregroundStyle(tint).frame(width: size, height: size).background(ground)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25)).accessibilityHidden(true)
    }
}

/// The KEY lists its batches by the numbers they hold: "0 to 99", "100 to 199"...
private func batchLabel(_ k: UInt32) -> String { "\(k * AddressSet.receivePerBatch) to \(k * AddressSet.receivePerBatch + AddressSet.receivePerBatch - 1)" }

/// "0.01250000 BTC" with the leading digits strong and the rest quiet, as wallets write it.
private struct BTCText: View {
    let sats: UInt64
    var size: CGFloat = 30
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Amount.btc(sats)).font(Brand.font(size, .bold)).foregroundStyle(Brand.ink).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text("BTC").font(Brand.font(size * 0.42, .semibold)).tracking(1.5).foregroundStyle(Brand.brass)
        }
    }
}

// MARK: - Home: the wallets

struct BitcoinHome: View {
    var onClose: () -> Void
    @ObservedObject private var store = BitcoinStore.shared
    @State private var adding = Demo.mode == "btc-add" || Demo.mode == "btc-multisig"
    @State private var showServer = Demo.mode == "btc-server"
    /// The sample runs that open the first wallet's page.
    private static var sampleOpensWallet: Bool {
        let m: String = Demo.mode ?? ""
        if m == "btc-only-wallet" || m == "btc-only-info" || m == "btc-receive" || (m.hasPrefix("btc-vault") && m != "btc-vault-cards") { return true }
        return m.hasPrefix("btc-wallet") || m.hasPrefix("btc-send") || m.hasPrefix("btc-address")
    }
    @State private var open: UUID? = BitcoinHome.sampleOpensWallet ? BitcoinStore.shared.wallets.first?.id : nil
    @Environment(\.scenePhase) private var phase
    @State private var background = BitcoinBackground.isOn

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bitcoin").font(Brand.headline).foregroundStyle(Brand.ink)
                        note("Watch here, sign on the KEY. The KEY signs offline in its BITCOIN door, by QR code.")
                    }
                    ForEach(store.wallets) { w in
                        Button { open = w.id } label: { walletCard(w) }.buttonStyle(.plain)
                    }
                    if store.wallets.isEmpty {
                        Panel {
                            Text("No wallet yet").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                            note("Add the wallet your KEY already holds: the KEY shows it as a QR code and the iPhone reads it. Nothing that can spend crosses; the KEY keeps the keys.")
                        }
                    }
                    BrandButton(title: "ADD A WALLET") { adding = true }
                    Panel {
                        label("Server")
                        Text(store.usingPublic ? "Public" : store.server.text).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                        DisclosureGroup("About the server") {
                            note(store.usingPublic
                                 ? "Balances and history come from a public Electrum server (the ones Sparrow lists). It can see which addresses are this wallet's, though never a key. Your own server keeps that to yourself."
                                 : "Balances and history come from your own Electrum server.")
                        }.font(Brand.body).foregroundStyle(Brand.brass).tint(Brand.brass)
                        Button(store.usingPublic ? "Use my own server" : "Change the server") { showServer = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                    }
                    Panel {
                        label("Updates")
                        HStack(spacing: 8) {
                            Circle().fill(store.live ? Brand.good : Brand.faint).frame(width: 8, height: 8)
                            Text(store.live ? "Live while open" : (store.wallets.isEmpty ? "Starts with your first wallet" : "Connecting")).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                        }
                        DisclosureGroup("About updates") {
                            VStack(alignment: .leading, spacing: 10) {
                                note("While BITCOIN is on the screen the server tells this iPhone the moment a payment arrives or confirms, as Sparrow does. Nothing to press.")
                                note("Best effort: iOS decides when a closed app may check, often hours apart, so a notification can be late. This iPhone asks your Electrum server itself; no other server watches your addresses. The notification names the wallet, never an amount.")
                            }
                        }.font(Brand.body).foregroundStyle(Brand.brass).tint(Brand.brass)
                        Toggle(isOn: Binding(get: { background }, set: { on in BitcoinBackground.turn(on: on) { background = $0 } })) {
                            Text("Check in the background too").font(Brand.body).foregroundStyle(Brand.ink)
                        }.tint(Brand.brassFill)
                    }
                    if Parked.quantumVault { ComputerPanel() }
                    CurrencyPanel()
                }
                .padding(20)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) { Lockup(mark: 22, word: 15) }
                ToolbarItem(placement: .cancellationAction) { Button("Home", action: onClose).foregroundStyle(Brand.brass) }
            }
            .navigationDestination(item: $open) { id in WalletPage(id: id) }
            .sheet(isPresented: $adding) { AddWallet(onDone: { w in adding = false; if let w { open = w.id } }) }
            .sheet(isPresented: $showServer) { ServerSheet() }
        }
        .tint(Brand.brass)
        .task { if Demo.mode == "btc-live" { await store.liveCheck() }; if Demo.mode == "btc-vault-search" { await store.vaultSearchCheck() }
            // The sample run of a job sent over the Nostr link: the computer's status line, as the vault page words it.
            if Demo.mode == "btc-vault-nostr", let w = store.wallets.first { VaultNostr.shared.line[w.id] = "Computer: 1.2 billion tries, 0.85 billion a second." } }
        // Live updates run while BITCOIN is on the screen and the app is in front (firmware issue #118).
        .onAppear { BitcoinLive.shared.start() }
        .onDisappear { BitcoinLive.shared.stop() }
        .onChange(of: phase) { _, p in if p == .active { BitcoinLive.shared.start() } else if p == .background { BitcoinLive.shared.stop() } }
        .onChange(of: store.wallets.map { $0.descriptor }) { _, _ in BitcoinLive.shared.restart() }
    }

    private func walletCard(_ w: BitcoinWallet) -> some View {
        let v = store.view(w)
        // A vault's card says where it stands: ready, loaded, spent (7 Dec 2026).
        let state: VaultState? = VaultState(w, v)
        let spent: Bool = state == .spent
        let edge: Color = state.map { $0.filled ? $0.tint.opacity(0.7) : Brand.line } ?? Brand.line
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let d = w.parsed { IconTile(name: kindIcon(d), size: 44, tint: spent ? Brand.grey : Brand.brass) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(w.name).font(Brand.font(18, .bold)).foregroundStyle(spent ? Brand.grey : Brand.ink).lineLimit(1)
                        if let state { VaultPill(state: state) }
                    }
                    Text(w.parsed.map(kindText) ?? "Unreadable wallet").font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey)
            }
            if !spent { BTCText(sats: v?.balance ?? 0, size: 24) }
            if let state { Text(state.line).font(Brand.small).foregroundStyle(state == .open ? Brand.danger : Brand.grey).fixedSize(horizontal: false, vertical: true) }
            if w.data.syncedAt == 0 { Text("Not read from the server yet").font(Brand.small).foregroundStyle(Brand.faint) }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(edge, lineWidth: state?.filled == true ? 1.5 : 1))
    }
}

// MARK: - The owner's currency

/// Which currency amounts are also shown and typed in. None is a real choice: then no price is fetched at all.
struct CurrencyPanel: View {
    @ObservedObject private var store = BitcoinStore.shared
    var body: some View {
        Panel {
            label("Currency")
            Menu {
                Button("None") { store.setCurrency("") }
                ForEach(BitcoinStore.currencies, id: \.self) { c in Button(c) { store.setCurrency(c) } }
            } label: {
                HStack(spacing: 6) {
                    Text(store.currency.isEmpty ? "None: bitcoin and sats only" : store.currency).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.brass)
                }
            }
            if !store.currency.isEmpty, let one = store.fiat(100_000_000) { note("1 BTC is \(one), from mempool.space.") }
            if let p = store.priceProblem { Text(p).font(Brand.small).foregroundStyle(Brand.danger) }
            note(store.currency.isEmpty
                 ? "Choose one to see amounts in it and to type a payment in it."
                 : "The price comes from mempool.space's public price list. The request names no wallet and no address.")
        }
        .task { await store.refreshPrice() }
    }
}

// MARK: - The computer a vault's search can go to (firmware issue #120, VaultNostr)

struct ComputerPanel: View {
    @ObservedObject private var nostr = VaultNostr.shared
    @State private var scanning = false
    @State private var relays = false
    @State private var problem: String?

    var body: some View {
        Panel {
            label("Your computer")
            if let pc = nostr.computer {
                Text("Linked to " + VaultLink.short(pc)).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note("A quantum vault's REMOTE search sends its job there over Nostr, and the answer comes back by itself.")
                Button("Unlink") { nostr.unlink(); problem = nil }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.danger)
            } else {
                Text("No computer linked").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note("For a quantum vault's REMOTE search. On the computer: the Favilla vault page in Chrome, This is my computer: search for a phone. It shows a link code: scan it here once.")
                HStack(spacing: 18) {
                    Button("Scan its link code") { problem = nil; scanning = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                    Button("Paste") { if let s = UIPasteboard.general.string { problem = nostr.link(s) } }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                }
            }
            if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
            if let me = nostr.me { note("This iPhone is " + VaultLink.short(me) + ".") }
            Button("Relays (\(nostr.relays.count))") { relays = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
        }
        .onAppear { nostr.resume() }
        .fullScreenCover(isPresented: $scanning) {
            QRScanner(hint: "Hold the iPhone on the computer's link code.", onResult: { s in
                scanning = false
                if case .text(let t) = s { problem = nostr.link(t) } else { problem = "That is not a link code. Scan the one the computer shows under Link code." }
            }, onCancel: { scanning = false })
        }
        .sheet(isPresented: $relays) { RelaysSheet() }
    }
}

struct RelaysSheet: View {
    @ObservedObject private var nostr = VaultNostr.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("Relays").font(Brand.headline).foregroundStyle(Brand.ink); Spacer(); Button("Close") { dismiss() }.foregroundStyle(Brand.grey) }
                note("A vault's job and the computer's answer go through these Nostr relays, sealed and gift-wrapped (NIP-44, NIP-59): a relay sees only that a message is for a link code, not who sent it or what is in it. The computer's vault page must use at least one of the same relays.")
                Panel {
                    label("One per line")
                    TextEditor(text: $text).font(Brand.body).foregroundStyle(Brand.ink).frame(minHeight: 120).scrollContentBackground(.hidden)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger) }
                }
                BrandButton(title: "SAVE") { if let why = nostr.setRelays(text) { problem = why } else { dismiss() } }
                BrandButton(title: "THE DEFAULT RELAYS", filled: false) { nostr.defaultRelays(); text = nostr.relays.joined(separator: "\n") }
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .onAppear { text = nostr.relays.joined(separator: "\n") }
    }
}

// MARK: - The server

struct ServerSheet: View {
    @ObservedObject private var store = BitcoinStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("Electrum server").font(Brand.headline).foregroundStyle(Brand.ink); Spacer(); Button("Close") { dismiss() }.foregroundStyle(Brand.grey) }
                note("The wallet reads its transactions from an Electrum server, as Sparrow does. Enter your own (Fulcrum, electrs or ElectrumX on your node) as host:port. Port 50002 with TLS is assumed.")
                Panel {
                    label("Your server")
                    TextField("node.example.com:50002", text: $text).font(Brand.body).foregroundStyle(Brand.ink)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger) }
                }
                BrandButton(title: "USE THIS SERVER") {
                    guard let s = ElectrumServer(parse: text) else { problem = "That isn't a server address. Write it as host:port."; return }
                    store.setServer(s); dismiss()
                }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                if !store.usingPublic { BrandButton(title: "GO BACK TO A PUBLIC SERVER", filled: false) { store.setServer(nil); dismiss() } }
                note("A server that signs its own certificate is remembered the first time and refused if it ever shows a different one. Whatever the server says, every transaction is checked against its id, and nothing is signed without the KEY showing it to you.")
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .onAppear { if !store.usingPublic { text = store.server.text } }
    }
}

// MARK: - Adding a wallet

struct AddWallet: View {
    var onDone: (BitcoinWallet?) -> Void
    @ObservedObject private var store = BitcoinStore.shared
    enum Step { case choose, scanBatch, scanSingle, scanVault, multisig, scanCosigner, scanImport, paste }
    @State private var step: Step = Demo.mode == "btc-multisig" ? .multisig : .choose
    @State private var name = ""
    @State private var cosigners: [DescriptorKey] = Demo.mode == "btc-multisig" ? (Descriptor(parse: BitcoinDemo.single)?.keys ?? []) : []
    @State private var threshold = 2
    @State private var pasted = ""
    @State private var problem: String?

    var body: some View {
        switch step {
        case .scanBatch:
            QRScanner(hint: "On the KEY: BITCOIN > Wallets > Single-sig > Send addresses, then 0 to 99. Hold the iPhone on the moving code until it is read.",
                      more: "The KEY sends 100 of its addresses and no key. This iPhone can see those addresses and nothing else: no xpub, and no public key until a coin is spent. Fetch more from the KEY when they run low.", onResult: gotBatch, onCancel: { step = .choose })
        case .scanSingle:
            QRScanner(hint: "On the KEY: \(KeyMenu.watchOnlyKey). Scan the first page.",
                      more: "The KEY sends its account key (xpub). It shows this iPhone every address and public key the wallet will ever have. Simpler, and what Sparrow uses.", onResult: gotSingle, onCancel: { step = .choose })
        case .scanVault:
            QRScanner(hint: "On the KEY: BITCOIN > Wallets > Single-sig > Quantum vault > Show a vault. Choose the vault and enter the spend PIN, then hold the iPhone on the moving code until it is read.",
                      more: "A test, not reviewed yet: keep amounts small. A vault is an address locked by hashes of secret numbers, not by a key a quantum computer could break. It takes one deposit and opens once. This iPhone rebuilds the address from what the KEY shows and takes it only if the two match.", onResult: gotVault, onCancel: { step = .choose })
        case .scanCosigner:
            QRScanner(hint: "On the KEY: \(KeyMenu.shareThisKey). Scan the first page.", onResult: gotCosigner, onCancel: { step = .multisig })
        case .scanImport:
            QRScanner(hint: "Scan a wallet's descriptor, or the multisig file another wallet app shows as a QR code.", onResult: gotImport, onCancel: { step = .choose })
        default:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack { Text(step == .multisig ? "Multisig: scan each KEY" : "Add a wallet").font(Brand.headline).foregroundStyle(Brand.ink); Spacer(); Button("Close") { onDone(nil) }.foregroundStyle(Brand.grey) }
                    if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
                    if step == .choose { choose } else if step == .multisig { multisig } else { paste }
                }
                .padding(20)
            }
            .background(Brand.bg.ignoresSafeArea())
        }
    }

    private func option(_ icon: String, system: Bool = false, _ title: String, _ text: String, tag: String? = nil, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(spacing: 14) {
                IconTile(name: icon, system: system)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Brand.font(17, .bold)).foregroundStyle(Brand.ink)
                    Text(text).font(Brand.small).foregroundStyle(Brand.grey).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if let tag { Text(tag).font(Brand.label).tracking(1.5).foregroundStyle(Brand.brass) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey)
            }
            .padding(14).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var choose: some View {
        option("BtcKeyShield", "Single sig (private)", "Your KEY sends addresses, never a key. Quantum hygiene: no public key leaves the KEY until a coin is spent.", tag: "RECOMMENDED") { problem = nil; step = .scanBatch }
        option("BtcKey", "Single sig (xpub)", "Your KEY sends its full account key. Shows every address. What Sparrow uses.") { problem = nil; step = .scanSingle }
        option("BtcKeyRing", "Multisig", "Several signers, any m of n to spend.") { problem = nil; step = .multisig }
        if Parked.quantumVault {
            option("BtcVault", "Quantum vault", "An address locked by hashes, not by a key. One deposit, opened once. Not reviewed yet: small amounts only.", tag: "TEST") { problem = nil; step = .scanVault }
        }
        option("square.and.arrow.down", system: true, "Made elsewhere", "Scan a wallet from Sparrow or another app.") { problem = nil; step = .scanImport }
        option("doc.on.clipboard", system: true, "Paste a descriptor", Parked.quantumVault ? "wpkh(...), wsh(sortedmulti(...)), or a vault's UR:BYTES lines." : "wpkh(...) or wsh(sortedmulti(...)).") { problem = nil; step = .paste }
    }

    @ViewBuilder private var multisig: some View {
        Panel {
            label("Name")
            TextField("Family vault", text: $name).font(Brand.body).foregroundStyle(Brand.ink)
        }
        Panel {
            label("Signers")
            if cosigners.isEmpty { note("None yet. Add each signer's cosigner key, 2 to 7 of them: KEYs, or other signing devices. Each one shows its cosigner key.") }
            ForEach(Array(cosigners.enumerated()), id: \.offset) { i, k in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Signer \(i + 1) · \(k.fingerprint.hex)").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink)
                        Text("m/" + BIP32Path.text(k.path)).font(Brand.small).foregroundStyle(Brand.grey)
                    }
                    Spacer()
                    Button("Remove") { cosigners.remove(at: i); threshold = min(threshold, max(1, cosigners.count)) }.font(Brand.small).foregroundStyle(Brand.danger)
                }
            }
            if cosigners.count < 7 { Button("Scan a signer's key") { problem = nil; step = .scanCosigner }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
        }
        if cosigners.count >= 2 {
            Panel {
                label("Signatures needed to spend")
                Stepper("\(min(threshold, cosigners.count)) of \(cosigners.count)", value: $threshold, in: 1...cosigners.count).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
            }
        }
        BrandButton(title: "CREATE THE WALLET") {
            let d = Descriptor(kind: .wshSortedMulti(min(threshold, cosigners.count)), keys: cosigners)
            onDone(store.add(name: name, d))
        }
        .disabled(cosigners.count < 2)
        note("After this the app shows the wallet as a QR code for each KEY to register (on the KEY: \(KeyMenu.addTheWallet)). A KEY signs only for a multisig wallet it has registered.")
    }

    @ViewBuilder private var paste: some View {
        Panel {
            label("Descriptor")
            TextField("wpkh([73c5da0a/84h/0h/0h]xpub...)", text: $pasted, axis: .vertical).font(Brand.small).foregroundStyle(Brand.ink)
                .lineLimit(3...8).textInputAutocapitalization(.never).autocorrectionDisabled()
            if Parked.quantumVault { note("Also takes a quantum vault's lock as text: every UR:BYTES line, pasted together.") }
        }
        BrandButton(title: "ADD") {
            // While the vault is parked its lines are not read: they get the ordinary answer below.
            if Parked.quantumVault, let got = BitcoinStore.vault(pasted: pasted) {
                // A vault's lock as text (the "UR:BYTES/..." lines): checked exactly as a scanned one.
                if let lock = got.lock { onDone(store.addVault(lock)) } else { problem = got.problem }
            }
            else if Parked.quantumVault, pasted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("fvpl(") {
                problem = "A vault is added from the KEY's code: scan it (Quantum vault), or paste its UR:BYTES lines here."
            }
            else if let d = Descriptor(parse: pasted) { onDone(store.add(name: name, d)) }
            else if let c = Exchange.descriptor(multisigConfig: pasted) { onDone(store.add(name: c.name, c.descriptor)) }
            else { problem = "That isn't a descriptor this wallet reads. It takes wpkh(...) and wsh(sortedmulti(...)), with the fingerprint and path in square brackets" + (Parked.quantumVault ? ", or a vault's UR:BYTES lines." : ".") }
        }
        .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func offered(_ s: Scanned) -> [Exchange.OfferedKey] {
        switch s {
        case .text(let t): return Exchange.keys(text: t)
        case .ur(let type, let cbor): return Exchange.keys(type: type, payload: cbor)
        }
    }

    private func gotBatch(_ s: Scanned) {
        let read = BitcoinStore.batch(s)
        guard let set = read.set else { problem = read.problem; step = .choose; return }
        let added = store.addBatch(set)
        if let w = added.wallet { onDone(w) } else { problem = added.problem; step = .choose }
    }

    private func gotVault(_ s: Scanned) {
        let read = BitcoinStore.vault(s)
        guard let lock = read.lock else { problem = read.problem; step = .choose; return }
        onDone(store.addVault(lock))
    }

    private func gotSingle(_ s: Scanned) {
        guard let k = offered(s).first(where: { !$0.multisig }) else {
            problem = "That code has no single-sig wallet in it. On the KEY: \(KeyMenu.watchOnlyKey)."; step = .choose; return
        }
        onDone(store.add(name: "Favilla KEY", Descriptor(kind: .wpkh, keys: [k.key])))
    }

    private func gotCosigner(_ s: Scanned) {
        step = .multisig
        guard let k = offered(s).first(where: { $0.multisig }) else { problem = "That code has no cosigner key in it. On the KEY: \(KeyMenu.shareThisKey)."; return }
        if cosigners.contains(where: { $0.key.publicKey == k.key.key.publicKey }) { problem = "That signer is already in the list."; return }
        problem = nil
        cosigners.append(k.key)
        threshold = min(max(threshold, 1), cosigners.count)
    }

    private func gotImport(_ s: Scanned) {
        var text: String?
        switch s {
        case .text(let t): text = t
        case .ur(let type, let cbor): if type == "bytes", let d = URCBOR.decode(cbor)?.data { text = String(decoding: d, as: UTF8.self) }
        }
        if let t = text, let d = Descriptor(parse: t) { onDone(store.add(name: "", d)); return }
        if let t = text, let c = Exchange.descriptor(multisigConfig: t) { onDone(store.add(name: c.name, c.descriptor)); return }
        problem = "That code isn't a wallet this app reads (a descriptor, or a multisig file as text)."; step = .choose
    }
}

// MARK: - One wallet

struct WalletPage: View {
    let id: UUID
    @ObservedObject private var store = BitcoinStore.shared
    @Environment(\.dismiss) private var dismiss
    enum Tab: String, CaseIterable { case history = "History", receive = "Receive", send = "Send", coins = "Coins" }
    @State private var tab: Tab = (Demo.mode == "btc-receive" || Demo.mode == "btc-vault" || Demo.mode?.hasPrefix("btc-address") == true) ? .receive : (Demo.mode?.hasPrefix("btc-send") == true || Demo.mode == "btc-vault-send" || Demo.mode == "btc-vault-sign" || Demo.mode == "btc-vault-job" || Demo.mode == "btc-vault-remote" || Demo.mode == "btc-vault-nostr" || Demo.mode == "btc-vault-v2") ? .send : Demo.mode == "btc-wallet-coins" ? .coins : .history
    @State private var chosen = Set<String>()         // coin control: empty means every coin
    @State private var showInfo = Demo.mode == "btc-wallet-info" || Demo.mode == "btc-only-info"
    @State private var receiveIndex: UInt32?
    @State private var tapped: String?                // a transaction row was tapped: its id
    @State private var bumping: Spend.Stuck?          // Send is set up to replace this waiting payment at a higher fee (firmware issue #117)
    @State private var showAddresses = Demo.mode == "btc-addresses" || Demo.mode == "btc-address-search"
    @State private var moving = Demo.mode == "btc-send-move"   // Send is set up to move the exposed coins to a fresh address
    @State private var fetching = false               // scanning the next batch of addresses from the KEY
    @State private var batchNote: String?
    @State private var showLow = Demo.mode == "btc-only-wallet"                // the addresses chip was tapped: its panel is open
    @State private var showExposed = Demo.mode == "btc-wallet-coins"   // the exposed chip was tapped: its panel is open

    private var wallet: BitcoinWallet? { store.wallets.first { $0.id == id } }

    var body: some View {
        Group {
            if let w = wallet, let d = w.parsed, let v = store.view(w) { page(w, d, v) }
            else { Text("This wallet is gone.").font(Brand.body).foregroundStyle(Brand.grey) }
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Brand.bg, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { Lockup(mark: 22, word: 15) }
            ToolbarItem(placement: .primaryAction) { Button { showInfo = true } label: { Image(systemName: "info.circle") }.foregroundStyle(Brand.brass).accessibilityLabel("Wallet details") }
        }
        .sheet(isPresented: $showInfo) { if let w = wallet { WalletInfo(wallet: w, onDelete: { showInfo = false; store.remove(id); dismiss() }) } }
        .confirmationDialog("Transaction", isPresented: Binding(get: { tapped != nil }, set: { if !$0 { tapped = nil } }), titleVisibility: .visible, presenting: tapped) { txid in
            if let w = wallet, let d = w.parsed, let s = Spend.stuck(wallet: d, data: w.data, txid: txid) {
                Button("Bump fee") { chosen = []; moving = false; bumping = s; tab = .send }
            }
            Button("Open in mempool.space") { if let u = URL(string: "https://mempool.space/tx/" + txid) { UIApplication.shared.open(u) } }
            Button("Copy the transaction id") { UIPasteboard.general.string = txid }
            Button("Cancel", role: .cancel) {}
        } message: { txid in
            Text(txid + changeNote(txid) + "\n\nmempool.space is a public site: it sees that this iPhone looked up this transaction.")
        }
        .sheet(isPresented: $fetching) {
            QRScanner(hint: "On the KEY: BITCOIN > Wallets > Single-sig > Send addresses, then " + batchLabel(wallet?.parsed?.addresses?.nextBatch ?? 0) + ". Hold the iPhone on the moving code until it is read.",
                      onResult: gotBatch, onCancel: { fetching = false })
                .padding(20).background(Brand.bg.ignoresSafeArea())
        }
        .sheet(isPresented: $showAddresses) {
            if let w = wallet, let d = w.parsed, let v = store.view(w) {
                AddressBook(wallet: w, descriptor: d, view: v) { i in receiveIndex = i; showAddresses = false; tab = .receive }
            }
        }
        .task {
            // Sample run: the exposed coin chosen, Send set up to move it.
            if Demo.mode == "btc-send-bump", let w = wallet, let d = w.parsed, let id = store.view(w)?.rows.first(where: { $0.height == 0 && $0.delta < 0 })?.txid {
                bumping = Spend.stuck(wallet: d, data: w.data, txid: id)
            }
            if Demo.mode == "btc-send-move", let w = wallet, let v = store.view(w) {
                let ids: [String] = v.exposedCoins.map { $0.id }
                chosen = Set<String>(ids)
            }
            await store.refreshPrice(); if wallet?.data.syncedAt == 0 { await store.sync(id) }
        }
    }

    private func page(_ w: BitcoinWallet, _ d: Descriptor, _ v: WalletView) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // The owner's layout (15 Dec 2026, as the Android page): symbol and name centred, the kind under them, the balance centred.
                VStack(spacing: 2) {
                    HStack(spacing: 8) {
                        Image(kindIcon(d)).resizable().scaledToFit().frame(width: d.isVault ? 24 : 20, height: d.isVault ? 24 : 20).foregroundStyle(Brand.brass)
                        Text(w.name).font(Brand.font(18, .bold)).foregroundStyle(Brand.ink).lineLimit(1)
                    }
                    Text(kindText(d)).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1).minimumScaleFactor(0.8)
                    if let state = VaultState(w, v) {
                        VaultPill(state: state).padding(.top, 6)
                        Text(state.line).font(Brand.small).foregroundStyle(state == .open ? Brand.danger : Brand.grey).multilineTextAlignment(.center)
                    }
                    BTCText(sats: v.balance, size: 34).padding(.top, 12)
                    Text("\(Amount.sats(v.balance)) sats" + (store.fiat(v.balance).map { " · " + $0 } ?? "")).font(Brand.small).foregroundStyle(Brand.grey)
                    if v.unconfirmed != 0 { Text("\(v.unconfirmed > 0 ? "+" : "-")\(Amount.sats(UInt64(abs(v.unconfirmed)))) sats unconfirmed").font(Brand.small).foregroundStyle(Brand.brass).padding(.top, 2) }
                }
                .frame(maxWidth: .infinity)
                HStack(spacing: 10) {
                    Button { Task { await store.sync(id) } } label: {
                        HStack(spacing: 8) {
                            if store.syncing == id { ProgressView().controlSize(.small).tint(Brand.brass) } else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.brass) }
                            Text(store.syncing == id ? (store.progress.isEmpty ? "Reading" : store.progress) : syncedText(w)).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
                        }
                        .padding(.horizontal, 12).frame(minHeight: 36).overlay(Capsule().stroke(Brand.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain).disabled(store.syncing != nil)
                    Spacer()
                }
                if let p = store.problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
                if store.live {
                    HStack(spacing: 6) {
                        Circle().fill(Brand.good).frame(width: 7, height: 7)
                        Text("Live" + (store.liveNote[id].map { " · " + $0 } ?? "")).font(Brand.small).foregroundStyle(Brand.good)
                    }
                }
                if d.isMultisig && !w.registered {
                    Panel {
                        Text("Register this wallet on each KEY").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                        note("A KEY signs only for a multisig wallet it has registered. Open the details and show each KEY the wallet's QR code.")
                        Button("Show the QR code") { showInfo = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                    }
                }
                if d.isVault { vaultPanel(v) }
                chips(d, v)
                if let set = d.addresses { addressesPanel(set, v) }
                if !v.exposedCoins.isEmpty && !moving && showExposed { exposedPanel(v) }
                tabBar.onChange(of: tab) { _, now in if now != .send { bumping = nil; if moving { moving = false; chosen = [] } } }
                switch tab {
                case .history: history(v)
                case .receive:
                    if d.isVault { vaultReceive(d, v) } else { receive(d, v) }
                case .send:
                    if let lock = d.vault { VaultSend(wallet: w, lock: lock, view: v, onSent: { tab = .history; Task { await store.sync(id) } }) } else {
                        SendFlow(wallet: w, descriptor: d, view: v, chosen: $chosen, moveTo: moving ? v.nextReceive : nil, bumping: bumping,
                                 onSent: { tab = .history; chosen = []; moving = false; bumping = nil; Task { await store.sync(id) } })
                            .id(bumping?.txid ?? "pay")
                    }
                case .coins: coins(v)
                }
            }
            .padding(20)
        }
    }

    /// The small flags under the balance (5 Dec 2026): addresses left, coins behind an exposed key. A tap opens the words and buttons.
    @ViewBuilder private func chips(_ d: Descriptor, _ v: WalletView) -> some View {
        let exposed: Int = moving || d.isVault ? 0 : v.exposedCoins.count      // a vault says its own (vaultPanel)
        if d.addresses != nil || exposed > 0 {
            HStack(spacing: 8) {
                if let set = d.addresses {
                    let left: Int = set.unused(change: false, from: v.nextReceive)
                    let low: Bool = left < AddressSet.lowReceive || set.unused(change: true, from: v.nextChange) < AddressSet.lowChange
                    let text: String = left == 1 ? "1 address left" : "\(left) addresses left"
                    chip("list.number", text, alert: low, open: showLow) { showLow.toggle() }
                }
                if exposed > 0 {
                    let text: String = exposed == 1 ? "1 coin exposed" : "\(exposed) coins exposed"
                    chip("eye", text, alert: true, open: showExposed) { showExposed.toggle() }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func chip(_ symbol: String, _ text: String, alert: Bool, open: Bool, _ go: @escaping () -> Void) -> some View {
        let tint: Color = alert ? Brand.danger : Brand.brass
        let edge: Color = alert ? Brand.danger.opacity(0.45) : Brand.line
        return Button(action: go) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(text).font(Brand.font(13, .semibold)).foregroundStyle(Brand.ink).lineLimit(1)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Brand.grey)
            }
            .padding(.horizontal, 12).frame(minHeight: 44).background(Brand.card).clipShape(Capsule()).overlay(Capsule().stroke(edge, lineWidth: 1))
        }
        .buttonStyle(.plain).accessibilityHint(open ? "Hides the details" : "Shows the details")
    }

    private var tabBar: some View {
        HStack(spacing: 10) {
            ForEach(Tab.allCases, id: \.self) { t in tabButton(t) }
        }
    }

    /// The owner's tabs (15 Dec 2026, as the Android page): four buttons, the chosen one filled brass.
    private func tabButton(_ t: Tab) -> some View {
        let on: Bool = tab == t
        let traits: AccessibilityTraits = on ? .isSelected : []
        return Button { tab = t } label: {
            VStack(spacing: 3) {
                tabIcon(t)
                Text(t.rawValue).font(Brand.font(11, .semibold)).lineLimit(1)
            }
            .foregroundStyle(on ? Brand.onBrass : Brand.grey)
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(on ? Brand.brassFill : Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Color.clear : Brand.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(traits)
    }

    @ViewBuilder private func tabIcon(_ t: Tab) -> some View {
        switch t {
        case .history: Image("BtcHistory").resizable().scaledToFit().frame(width: 20, height: 20)
        case .receive: Image(systemName: "arrow.down.left").font(.system(size: 16, weight: .semibold)).frame(width: 20, height: 20)
        case .send: Image(systemName: "arrow.up.right").font(.system(size: 16, weight: .semibold)).frame(width: 20, height: 20)
        case .coins: Image("BtcCoins").resizable().scaledToFit().frame(width: 20, height: 20)
        }
    }

    /// For a payment whose change is not on any address this iPhone holds (firmware issue #119): say so, plainly.
    private func changeNote(_ txid: String) -> String {
        guard let w = wallet, store.view(w)?.rows.first(where: { $0.txid == txid })?.changeNotHeld == true else { return "" }
        return "\n\nThis payment's change went to an address this iPhone doesn't hold, so it is shown as leaving the wallet whole. It has not been lost: fetch the next batch of addresses from the KEY and it will be counted."
    }

    private func gotBatch(_ s: Scanned) {
        fetching = false
        let read = BitcoinStore.batch(s)
        guard let set = read.set else { batchNote = read.problem; return }
        guard set.fingerprint == wallet?.parsed?.fingerprint else { batchNote = "That batch is from another KEY (\(set.fingerprint.hex)). Nothing was taken."; return }
        let added = store.addBatch(set)
        batchNote = added.problem ?? "Addresses added."
        if added.wallet != nil { Task { await store.sync(id) } }
    }

    /// An address-only wallet: how many unused addresses this iPhone still holds, and how to fetch more.
    @ViewBuilder private func addressesPanel(_ set: AddressSet, _ v: WalletView) -> some View {
        let receiveLeft = set.unused(change: false, from: v.nextReceive)
        let changeLeft = set.unused(change: true, from: v.nextChange)
        let low = receiveLeft < AddressSet.lowReceive || changeLeft < AddressSet.lowChange
        let out = receiveLeft == 0 || changeLeft == 0
        // Out of addresses is never hidden behind the chip; nor is what the last scan said.
        if showLow || out || batchNote != nil {
            let title: String = out ? "Out of addresses" : low ? "Running low on addresses" : "Addresses from the KEY"
            Panel {
                Text(title).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note(lowText(receiveLeft, changeLeft, set.nextBatch))
                Button("Scan the next batch") { batchNote = nil; fetching = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                if let b = batchNote { note(b) }
            }
        }
    }

    private func lowText(_ receiveLeft: Int, _ changeLeft: Int, _ next: UInt32) -> String {
        let r: String = receiveLeft == 1 ? "1 unused receive address" : "\(receiveLeft) unused receive addresses"
        let c: String = changeLeft == 1 ? "1 change address" : "\(changeLeft) change addresses"
        let which: String = batchLabel(next)
        return "This iPhone holds \(r) and \(c) for this wallet. The KEY has the rest. On the KEY: BITCOIN > Wallets > Single-sig > Send addresses, then choose \(which)."
    }

    /// The coins that sit behind a public key the chain has already seen (5 Dec 2026).
    /// The KEY signs for 8 coins at a time, so a move takes the 8 largest.
    private func exposedToMove(_ v: WalletView) -> [Coin] {
        Array(v.exposedCoins.sorted { $0.value > $1.value }.prefix(PSBT.limitInputs))
    }

    private func exposedPanel(_ v: WalletView) -> some View {
        let all = v.exposedCoins
        let total: UInt64 = all.reduce(0) { $0 + $1.value }
        let title = all.count == 1 ? "1 coin needs attention" : "\(all.count) coins need attention"
        let one = all.count == 1
        let sits: String = one ? "It sits on an address" : "They sit on addresses"
        let it: String = one ? "it" : "them"
        let amount: String = Amount.btc(total)
        let why: String = "\(sits) this wallet has already spent from, so the public key is on the blockchain for anyone to read. \(amount) BTC. Moving \(it) to a fresh address puts \(it) behind a key nobody has seen."
        return Panel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 14)).foregroundStyle(Brand.danger)
                Text(title).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
            }
            note(why)
            if all.count > PSBT.limitInputs { note("The KEY signs for \(PSBT.limitInputs) coins at a time: a move takes the \(PSBT.limitInputs) largest, then the rest.") }
            HStack(spacing: 18) {
                Button("Move to a fresh address") {
                    let ids: [String] = exposedToMove(v).map { $0.id }
                    chosen = Set<String>(ids)
                    moving = true
                    tab = .send
                }
                .font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                Button("Show the coins") { tab = .coins }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
            }
        }
    }

    private func syncedText(_ w: BitcoinWallet) -> String {
        guard w.data.syncedAt > 0 else { return "Read from the server" }
        let f = DateFormatter(); f.dateFormat = "d MMM, HH:mm"
        return "Read " + f.string(from: Date(timeIntervalSince1970: TimeInterval(w.data.syncedAt))) + (w.data.tip > 0 ? " · block \(w.data.tip)" : "")
    }

    @ViewBuilder private func history(_ v: WalletView) -> some View {
        if v.rows.isEmpty { note("No transactions yet. Receive shows an address to pay into.") }
        else {
            Text("HISTORY").font(Brand.label).tracking(2).foregroundStyle(Brand.brass)
            VStack(spacing: 0) {
                ForEach(Array(v.rows.enumerated()), id: \.element.txid) { i, r in
                    if i > 0 { Divider().overlay(Brand.line) }
                    Button { tapped = r.txid } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: rowSymbol(r.height, r.delta)).font(.system(size: 14, weight: .bold))
                            .foregroundStyle(rowTint(r.height, r.delta)).frame(width: 30, height: 30).background(Brand.bg).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.height == 0 ? "Unconfirmed" : when(r.time)).font(Brand.font(15, .semibold)).foregroundStyle(r.height == 0 ? Brand.brass : Brand.ink)
                            Text(r.height == 0 ? "Waiting for a block" : r.confirmations < 6 ? "\(r.confirmations) of 6 confirmations" : String(r.txid.prefix(10)) + "…").font(Brand.small).foregroundStyle(Brand.grey)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text((r.delta >= 0 ? "+" : "-") + Amount.btc(UInt64(abs(r.delta)))).font(Brand.font(15, .semibold)).monospacedDigit().foregroundStyle(r.delta >= 0 ? Brand.good : Brand.ink)
                            if let f = r.fee { Text("fee \(Amount.sats(f))").font(Brand.small).foregroundStyle(Brand.grey) }
                            if r.changeNotHeld { Text("change not held").font(Brand.small).foregroundStyle(Brand.danger) }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            note("Tap a transaction to open it in mempool.space or copy its id. A payment of yours that is still waiting can have its fee bumped from there.")
        }
    }

    /// A row's symbol: a clock while it waits for a block, then the arrow in or out.
    private func rowSymbol(_ height: Int, _ delta: Int64) -> String {
        if height == 0 { return "clock" }
        return delta >= 0 ? "arrow.down.left" : "arrow.up.right"
    }

    private func rowTint(_ height: Int, _ delta: Int64) -> Color {
        if height == 0 { return Brand.brass }
        return delta >= 0 ? Brand.good : Brand.ink
    }

    private func when(_ t: Int?) -> String {
        guard let t else { return "Confirmed" }
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy, HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    @ViewBuilder private func receive(_ d: Descriptor, _ v: WalletView) -> some View {
        let index = receiveIndex ?? v.nextReceive
        if let addr = d.address(change: false, index: index) {
            QRCard(text: "bitcoin:" + addr.uppercased())
            Panel {
                label("Address " + String(index + 1) + (index == v.nextReceive ? " · unused" : v.isSpentFrom(change: false, index: index) ? " · spent from" : index < v.nextReceive ? " · used before" : ""))
                Text(addr).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 18) {
                    Button("Copy") { UIPasteboard.general.string = addr }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                    Button("Next address") { receiveIndex = index + 1 }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                    Button("All addresses") { showAddresses = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                }
                if index != v.nextReceive { Button("Back to the next unused address") { receiveIndex = nil }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
            }
            if v.isSpentFrom(change: false, index: index) {
                Text("This wallet has spent from this address, so its public key is on the blockchain. Anything paid here sits behind a key that is already known. Use the next unused address.")
                    .font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            }
            if !d.isAddressOnly && index >= v.nextReceive + UInt32(WalletSync.gap) {
                Text(verbatim: "This address is more than \(WalletSync.gap) past the last one used. The wallet only looks \(WalletSync.gap) ahead, as other wallets do, so a payment here will not show in the balance until the addresses before it are used. The bitcoin would still be yours and the KEY could still spend it.")
                    .font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            }
            note("Before a large payment, prove the address is your KEY's: on the KEY choose BITCOIN > RECEIVE > Verify address and scan this code. The KEY says whether it is address \(index + 1) of this wallet.")
        } else if let set = d.addresses {
            Panel {
                Text("Address \(index + 1) is not on this iPhone").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note("This wallet holds the addresses the KEY has sent, not the key that makes them. On the KEY: BITCOIN > Wallets > Single-sig > Send addresses, then choose " + batchLabel(set.nextBatch) + ".")
                Button("Scan the next batch") { batchNote = nil; fetching = true }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                if index != v.nextReceive { Button("Back to the next unused address") { receiveIndex = nil }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
            }
        }
    }

    // MARK: A quantum-safe vault (6 Dec 2026, firmware issues #115 and #116): one address, one deposit, opened once

    /// Payments that have arrived at the vault. More than one is a problem: the KEY opens a vault once, for one coin.
    private func vaultDeposits(_ v: WalletView) -> Int { v.rows.filter { $0.delta > 0 }.count }

    @ViewBuilder private func vaultPanel(_ v: WalletView) -> some View {
        // The KEY has answered and the payment is not on the chain: the openings are out (firmware issues #115, #118).
        if wallet?.vaultTx != nil && !v.coins.isEmpty {
            Panel {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.danger)
                    Text("This vault is open and its payment is not sent").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                }
                note("The KEY has given its answer for this vault, and the payment is not on the network yet. Go to Send and tap SEND IT NOW.")
            }
        }
        Panel {
            label("Test")
            note("Quantum vaults are a test and have not been reviewed yet. Keep amounts small.")
            if !Parked.quantumVault { note("Quantum vaults are not in this release. This one stays here so you can see it. Spending it needs a KEY whose firmware has the quantum vault.") }
        }
        if vaultDeposits(v) > 1 {
            Panel {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.danger)
                    Text("More than one payment has arrived").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                }
                note("A vault takes one deposit. The KEY opens a vault once, and that spends one coin, so any other coin here cannot be spent through the KEY. Do not send to this address again.")
            }
        }
    }

    @ViewBuilder private func vaultReceive(_ d: Descriptor, _ v: WalletView) -> some View {
        let number: String = String(d.vault?.index ?? 0)
        if v.rows.isEmpty, let addr = d.address(change: false, index: 0) {
            QRCard(text: "bitcoin:" + addr.uppercased())
            Panel {
                label("Vault " + number + " · one deposit only")
                Text("One deposit only. Send the whole amount in one payment.").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text(addr).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button("Copy") { UIPasteboard.general.string = addr }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
            }
            note("Check it against the KEY before paying: the KEY's card for Vault " + number + " ends with the same 6 characters, " + String(addr.suffix(6)) + ".")
            note("After the deposit this address is not shown again. For another deposit, make the next vault on the KEY: Quantum vault > Show a vault, the next number.")
        } else {
            Panel {
                Text("This vault has had its deposit").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note("A vault takes one deposit and opens once, so its address is not shown again. For another deposit, make the next vault on the KEY: BITCOIN > Wallets > Single-sig > Quantum vault > Show a vault, the next number, and add it here.")
            }
        }
    }

    @ViewBuilder private func coins(_ v: WalletView) -> some View {
        if v.coins.isEmpty { note("No coins to spend.") }
        else {
            note(chosen.isEmpty ? "Send spends from all of these, largest first. Tap coins to choose which ones a payment may use." : "\(chosen.count) chosen. Send will use only these.")
            VStack(spacing: 0) {
                ForEach(Array(v.coins.enumerated()), id: \.element.id) { i, c in
                    if i > 0 { Divider().overlay(Brand.line) }
                    Button { if chosen.contains(c.id) { chosen.remove(c.id) } else { chosen.insert(c.id) } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: chosen.contains(c.id) ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(chosen.contains(c.id) ? Brand.brass : Brand.faint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Amount.btc(c.value)).font(Brand.font(15, .semibold)).monospacedDigit().foregroundStyle(Brand.ink)
                                Text((c.change ? "Change \(c.index + 1)" : "Address \(c.index + 1)") + (c.height == 0 ? " · unconfirmed" : "")).font(Brand.small).foregroundStyle(Brand.grey)
                                if c.exposed {
                                    HStack(spacing: 5) {
                                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                                        Text("Public key exposed: this address has been spent from").font(Brand.small)
                                    }
                                    .foregroundStyle(Brand.danger)
                                }
                            }
                            Spacer()
                            Text(String(c.txid.prefix(8)) + "…:\(c.vout)").font(Brand.small).foregroundStyle(Brand.faint)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                    }.buttonStyle(.plain)
                }
            }
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            if !chosen.isEmpty { Button("Use all coins again") { chosen = [] }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
            note(v.exposedCoins.isEmpty
                 ? "None of these coins has its public key on the blockchain: each sits on an address this wallet has never spent from."
                 : "A coin is marked when its address has been spent from before. A spend publishes the address's public key, and the coin now sits behind that known key.")
        }
    }
}

// MARK: - Every address (Receive > All addresses)

struct AddressBook: View {
    let wallet: BitcoinWallet
    let descriptor: Descriptor
    let view: WalletView
    var onPick: (UInt32) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var change = false
    @State private var query = Demo.mode == "btc-address-search" ? "101010" : ""
    @State private var shown = 30

    /// What the wallet's transactions say about its addresses: which have been paid to, and what sits on each now.
    private var used: Set<Data> {
        var out = Set<Data>()
        for st in wallet.data.txs.values { if let raw = Data(hex: st.raw), let t = BitcoinTx(raw) { for o in t.outputs { out.insert(o.script) } } }
        return out
    }
    private func held(_ index: UInt32) -> UInt64 { view.coins.filter { $0.change == change && $0.index == index }.reduce(0) { $0 + $1.value } }

    /// How many rows to list: an address-only wallet has only the addresses the KEY has sent.
    private var listed: Int {
        guard let set = descriptor.addresses else { return shown }
        return min(shown, set.unused(change: change, from: 0))
    }

    /// The number typed, as an address number from 1; nil when it is not one.
    private var wanted: UInt32? {
        let t = query.trimmingCharacters(in: .whitespaces)
        guard let n = UInt32(t), n >= 1, n <= 0x7FFF_FFFF else { return nil }
        return n - 1
    }

    var body: some View {
        let usedScripts = used
        let next = change ? view.nextChange : view.nextReceive
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("All addresses").font(Brand.headline).foregroundStyle(Brand.ink); Spacer(); Button("Close") { dismiss() }.foregroundStyle(Brand.grey) }
                Picker("", selection: $change) { Text("Receive").tag(false); Text("Change").tag(true) }.pickerStyle(.segmented)
                Panel {
                    label("Go to address number")
                    TextField("101010", text: $query).font(Brand.font(20, .bold)).foregroundStyle(Brand.ink).keyboardType(.numberPad)
                    if !query.isEmpty && wanted == nil { Text("Type a number from 1 to 2147483647.").font(Brand.small).foregroundStyle(Brand.danger) }
                }
                if let i = wanted {
                    VStack(spacing: 0) { row(i, usedScripts, next) }.background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                    if !descriptor.isAddressOnly && i >= next + UInt32(WalletSync.gap) {
                        Text(verbatim: "Address \(i + 1) is more than \(WalletSync.gap) past the last one used. The wallet only looks \(WalletSync.gap) ahead, so a payment to it will not show in the balance until the addresses before it are used.")
                            .font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(0..<listed, id: \.self) { n in
                            if n > 0 { Divider().overlay(Brand.line) }
                            row(UInt32(n), usedScripts, next)
                        }
                    }
                    .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                    if listed == shown { BrandButton(title: "SHOW 30 MORE", filled: false) { shown += 30 } }
                    else if descriptor.isAddressOnly { note("That is every \(change ? "change" : "receive") address this iPhone holds. The KEY has the rest: Send addresses, on the KEY.") }
                }
                note(change
                     ? "Change addresses are where the rest of a spent coin comes back to. The wallet picks them itself; they are listed to check against the KEY or another wallet."
                     : "Tap a receive address to show its QR code. Every one of these belongs to this wallet and the KEY can spend from any of them.")
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
    }

    private func shownAddress(_ addr: String) -> String { addr.isEmpty ? "Not on this iPhone: the KEY has it" : addr }
    private func rowStatus(_ i: UInt32, addr: String, sats: UInt64, isUsed: Bool, next: UInt32) -> String {
        if addr.isEmpty {
            let per: UInt32 = change ? AddressSet.changePerBatch : AddressSet.receivePerBatch
            return "On the KEY, Send addresses: " + batchLabel(i / per)
        }
        if sats > 0 { return "\(Amount.btc(sats)) BTC here" }
        if isUsed { return "Used before, empty now" }
        return i == next ? "Next unused" : "Unused"
    }

    @ViewBuilder private func row(_ i: UInt32, _ usedScripts: Set<Data>, _ next: UInt32) -> some View {
        let addr = descriptor.address(change: change, index: i) ?? ""
        let isUsed = descriptor.scriptPubKey(change: change, index: i).map { usedScripts.contains($0) } ?? false
        let sats = held(i)
        Button { if addr.isEmpty { return }; if !change { onPick(i) } else { UIPasteboard.general.string = addr } } label: {
            HStack(alignment: .center, spacing: 12) {
                Text(verbatim: String(i + 1)).font(Brand.font(15, .bold)).monospacedDigit().foregroundStyle(Brand.brass).frame(minWidth: 34, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(shownAddress(addr)).font(Brand.font(13, .semibold)).foregroundStyle(addr.isEmpty ? Brand.grey : Brand.ink).lineLimit(1).truncationMode(.middle)
                    Text(rowStatus(i, addr: addr, sats: sats, isUsed: isUsed, next: next))
                        .font(Brand.small).foregroundStyle(sats > 0 ? Brand.good : i == next ? Brand.brass : Brand.grey)
                    if view.isSpentFrom(change: change, index: i) {
                        Text(sats > 0 ? "Spent from before: its public key is exposed" : "Spent from: do not reuse").font(Brand.small).foregroundStyle(Brand.danger)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: change ? "doc.on.doc" : "qrcode").font(.system(size: 14, weight: .semibold)).foregroundStyle(Brand.grey)
            }
            .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((change ? "Change address " : "Address ") + "\(i + 1)")
    }
}

// MARK: - A wallet's details

struct WalletInfo: View {
    let wallet: BitcoinWallet
    var onDelete: () -> Void
    @ObservedObject private var store = BitcoinStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sure = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("Wallet details").font(Brand.headline).foregroundStyle(Brand.ink); Spacer(); Button("Close") { store.rename(wallet.id, name.isEmpty ? wallet.name : name); dismiss() }.foregroundStyle(Brand.grey) }
                Panel { label("Name"); TextField("Name", text: $name).font(Brand.body).foregroundStyle(Brand.ink) }
                if let d = wallet.parsed {
                    if d.isMultisig {
                        Panel {
                            label("Register on each KEY")
                            note("On the KEY: \(KeyMenu.addTheWallet), then scan this. Do it once on every KEY that signs for this wallet, and check the KEY shows \(d.threshold) of \(d.keys.count).")
                            AnimatedQR(make: { n in Exchange.multisigConfigEncoder(name: wallet.name, d, maxFragment: n) ?? UREncoder(type: "bytes", cbor: Data([0x40])) })
                            if !wallet.registered { Button("My KEYs have registered it") { store.setRegistered(wallet.id) }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass) }
                        }
                    }
                    if let lock = d.vault {
                        Panel {
                            label("Quantum vault " + String(lock.index) + " · test")
                            Text(d.address(change: false, index: 0) ?? "").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            note("Lock " + lock.version + (lock.tagged ? " (the lock with tags)" : " (the lock with pins)") + ", level " + String(lock.level) + (lock.level >= 88 ? " (256 times the forgery work of level 80, and 256 times the search to spend it)" : "") + ". The address is locked by hashes of " + String(lock.n) + " secret numbers the KEY makes from its words, not by a key. This iPhone holds the public lock only: it rebuilt the address from it and checked the two match. It cannot spend. One deposit, opened once. Not reviewed yet.")
                        }
                    } else {
                    Panel {
                        label(d.isMultisig ? "Signers" : "Signer")
                        ForEach(Array(d.keys.enumerated()), id: \.offset) { _, k in
                            Text("\(k.fingerprint.hex) · m/\(BIP32Path.text(k.path))").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink)
                        }
                        if d.isAddressOnly { Text("\(d.fingerprint.hex) · m/84h/0h/0h").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink) }
                    }
                    }
                    if d.isVault {
                        // For the KEY's proof tool (firmware issue #115): the lock as kept, to copy.
                        Panel {
                            label("Public lock (for the proof)")
                            note("It holds the top part of each of this vault's secrets: enough to search, not to spend. Share it only after the vault is spent.")
                            Button("Copy the public lock") { UIPasteboard.general.string = wallet.descriptor }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                        }
                    } else if let set = d.addresses {
                        Panel {
                            label("Addresses on this iPhone")
                            Text("\(set.receive.count) receive · \(set.change.count) change").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                            note("Single sig (private): an address-only wallet. The KEY sent these addresses and no key: this iPhone holds no xpub, and learns an address's public key only when a coin is spent from it. It cannot work out any other address. Fetch more from the KEY when they run low.")
                        }
                    } else {
                    Panel {
                        label("Descriptor")
                        Text(wallet.descriptor).font(Brand.font(12)).foregroundStyle(Brand.grey).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Button("Copy") { UIPasteboard.general.string = wallet.descriptor }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                        note("Public keys only: it shows this wallet's balance to whoever has it, and cannot spend. It opens the same wallet in Sparrow.")
                        if !d.isMultisig { note("This is the wallet's full key (xpub): it shows this iPhone, and anyone who gets a copy, every address and public key the wallet will ever have. A Single sig (private) wallet holds none of that.") }
                    }
                    }
                }
                Button(sure ? "Tap again to remove it from this iPhone" : "Remove this wallet") { if sure { onDelete() } else { sure = true } }.font(Brand.font(15)).foregroundStyle(Brand.danger)
                note("Removing it here forgets the watch-only copy. The bitcoin stays where it is, under the keys on your KEY.")
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .onAppear { name = wallet.name }
    }
}

// MARK: - Sending

struct SendFlow: View {
    let wallet: BitcoinWallet
    let descriptor: Descriptor
    let view: WalletView
    @Binding var chosen: Set<String>
    /// Set when the chosen coins are being moved to the wallet's own receive address of this number (exposed keys, 5 Dec 2026).
    var moveTo: UInt32? = nil
    /// Set when this replaces one of the wallet's waiting payments at a higher fee (bump fee, firmware issue #117).
    var bumping: Spend.Stuck? = nil
    var onSent: () -> Void
    @ObservedObject private var store = BitcoinStore.shared

    enum Step { case form, review, sign, scan, scanAddress, ready, sent }
    @State private var step: Step = Demo.mode == "btc-send-review" ? .review : Demo.mode == "btc-send-sign" ? .sign : .form   // the sample runs build the payment in onAppear
    @State private var address = Demo.mode?.hasPrefix("btc-send") == true ? "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4" : ""
    @State private var amount = Demo.mode == "btc-send-fiat" ? "250" : Demo.mode?.hasPrefix("btc-send") == true ? "0.005" : ""
    @State private var sendAll = false
    enum AmountUnit: String { case btc, sats, fiat }
    @State private var unit: AmountUnit = Demo.mode == "btc-send-fiat" ? .fiat : Demo.mode != nil ? .btc : AmountUnit(rawValue: UserDefaults.standard.string(forKey: "btcAmountUnit") ?? "") ?? .btc
    @State private var speed = 1
    @State private var customRate = ""
    @State private var allowHighFee = false
    @State private var spend: Spend?
    @State private var problem: String?
    @State private var busy = false
    @State private var txid = ""

    private var coins: [Coin] { chosen.isEmpty ? view.coins : view.coins.filter { chosen.contains($0.id) } }
    private var rate: Double { speed == 4 ? (Double(customRate.replacingOccurrences(of: ",", with: ".")) ?? 0) : store.rates[min(speed, store.rates.count - 1)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
            switch step {
            case .form: form
            case .review: review
            case .sign: sign
            case .ready: ready
            case .sent: sent
            case .scan, .scanAddress: EmptyView()
            }
        }
        .onAppear {
            if let n = moveTo, let own = descriptor.address(change: false, index: n), step == .form { address = own; sendAll = true }
            if Demo.mode == "btc-send-review" || Demo.mode == "btc-send-sign", spend == nil { build(); if Demo.mode == "btc-send-sign", spend != nil { step = .sign } }
        }
        .fullScreenCover(isPresented: Binding(get: { step == .scan }, set: { if !$0 && step == .scan { step = .sign } })) {
            QRScanner(hint: "Scan the signed transaction on the KEY's screen.", onResult: gotSigned, onCancel: { step = .sign })
        }
        .fullScreenCover(isPresented: Binding(get: { step == .scanAddress }, set: { if !$0 && step == .scanAddress { step = .form } })) {
            QRScanner(hint: "Scan the address to pay.", onResult: gotAddress, onCancel: { step = .form })
        }
    }

    // The form
    private var moveTitle: String { coins.count == 1 ? "Moving 1 exposed coin" : "Moving \(coins.count) exposed coins" }
    private func moveNote(_ n: UInt32) -> String {
        let what: String = coins.count == 1 ? "the coin" : "these coins"
        return "To this wallet's own address \(n + 1), which has never been used. Everything in \(what) goes there, less the network fee. The KEY signs it like any payment."
    }

    @ViewBuilder private var form: some View {
        if let b = bumping { bumpForm(b) } else { payForm }
    }

    // Bump fee: the same payment again at a higher rate (replace-by-fee)
    private func rateText(_ fee: UInt64, _ vsize: Int) -> String { String(format: "%.1f", Double(fee) / Double(max(1, vsize))) + " sat/vB" }
    private func feeText(_ fee: UInt64) -> String { Amount.sats(fee) + " sats" + (store.fiat(fee).map { " · " + $0 } ?? "") }
    private func bumped(_ b: Spend.Stuck) -> Result<(spend: Spend, droppedChange: Bool, added: Int), SpendProblem> {
        let spare: UInt32? = descriptor.scriptPubKey(change: true, index: view.nextChange) != nil ? view.nextChange : nil
        do { return .success(try Spend.bump(wallet: descriptor, b, spare: view.coins, feeRate: rate, newChangeIndex: spare)) }
        catch let e as SpendProblem { return .failure(e) }
        catch { return .failure(.badAddress) }
    }

    @ViewBuilder private func bumpForm(_ b: Spend.Stuck) -> some View {
        let names: [String] = ["Next block", "Within the hour", "Today", "No hurry"]
        Panel {
            label("Bump fee")
            Text("Bumping replaces the transaction, so it gets a new id.").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            note("The payment and who it goes to stay the same. The extra fee comes out of your change.")
            Divider().overlay(Brand.line)
            row("Fee now", feeText(b.fee))
            row("", rateText(b.fee, b.vsize))
        }
        Panel {
            label("New fee rate")
            ForEach(0..<4, id: \.self) { i in
                Button { speed = i } label: {
                    HStack {
                        Image(systemName: speed == i ? "largecircle.fill.circle" : "circle").foregroundStyle(speed == i ? Brand.brass : Brand.grey)
                        Text(names[i]).font(Brand.body).foregroundStyle(Brand.ink)
                        Spacer()
                        Text("\(Int(store.rates[min(i, store.rates.count - 1)])) sat/vB").font(Brand.small).foregroundStyle(Brand.grey)
                    }.frame(minHeight: 36).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button { speed = 4 } label: {
                HStack {
                    Image(systemName: speed == 4 ? "largecircle.fill.circle" : "circle").foregroundStyle(speed == 4 ? Brand.brass : Brand.grey)
                    Text("My own rate").font(Brand.body).foregroundStyle(Brand.ink)
                    Spacer()
                }.frame(minHeight: 36).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if speed == 4 {
                HStack { TextField("sat/vB", text: $customRate).keyboardType(.decimalPad).font(Brand.body).foregroundStyle(Brand.ink); Text("sat/vB").font(Brand.small).foregroundStyle(Brand.grey) }
            }
            note("The rates are from the last read of the server. Read again first if that was a while ago.")
        }
        switch bumped(b) {
        case .success(let r):
            Panel {
                label("New fee")
                row("Fee after", feeText(r.spend.fee), strong: true)
                row("", rateText(r.spend.fee, r.spend.vsize))
                row("Extra", feeText(r.spend.fee - b.fee))
                if r.droppedChange { note("Your change would be too small to be worth an output (under 546 sats), so all of it goes to the fee.") }
                if r.added > 0 { note("Your change cannot cover this fee, so \(r.added == 1 ? "another coin" : "\(r.added) more coins") of this wallet will be added. What is left comes back as change.") }
            }
            BrandButton(title: "REVIEW") { build() }
        case .failure(let e):
            Text(e.text).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            BrandButton(title: "REVIEW") { build() }.disabled(true)
        }
    }

    @ViewBuilder private var payForm: some View {
        if let n = moveTo {
            Panel {
                Text(moveTitle).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                note(moveNote(n))
                if coins.count > 1 { note("Moving several coins in one payment shows the world they belong to one wallet. To avoid that, go to Coins and move them one at a time.") }
            }
        }
        Panel {
            label("Pay to")
            TextField("bc1q...", text: $address, axis: .vertical).font(Brand.body).foregroundStyle(Brand.ink).textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(1...3)
            HStack(spacing: 18) {
                Button("Scan") { step = .scanAddress }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
                Button("Paste") { if let s = UIPasteboard.general.string { takeAddress(s) } }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
            }
        }
        Panel {
            HStack {
                label("Amount")
                Spacer()
                // The unit the amount is typed in. The third is the owner's currency, or a way to choose one.
                Picker("", selection: Binding(get: { unit }, set: { setUnit($0) })) {
                    Text("BTC").tag(AmountUnit.btc); Text("sats").tag(AmountUnit.sats); Text(store.currency.isEmpty ? "$" : store.currency).tag(AmountUnit.fiat)
                }
                .pickerStyle(.segmented).frame(width: 190)
            }
            HStack {
                TextField(unit == .btc ? "0.00000000" : "0", text: $amount).font(Brand.font(22, .bold)).foregroundStyle(Brand.ink)
                    .keyboardType(unit == .sats ? .numberPad : .decimalPad).disabled(sendAll).opacity(sendAll ? 0.4 : 1)
                Text(unit == .btc ? "BTC" : unit == .sats ? "SATS" : store.currency).font(Brand.font(13, .semibold)).tracking(1.5).foregroundStyle(Brand.brass)
            }
            if !sendAll, let sats = typedSats, sats > 0 {
                // The same amount in the other units, so the number sent is never in doubt.
                note([unit == .btc ? nil : Amount.btc(sats) + " BTC", unit == .sats ? nil : Amount.sats(sats) + " sats", unit == .fiat ? nil : store.fiat(sats)].compactMap { $0 }.joined(separator: " · "))
            }
            if unit == .fiat {
                if store.currency.isEmpty { CurrencyPanel() }
                else if store.price == nil { note(store.priceProblem ?? "Reading the price.") }
                else { note("At \(store.fiat(100_000_000) ?? "") a bitcoin (mempool.space). The KEY shows and signs the bitcoin amount, not this one.") }
            }
            Toggle("Send everything" + (chosen.isEmpty ? "" : " in the chosen coins"), isOn: $sendAll).font(Brand.body).foregroundStyle(Brand.ink).tint(Brand.brassFill)
            note("Spendable: \(Amount.btc(coins.reduce(0) { $0 + $1.value })) BTC" + (store.fiat(coins.reduce(0) { $0 + $1.value }).map { " · " + $0 } ?? "") + (chosen.isEmpty ? "" : " in \(coins.count) chosen coin\(coins.count == 1 ? "" : "s")"))
        }
        Panel {
            label("Fee")
            let names = ["Next block", "Within the hour", "Today", "No hurry"]
            ForEach(0..<4, id: \.self) { i in
                Button { speed = i } label: {
                    HStack {
                        Image(systemName: speed == i ? "largecircle.fill.circle" : "circle").foregroundStyle(speed == i ? Brand.brass : Brand.faint)
                        Text(names[i]).font(Brand.body).foregroundStyle(Brand.ink)
                        Spacer()
                        Text("\(Int(store.rates[min(i, store.rates.count - 1)])) sat/vB").font(Brand.small).foregroundStyle(Brand.grey)
                    }
                }.buttonStyle(.plain)
            }
            Button { speed = 4 } label: {
                HStack {
                    Image(systemName: speed == 4 ? "largecircle.fill.circle" : "circle").foregroundStyle(speed == 4 ? Brand.brass : Brand.faint)
                    Text("My own rate").font(Brand.body).foregroundStyle(Brand.ink)
                    Spacer()
                    if speed == 4 { TextField("sat/vB", text: $customRate).font(Brand.body).foregroundStyle(Brand.ink).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90) }
                }
            }.buttonStyle(.plain)
            if wallet.data.syncedAt == 0 { note("These are placeholders until the wallet has been read from the server.") }
        }
        BrandButton(title: "REVIEW") { build() }.disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || (!sendAll && amount.isEmpty))
    }

    /// What is typed, in sats, whatever unit it is typed in; nil when it is not an amount (or there is no price for a currency amount).
    private var typedSats: UInt64? {
        let t = amount.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        switch unit {
        case .btc: return Amount.parseBTC(t)
        case .sats: return UInt64(t.replacingOccurrences(of: " ", with: "")).flatMap { $0 <= 2_100_000_000_000_000 ? $0 : nil }
        case .fiat:
            guard let p = store.price, p > 0, let v = Double(t), v >= 0, v.isFinite else { return nil }
            let sats = (v / p * 100_000_000).rounded()
            return sats < 2.1e15 ? UInt64(sats) : nil
        }
    }

    /// Change the unit and rewrite what is typed in it, so the amount stays the same amount.
    private func setUnit(_ u: AmountUnit) {
        let sats = typedSats
        unit = u
        UserDefaults.standard.set(u.rawValue, forKey: "btcAmountUnit")
        guard let s = sats, s > 0 else { if u == .fiat { Task { await store.refreshPrice() } }; return }
        switch u {
        case .btc: amount = Amount.btc(s)
        case .sats: amount = String(s)
        case .fiat:
            if let p = store.price { amount = String(format: store.currency == "JPY" ? "%.0f" : "%.2f", Double(s) / 100_000_000 * p) } else { amount = ""; Task { await store.refreshPrice() } }
        }
    }

    private func takeAddress(_ raw: String) {
        // "bitcoin:ADDRESS?amount=0.01" or a bare address.
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("bitcoin:") { s.removeFirst(8) }
        if let q = s.firstIndex(of: "?") {
            let query = s[s.index(after: q)...]
            for part in query.split(separator: "&") { let kv = part.split(separator: "=", maxSplits: 1); if kv.count == 2, kv[0].lowercased() == "amount", Amount.parseBTC(String(kv[1])) != nil { unit = .btc; amount = String(kv[1]) } }
            s = String(s[..<q])
        }
        // An upper-case bech32 address (from a QR) reads the same in lower case.
        address = s.lowercased().hasPrefix("bc1") || s.lowercased().hasPrefix("tb1") ? s.lowercased() : s
    }

    private func gotAddress(_ s: Scanned) {
        step = .form
        if case .text(let t) = s { takeAddress(t) } else { problem = "That code isn't an address." }
    }

    private func build() {
        problem = nil
        if let b = bumping {
            switch bumped(b) {
            case .success(var r):
                r.spend.fitForQR()
                // The first payment's address, for the check page (the payments are the old ones, unchanged).
                address = b.tx.outputs.enumerated().first(where: { $0.offset != b.changeAt }).flatMap { Script.address($0.element.script, descriptor.network) } ?? ""
                spend = r.spend; step = .review
            case .failure(let e): problem = e.text
            }
            return
        }
        let sats = sendAll ? 0 : (typedSats ?? 0)
        if !sendAll && sats == 0 {
            problem = unit == .fiat && store.price == nil ? "There is no price to work the amount out from yet. Type it in BTC or sats." : "Enter the amount."
            return
        }
        guard rate >= 1 else { problem = "Enter a fee rate of 1 sat/vB or more."; return }
        do {
            var s = try Spend.make(wallet: descriptor, coins: coins, payments: [.init(address: address, amount: sats)], feeRate: rate, changeIndex: view.nextChange, sendAll: sendAll, allowHighFee: allowHighFee)
            s.fitForQR()
            spend = s; step = .review
        } catch let e as SpendProblem {
            problem = e.text
            if e == .feeTooHigh { allowHighFee = true; problem = e.text + " Tap REVIEW again to go ahead with it." }
        } catch { problem = "\(error)" }
    }

    private func grouped(_ a: String) -> String {
        var out = ""
        for (i, c) in a.enumerated() { if i > 0 && i % 4 == 0 { out += " " }; out.append(c) }
        return out
    }

    private func row(_ k: String, _ v: String, strong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(Brand.small).foregroundStyle(Brand.grey)
            Spacer()
            Text(v).font(Brand.font(strong ? 17 : 15, .semibold)).monospacedDigit().foregroundStyle(Brand.ink).multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private var review: some View {
        if let s = spend {
            let paid = s.psbt.tx.outputs.reduce(UInt64(0)) { $0 + $1.value } - s.changeValue
            if let b = bumping {
                Panel {
                    label("Replacing a waiting payment")
                    row("Fee before", feeText(b.fee))
                    row("Fee after", feeText(s.fee), strong: true)
                    note("Bumping replaces the transaction, so it gets a new id. The KEY signs it like any payment: check the address and amount on its screen as usual.")
                }
            }
            Panel {
                label("Check the payment")
                // In fours, so it can be compared with the KEY's screen a group at a time.
                Text(grouped(address)).font(Brand.font(15, .semibold)).monospacedDigit().foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Divider().overlay(Brand.line)
                row("Amount", Amount.btc(paid) + " BTC", strong: true)
                if let f = store.fiat(paid) { row("", "\(Amount.sats(paid)) sats · about \(f)") } else { row("", "\(Amount.sats(paid)) sats") }
                row("Fee", "\(Amount.sats(s.fee)) sats · \(String(format: "%.1f", Double(s.fee) / Double(max(1, s.vsize)))) sat/vB" + (store.fiat(s.fee).map { " · " + $0 } ?? ""))
                row("Total leaving the wallet", Amount.btc(paid + s.fee) + " BTC")
                if s.changeValue > 0 { row("Change back to you", Amount.btc(s.changeValue) + " BTC") }
                row("Coins spent", "\(s.inputs.count)")
            }
            if s.psbt.inputs.contains(where: { $0.previousTx == nil }) {
                note("This payment is too large to carry its previous transactions in the QR code, so the KEY will show the amounts as stated, not proven. Check them on its screen against these.")
            }
            Panel {
                label("On the KEY")
                note(descriptor.isMultisig
                     ? "Each signer in turn: power the KEY on, choose BITCOIN, enter the BTC PIN, choose SIGN. \(descriptor.threshold) of \(descriptor.keys.count) must sign."
                     : "Power the KEY on, choose BITCOIN, enter the BTC PIN, choose SIGN. Its camera reads the code on the next page.")
            }
            BrandButton(title: "SHOW THE CODE FOR THE KEY") { step = .sign }
            BrandButton(title: "CHANGE IT", filled: false) { step = .form }
        }
    }

    @ViewBuilder private var sign: some View {
        if let s = spend {
            let have = s.psbt.signatureCount(0)
            label(descriptor.isMultisig ? "Signature \(min(have.have + 1, have.need)) of \(have.need)" : "For the KEY's camera")
            AnimatedQR(make: { n in Exchange.psbtEncoder(s.psbt, maxFragment: n) })
            note("Hold the KEY's camera to this code until it has read every frame. Then check the address and amount on the KEY's own screen: that screen, not this one, is what you are signing.")
            BrandButton(title: "SCAN THE KEY'S ANSWER") { problem = nil; step = .scan }
            BrandButton(title: "BACK", filled: false) { step = .review }
        }
    }

    private func gotSigned(_ sc: Scanned) {
        step = .sign
        guard var s = spend else { return }
        var signed: PSBT?
        switch sc {
        case .ur(let type, let cbor): signed = Exchange.psbt(type: type, cbor: cbor)
        case .text(let t): signed = PSBT(base64: t)
        }
        guard let got = signed else { problem = "That code isn't a signed transaction."; return }
        do {
            let n = try s.psbt.merge(got)
            spend = s
            if s.psbt.isFullySigned { problem = nil; step = .ready }
            else if n == 0 { problem = "No new signature in that code. If this signer has already signed, show the code to the next one." }
            else { problem = nil }
        } catch PSBT.MergeProblem.differentTransaction {
            problem = "The KEY answered for a different transaction than this one. Nothing was taken. Start the signing again from this code."
        } catch {
            problem = "A signature in that code doesn't check out for this wallet. Nothing was taken. Is this the right KEY, and has it registered this wallet?"
        }
    }

    @ViewBuilder private var ready: some View {
        if let s = spend, let tx = s.psbt.finalized() {
            let paid = tx.outputs.reduce(UInt64(0)) { $0 + $1.value } - s.changeValue
            Panel {
                label("Signed. Ready to send")
                note("Every signature has been checked against this wallet's keys. Sending cannot be undone.")
                row("To", String(address.prefix(12)) + "…" + String(address.suffix(8)))
                row("Amount", Amount.btc(paid) + " BTC", strong: true)
                row("Fee", "\(Amount.sats(s.fee)) sats")
            }
            BrandButton(title: busy ? "SENDING" : "SEND IT") {
                busy = true; problem = nil
                Task {
                    do { txid = try await store.broadcast(tx); step = .sent }
                    catch { problem = "The server didn't take it: " + ((error as? ElectrumFailure)?.text ?? "\(error)") }
                    busy = false
                }
            }.disabled(busy)
            BrandButton(title: "NOT NOW", filled: false) { step = .form; spend = nil }
        }
    }

    @ViewBuilder private var sent: some View {
        Panel {
            label("Sent")
            Text(bumping == nil ? "The payment is on its way." : "The replacement is on its way. It has a new id; the old one drops out at the next read of the server.").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            Text(txid).font(Brand.font(12)).foregroundStyle(Brand.grey).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button("Copy the transaction id") { UIPasteboard.general.string = txid }.font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass)
        }
        BrandButton(title: "DONE") { onSent() }
    }
}
