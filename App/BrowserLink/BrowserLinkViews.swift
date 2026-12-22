// BrowserLinkViews.swift - the pages of the browser link (firmware issue #136, 21 Dec 2026): the scanner, the
// pairing page and its warning, the run with its waiting states, and the list of paired browsers.
//
// The site is the largest thing on the page, as on the sign-in sheet: it is what the owner checks against the
// KEY's screen. The six digits are the second: they are what the owner checks against the browser's popup.

import SwiftUI

/// VAULT > the plus > Sign in on a computer.
struct BrowserLinkView: View {
    /// A link that came from outside the app (the phone's camera, firmware
    /// issue #144): read at once, by the same checks as a scan.
    var initial: String? = nil
    let onClose: () -> Void
    @ObservedObject private var store = BrowserStore.shared
    @ObservedObject private var outside = LinkOpener.shared
    @State private var job: BrowserLinkJob?
    @State private var refused: String?
    @State private var showBrowsers = false
    @State private var tookInitial = false
    @State private var kept = false

    init(initial: String? = nil, onClose: @escaping () -> Void) { self.initial = initial; self.onClose = onClose }

    var body: some View {
        Group {
            if let job {
                BrowserLinkRun(job: job, onClose: { job.leave(); onClose() }, onAgain: { job.leave(); self.job = nil })
            } else if let refused {
                notTaken(refused)
            } else if showBrowsers {
                NavigationStack {
                    BrowsersPage()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { showBrowsers = false }.font(Brand.button).foregroundStyle(Brand.brass) } }
                }
                .tint(Brand.brass)
            } else {
                QRScanner(hint: "On the computer: the Favilla button in the browser's toolbar, then Sign up with my KEY. Scan the QR code it shows.",
                          more: "The QR works once and runs out after 2 minutes. Paired browsers: \(store.browsers.count).",
                          from: "the computer's screen",
                          onResult: scanned, onCancel: onClose)
                    .safeAreaInset(edge: .bottom) {
                        Button { showBrowsers = true } label: {
                            Text("Paired browsers").font(Brand.button).foregroundStyle(Brand.brass).frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .padding(.horizontal, 20).padding(.bottom, 8).background(Brand.bg)
                    }
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .onAppear {
            sample()
            outside.pagesOpen += 1
            if let initial, !tookInitial { tookInitial = true; scanned(.text(initial)) }
        }
        .onDisappear { outside.pagesOpen -= 1 }
        // Another link arrives while this page is open: a run that is going is
        // kept, and said to be; a page with no run takes the new one.
        .onChange(of: outside.arrived) { _, n in
            guard n > 0, let uri = outside.take() else { return }
            if job != nil { kept = true } else { showBrowsers = false; refused = nil; scanned(.text(uri)) }
        }
        .alert("A browser link is already open", isPresented: $kept) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This one is kept and the new QR was not taken. Finish or close this one, then scan the new QR.")
        }
    }

    private func scanned(_ s: Scanned) {
        guard case .text(let uri) = s else { refused = BrowserLinkView.words("not a link QR"); return }
        do {
            let f = try BrowserLink.readQr(uri.trimmingCharacters(in: .whitespacesAndNewlines), now: Int(Date().timeIntervalSince1970))
            guard KeyLink.appPaired else { refused = "This iPhone is not paired with your KEY yet. Pair it first (PAIR THE APP on the home screen), then make a new QR in the browser."; return }
            guard let j = BrowserLinkJob(f, paired: store.browsers) else { refused = BrowserLinkView.words("error"); return }
            job = j
            j.start()
        } catch {
            let why = (error as? BrowserLink.Refused)?.why ?? "error"
            Bunker.log("browser link: a QR was refused (\(why))")
            refused = BrowserLinkView.words(why)
        }
    }

