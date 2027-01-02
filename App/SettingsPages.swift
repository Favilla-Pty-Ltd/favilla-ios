// SettingsPages.swift - Settings > This iPhone, laid out as a settings screen
// (12 Nov 2026). One scrolling page: the KEY card, then grouped rows that
// open a page each, so nothing is crammed and each feature has room to
// explain itself where it is used.
//
//   YOUR KEY      the pairing state (KeyCard)
//   NOSTR         Route (Bluetooth or Wi-Fi), Sign for other apps (the bunker)
//   VAULT         Accounts, Keyboard bar, Backup
//   DIAGNOSTICS   Last sign-in, Bluetooth log, Bunker and calls log
//
// Type scale as Brand.swift: rows at body 15 with a 13 subtitle, section
// labels 11 tracked brass, page titles in the navigation bar.

import SwiftUI
import UIKit

// MARK: - Building blocks

/// One row: an icon on a brass tile, a title, a subtitle, a chevron.
struct SettingsRow: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var tint: Color = Brand.brass

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.body).foregroundStyle(Brand.ink)
                if let s = subtitle, !s.isEmpty {
                    Text(s).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.faint)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// A labelled card of rows with hairlines between them.
struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Brand.label).tracking(2).foregroundStyle(Brand.brass).padding(.leading, 4)
            VStack(spacing: 0) { content }
                .background(Brand.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }
}

/// The hairline between two rows, inset past the icon.
struct RowLine: View {
    var body: some View { Divider().overlay(Brand.line).padding(.leading, 62) }
}

/// A page's chrome: the brand background, the title, 20 pt gutters.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }.padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Brand.bg, for: .navigationBar)
    }
}

/// A card of explanation and controls on a page.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Explanatory copy under a card.
struct Footnote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }
}

// MARK: - Pages

/// Where the Settings sheet opens (the page's "Activity log" goes straight to
/// the log), and the way back to the page's Connect apps (27 Nov: one page
/// for the bunker).
enum SettingsStart {
    static var next: SettingsDest?
    static let openConnect = Notification.Name("FavillaOpenConnectApps")
}

enum SettingsDest: Hashable {
    case route, bunker, accounts, keyboard, backup, browsers, lastRequest, bluetoothLog, bunkerLog, chatLog
    case yourKey, autofill, ring, troubleshooting       // the simpler Settings (firmware issue #180)
}

/// NOSTR > Route: how this iPhone reaches the KEY for the Nostr client.
struct RoutePage: View {
    @Binding var route: KeyRoute
    @ObservedObject private var nostr = NostrLink.shared
    @ObservedObject private var life = KeyLife.shared
    @State private var host = UserDefaults.standard.string(forKey: WifiTransport.hostKey) ?? ""

