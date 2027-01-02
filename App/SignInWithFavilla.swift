// SignInWithFavilla.swift - "Sign in with Favilla" (firmware issue #183, KEY
// 11jh): another Nostr app's nostrconnect request, scanned in the app or
// opened as https://favillakey.io/connect/#... The page names the app, asks
// ALLOW or STOP, then the KEY asks once (ENTER). The KEY makes the answer; the
// iPhone carries it to the relays the request named, keeps it a minute for the
// same request opened again, and opens the app's callback.
// The bytes and rules are Shared/SignIn.swift (the Android app's SignIn.kt,
// the same vectors).
//
// Any web page can open the link: nothing is relaxed for it, and nothing is
// asked of the KEY before ALLOW. The request holds the secret: it is never
// logged and never stored (only its client key and relays are kept, to listen
// there while the app is paired).
//
// A TEST (Parked.signInWithFavilla), kept off main until the owner has
// benched it. NOT RUN ON A PHONE YET (written 30 Dec 2026).

import SwiftUI
import UIKit

@MainActor
final class SignInRun: ObservableObject {
    enum Phase { case scan, ask, working, waiting, done, failed }

    @Published var phase: Phase = .scan
    @Published var request: SignIn.Request?
    @Published var line = ""
    @Published var failure = ""
    /// After a yes: what to do next when there is no callback, or it could not be opened.
    @Published var after = ""
    /// A request arrived while one was with the KEY: that one is kept.
    @Published var kept = false

    /// The answers of the last minute, for the same request opened again.
    private static let answers = SignIn.Kept(life: SignIn.Words.holds)
    /// None of the app's relays took the answer: which, how often it was tried, and until when it goes again.
    @Published private(set) var faults: [String] = []
    @Published private(set) var tries = 0
    @Published private(set) var retryUntil: Date?
    private var retry: Task<Void, Never>?
    var canRetry: Bool { !faults.isEmpty && (retryUntil ?? .distantPast) > Date() }
    /// The link is offered once a second try has failed, or the 5 minutes are up.
    var offerLink: Bool { !faults.isEmpty && (tries >= 2 || !canRetry) }
    private func clearRetry() { faults = []; tries = 0; retryUntil = nil; retry?.cancel(); retry = nil }

    /// The owner's TRY AGAIN on a relay that did not answer.
    func tryAgain() {
        guard canRetry else { return }
        retry?.cancel(); retry = nil
        if scannedByKey { ScannedByKey.shared.tryAgain() } else if task == nil { phase = .ask; allow() }
    }
    private var task: Task<Void, Never>?
    var busy: Bool { task != nil }

    static let notOffered = "This build of Favilla does not have Sign in with Favilla yet."
    static let notOne = "That is not a sign-in request. Favilla takes a Nostr app's \"nostrconnect\" code."
    static let needsBluetooth = "Favilla is set to reach your KEY over Wi-Fi. Sign in with Favilla goes over Bluetooth: choose Bluetooth in Settings > Connection, put the KEY in NOSTR over Bluetooth, then open the request again."
    static let notNostr = "Unlock your KEY and open NOSTR, over Bluetooth. Then try again."

    /// A scanned code, or a link opened from outside the app. Never logged: it holds the secret.
    func take(_ text: String?) {
        if busy { kept = true; return }
        clearRetry()
        kept = false; failure = ""; after = ""
        guard Parked.signInWithFavilla else { request = nil; failure = SignInRun.notOffered; phase = .failed; return }
        let r = text.flatMap { SignIn.parse($0) }
        Bunker.log("sign in with Favilla: a request " + (r != nil ? "read" : "refused as unreadable"))
        guard let r else { request = nil; failure = SignInRun.notOne; phase = .failed; return }
        request = r
        guard Credentials.isPaired else { failure = NostrLink.notPaired; phase = .failed; return }
        guard KeyRoute.current == .bluetooth else { failure = SignInRun.needsBluetooth; phase = .failed; return }
        phase = .ask
    }