    /// Why a QR was not taken, in a sentence the owner can act on.
    static func words(_ why: String) -> String {
        switch why {
        case "not a link QR": return "That is not a Favilla browser QR. On the computer, open the Favilla button in the browser's toolbar and choose Sign up with my KEY, then scan the QR it shows."
        case "expired": return "That QR has run out: it lasts 2 minutes. Make a new one in the browser and scan it."
        case "from the future": return "That QR's time is ahead of this iPhone's clock. Check the date and time on the computer and on this iPhone, then make a new QR."
        case "bad signature": return "That QR is not signed by the browser key it names, so it was not taken. Nothing was sent. Only scan a QR from the Favilla button in your browser's toolbar."
        case "unknown version": return "That QR is from a newer Favilla extension than this app understands. Update the Favilla app."
        default: return "That QR is not in the form Favilla's extension makes, so it was not taken. Nothing was sent. Make a new one from the Favilla button in the browser's toolbar."
        }
    }

    private func notTaken(_ why: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Lockup(mark: 22, word: 15); Spacer(); Button("Close", action: onClose).font(Brand.body).foregroundStyle(Brand.grey).frame(minHeight: 44) }
            Text("QR not taken").font(Brand.headline).foregroundStyle(Brand.ink)
            Text(why).font(Brand.body).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            Spacer()
            BrandButton(title: "SCAN AGAIN", filled: true) { refused = nil }
        }
        .padding(20)
    }

    private func sample() {
        #if targetEnvironment(simulator)
        guard let m = Demo.mode, m.hasPrefix("vault-link"), job == nil else { return }
        // The sample's fields, made here: no signature is checked for a picture.
        guard let b = BrowserLink.unb64url("eb5mfvncu6xVoGKVzocLBwKb_NstzijZWfKBWxb4F5g"), let e = BrowserLink.unb64url("xgR_lEHtfW0wRUBulcB82Fx3jkuM7zynq6wJuVxwnuU") else { return }
        var f = BrowserLink.Fields(op: 1, b: b, e: e, t: Int(Date().timeIntervalSince1970), relays: ["nos.lol", "relay.damus.io"], name: "Chrome on Windows", site: "eessplatform.eess.gov.au", user: "accounts@example.com")
        switch m {
        case "vault-link-pair": job = BrowserLinkJob(sample: f, trust: .first, phase: .pairing)
        case "vault-link-warn": f.op = 3; job = BrowserLinkJob(sample: f, trust: .unknown, phase: .pairing)
        case "vault-link-filled": job = BrowserLinkJob(sample: f, trust: .known, phase: .filled(2))
        case "vault-link-refused": refused = BrowserLinkView.words("bad signature")
        case "vault-link-pages": f.op = 4; job = BrowserLinkJob(sample: f, trust: .known, phase: .onKey("The page asks for your password. The KEY shows eessplatform.eess.gov.au. Press ENTER there."))
        case "vault-link-pages-wait": f.op = 4; job = BrowserLinkJob(sample: f, trust: .known, phase: .waiting("The browser filled 1 box on the page."))
        case "vault-link-browsers": showBrowsers = true
        default: job = BrowserLinkJob(sample: f, trust: .known, phase: .onKey("The KEY shows NEW ENTRY for eess.gov.au. Hold ENTER there to save it."))
        }
        #endif
    }
}

/// One run, from a good scan to "Filled".
struct BrowserLinkRun: View {
    @ObservedObject var job: BrowserLinkJob
    let onClose: () -> Void
    let onAgain: () -> Void
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var what: String {
        switch job.op {
        case BrowserLink.opChange: return "CHANGING THE PASSWORD ON"
        case BrowserLink.opFill, BrowserLink.opPages: return "SIGNING IN ON"
        default: return "NEW LOGIN ON"
        }
    }
    private var browser: String { job.fields.name.isEmpty ? "the browser" : job.fields.name }
    private var spaced: String { String(job.code.prefix(3)) + " " + String(job.code.suffix(3)) }