    var body: some View {
        SettingsPage(title: KeyMenu.Settings.connection) {
            SettingsCard {
                Picker("Route", selection: $route) {
                    ForEach(KeyRoute.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if route == .bluetooth {
                    Text(btStatus).font(Brand.small).foregroundStyle(btStatusColour).fixedSize(horizontal: false, vertical: true)
                } else {
                    TextField("favilla-xxxxxxxx.local or 192.168.x.x", text: $host)
                        .font(Brand.body).foregroundStyle(Brand.ink)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .padding(12).background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 10))
                        .onSubmit(saveHost)
                    if !host.isEmpty && !WifiTransport.isLocal(host) {
                        Text("That isn't a local address. Use the KEY's .local name or its 192.168 / 10. address.")
                            .font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if route == .bluetooth {
                Footnote("On the KEY, choose NOSTR, then Settings > Network > Change mode > Bluetooth, and enter the NOSTR PIN. The KEY never starts Wi-Fi: the app reaches it over the paired Bluetooth link and reaches relays over this iPhone's own internet.")
            } else {
                Footnote("Choose NOSTR on the KEY's Select Mode screen, on the same Wi-Fi as this iPhone. The address is filled in when you pair the KEY, or type it here.")
            }
        }
        .onDisappear(perform: saveHost)
    }

    private var btStatus: String {
        guard KeyLink.appPaired else { return "Pair your KEY first: Settings, then the card at the top." }
        if life.isVault { return NostrLink.vaultMode }
        switch nostr.state {
        case .ready: return "Connected to your KEY over Bluetooth."
        case .connecting: return "Connecting to your KEY…"
        case .failed(let why):
            if why == NostrLink.vaultWait, let w = nostr.otherLifeWait { return why + " It tries the KEY again in \(w) s." }
            return why
        case .idle: return "App paired. The link opens when the Nostr client next calls the KEY."
        }
    }

    private var btStatusColour: Color {
        if life.isVault { return Brand.grey }
        if case .failed = nostr.state { return Brand.danger }
        return KeyLink.appPaired ? Brand.brass : Brand.grey
    }

    private func saveHost() {
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty || WifiTransport.isLocal(h) { UserDefaults.standard.set(h, forKey: WifiTransport.hostKey) }
    }
}

/// A sign-in link made inside Favilla and copied (firmware issue #189, the owner's bench of
/// 2 Jan 2027: the AutoFill menu on a plain text box is hard to find). Never logged or stored.
struct SignInLinkCard: View {
    @StateObject private var run = LinkInstead()
    @State private var name = Demo.mode == "settings-link" ? "Coracle" : ""
    @FocusState private var typing: Bool

    var body: some View {
        SettingsCard {
            Text("Sign-in link").font(Brand.body).foregroundStyle(Brand.ink)
            switch run.phase {
            case .idle, .failed:
                Text("For an app that takes a bunker link. Favilla makes the link with your KEY and copies it; you paste it into the app. A test.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                TextField("The app's name", text: $name)
                    .font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                    .autocorrectionDisabled().submitLabel(.go).focused($typing)
                    .onSubmit { typing = false; run.start(name: name) }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Brand.bg))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.brass.opacity(0.5), lineWidth: 1))
                Text("Your KEY shows this name when it asks. It has to be in NOSTR over Bluetooth.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                if run.phase == .failed { Text(run.failure).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
                BrandButton(title: "MAKE A SIGN-IN LINK", filled: false) { typing = false; run.start(name: name) }
            case .working:
                Text(run.line).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text("Your KEY shows NEW APP and the app's name. ENTER allows it, BACK declines.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            case .copied:
                Text("Link copied").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text(SignIn.Words.linkCopied(name.trimmingCharacters(in: .whitespaces))).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text(BunkerLink.Words.whatItIs).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "MAKE ANOTHER", filled: false) { name = ""; run.reset() }
            }
        }
        .onDisappear { run.leave() }
    }
}

/// NOSTR > Sign for other apps: the Bluetooth bunker.
struct BunkerPage: View {
    @ObservedObject private var b = BunkerService.shared
    @State private var showAll = false
    @State private var scanning = false

    var body: some View {
        SettingsPage(title: "Sign for other apps") {
            SettingsCard {
                Toggle(isOn: Binding(get: { b.on }, set: { $0 ? b.turnOn() : b.turnOff() })) {
                    Text("Sign for other apps").font(Brand.body).foregroundStyle(Brand.ink)
                }
                .tint(Brand.brass)
                .disabled(b.busy)
                if !b.status.isEmpty {
                    Text(b.status).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
                if b.on, let i = b.info {
                    Text("Relays: " + i.relays.map { $0.replacingOccurrences(of: "wss://", with: "") }.joined(separator: ", "))
                        .font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                    Text(b.listening > 0 ? "Listening on \(b.listening) relay\(b.listening == 1 ? "" : "s") while Favilla is open." : "Favilla is closed or in the background: the push bridge wakes this iPhone.")
                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
            }
            if Parked.signInWithFavilla {
                SettingsCard {
                    Text("Sign in with Favilla").font(Brand.body).foregroundStyle(Brand.ink)
                    Text("An app on another device, or one with a \"Sign in with Favilla\" button, shows a code. Scan it here. A test.")
                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    BrandButton(title: "SCAN AN APP'S CODE", filled: false) { scanning = true }
                }
                SignInLinkCard()
            }
            Footnote("Lets Nostr apps like Amethyst, Primal and Coracle sign with your KEY while it is in Bluetooth mode. This iPhone passes each request to the KEY over Bluetooth and sends the answer back, even with Favilla closed. Make each app's bunker link in the Nostr client: Settings > Connect apps.")
            if !b.log.isEmpty {
                BunkerLogCard(showAll: $showAll)
            }
        }
        .onAppear { b.reloadLog() }
        .fullScreenCover(isPresented: $scanning) { SignInWithFavillaView(onClose: { scanning = false }) }
    }
}

/// The bunker and calls log: the KEY's bunker traffic, calls, the client's own lines.
struct BunkerLogCard: View {
    @ObservedObject private var b = BunkerService.shared
    @Binding var showAll: Bool
    @State private var copied = false

    var body: some View {
        SettingsCard {
            HStack(spacing: 12) {
                Text("Log (\(b.log.count))").font(Brand.button).foregroundStyle(Brand.ink)
                Spacer()
                Button("Refresh") { b.reloadLog() }.font(Brand.button).foregroundStyle(Brand.brass)
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = b.log.joined(separator: "\n")
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }.font(Brand.button).foregroundStyle(Brand.brass)
            }
            Text(b.log.prefix(showAll ? 120 : 8).joined(separator: "\n"))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Brand.ink)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 10))
            if b.log.count > 8 {
                Button(showAll ? "Show fewer" : "Show all") { showAll.toggle() }.font(Brand.button).foregroundStyle(Brand.grey)
            }
        }
    }
}