    func allow() {
        guard let r = request, task == nil else { return }
        phase = .working; line = "Connecting to your KEY"
        task = Task { [weak self] in
            defer { self?.task = nil }
            do {
                var message = SignInRun.answers.get(r)
                if message == nil {
                    NostrLink.shared.stayUp()
                    let got = try await SignIn.accept(r, via: NostrLink.shared,
                        onAsking: { shown in Task { @MainActor in self?.line = shown ? "Press ENTER on your KEY" : "Go back to the KEY's home page" } },
                        // Another app's reply that came out with ours: published as it would have been.
                        stray: { m in Task { _ = await Bunker.publish([m], to: Bunker.Info.load()?.allRelays ?? []) } })
                    message = got.message
                    SignInRun.answers.put(r, got.message)
                    // Listen for this app on its own relays too, for as long as it is paired.
                    SignIn.storedRelays = SignIn.withRelays(SignIn.storedRelays, r)
                    Bunker.log("sign in with Favilla: allowed on the KEY")
                } else {
                    Bunker.log("sign in with Favilla: the same request again within a minute, the same answer")
                }
                guard let message else { return }
                self?.line = "Sending the answer to the app"
                // The rest goes on with Favilla behind the other app.
                let bg = UIApplication.shared.beginBackgroundTask(withName: "sign-in-run") {}
                defer { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }
                // Listen before answering (the bench of 1 Jan 2027): the app sends its first request the
                // moment it has the answer. The bunker key is the answer's author.
                let service = BunkerService.shared
                let bunkerKey = (Bunker.event(of: message)?["pubkey"] as? String) ?? ""
                _ = await service.hold(client: r.client, bunkerKey: bunkerKey, relays: r.relays)
                // To every relay the request named: the first OK must not cancel the others. The
                // relays that fail are named in the log and on the page, and it goes again by itself.
                let failed = await service.deliver(message, client: r.client, bunkerKey: bunkerKey, relays: r.relays,
                                                   what: "sign in with Favilla" + ((self?.tries ?? 0) > 0 ? ", try \((self?.tries ?? 0) + 1)" : ""))
                guard failed.isEmpty else { self?.notTaken(r, failed.map { $0.relay }); return }
                self?.clearRetry()
                self?.after = SignIn.Words.waiting(r.name)
                self?.phase = .waiting
                // Only after a yes, only https or the app's own scheme (SignIn.callback), and nothing added to it.
                if let cb = r.callback, let url = URL(string: cb) {
                    UIApplication.shared.open(url, options: [:]) { ok in if !ok { Bunker.log("sign in with Favilla: the app's callback could not be opened") } }
                }
                // "Signed in" only once the app has asked the KEY something.
                let asked = await service.firstAsk(within: SignIn.Words.patience)
                Bunker.log("sign in with Favilla: " + (asked ? "the app has asked its first question" : "the app has not asked anything in \(Int(SignIn.Words.patience)) s"))
                if asked { self?.after = SignIn.Words.signedIn(r.name); self?.phase = .done }
                else { self?.silent = true; self?.failure = SignIn.Words.silent(r.name, byKey: false); self?.phase = .failed }
            } catch is CancellationError {
            } catch {
                var why = "\(error)"
                if case KeyApiError.notReady = error { why = SignInRun.notNostr }
                self?.failure = why
                self?.phase = .failed
            }
        }
    }

