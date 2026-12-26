// MultisigSetup.swift - the guided multisig setup, five steps (the owner's design,
// 26 Dec 2026; firmware issue #164, section 2, with the pages of section 4).
//
//   1 How many KEYs?         2 of 3, 2 of 2, 3 of 5, or other numbers; the name
//   2 Scan each KEY          each KEY shows its key (1 Share this KEY); one row a KEY
//   3 Show it to each KEY    the wallet's code for each KEY to add (2 Add the wallet)
//   4 Test it                address 0 as a code; each KEY should say It matches (3 Check it)
//   5 Keep a copy            the wallet file, which a multisig needs as well as seed words
//
// No "cosigner", "descriptor", "config" or "policy" on these pages. The wallet exists
// only after step 2 is complete. Progress is kept (MultisigDraft): a setup left half
// way opens again at its step with the KEYs already scanned. The app cannot know a KEY
// has added the wallet, so step 3 is ticked by hand, KEY by KEY.

import SwiftUI

struct MultisigDraft: Codable, Equatable {
    var step = 1
    var m = 2
    var n = 3
    var name = ""
    var keys: [String] = []          // each KEY's key as text (DescriptorKey.text), in the order scanned
    var names: [String] = []         // one a KEY: "Home KEY", "KEY 2"...
    var wallet: UUID?                // made when step 2 is complete
    var shown = 0                    // step 3: how many KEYs the owner says have added it

    static let store = "btcMultisigDraft"

    /// The KEY keeps 23 characters of the name.
    static let nameLimit = 23

    static func defaultName(_ i: Int) -> String { i == 0 ? "Home KEY" : "KEY \(i + 1)" }
    func keyName(_ i: Int) -> String { i < names.count && !names[i].isEmpty ? names[i] : MultisigDraft.defaultName(i) }

    var parsedKeys: [DescriptorKey] { keys.compactMap { DescriptorKey(parse: $0) } }
    var descriptor: Descriptor? {
        let k = parsedKeys
        guard k.count == n, k.count >= 2, m >= 1, m <= n else { return nil }
        return Descriptor(kind: .wshSortedMulti(m), keys: k)
    }

    static func load() -> MultisigDraft? {
        if let d = MultisigDraft.sample { return d }
        guard Demo.mode == nil, let data = UserDefaults.standard.data(forKey: store) else { return nil }
        return try? JSONDecoder().decode(MultisigDraft.self, from: data)
    }

    func save() {
        guard Demo.mode == nil, let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: MultisigDraft.store)
    }

    static func clear() { if Demo.mode == nil { UserDefaults.standard.removeObject(forKey: store) } }

    /// A wallet whose setup was not finished (not added on its KEYs, or not tested): the draft to carry on
    /// from. The kept one if it is this wallet's, else one made from the wallet itself.
    static func resume(_ w: BitcoinWallet) -> MultisigDraft? {
        if let d = load(), d.wallet == w.id { return d }
        guard let d = w.parsed, d.isMultisig else { return nil }
        var out = MultisigDraft()
        out.m = d.threshold; out.n = d.keys.count; out.name = w.name
        out.keys = d.keys.map { $0.text }
        out.names = (0..<d.keys.count).map { defaultName($0) }
        out.wallet = w.id
        out.shown = w.registered ? d.keys.count : 0
        out.step = w.registered ? 4 : 3
        return out
    }

    /// The sample runs' drafts: the pictures' own state (Home KEY added, KEY 2 next).
    static var sample: MultisigDraft? {
        guard let mode = Demo.mode, mode.hasPrefix("btc-multisig"), mode != "btc-multisig-untested" else { return nil }
        var d = MultisigDraft()
        d.name = "My multisig"
        d.names = [defaultName(0), defaultName(1), defaultName(2)]
        let all: [String] = BitcoinDemo.multisigKeys
        switch mode {
        case "btc-multisig-1": d.step = 1
        case "btc-multisig": d.step = 2; d.keys = Array(all.prefix(1))
        case "btc-multisig-add": d.step = 3; d.keys = all
        case "btc-multisig-test": d.step = 4; d.keys = all; d.shown = 3
        default: d.step = 5; d.keys = all; d.shown = 3
        }
        return d
    }
}