    private var headline: String {
        switch job.phase {
        case .pairing: return job.trust == .first ? "Pair this browser?" : "Not a browser you have paired"
        case .connecting: return job.paged ? "Waiting for the page" : "Connecting to your KEY"
        case .onKey: return job.paged ? BrowserLinkRun.asks(job.asking) : "Check your KEY"
        case .sending: return "Sending to the browser"
        case .sent: return "Sent to the browser"
        case .filled: return "Filled"
        case .notHeard: return "Sent"
        case .failed: return "Not done"
        case .waiting(let note): return job.answered == 0 && note.isEmpty ? "Waiting for the page" : "Waiting for the next page"
        case .ended: return "Finished"
        }
    }

    /// Page by page (op 4): what the page in front of the owner asks for, in the owner's words.
    static func asks(_ what: String?) -> String {
        switch what {
        case "user": return "The page asks for your username"
        case "login": return "The page asks for your password"
        case "code": return "The page asks for a one-time code"
        case "new": return "The page asks for a new password"
        case "change": return "The page asks to change the password"
        default: return "Check your KEY"
        }
    }

    /// The row that is running: 0 the code, 1 the KEY's link, 2 the KEY's question, 3 the sending, 4 the browser's filling, 5 all done.
    private var current: Int {
        switch job.phase {
        case .pairing: return 0
        case .connecting: return 1
        case .onKey: return 2
        case .sending: return 3
        case .sent, .notHeard: return 4
        case .filled: return 5
        case .failed, .waiting, .ended: return -1
        }
    }
    private var steps: [(String, Int)] {     // 0 to do, 1 now, 2 done
        let third: String
        switch job.op {
        case BrowserLink.opChange: third = "Two presses on the KEY: ENTER, then hold ENTER"
        case BrowserLink.opFill: third = "Check the site on the KEY, press ENTER"
        default: third = "Check the site on the KEY, hold ENTER"
        }
        let rows: [String] = ["The browser shows the same code", "Connected to your KEY", third, "Sent to the browser, encrypted", "The browser fills the page"]
        let cur = current
        var out: [(String, Int)] = []
        for (i, t) in rows.enumerated() {
            let st: Int = i < cur ? 2 : (i == cur ? 1 : 0)
            out.append((t, st))
        }
        return out
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Lockup(mark: 22, word: 15)
                    Spacer()
                    Button("Close", action: onClose).font(Brand.body).foregroundStyle(Brand.grey).frame(minHeight: 44)
                }
                Text(headline).font(Brand.headline).foregroundStyle(job.phase == .pairing && job.trust == .unknown ? Brand.danger : Brand.ink)