    /// The answer is kept (in memory, 5 minutes) and sent again every 20 s, or at TRY AGAIN.
    private func notTaken(_ r: SignIn.Request, _ relays: [String]) {
        tries += 1
        faults = relays
        if retryUntil == nil { retryUntil = Date().addingTimeInterval(SignIn.Words.holds) }
        failure = SignIn.Words.relaysFailed(r.name, relays: relays)
        phase = .failed
        retry?.cancel()
        guard Date().addingTimeInterval(SignIn.Words.retryEvery) < (retryUntil ?? .distantPast) else { retry = nil; return }
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SignIn.Words.retryEvery * 1e9))
            guard !Task.isCancelled, let self, self.phase == .failed, !self.faults.isEmpty, self.task == nil else { return }
            self.phase = .ask; self.allow()
        }
    }

    /// The KEY scanned an app's code itself and the iPhone finished it (ScannedByKey): say what happened.
    @Published var byKey = ""
    private(set) var scannedByKey = false
    /// The app took the answer and never asked anything: its page needs a new code.
    private(set) var silent = false
    /// Whose sign-in the page is waiting on, when the KEY scanned the code.
    private(set) var scannedName = ""
    func scanned(_ o: ScannedByKey.Outcome) {
        request = nil; kept = false; scannedByKey = true; scannedName = o.name; silent = false
        byKey = o.turnedOn ? SignIn.Words.turnedOn(device: "iPhone") : ""
        failure = ""
        faults = o.stage == .notTaken ? o.faults : []; tries = o.tries; retryUntil = o.until
        switch o.stage {
        case .sending: line = "Sending the answer to the app"; phase = .working
        case .waiting: after = SignIn.Words.waiting(o.name); phase = .waiting
        case .signedIn: after = SignIn.Words.signedIn(o.name); phase = .done
        case .silent: silent = true; failure = SignIn.Words.silent(o.name, byKey: true); phase = .failed
        case .notCollected: failure = SignIn.Words.notCollected(o.name); phase = .failed
        case .notTaken: failure = SignIn.Words.relaysFailed(o.name, relays: o.faults); phase = .failed
        }
    }

    func again() { clearRetry(); failure = ""; silent = false; phase = request == nil ? .scan : .ask }
    /// The page closes. A run that has sent its answer is left to finish: the app may still ask.
    func leave() { retry?.cancel(); retry = nil; linkRun.leave(); if phase != .waiting { task?.cancel(); task = nil } }

    /// A sign-in link made here instead, when the app's relay will not answer.
    let linkRun = LinkInstead()

    /// Sample runs (the simulator, no KEY).
    func sample(_ name: String) {
        request = SignIn.parse("nostrconnect://" + String(repeating: "ab", count: 32) + "?relay=wss%3A%2F%2Frelay.favillakey.io&secret=sample&name=Nostr%20Vault")
        switch name {
        case "signin-ask": phase = .ask
        case "signin-key": phase = .working; line = "Press ENTER on your KEY"
        case "signin-done": phase = .done; after = "Go back to Nostr Vault. It is signed in."
        case "signin-scanned": scanned(ScannedByKey.Outcome(name: "Coracle", stage: .signedIn, turnedOn: true, at: Date()))
        case "signin-waiting": scanned(ScannedByKey.Outcome(name: "Coracle", stage: .waiting, turnedOn: false, at: Date()))
        case "signin-silent": scanned(ScannedByKey.Outcome(name: "Coracle", stage: .silent, turnedOn: false, at: Date()))
        case "signin-relay": scanned(ScannedByKey.Outcome(name: "noStrudel", stage: .notTaken, turnedOn: false, at: Date(), faults: ["wss://bucket.coracle.social/"], tries: 1, until: Date().addingTimeInterval(240)))
        case "signin-relay-link": scanned(ScannedByKey.Outcome(name: "noStrudel", stage: .notTaken, turnedOn: false, at: Date(), faults: ["wss://bucket.coracle.social/"], tries: 3, until: Date().addingTimeInterval(120)))
        case "signin-link-copied": scanned(ScannedByKey.Outcome(name: "noStrudel", stage: .notTaken, turnedOn: false, at: Date(), faults: ["wss://bucket.coracle.social/"], tries: 3, until: nil)); linkRun.sample()
        default: phase = .failed; failure = SignInRun.notNostr
        }
    }
}

/// The page: a scanner when opened from Settings, the request's page when a link brought it.
struct SignInWithFavillaView: View {
    let initial: String?
    let onClose: () -> Void
    @StateObject private var run = SignInRun()
    @ObservedObject private var outside = LinkOpener.shared
    @ObservedObject private var bunker = BunkerService.shared
    @State private var tookInitial = false

    @ObservedObject private var scannedRun = ScannedByKey.shared
    private var byKey = false

    init(initial: String? = nil, onClose: @escaping () -> Void) { self.initial = initial; self.onClose = onClose }
    /// The page for a code the KEY scanned itself: it follows ScannedByKey's run, the newest scan always.
    init(byKey: Bool, onClose: @escaping () -> Void) { self.initial = nil; self.onClose = onClose; self.byKey = byKey }

    private func close() { run.leave(); onClose() }