struct MultisigSetup: View {
    /// The setup is finished (the wallet), or left (nil). Progress is kept either way.
    var onDone: (BitcoinWallet?) -> Void
    @ObservedObject private var store = BitcoinStore.shared
    @State private var draft: MultisigDraft
    @State private var scanning = false
    @State private var problem: String?
    @State private var showing: BtcInfo?
    @State private var renaming: Int?
    @State private var newName = ""
    @State private var sharing: URL?

    init(start: MultisigDraft? = nil, onDone: @escaping (BitcoinWallet?) -> Void) {
        self.onDone = onDone
        var d: MultisigDraft = start ?? MultisigDraft.load() ?? MultisigDraft()
        // The sample runs past step 2 use the sample multisig wallet.
        if Demo.mode != nil, d.step >= 3, d.wallet == nil { d.wallet = BitcoinStore.shared.wallets.first(where: { $0.parsed?.isMultisig == true })?.id }
        // A kept draft whose wallet has since been removed starts again.
        if let id = d.wallet, !BitcoinStore.shared.wallets.contains(where: { $0.id == id }) { d = MultisigDraft() }
        _draft = State(initialValue: d)
    }

    private var wallet: BitcoinWallet? { draft.wallet.flatMap { id in store.wallets.first { $0.id == id } } }
    private var next: Int { draft.keys.count }                 // the KEY to scan next (step 2)
    private var scannedAll: Bool { draft.keys.count >= draft.n }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TopBar(onBack: back, info: { showing = .multi })
            StepBar(count: 5, at: draft.step)
            Text(title).font(Simple.title).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            if let p = problem { Text(p).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
            switch draft.step {
            case 1: stepHowMany
            case 2: stepScan
            case 3: stepShow
            case 4: stepTest
            default: stepKeep
            }
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 20)
        .background(Brand.bg.ignoresSafeArea())
        .onChange(of: draft) { _, d in d.save() }
        .sheet(item: $showing) { InfoSheet(info: $0) }
        .fullScreenCover(isPresented: $scanning) {
            QRScanner(title: "Scan " + draft.keyName(next), route: .multiShare, info: .multi, bar: (at: 2, count: 5),
                      onResult: gotKey, onCancel: { scanning = false })
        }
        .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
            if let u = sharing { WalletFileShare(url: u) }
        }
        .alert("Name this KEY", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let i = renaming {
                    while draft.names.count <= i { draft.names.append(MultisigDraft.defaultName(draft.names.count)) }
                    let t = newName.trimmingCharacters(in: .whitespaces)
                    draft.names[i] = t.isEmpty ? MultisigDraft.defaultName(i) : String(t.prefix(16))
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var title: String {
        switch draft.step {
        case 1: return "How many KEYs?"
        case 2: return "Scan each KEY"
        case 3: return "Show it to each KEY"
        case 4: return "Test it before you use it"
        default: return "Keep a copy of the wallet"
        }
    }

    private func back() {
        problem = nil
        if draft.step > 1 { draft.step -= 1 } else { onDone(nil) }
    }

    // MARK: 1 How many KEYs?

    private var preset: Int {
        if draft.m == 2 && draft.n == 3 { return 0 }
        if draft.m == 2 && draft.n == 2 { return 1 }
        if draft.m == 3 && draft.n == 5 { return 2 }
        return 3
    }
    @State private var other = false

    @ViewBuilder private var stepHowMany: some View {
        Text("You choose how many must agree before any bitcoin moves.").font(Brand.font(15)).foregroundStyle(Brand.grey)
            .fixedSize(horizontal: false, vertical: true)
        ScrollView {
            VStack(spacing: 12) {
                choice(0, "2 of 3", "Best for most people. Lose one KEY and you can still spend.") { other = false; draft.m = 2; draft.n = 3 }
                choice(1, "2 of 2", "Two people, both agree. Lose either one and its words, and the money is stuck.") { other = false; draft.m = 2; draft.n = 2 }
                choice(2, "3 of 5", "A family or a business. Two can go missing.") { other = false; draft.m = 3; draft.n = 5 }
                choice(3, "Other", "Pick your own numbers. Up to 7 KEYs.") { other = true }
                if other || preset == 3 {
                    VStack(spacing: 4) {
                        Stepper("\(draft.n) KEYs", value: Binding(get: { draft.n }, set: { draft.n = $0; draft.m = min(draft.m, $0) }), in: 2...7)
                        Stepper("\(draft.m) must agree", value: $draft.m, in: 1...draft.n)
                    }
                    .font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                    .padding(14).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                TextField("Name the wallet", text: Binding(get: { draft.name }, set: { draft.name = String($0.prefix(MultisigDraft.nameLimit)) }))
                    .font(Brand.font(17)).foregroundStyle(Brand.ink)
                    .padding(.horizontal, 16).frame(minHeight: 52).background(Brand.card)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
            }
        }
        BrandButton(title: "NEXT") {
            // Fewer KEYs than were scanned: the extra ones are dropped, never the wallet made.
            if draft.keys.count > draft.n { draft.keys = Array(draft.keys.prefix(draft.n)) }
            draft.step = 2
        }
    }

    private func choice(_ i: Int, _ head: String, _ text: String, _ pick: @escaping () -> Void) -> some View {
        let on: Bool = (other ? 3 : preset) == i
        return Button(action: pick) {
            VStack(alignment: .leading, spacing: 4) {
                Text(head).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text(text).font(Brand.font(14)).foregroundStyle(Brand.grey).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(on ? Brand.brass : Brand.line, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .disabled(draft.wallet != nil)
    }

    // MARK: 2 Scan each KEY

    private func code(_ i: Int) -> String {
        guard i < draft.keys.count, let k = DescriptorKey(parse: draft.keys[i]) else { return "" }
        let h: String = k.fingerprint.hex.uppercased()
        return String(h.prefix(4)) + " " + String(h.dropFirst(4))
    }

    @ViewBuilder private var stepScan: some View {
        OnYourKey(route: .multiShare)
        ScrollView {
            VStack(spacing: 10) {
                ForEach(0..<draft.n, id: \.self) { i in keyRow(i) }
            }
        }
        if scannedAll {
            BrandButton(title: "NEXT") { makeWallet() }
        } else {
            BrandButton(title: "SCAN " + draft.keyName(next).uppercased()) { problem = nil; scanning = true }
        }
    }

    private func keyRow(_ i: Int) -> some View {
        let added: Bool = i < draft.keys.count
        let isNext: Bool = i == next && !scannedAll
        return Button { newName = draft.keyName(i); renaming = i } label: {
            HStack(spacing: 12) {
                MenuIcon(name: "key", size: 24).foregroundStyle(Brand.brass)
                (Text(draft.keyName(i)).font(Brand.font(16, .semibold)).foregroundColor(Brand.ink)
                 + Text(added ? "  " + code(i) : "").font(Brand.font(13)).foregroundColor(Brand.grey))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(added ? "Added" : isNext ? "Next" : "Not yet").font(Brand.font(14, .semibold))
                    .foregroundStyle(added ? Brand.good : isNext ? Brand.brass : Brand.grey)
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(isNext ? Brand.brass : Brand.line, lineWidth: isNext ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Renames this KEY")
    }

    private func gotKey(_ s: Scanned) {
        scanning = false
        let offered: [Exchange.OfferedKey]
        switch s {
        case .text(let t): offered = Exchange.keys(text: t)
        case .ur(let type, let cbor): offered = Exchange.keys(type: type, payload: cbor)
        }
        guard let k = offered.first(where: { $0.multisig }) else {
            problem = "That code has no multisig key in it. Try again."; return
        }
        if draft.parsedKeys.contains(where: { $0.key.publicKey == k.key.key.publicKey }) {
            problem = "That KEY is already added. Scan the next one."; return
        }
        problem = nil
        draft.keys.append(k.key.text)
        while draft.names.count < draft.keys.count { draft.names.append(MultisigDraft.defaultName(draft.names.count)) }
    }

    /// Step 2 is complete: the wallet is made here, and not before.
    private func makeWallet() {
        if draft.wallet == nil {
            guard let d = draft.descriptor, let w = store.add(name: draft.name, d) else {
                problem = "Those keys do not make a wallet. Scan each KEY again."; return
            }
            if !w.registered { store.setTested(w.id, false) }
            draft.wallet = w.id
        }
        problem = nil
        draft.step = 3
    }

    // MARK: 3 Show it to each KEY

    @ViewBuilder private var stepShow: some View {
        OnYourKey(route: .multiAdd)
        if let w = wallet, let d = w.parsed {
            AnimatedQR(make: { n in Exchange.multisigConfigEncoder(name: w.name, d, maxFragment: n) ?? UREncoder(type: "bytes", cbor: Data([0x40])) }, bare: true)
                .padding(.horizontal, 30)
            Spacer(minLength: 0)
            let i: Int = min(draft.shown, draft.n - 1)
            BrandButton(title: draft.keyName(i).uppercased() + " HAS IT") {
                draft.shown = min(draft.n, draft.shown + 1)
                if draft.shown >= draft.n { store.setRegistered(w.id); draft.step = 4 }
            }
        } else {
            Text("This wallet is gone.").font(Brand.body).foregroundStyle(Brand.grey)
            Spacer(minLength: 0)
        }
    }

    // MARK: 4 Test it before you use it

    @ViewBuilder private var stepTest: some View {
        OnYourKey(route: .multiCheck)
        if let w = wallet, let d = w.parsed, let addr = d.address(change: false, index: 0) {
            QRCard(text: "bitcoin:" + addr.uppercased()).padding(.horizontal, 44)
            // In plain view, never only behind an (i): stop if it does not match.
            Text("If a KEY does not say It matches, stop. Do not send bitcoin here.")
                .font(Brand.font(15, .semibold)).foregroundStyle(Brand.danger)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            BrandButton(title: "IT MATCHES") { store.setTested(w.id, true); draft.step = 5 }
        } else {
            Text("This wallet is gone.").font(Brand.body).foregroundStyle(Brand.grey)
            Spacer(minLength: 0)
        }
    }

    // MARK: 5 Keep a copy of the wallet

    @ViewBuilder private var stepKeep: some View {
        // In plain view: a multisig needs its wallet file as well as seed words.
        Text("Seed words alone may not be enough to get a multisig back. If a KEY is lost, you need this file as well as the other words.")
            .font(Brand.font(16)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
        Text("Keep one copy with each set of seed words. It can't spend, but it shows your balance.")
            .font(Brand.font(15)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        BrandButton(title: "SAVE THE WALLET FILE") { saveFile() }
        BrandButton(title: "DONE", filled: false) {
            let w = wallet
            MultisigDraft.clear()
            onDone(w)
        }
    }

    private func saveFile() {
        guard let w = wallet, let d = w.parsed, let text = Exchange.multisigConfig(name: w.name, d) else {
            problem = "The wallet file could not be made."; return
        }
        let safe: String = w.name.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "multisig" : safe) + "-wallet.txt")
        do { try text.write(to: url, atomically: true, encoding: .utf8); problem = nil; sharing = url }
        catch { problem = "The wallet file could not be made." }
    }
}

/// The system's share sheet for the wallet file (Files, AirDrop, print).
private struct WalletFileShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