/// VAULT > Keyboard bar: the opt-in account list iOS keeps.
struct KeyboardListPage: View {
    @ObservedObject var link: KeyLink
    @State private var listOn = AccountList.isOn
    @State private var count = AccountList.entries.count
    @State private var listNote: String?
    private var appPaired: Bool { KeyLink.appPaired }

    var body: some View {
        SettingsPage(title: "Keyboard bar") {
            SettingsCard {
                Toggle(isOn: Binding(get: { listOn }, set: { on in
                    listOn = on
                    AccountList.setOn(on) { _ in count = AccountList.entries.count }
                })) {
                    Text("Show my accounts in the keyboard bar").font(Brand.body).foregroundStyle(Brand.ink)
                }
                .tint(Brand.brass)
                if listOn {
                    Divider().overlay(Brand.line)
                    HStack {
                        Text("Accounts listed").font(Brand.body).foregroundStyle(Brand.ink)
                        Spacer()
                        Text("\(count)").font(Brand.body).foregroundStyle(Brand.grey)
                    }
                }
            }
            Footnote("iOS keeps a list of the site names and usernames you use through Favilla, so it can offer them the moment you tap a login field, and offer Favilla on a code field for sites with a one-time code on the KEY. Passwords, codes and passkeys stay on the KEY until you approve one there. Off: Favilla is one entry under the key icon, and iOS holds no account names.")
            if listOn {
                if appPaired {
                    BrandButton(title: link.busy && link.mode == .list ? "CANCEL" : "FILL THE LIST FROM MY KEY", filled: false) {
                        link.busy ? link.cancel() : link.list()
                    }
                    Footnote(listNote ?? "Only site names and usernames come over, never passwords. The list is matched to your KEY every time Favilla reads your accounts in VAULT, and also fills as you sign in through Favilla.")
                    Footnote(AccountList.refreshedText() + ". iOS offers only what is in this list first: a passkey made since then (on a computer by USB, or from another phone) is under Use another account on the sign-in sheet until the list is matched again.")
                }
                Button {
                    AccountList.setOn(false) { _ in AccountList.setOn(true) { _ in count = AccountList.entries.count } }
                } label: {
                    Text("Remove the list from this iPhone").font(Brand.body).foregroundStyle(Brand.danger)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .onReceive(link.$outcome) { o in
            switch o {
            case .list(let l)?:
                AccountList.replace(with: l) { n in
                    count = AccountList.entries.count
                    listNote = n == l.count ? "\(n) accounts from your KEY." : "\(n) of the KEY's \(l.count) accounts listed. iOS lists websites only; left out: \(AccountList.leftOutText())."
                }
            case .failed(let why)? where link.mode == .list:
                listNote = why
            default: break
            }
        }
    }
}

/// VAULT > Backup.
struct VaultPage: View {
    @ObservedObject private var v = VaultService.shared
    @State private var showLog = false
    @State private var restoreOpen = false
    @State private var showing: BtcInfo?
    private static let when: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()

    var body: some View {
        SettingsPage(title: "Backup") {
            SettingsCard {
                if let i = v.info {
                    Text("Last backup: " + (i.lastBackup.map { Self.when.string(from: $0) } ?? "never"))
                        .font(Brand.body).foregroundStyle(Brand.ink)
                    Text("\(i.records) record\(i.records == 1 ? "" : "s")" + (i.dirty ? " · changes since the last backup" : "") + " · relay \(i.host)")
                        .font(Brand.small).foregroundStyle(i.dirty ? Brand.brass : Brand.grey).fixedSize(horizontal: false, vertical: true)
                    if i.status != 0 { Text(Vault.words(i.status)).font(Brand.small).foregroundStyle(Brand.brass).fixedSize(horizontal: false, vertical: true) }
                } else {
                    Text("Ask the KEY for its backup state: Refresh, with the KEY in VAULT mode and its VAULT PIN in.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
                if !v.status.isEmpty {
                    Text(v.status).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            if v.step != nil || v.doneOK { VaultSteps(step: v.step, backup: v.runIsBackup) }
            BrandButton(title: v.busy.isEmpty ? "BACK UP NOW" : v.busy.uppercased()) { v.run(backup: true, why: "the button") }
                .disabled(!v.busy.isEmpty)
            // The simpler page (firmware issue #165): what the KEY needs as a strip, Restore behind a drop-down, the rest behind the (i).
            OnYourKey(prompt: .backup)
            DropHeader(icon: "sf:arrow.counterclockwise", title: "Restore", open: restoreOpen) { restoreOpen.toggle() }
            if restoreOpen {
                Text("Puts the last backup back on this KEY. The KEY asks before it changes anything.").font(Brand.font(14)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "RESTORE", filled: false) { v.run(backup: false, why: "the button") }.disabled(!v.busy.isEmpty)
            }
            SimpleRow(icon: "sf:arrow.clockwise", title: "Ask the KEY again", big: false) { v.refresh() }.disabled(!v.busy.isEmpty)
            if !v.log.isEmpty {
                Button(showLog ? "Hide log" : "Log (\(v.log.count))") { showLog.toggle() }.font(Brand.button).foregroundStyle(Brand.grey).padding(.horizontal, 4)
                if showLog { LogBox(lines: Array(v.log.prefix(40)), maxHeight: 260) }
            }
        }
        .onAppear { v.refresh() }
        .toolbar { ToolbarItem(placement: .primaryAction) { InfoButton(label: "About the backup") { showing = .backup } } }
        .sheet(item: $showing) { InfoSheet(info: $0) }
    }
}

/// The steps of a backup or restore, the same ones the KEY's screen shows
/// (issue #59). `step` nil = all done.
struct VaultSteps: View {
    let step: Vault.Step?
    let backup: Bool

    /// (index of the running row, its fraction when there is one). A fraction
    /// is shown only once something has come across: while the KEY is still
    /// sealing and signing there is nothing to count, and a bar that sits on
    /// 0% and then jumps to done says nothing (the owner, 22 Dec 2026).
    private var at: (Int, Double?) {
        guard let step else { return (99, nil) }
        func moving(_ f: Double) -> Double? { f > 0 ? f : nil }
        if backup {
            switch step {
            case .checking(let f): return (0, moving(f))
            case .merging: return (0, nil)
            case .sealing(let f): return (1, moving(f))
            case .relay: return (2, nil)
            }
        }
        switch step {
        case .checking(let f): return (0, moving(f))
        default: return (1, nil)
        }
    }

    /// What the running row is waiting on when there is no fraction to show.
    private var waitingOn: String? {
        guard backup, case .sealing(let f)? = step, f <= 0 else { return nil }
        return "The KEY is sealing and signing it. A few seconds."
    }

    private var rows: [String] {
        backup ? ["Checking the relay", "Sealed and sent", "Relay keeps it"] : ["Fetching the backup", "Checked and merged"]
    }

    var body: some View {
        let (now, part) = at
        SettingsCard {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, text in
                    VStack(alignment: .leading, spacing: 8) {
                        StepRow(text: i == now && part != nil ? "\(text) \(Int((part! * 100).rounded()))%" : text,
                                state: i < now ? 2 : (i == now ? 1 : 0))
                        if i == now, let part { WaitBar(fraction: part).padding(.leading, 34) }
                        if i == now, part == nil, let waitingOn {
                            Text(waitingOn).font(Brand.small).foregroundStyle(Brand.grey).padding(.leading, 34)
                        }
                    }
                }
            }
        }
    }
}

/// DIAGNOSTICS > Last sign-in.
struct LastRequestPage: View {
    var body: some View {
        SettingsPage(title: "Last sign-in") {
            LogBox(lines: (LastRequest.load() ?? "No request yet.").components(separatedBy: "\n"), maxHeight: 520)
                .textSelection(.enabled)
            Footnote("The steps of the last AutoFill request: what was asked, how the KEY was reached, and what it answered. Lengths and reasons only, never a password.")
        }
    }
}

/// DIAGNOSTICS > Bluetooth log.
struct BluetoothLogPage: View {
    @ObservedObject private var log = LinkLog.shared
    @State private var copied = false

    var body: some View {
        SettingsPage(title: "Bluetooth log") {
            HStack(spacing: 14) {
                BrandButton(title: copied ? "COPIED" : "COPY LOG") {
                    UIPasteboard.general.string = log.text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }.disabled(log.lines.isEmpty)
                BrandButton(title: "CLEAR", filled: false) { log.clear() }.disabled(log.lines.isEmpty)
            }
            ScrollView([.horizontal, .vertical]) {
                Text(log.lines.suffix(400).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Brand.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 520)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            Footnote("What the app's Bluetooth links did: pairing and FIND MY KEY (lines starting key:), and the Nostr client's link: connects, requests, notifications, answers and why any failed (\(log.lines.count) lines kept). No keys or message contents.")
        }
    }
}

/// DIAGNOSTICS > Bunker and calls log (the same log as on the bunker page).
struct BunkerLogPage: View {
    @State private var showAll = true
    var body: some View {
        SettingsPage(title: "Bunker and calls") {
            BunkerLogCard(showAll: $showAll)
            Footnote("Signing for other apps, incoming calls, pairing resets, and the client's own call, secure-chat and DM lines (120 kept).")
        }
        .onAppear { BunkerService.shared.reloadLog() }
    }
}

/// DIAGNOSTICS > Secure chat log: the page's own [mmx] lines, newest first.
struct ChatLogPage: View {
    @State private var lines: [String] = []
    @State private var copied = false
    private func load() { lines = (Bunker.store.stringArray(forKey: "chatLog") ?? []).reversed() }

    var body: some View {
        SettingsPage(title: "Secure chat") {
            SettingsCard {
                HStack(spacing: 12) {
                    Text("Log (\(lines.count))").font(Brand.button).foregroundStyle(Brand.ink)
                    Spacer()
                    Button("Refresh") { load() }.font(Brand.button).foregroundStyle(Brand.brass)
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = lines.joined(separator: "\n")
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }.font(Brand.button).foregroundStyle(Brand.brass)
                }
                Text(lines.isEmpty ? "Nothing yet. Open NOSTR and a secure chat, then come back." : lines.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Brand.ink)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Footnote("What the client page says about secure chat as it runs (newest first, 120 kept). No message text; it can hold the first characters of public keys.")
        }
        .onAppear { load() }
    }
}


// MARK: - The simpler Settings (firmware issue #180)

/// One setting on one line: the KEY's own icon, the name, its state at the right.
struct SetRow: View {
    enum Trailing { case chevron, out, none }
    let icon: String
    let title: String
    var state: String? = nil
    var brass = false
    var trailing: Trailing = .chevron

    var body: some View {
        HStack(spacing: 14) {
            MenuIcon(name: icon, size: 22).foregroundStyle(Brand.brass).frame(width: 26)
            Text(title).font(Brand.font(17)).foregroundStyle(Brand.ink)
            Spacer(minLength: 8)
            if let st = state, !st.isEmpty {
                Text(st).font(Brand.font(16, brass ? .semibold : .regular)).foregroundStyle(brass ? Brand.brass : Brand.grey).lineLimit(1)
            }
            switch trailing {
            case .chevron: Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.faint)
            case .out: Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.faint)
            case .none: EmptyView()
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct SetGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Brand.label).tracking(2).foregroundStyle(Brand.brass).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content }.background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct SetLine: View {
    var body: some View { Divider().overlay(Brand.line).padding(.leading, 56) }
}

/// Opening a page of ours, or the mail app, from Settings.
enum Support {
    static func open(_ url: URL) { UIApplication.shared.open(url) }

    /// Every log in one text, for COPY ALL LOGS. The logs hold steps, lengths and reasons, never a
    /// password or a message (each log's own page says what it keeps).
    @MainActor static func allLogs() -> String {
        typealias S = KeyMenu.Settings
        BunkerService.shared.reloadLog()
        let chat = (Bunker.store.stringArray(forKey: "chatLog") ?? []).reversed().joined(separator: "\n")
        let parts: [(String, String)] = [
            (S.lastSignIn, LastRequest.load() ?? ""),
            (S.bluetoothLog, LinkLog.shared.text),
            (S.appsLog, BunkerService.shared.log.joined(separator: "\n")),
            (S.chatLog, chat),
        ]
        return (["Favilla \(ThisPhoneView.version), iOS \(UIDevice.current.systemVersion)"]
                + parts.map { "== \($0.0) ==\n" + ($0.1.isEmpty ? "(nothing yet)" : $0.1) }).joined(separator: "\n\n")
    }

    /// The mail to support: the address, a subject and the app's version. The logs are not in it.
    static var mail: URL? {
        var c = URLComponents()
        c.scheme = "mailto"; c.path = KeyMenu.Settings.support
        c.queryItems = [URLQueryItem(name: "subject", value: KeyMenu.Settings.emailSubject),
                        URLQueryItem(name: "body", value: "\n\nFavilla \(ThisPhoneView.version), iOS \(UIDevice.current.systemVersion)")]
        return c.url
    }
}

/// Settings > the KEY card: find it, switch mode, forget it. Not paired: the pairing run.
struct YourKeyPage: View {
    @ObservedObject var link: KeyLink
    @Binding var appPaired: Bool
    var modeName: String?
    var onSwitch: (() -> Void)?
    @ObservedObject private var life = KeyLife.shared
    @State private var asking = false
    @State private var armed = false
    private typealias S = KeyMenu.Settings
    private var paired: Bool { Demo.mode != nil ? true : appPaired }
    private var mode: String? {
        if Demo.mode != nil { return "VAULT" }
        if let m = modeName { return m }
        switch life.shape { case 1, 2: return "VAULT"; case 3: return "NOSTR"; default: return nil }
    }

    var body: some View {
        SettingsPage(title: S.yourKey) {
            if paired, !link.maybeReset {
                HStack(spacing: 14) {
                    EmberMark(size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(S.keyName).font(Brand.font(19, .semibold)).foregroundStyle(Brand.ink)
                        HStack(spacing: 8) {
                            Circle().fill(Brand.ink).frame(width: 8, height: 8)
                            Text(S.paired).font(Brand.font(15)).foregroundStyle(Brand.grey)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).frame(minHeight: 76)
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityElement(children: .combine)

                VStack(spacing: 0) {
                    Button { link.busy ? link.cancel() : link.probe() } label: {
                        SetRow(icon: "sf:magnifyingglass", title: S.find, state: link.busy ? "Cancel" : nil)
                    }
                    if let onSwitch {
                        SetLine()
                        Button(action: onSwitch) { SetRow(icon: "sf:square.grid.2x2", title: S.switchMode, state: mode) }
                    }
                }
                .buttonStyle(.plain)
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                if link.busy || link.result != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(KeyStatus.headline(link)).font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink)
                        if let d = KeyStatus.detail(link) { Text(d).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
                    }
                    .padding(.horizontal, 4)
                }
                Footnote(S.lockedLink)

                // Asked twice: the question, then a second tap.
                Button {
                    if armed { forget() } else { asking = true }
                } label: {
                    Text(armed ? S.forgetAgain : S.forget).font(Brand.font(17, armed ? .semibold : .regular)).foregroundStyle(armed ? Brand.danger : Brand.brass)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .confirmationDialog(S.forgetAsk, isPresented: $asking, titleVisibility: .visible) {
                    Button(S.forget, role: .destructive) {
                        armed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { armed = false }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { Text(S.forgetAskLine) }
                Footnote(S.forgetLine)
            } else {
                // Not paired, or the KEY may have been reset: the pairing run, with its search and its code.
                KeyCard(link: link, appPaired: $appPaired)
            }
        }
        .onReceive(link.$outcome) { _ in appPaired = KeyLink.appPaired }
    }

    private func forget() {
        armed = false
        guard Demo.mode == nil else { return }
        link.cancel()
        link.forgetApp(); appPaired = false
        BunkerService.shared.pairingForgotten()     // every registration at the push bridge is taken back (issue #157)
    }
}

/// Settings > AutoFill: whether iOS lets Favilla fill, and the keyboard bar inside it.
struct AutoFillPage: View {
    var listOn: Bool
    @ObservedObject private var state = AutoFillState.shared
    private typealias S = KeyMenu.Settings

    var body: some View {
        SettingsPage(title: S.autofill) {
            SettingsCard {
                HStack {
                    Text(KeyMenu.AutoFill.items(android: false)[0].title).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                    Spacer()
                    if let on = state.on { Text(on ? S.on : S.off).font(Brand.font(16)).foregroundStyle(on ? Brand.good : Brand.grey) }
                }
                Text(KeyMenu.AutoFill.line).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                if state.on == false { BrandButton(title: KeyMenu.AutoFill.turnOn) { state.turnOn() } }
            }
            VStack(spacing: 0) {
                NavigationLink(value: SettingsDest.keyboard) { SetRow(icon: "sf:keyboard", title: "Keyboard bar", state: listOn ? S.on : S.off) }
            }
            .buttonStyle(.plain)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            Footnote("The keyboard bar shows your accounts above the keyboard. It holds sites and usernames only, never a password.")
        }
        .onAppear { state.refresh() }
    }
}

/// Settings > Ring for calls: the switch, and what the push service keeps while it is on (firmware issue #157).
struct RingPage: View {
    @ObservedObject private var bunker = BunkerService.shared
    private var text: String {
        if bunker.ringClosed {
            return "On: Favilla's push service keeps your Nostr public key, your call relays and this iPhone's alert tokens, so a call can ring."
        }
        return bunker.forgetDue
            ? "Off: calls ring only while Favilla is open. The push service could not be reached to forget this iPhone; Favilla tells it again when next opened."
            : "Off: calls ring only while Favilla is open, and the push service has been told to forget this iPhone for calls."
    }
    var body: some View {
        SettingsPage(title: KeyMenu.Settings.ring) {
            SettingsCard {
                Toggle(isOn: Binding(get: { bunker.ringClosed }, set: { bunker.setRingClosed($0) })) {
                    Text("Ring for calls when Favilla is closed").font(Brand.body).foregroundStyle(Brand.ink)
                }
                .tint(Brand.brass)
                Text(text).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Settings > Troubleshooting: every log in one place, one tap to copy them all, and the way to support.
struct TroubleshootingPage: View {
    @State private var copied = false
    @State private var noMail = false
    private typealias S = KeyMenu.Settings

    var body: some View {
        SettingsPage(title: S.troubleshooting) {
            Text(S.troubleLine).font(Brand.font(16)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            SetGroup(title: S.logs) {
                NavigationLink(value: SettingsDest.lastRequest) { SetRow(icon: "password", title: S.lastSignIn) }
                SetLine()
                NavigationLink(value: SettingsDest.bluetoothLog) { SetRow(icon: "bluetooth", title: S.bluetoothLog) }
                SetLine()
                NavigationLink(value: SettingsDest.bunkerLog) { SetRow(icon: "sign", title: S.appsLog) }
                SetLine()
                NavigationLink(value: SettingsDest.chatLog) { SetRow(icon: "sf:bubble.left", title: S.chatLog) }
            }
            .buttonStyle(.plain)
            BrandButton(title: copied ? S.copied : S.copyAll) {
                guard Demo.mode == nil else { return }
                UIPasteboard.general.string = Support.allLogs()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            BrandButton(title: S.email, filled: false) {
                guard Demo.mode == nil, let u = Support.mail else { return }
                UIApplication.shared.open(u) { ok in if !ok { DispatchQueue.main.async { noMail = true } } }
            }
            Footnote(noMail ? "No mail app is set up on this iPhone. Write to \(S.support)." : S.emailLine)
        }
    }
}

// MARK: - The screen

/// Settings > This iPhone.
struct ThisPhoneView: View {
    @ObservedObject var link: KeyLink
    @Binding var route: KeyRoute
    /// The app's shape (AppShape.swift): only what this mode can use is shown.
    var mode: AppMode = .unknown
    /// The door the settings were opened from (nil: the home page), and the way
    /// to another: a second route to Home and the other mode, should the
    /// client's own NOSTR chip ever be missing.
    var door: Door? = nil
    var go: ((Door?) -> Void)? = nil
    @ObservedObject private var nostr = NostrLink.shared
    @ObservedObject private var bunker = BunkerService.shared
    @ObservedObject private var vault = VaultService.shared
    @State private var appPaired = KeyLink.appPaired
    @State private var listOn = AccountList.isOn
    @State private var listCount = AccountList.entries.count
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsDest] = []

    // One screen (30 Dec 2026, firmware issue #180; the picture is the firmware branch bitcoin-menus,
    // docs/design/app-settings): the KEY card, then PASSWORDS, NOSTR and HELP, one line a setting with
    // its state at the right. The same page whichever mode it was opened from. Every explanation is on
    // the setting's own page. A state the app does not know is left blank, never guessed.
    private typealias S = KeyMenu.Settings
    @ObservedObject private var autofill = AutoFillState.shared
    @ObservedObject private var browsers = BrowserStore.shared
    private var sample: String? { Demo.mode }
    private var newOwner: Bool { sample == "settings-new" }
    private var isPaired: Bool { sample != nil ? !newOwner : appPaired }
    private var autofillOn: Bool? { sample != nil ? !newOwner : autofill.on }
    private var backupState: String? {
        if sample != nil { return newOwner ? S.never : "28 Dec" }
        guard let i = vault.info else { return nil }                // not known with no KEY near: blank
        guard let d = i.lastBackup else { return S.never }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_AU"); f.dateFormat = "d MMM"
        return f.string(from: d)
    }
    private var computerCount: Int { sample != nil ? (newOwner ? 0 : 2) : browsers.browsers.count }

    private var keyCard: some View {
        HStack(spacing: 14) {
            EmberMark(size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(isPaired ? S.keyName : S.noKey).font(Brand.font(19, .semibold)).foregroundStyle(Brand.ink)
                HStack(spacing: 8) {
                    Circle().fill(isPaired ? Brand.ink : Brand.grey).frame(width: 8, height: 8)
                    Text(isPaired ? S.paired : S.noKeyLine).font(Brand.font(15)).foregroundStyle(Brand.grey)
                }
            }
            Spacer(minLength: 8)
            if isPaired { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.faint) }
        }
        .padding(.horizontal, 16).frame(minHeight: 76)
        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(S.title).font(Brand.font(26, .bold)).foregroundStyle(Brand.ink).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(S.done) { dismiss() }.font(Brand.font(17, .semibold)).foregroundStyle(Brand.brass).frame(minWidth: 44, minHeight: 44)
                    }
                    if isPaired {
                        NavigationLink(value: SettingsDest.yourKey) { keyCard }.buttonStyle(.plain)
                    } else {
                        keyCard
                        BrandButton(title: S.pair) { path = [.yourKey]; if sample == nil { link.pairApp() } }
                    }

                    SetGroup(title: S.passwords) {
                        NavigationLink(value: SettingsDest.autofill) {
                            SetRow(icon: "password", title: S.autofill, state: autofillOn.map { $0 ? S.on : S.turnOn }, brass: autofillOn == false)
                        }
                        SetLine()
                        NavigationLink(value: SettingsDest.backup) { SetRow(icon: "backup", title: S.backup, state: backupState) }
                        SetLine()
                        NavigationLink(value: SettingsDest.browsers) { SetRow(icon: "browser", title: S.computers, state: S.computers(computerCount)) }
                    }

                    SetGroup(title: S.nostr) {
                        NavigationLink(value: SettingsDest.route) {
                            SetRow(icon: route == .bluetooth ? "bluetooth" : "sf:wifi", title: S.connection, state: route == .bluetooth ? KeyMenu.Connection.bluetooth : KeyMenu.Connection.wifi)
                        }
                        SetLine()
                        // One page for the bunker: the client's Connect apps (its switch, the apps, the links).
                        Button {
                            dismiss(); go?(.nostr)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { NotificationCenter.default.post(name: SettingsStart.openConnect, object: nil) }
                        } label: { SetRow(icon: "sign", title: S.connectApps, state: bunker.on ? S.on : S.off) }
                        SetLine()
                        // What the switch means for the push service is on the row's own page (firmware issue #157).
                        HStack(spacing: 0) {
                            NavigationLink(value: SettingsDest.ring) { SetRow(icon: "sf:phone", title: S.ring, trailing: .none) }
                            Toggle(S.ring, isOn: Binding(get: { bunker.ringClosed }, set: { bunker.setRingClosed($0) }))
                                .labelsHidden().tint(Brand.brass).padding(.trailing, 14)
                        }
                    }

                    SetGroup(title: S.help) {
                        Button { Support.open(URL(string: S.guideUrl)!) } label: { SetRow(icon: "book", title: S.guide, trailing: .out) }
                        SetLine()
                        NavigationLink(value: SettingsDest.troubleshooting) { SetRow(icon: "sf:wrench.adjustable", title: S.troubleshooting) }
                        SetLine()
                        Button { PrivacyPolicy.open() } label: { SetRow(icon: "sf:checkmark.shield", title: S.privacy, trailing: .out) }
                    }

                    Text("Favilla \(ThisPhoneView.version)").font(Brand.font(13)).foregroundStyle(Brand.faint).frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 16)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(S.title)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if let s = SettingsStart.next { SettingsStart.next = nil; path = [s] }
                else if sample == "settings-key" { path = [.yourKey] }
                else if sample == "settings-help" { path = [.troubleshooting] }
                else if sample == "settings-link" { path = [.bunker] }
                autofill.refresh()
            }
            .navigationDestination(for: SettingsDest.self) { d in
                switch d {
                case .route: RoutePage(route: $route)
                case .bunker: BunkerPage()
                case .accounts: AccountsView(pushed: true)
                case .keyboard: KeyboardListPage(link: link)
                case .backup: VaultPage()
                case .browsers: BrowsersPage()
                case .lastRequest: LastRequestPage()
                case .bluetoothLog: BluetoothLogPage()
                case .bunkerLog: BunkerLogPage()
                case .chatLog: ChatLogPage()
                case .yourKey: YourKeyPage(link: link, appPaired: $appPaired, modeName: door?.title, onSwitch: go.map { g in { dismiss(); g(nil) } })
                case .autofill: AutoFillPage(listOn: listOn)
                case .ring: RingPage()
                case .troubleshooting: TroubleshootingPage()
                }
            }
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .tint(Brand.brass)
            .onChange(of: route) { _, r in
                KeyRoute.current = r
                if r == .wifi { nostr.disconnect() }
                BunkerService.shared.refresh()
            }
            .onChange(of: phase) { _, p in if p == .active { refreshCounts() } }
            .onAppear(perform: refreshCounts)
            .onReceive(NotificationCenter.default.publisher(for: PairIdentity.cleared)) { _ in appPaired = false }
            .onReceive(link.$outcome) { _ in refreshCounts() }
        }
    }

    private func refreshCounts() {
        appPaired = KeyLink.appPaired
        listOn = AccountList.isOn
        listCount = AccountList.entries.count
    }

    private var routeSubtitle: String {
        if route == .wifi { return LinkSettingsView.routeText(.wifi) }
        switch nostr.state {
        case .ready: return "Bluetooth · connected"
        case .connecting: return "Bluetooth · connecting…"
        case .failed(let why): return "Bluetooth · " + why
        case .idle: return "Bluetooth"
        }
    }

    private var bunkerSubtitle: String {
        guard bunker.on else { return "Off" }
        if bunker.listening > 0 { return "On · listening on \(bunker.listening) relay\(bunker.listening == 1 ? "" : "s")" }
        return "On · the push bridge wakes this iPhone"
    }

    private var backupSubtitle: String {
        guard let i = vault.info else { return "Passkeys and passwords, through this iPhone to the vault relay" }
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return (i.lastBackup.map { "Last backup " + f.string(from: $0) } ?? "Never backed up") + (i.dirty ? " · changes since" : "")
    }

    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(v) (\(b))"
    }
}