                VStack(alignment: .leading, spacing: 8) {
                    Text(what).font(Brand.label).tracking(2).foregroundStyle(Brand.grey)
                    Text(job.fields.site).font(Brand.font(30, .bold)).foregroundStyle(Brand.ink).lineLimit(2).minimumScaleFactor(0.6)
                    Text(job.fields.user.isEmpty ? "The page gave no username" : "as \(job.fields.user)").font(Brand.body).foregroundStyle(Brand.grey)
                    Text("in \(browser)").font(Brand.small).foregroundStyle(Brand.grey)
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))

                if job.phase == .pairing {
                    pairing
                } else {
                    codeCard
                    if case .failed(let why) = job.phase {
                        Text(why).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                        Text("The browser was told, if a relay could be reached. Nothing is kept on this iPhone.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    } else if job.paged {
                        paging
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { _, s in StepRow(text: s.0, state: s.1) }
                        }
                        .padding(.horizontal, 2)
                        switch job.phase {
                        case .connecting: WaitCard(title: "Reaching your KEY", detail: "Keep the KEY on, in VAULT mode with its VAULT PIN in, and near this iPhone. The browser is waiting and shows the code.")
                        case .onKey(let ask): WaitCard(title: "Check your KEY", detail: ask + " The browser is waiting.")
                        case .sending: WaitCard(title: "Sending", detail: "The KEY has answered. The answer is going to the browser, encrypted for it alone.")
                        case .sent: WaitCard(title: "Waiting for the browser", detail: "It has the answer and is filling the page. This iPhone waits for it to say so.")
                        case .filled(let n):
                            Text(n == 0 ? "The browser got the answer but found no box to fill on the page. Open the page's form and make a new QR."
                                        : "The browser filled \(n) box\(n == 1 ? "" : "es") on the page. Nothing is kept on this iPhone or in the browser." + (job.op == BrowserLink.opFill ? "" : " The login is saved on your KEY."))
                                .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                        case .notHeard:
                            Text("The answer was sent, but the browser has not said it filled the page. Look at the page: if the boxes are empty, make a new QR and choose Sign in." + (job.op == BrowserLink.opFill ? "" : " The new password is saved on your KEY."))
                                .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                        default: EmptyView()
                        }
                    }
                }

                switch job.phase {
                case .pairing: EmptyView()
                case .filled, .notHeard:
                    if job.autoClose { Text("This page closes by itself.").font(Brand.small).foregroundStyle(Brand.grey) }
                    BrandButton(title: "DONE", filled: true, action: onClose)
                case .failed: BrandButton(title: "SCAN A NEW QR", filled: true, action: onAgain)
                default: EmptyView()
                }
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .interactiveDismissDisabled()
        // Finished or stopped: the page goes by itself, after long enough to read the line.
        .task(id: job.autoClose) {
            guard job.autoClose, Demo.mode == nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { onClose() }
        }
    }

    private var pagesOver: Bool { if case .ended = job.phase { return true }; return false }
    private var pagesNote: String { if case .waiting(let n) = job.phase { return n }; return "" }

    /// Page by page (op 4): what is asked now, waiting for the next page in between, and Stop all the time.
    @ViewBuilder private var paging: some View {
        switch job.phase {
        case .onKey(let ask):
            WaitCard(title: "Check your KEY", detail: ask + " The browser is waiting.")
        case .ended(let why):
            Text(why).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            if job.autoClose { Text("This page closes by itself.").font(Brand.small).foregroundStyle(Brand.grey) }
            BrandButton(title: "DONE", filled: true, action: onClose)
        default:
            WaitCard(title: job.answered == 0 && pagesNote.isEmpty ? "Waiting for the browser to ask" : "Waiting for the next page",
                     detail: (pagesNote.isEmpty ? "" : pagesNote + " ") + "Go on in the browser. Each page asks your KEY again, one ENTER a page, so no password waits in the browser between pages.")
        }
        if !pagesOver {
            Text("Keep Favilla open on this page until you are signed in. If you leave it, a page the browser asks for meanwhile can be missed: come back, press STOP and make a new QR. The session ends by itself five minutes after the QR was made.")
                .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            BrandButton(title: "STOP", filled: false) { job.stop() }
        }
    }

    /// The six digits, as large as the site's name: the popup shows the same.
    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CODE").font(Brand.label).tracking(2).foregroundStyle(Brand.grey)
            Text(spaced).font(Brand.font(30, .bold)).monospacedDigit().foregroundStyle(Brand.brass)
            Text(job.helloTook == false ? "The browser could not be reached to show its code." : "The browser's popup shows the same six digits. If it shows others, close this and do not press ENTER on the KEY.")
                .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.brass.opacity(0.5), lineWidth: 1))
    }

    @ViewBuilder private var pairing: some View {
        if job.trust == .first {
            // The first browser: said plainly, the code shown, the owner says the two match.
            codeCard
            Text("This iPhone has not seen this browser before. Pairing lets it answer this browser's QR codes without asking again.")
                .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            Text("Only pair from a QR you opened yourself from the Favilla button in the browser's toolbar. A web page can draw a QR that looks the same.")
                .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            BrandButton(title: "THE CODES MATCH: PAIR", filled: true) { job.pairAndGo() }
            BrandButton(title: "THEY DON'T MATCH", filled: false) { job.refuse() }
        } else {
            // A browser key this iPhone does not know, or a saved password asked for by a browser not paired yet:
            // a warning, with the safe choice first and the way on behind typing the popup's code.
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.danger)
                    Text(job.op == BrowserLink.opFill ? "It is asking for a saved password" : job.paged ? "It can ask for a saved password" : "This QR is not from a paired browser").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                }
                Text("A web page can draw a QR that looks like Favilla's, but it cannot sign one as a browser you have paired. If you did not just open this QR from the Favilla button in the toolbar of a browser you are setting up, stop.")
                    .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text("Paired on this iPhone: " + (BrowserStore.shared.browsers.isEmpty ? "none yet" : BrowserStore.shared.browsers.map { $0.name }.joined(separator: ", ")) + ".")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.danger, lineWidth: 1.5))
            BrandButton(title: "STOP", filled: true) { job.refuse() }
            VStack(alignment: .leading, spacing: 8) {
                Text("TO PAIR THIS BROWSER").font(Brand.label).tracking(2).foregroundStyle(Brand.grey)
                Text("Type the six digits the browser's popup shows. They are not shown here.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                TextField("", text: $typed, prompt: Text("000 000").foregroundColor(Brand.grey))
                    .keyboardType(.numberPad).font(Brand.font(24, .bold)).monospacedDigit().foregroundStyle(Brand.ink).tint(Brand.brass)
                    .focused($typing).padding(12).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 10))
                let digits = typed.filter { $0.isNumber }
                if digits.count == 6, digits != job.code {
                    Text("Those are not this session's digits. If the popup shows them, this QR did not come from it: stop.").font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                }
                BrandButton(title: "PAIR AND GO ON", filled: false) { typing = false; job.pairAndGo() }
                    .disabled(digits != job.code).opacity(digits == job.code ? 1 : 0.4)
            }
            .padding(.top, 6)
        }
    }
}