    var body: some View {
        Group {
            if run.phase == .scan {
                QRScanner(title: "Scan the app's code", hint: "Point this iPhone at the other app's sign-in code.",
                          onResult: { s in if case .text(let t) = s { run.take(t) } else { run.take(nil) } }, onCancel: close)
            } else {
                page
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .onAppear {
            outside.signInOpen += 1
            if byKey { scannedRun.page(open: true) }
            guard !tookInitial else { return }
            tookInitial = true
            if let m = Demo.mode, m.hasPrefix("signin-") { run.sample(m) } else if byKey { if let o = scannedRun.outcome { run.scanned(o) } } else if let initial { run.take(initial) }
        }
        .onChange(of: scannedRun.outcome) { _, o in if byKey, let o { run.scanned(o) } }
        .onDisappear { outside.signInOpen -= 1; if byKey { scannedRun.page(open: false) }; run.leave() }
        // Another request arrives while this page is open: one that is with the KEY is kept.
        .onChange(of: outside.signInArrived) { _, n in
            guard n > 0, let text = outside.takeSignIn() else { return }
            run.take(text)
        }
    }

    /// Said in plain view: the KEY's scan turned a switch on.
    private var scannedNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sign for other apps is now on").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink)
            Text(run.byKey).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Brand.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.brass.opacity(0.6), lineWidth: 1))
    }

    /// A relay did not answer: it is tried again for 5 minutes, and a link is offered instead.
    @ViewBuilder private func relayHelp(_ name: String) -> some View {
        if run.canRetry {
            Text(SignIn.Words.keepsTrying).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            BrandButton(title: SignIn.Words.tryAgain, filled: true) { run.tryAgain() }
        }
        if run.offerLink { LinkInsteadCard(run: run.linkRun, name: name) }
    }

    private var test: some View {
        Text("TEST").font(Brand.font(11, .semibold)).foregroundStyle(Brand.brass)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(Brand.brass.opacity(0.6), lineWidth: 1))
            .accessibilityLabel("A test feature")
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Brand.card))
    }

    private var page: some View {
        let name = run.request.flatMap { $0.name.isEmpty ? nil : $0.name } ?? (run.scannedName.isEmpty ? nil : run.scannedName)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { TopBar(onBack: close) }
                HStack { Spacer(); test }
                switch run.phase {
                case .ask, .scan:
                    Text("Sign in with your KEY?").font(Simple.title).foregroundStyle(Brand.ink)
                    card {
                        Text("AN APP ASKS TO SIGN IN").font(Brand.font(11, .semibold)).kerning(1.2).foregroundStyle(Brand.grey)
                        Text(name ?? "An app that gave no name").font(Brand.font(24, .bold)).foregroundStyle(Brand.ink).lineLimit(2)
                        Text("This name is what the app calls itself. Favilla cannot check it.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    }
                    card {
                        Text("Only if you just asked for this").font(Brand.font(17, .semibold)).foregroundStyle(Brand.danger)
                        Text("Any web page or app can open this request. If you did not start a sign-in a moment ago, tap STOP.").font(Brand.font(14)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.danger.opacity(0.5), lineWidth: 1))
                    Text(SignIn.Words.whatItCanDo + " Your KEY still decides each time by its own signing mode, and your Nostr key never leaves the KEY.")
                        .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                    if !bunker.on {
                        Text("This turns on Sign for other apps, so this iPhone can carry the app's requests to your KEY.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Next, your KEY asks too: press ENTER there once.").font(Brand.small).foregroundStyle(Brand.grey)
                    BrandButton(title: "ALLOW", filled: true) { run.allow() }
                    BrandButton(title: "STOP", filled: false) { close() }
                case .working:
                    Text("Signing in" + (name.map { " to \($0)" } ?? "")).font(Simple.title).foregroundStyle(Brand.ink).lineLimit(2)
                    let asking = run.line.hasPrefix("Press") || run.line.hasPrefix("Go back")
                    let sending = run.line.hasPrefix("Sending")
                    let connecting = run.line == "Connecting to your KEY"
                    VStack(alignment: .leading, spacing: 14) {
                        StepRow(text: connecting ? run.line : "Connected to your KEY", state: connecting ? 1 : 2)
                        StepRow(text: run.scannedByKey ? "Allowed on your KEY" : asking ? run.line : "Press ENTER on your KEY", state: sending ? 2 : asking ? 1 : 0)
                        StepRow(text: "The answer goes to the app", state: sending ? 1 : 0)
                    }
                    if !run.scannedByKey {
                        Text("Your KEY shows NEW APP and the app's name. ENTER allows it, BACK declines.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    }
                    if run.kept { Text("Another request arrived. This one is finished first.").font(Brand.small).foregroundStyle(Brand.brass) }
                case .waiting:
                    Text(SignIn.Words.waitingTitle(name ?? "")).font(Simple.title).foregroundStyle(Brand.ink).lineLimit(2)
                    VStack(alignment: .leading, spacing: 14) {
                        StepRow(text: "Allowed on your KEY", state: 2)
                        StepRow(text: "The answer went to the app", state: 2)
                        StepRow(text: "The app asks your KEY its first question", state: 1)
                    }
                    Text(run.after).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                    if !run.byKey.isEmpty { scannedNote }
                    BrandButton(title: "CLOSE", filled: false) { close() }
                case .done:
                    Text("Signed in").font(Simple.title).foregroundStyle(Brand.ink)
                    VStack(alignment: .leading, spacing: 14) {
                        StepRow(text: "Allowed on your KEY", state: 2)
                        StepRow(text: "The answer went to the app", state: 2)
                        StepRow(text: "The app has asked your KEY", state: 2)
                    }
                    Text(run.after).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                    if !run.byKey.isEmpty { scannedNote }
                    Text("Keep your KEY in NOSTR over Bluetooth while you use the app: it asks your KEY each time it signs.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                    BrandButton(title: "DONE", filled: true) { close() }
                case .failed:
                    Text(run.silent ? "No word from " + SignIn.Words.app(name ?? "") : !run.faults.isEmpty ? "The relay did not answer" : run.request == nil ? "Not taken" : "Not signed in").font(Simple.title).foregroundStyle(Brand.ink).lineLimit(2)
                    Text(run.failure).font(Brand.body).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                    if !run.byKey.isEmpty { scannedNote }
                    if !run.faults.isEmpty { relayHelp(name ?? "") }
                    if Parked.signInWithFavilla, Credentials.isPaired, !run.scannedByKey, run.faults.isEmpty { BrandButton(title: run.request == nil ? "SCAN A CODE" : "TRY AGAIN", filled: true) { run.again() } }
                    BrandButton(title: "CLOSE", filled: false) { close() }
                }
            }
            .padding(20)
        }
    }
}

// MARK: - A sign-in link instead (the app's relay will not answer)

/// Made inside Favilla over the link the Nostr client already has to the KEY, then copied for
/// 2 minutes, on this iPhone only. The link holds the secret: never logged, never stored.
@MainActor
final class LinkInstead: ObservableObject {
    enum Phase: Equatable { case idle, working, copied, failed }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var line = ""
    @Published private(set) var failure = ""
    private var task: Task<Void, Never>?

    func sample() { phase = .copied }
    func reset() { phase = .idle; failure = "" }
    func leave() { task?.cancel(); task = nil }

    func start(name: String) {
        guard task == nil else { return }
        failure = ""; phase = .working; line = BunkerLink.Words.connecting
        let label = BunkerLink.label(name)
        task = Task { [weak self] in
            defer { self?.task = nil }
            do {
                NostrLink.shared.stayUp()
                let known = Bunker.Info.load()?.relays ?? []
                let checking = Task { await BunkerLink.checkAll(known) }
                let got = try await BunkerLink.mint(name: label, via: NostrLink.shared) { shown in
                    Task { @MainActor in self?.line = shown ? BunkerLink.Words.press : BunkerLink.Words.pressMenu }
                }
                var found = await checking.value
                let unasked = got.info.relays.filter { found[$0] == nil }
                if !unasked.isEmpty { for (r, c) in await BunkerLink.checkAll(unasked) { found[r] = c } }
                Bunker.log("sign-in link: relays: " + BunkerLink.checkLine(found))
                let chosen = BunkerLink.pick(got.info.relays, checks: BunkerLink.storedChecks)
                guard let url = BunkerLink.url(bunkerKey: got.bunkerKey, relays: chosen, secret: got.secret) else {
                    throw KeySession.Failure("The KEY's link couldn't be put together. Try again.")
                }
                self?.line = BunkerLink.Words.listening
                await BunkerService.shared.heard(got.info, bunkerKey: got.bunkerKey)
                UIPasteboard.general.setItems([["public.utf8-plain-text": url]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                Bunker.log("sign-in link: allowed on the KEY and copied; in the link: " + chosen.map { SignIn.Words.host($0) }.joined(separator: ", "))
                self?.phase = .copied
            } catch is CancellationError {
                self?.phase = .idle
            } catch {
                var why = (error as? KeySession.Failure)?.description ?? "\(error)"
                if case KeyApiError.notReady = error { why = SignInRun.notNostr }
                self?.failure = why; self?.phase = .failed
            }
        }
    }
}

struct LinkInsteadCard: View {
    @ObservedObject var run: LinkInstead
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch run.phase {
            case .idle, .failed:
                Text(SignIn.Words.stillFailed(name)).font(Brand.font(14)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                if run.phase == .failed { Text(run.failure).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
                BrandButton(title: SignIn.Words.linkInstead, filled: false) { run.start(name: name) }
            case .working:
                Text(run.line).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text("Your KEY shows NEW APP and the app's name. ENTER allows it, BACK declines.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            case .copied:
                Text("Link copied").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text(SignIn.Words.linkCopied(name)).font(Brand.font(14)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text(BunkerLink.Words.whatItIs).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Brand.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.brass.opacity(0.6), lineWidth: 1))
    }
}