/// Settings (from VAULT) > BROWSERS, and the scanner's "Paired browsers".
struct BrowsersPage: View {
    @ObservedObject private var store = BrowserStore.shared
    @State private var forgetting: BrowserLink.Browser?
    private static let when: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f }()

    var body: some View {
        SettingsPage(title: "Paired browsers") {
            if store.browsers.isEmpty {
                SettingsCard {
                    Text("No browser is paired yet.").font(Brand.body).foregroundStyle(Brand.ink)
                    Text("A browser is paired the first time you scan its QR: VAULT, the plus, Sign in on a computer.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                SettingsCard {
                    ForEach(Array(store.browsers.enumerated()), id: \.element.key) { i, b in
                        if i > 0 { Divider().overlay(Brand.line) }
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: "desktopcomputer").font(.system(size: 18)).foregroundStyle(Brand.brass).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.name).font(Brand.body).foregroundStyle(Brand.ink).lineLimit(1)
                                Text("Paired " + Self.when.string(from: Date(timeIntervalSince1970: TimeInterval(b.pairedAt))) + " · key " + String(b.key.prefix(8)))
                                    .font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button("Forget") { forgetting = b }.font(Brand.button).foregroundStyle(Brand.danger).frame(minHeight: 44)
                        }
                    }
                }
            }
            Footnote("A paired browser's QR codes are answered without the pairing question; the six digits and the KEY's ENTER are still asked every time. This iPhone keeps a browser's public key, its name and the date. It never keeps a site, a username or a password from a run. Forgetting a browser means its next QR is treated as unknown.")
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "this browser")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
            Button("Forget", role: .destructive) { if let b = forgetting { store.forget(b) }; forgetting = nil }
            Button("Cancel", role: .cancel) { forgetting = nil }
        }
    }
}
