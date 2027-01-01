// CredentialProviderViewController.swift - the AutoFill extension.
//
// Passwords (KEY 9c): ask the KEY for the site's login (FILL on 8F1A0003, answer
// on 8F1A0004); the owner picks it on the KEY and presses ENTER; hand it to iOS
// as an ASPasswordCredential and keep nothing.
//
// Passkeys (KEY 9a, favilla-key-firmware docs/BLE_PASSKEY_PROTOCOL.md): sign-in
// sends CTAP2 getAssertion and hands the KEY's signature to iOS; creation sends
// makeCredential and hands iOS the attestation object (as "none").
//
// One-time codes (KEY 9i, iOS 18 and later): OTP on the app channel; the owner
// picks the code on the KEY; hand iOS the digits as an ASOneTimeCodeCredential.
//
// Once the app is paired with the KEY (9g), all of these go over the app
// channel (KeyLink); the KEY then refuses the raw paths.
//
// Two ways in (option 1, ruled 6 Nov 2026):
//  - the generic Favilla entry (key icon > Favilla, or Other Options): iOS says
//    only the site, the KEY shows its matches;
//  - an account iOS listed above the keyboard or first in the passkey prompt
//    (the opt-in AccountList): iOS says which account, the sheet shows it.
// Every account used while the list is on is added to it (site + username, and
// for a passkey its id and user handle; never a password).

import AuthenticationServices
import Combine
import SwiftUI

final class CredentialProviderViewController: ASCredentialProviderViewController {
    private let link = KeyLink()
    private var purpose: SheetPurpose = .password
    private var user = ""
    private var notice: String?
    private var configuring = false
    private var watch: AnyCancellable?
    private var closed = false
    private var retry: () -> Void = {}
    /// iOS named nothing the KEY can take: the owner types the app's name, and
    /// this runs the request with it.
    private var onName: ((String) -> Void)?
    /// A passkey sign-in from the generic entry, where iOS also takes a
    /// password: the password route for the same page (issue #104).
    private var passwordRoute: (() -> Void)?
    private var offerPassword = false
    /// A passkey sign-in iOS named the account for: the same request with no
    /// account named, so the KEY shows its picker (firmware issue #135).
    private var otherAccount: (() -> Void)?
    private var switching = false
    /// A box iOS hands over as plain text (AutoFill > Passwords, or the key icon
    /// on a code box iOS does not serve as a one-time code): the owner says what
    /// goes in before the KEY is asked. Nothing is sent to the box unasked.
    private var choosingText = false
    /// A bunker:// link for another Nostr app's box (firmware issue #189).
    private var bunkerRun: BunkerLinkRun?
    private var lastForText: (site: String, user: String)?

    // Firmware issue #151 (23 Dec 2026): making a passkey was always told "Bluetooth is off" while a
    // password fill reached the KEY. The registration sheet sits on top of iOS's own passkey sheet, and
    // the best guess is that iOS does not count this extension as in front when its Bluetooth manager
    // is made in prepareInterface. So that request waits for viewDidAppear, the host's notifications
    // are passed to the link (which asks iOS again while Bluetooth is not on), and each request's log
    // starts with how it came in.
    private let loaded = Date()
    private var appeared: Date?
    private var entry = "none yet"
    private var pending: (() -> Void)?
    private var hostWatch: [NSObjectProtocol] = []

    private func came(_ how: String) {
        entry = how
        context()
    }

    private func context() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let shown = appeared.map { "viewDidAppear at \(Int($0.timeIntervalSince(loaded) * 1000)) ms" } ?? "viewDidAppear not yet"
        link.context = "Entry: \(entry). iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion). Sheet loaded \(Int(Date().timeIntervalSince(loaded) * 1000)) ms ago, \(shown)"
    }

    /// Run once the sheet is on the screen (or after 2 s, so a sheet iOS never reports as shown still runs).
    private func whenAppeared(_ run: @escaping () -> Void) {
        if appeared != nil { context(); run(); return }
        pending = run
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.closed, let p = self.pending else { return }
            self.pending = nil
            self.context()
            p()
            self.link.note("Started without viewDidAppear (2 s passed)")
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        show()
        let names: [(NSNotification.Name, String)] = [
            (.NSExtensionHostDidBecomeActive, "Host: did become active"),
            (.NSExtensionHostWillEnterForeground, "Host: will enter foreground"),
            (.NSExtensionHostWillResignActive, "Host: will resign active"),
            (.NSExtensionHostDidEnterBackground, "Host: did enter background"),
        ]
        for (n, text) in names {
            hostWatch.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                self?.link.hostEvent(text)
            })
        }
    }

    deinit { hostWatch.forEach { NotificationCenter.default.removeObserver($0) } }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if appeared == nil { appeared = Date() }
        context()
        if let p = pending, !closed {
            pending = nil
            p()
        } else {
            link.hostEvent("viewDidAppear")
        }
    }

    private func show() {
        guard isViewLoaded else { return }   // viewDidLoad shows it
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        let onClose: () -> Void = { [weak self] in self?.close() }
        let onRetry: () -> Void = { [weak self] in self?.retry() }
        let root: AnyView = configuring
            ? AnyView(ProbeView(link: link, onClose: onClose))
            : bunkerRun != nil
            ? AnyView(BunkerLinkView(run: bunkerRun!, onClose: onClose))
            : choosingText
            ? AnyView(TextChoiceView(site: lastForText?.site, user: lastForText?.user ?? "",
                                     onCode: { [weak self] in if #available(iOS 18.0, *) { self?.textCode() } },
                                     onPassword: lastForText == nil ? nil : { [weak self] in self?.textPassword() },
                                     onBunkerLink: Credentials.isPaired ? { [weak self] in if #available(iOS 18.0, *) { self?.textBunkerLink() } } : nil,
                                     onClose: onClose))
            : AnyView(SignInView(link: link, purpose: purpose, user: user, notice: notice, onRetry: onRetry, onName: onName,
                                 onNewPassword: purpose == .password && notice == nil ? { [weak self] in self?.startNewPassword() } : nil,
                                 onPassword: offerPassword ? passwordRoute : nil,
                                 onOtherAccount: otherAccount, switching: switching,
                                 onClose: onClose))
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = UIColor(Brand.bg)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    // MARK: - Ways in

    // Passwords, the generic entry: only the site (or app) is known.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        came("prepareCredentialList")
        let (site, isApp) = Self.pick(serviceIdentifiers)
        link.given = Self.describe(serviceIdentifiers)
        fillPassword(site: site, user: "", isApp: isApp)
    }

    /// What iOS gave, written out: each identifier's kind, text and (for an app) name.
    static func describe(_ ids: [ASCredentialServiceIdentifier]) -> String {
        if ids.isEmpty { return "nothing (no site, no app name)" }
        return ids.map { id in
            var kind = "other"
            switch id.type {
            case .domain: kind = "domain"
            case .URL: kind = "URL"
            default: if #available(iOS 26.2, *), id.type == .app { kind = "app" }
            }
            var s = "\(kind) \"\(id.identifier)\""
            if #available(iOS 26.2, *), id.type == .app { s += " named \"\(id.displayName ?? "")\"" }
            return s
        }.joined(separator: "; ")
    }

    /// The website iOS gave, if any (a native app linked to its site gives its
    /// domain); else, from iOS 26.2, an app not linked to a website comes as an
    /// app ID with a display name: send the name, and the KEY offers all logins
    /// when nothing matches (ruled 6 Nov 2026).
    static func pick(_ ids: [ASCredentialServiceIdentifier]) -> (String, Bool) {
        if let web = ids.first(where: { $0.type == .domain || $0.type == .URL }) { return (web.identifier, false) }
        if #available(iOS 26.2, *), let app = ids.first(where: { $0.type == .app }) {
            // An empty name is no name: fall back to the app's ID (27 Nov).
            if let n = app.displayName, KeyLink.cleanAppName(n) != nil { return (n, true) }
            return (app.identifier, true)
        }
        return (ids.first?.identifier ?? "", false)
    }

    // Passkey sign-in, the generic entry (Other Options > Favilla).
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier],
                                        requestParameters: ASPasskeyCredentialRequestParameters) {
        let (site, isApp) = Self.pick(serviceIdentifiers)
        let given = Self.describe(serviceIdentifiers)
        passwordRoute = { [weak self] in
            guard let self else { return }
            self.link.given = given
            self.fillPassword(site: site.isEmpty ? requestParameters.relyingPartyIdentifier : site, user: "", isApp: isApp)
        }
        signInWithPasskey(rp: requestParameters.relyingPartyIdentifier, user: "", clientDataHash: requestParameters.clientDataHash,
                          uv: requestParameters.userVerificationPreference, allow: requestParameters.allowedCredentials)
    }

    // One-time codes (iOS 18+): the code field's site or app.
    @available(iOS 18.0, *)
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        let (site, isApp) = Self.pick(serviceIdentifiers)
        link.given = Self.describe(serviceIdentifiers)
        oneTimeCode(site: site, isApp: isApp)
    }

    // An account iOS listed: always needs the KEY, so ask for the sheet.
    override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain,
                                                          code: ASExtensionError.userInteractionRequired.rawValue))
    }

    // An account iOS listed, with the sheet.
    override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
        came("prepareInterfaceToProvideCredential")
        if #available(iOS 18.0, *), credentialRequest.type == .oneTimeCode {
            let (site, isApp) = Self.pick([credentialRequest.credentialIdentity.serviceIdentifier])
            link.given = Self.describe([credentialRequest.credentialIdentity.serviceIdentifier])
            oneTimeCode(site: site, isApp: isApp)
            return
        }
        if let p = credentialRequest as? ASPasskeyCredentialRequest, let id = p.credentialIdentity as? ASPasskeyCredentialIdentity {
            // iOS offers only the accounts in the app's list, which can be behind
            // the KEY (a passkey made over USB or from another phone). The sheet
            // cannot ask the KEY how many it holds for a site, so the way to the
            // KEY's own picker is always there when iOS named the account.
            let rp = id.relyingPartyIdentifier, cdh = p.clientDataHash, uv = p.userVerificationPreference
            otherAccount = { [weak self] in
                guard let self, !self.closed, !self.switching else { return }
                self.otherAccount = nil
                self.watch = nil
                self.retry = {}
                self.link.note("Use another account: sending the request again with no account named")
                self.link.cancel()                     // takes the first request off the KEY's screen
                self.switching = true
                self.show()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, !self.closed else { return }
                    self.switching = false
                    self.signInWithPasskey(rp: rp, user: "", clientDataHash: cdh, uv: uv, allow: [])
                }
            }
            signInWithPasskey(rp: id.relyingPartyIdentifier, user: id.userName, clientDataHash: p.clientDataHash,
                              uv: p.userVerificationPreference, allow: [id.credentialID], handle: id.userHandle)
        } else if let id = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity {
            let (site, isApp) = Self.pick([id.serviceIdentifier])
            link.given = Self.describe([id.serviceIdentifier])
            fillPassword(site: site, user: id.user == AccountList.unknownUser ? "" : id.user, isApp: isApp)   // a list entry the KEY hadn't labelled: ask by site
        } else {
            notice = "iOS asked for something Favilla can't read."
            show()
        }
    }

    // Passkey creation.
    override func prepareInterface(forPasskeyRegistration registrationRequest: ASCredentialRequest) {
        guard let req = registrationRequest as? ASPasskeyCredentialRequest,
              let id = req.credentialIdentity as? ASPasskeyCredentialIdentity else {
            notice = "iOS didn't send a passkey request Favilla can read."
            show()
            return
        }
        came("prepareInterface(forPasskeyRegistration:)")
        makePasskey(rp: id.relyingPartyIdentifier, user: id.userName, userHandle: id.userHandle,
                    clientDataHash: req.clientDataHash, uv: req.userVerificationPreference,
                    algorithms: req.supportedAlgorithms.map { $0.rawValue })
    }

    // MARK: - New passwords (iOS 26.2, KEY 11bi, issue #38)

    // A new-password field: iOS's strong-password suggestion, which fills the
    // new and the confirm box together. iOS gives no time to reach the KEY
    // here, so the iPhone makes it (NewPassword.make); the KEY gets it with a
    // held ENTER when the form is sent (the save request below).
    @available(iOS 26.2, *)
    override func performWithoutUserInteraction(generatePasswordsRequest request: ASGeneratePasswordsRequest) {
        let rules = NewPassword.rules(request.passwordFieldPasswordRules)
        var out: [ASGeneratedPassword] = []
        if rules.allowsSpecial { out.append(ASGeneratedPassword(kind: .strong, value: NewPassword.make(rules))) }
        out.append(ASGeneratedPassword(kind: .alphanumeric, value: NewPassword.make(rules, plain: true)))
        out.removeAll { $0.value.isEmpty }
        LastRequest.save("Strong password for \(request.serviceIdentifier.identifier)", ["\(out.count) password(s) made on this iPhone and handed to iOS"])
        if out.isEmpty {
            extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.failed.rawValue))
        } else {
            extensionContext.completeGeneratePasswordRequest(results: out, completionHandler: nil)
        }
    }

    // iOS's save: always needs the KEY's ENTER, so the sheet; except a login the
    // KEY itself just sent or just saved. A strong password is saved when it is
    // filled (30 Nov): waiting for the form to be sent lost it on pages iOS
    // never sees being sent (a change-password page that stays where it is),
    // and the only copy of the new password was then the one in the form.
    @available(iOS 26.2, *)
    override func performWithoutUserInteractionIfPossible(savePasswordRequest request: ASSavePasswordRequest) {
        let known = alreadyOnKey(request)
        LastRequest.save("Save asked by iOS for \(request.serviceIdentifier.identifier)",
                         ["event \(request.event.rawValue)\(request.event == .generatedPasswordFilled ? " (strong password filled)" : ""), username \(request.credential.user.isEmpty ? "empty" : "given"), \(known ? "already on the KEY: skipped" : "opening the save sheet")"])
        if known {
            extensionContext.completeSavePasswordRequest(completionHandler: nil)
            return
        }
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }

    @available(iOS 26.2, *)
    override func prepareInterface(for request: ASSavePasswordRequest) {
        if alreadyOnKey(request) {
            extensionContext.completeSavePasswordRequest(completionHandler: nil)
            return
        }
        let (site, isApp) = Self.pick([request.serviceIdentifier])
        let job = SaveJob(site: site, user: request.credential.user, pass: request.credential.password, isApp: isApp)
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        let view = SaveToKeyView(job: job, onDone: { [weak self] in
            self?.closed = true
            self?.extensionContext.completeSavePasswordRequest(completionHandler: nil)
        }, onCancel: { [weak self] in
            self?.closed = true
            self?.extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
        })
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = UIColor(Brand.bg)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await job.run() }
    }

    @available(iOS 26.2, *)
    private func alreadyOnKey(_ r: ASSavePasswordRequest) -> Bool {
        let (site, isApp) = Self.pick([r.serviceIdentifier])
        let name = NewPassword.name(site, isApp: isApp)
        return NewPassword.justFilled(site: name, user: r.credential.user, password: r.credential.password)
            || NewPassword.justSaved(site: name, password: r.credential.password)
    }

    // Settings > AutoFill & Passwords > Favilla: the link check (and pairing).
    override func prepareInterfaceForExtensionConfiguration() {
        configuring = true
        show()
        link.probe()
    }

    // MARK: - Passwords

    // MARK: - A new password, run by the app (18 Nov)

    private var changeJob: ChangeJob?

    /// From the sign-in sheet: stop the KEY's login picker and run the change
    /// from the phone (NewPasswordFlow.swift). The KEY only asks for ENTER.
    private func startNewPassword() {
        let site = link.site
        let host = (link.siteIsAppName ? KeyLink.cleanAppName(site) : KeyLink.cleanSite(site)) ?? site
        watch = nil
        retry = {}
        link.cancel()
        let job = ChangeJob(site: host, isApp: link.siteIsAppName)
        changeJob = job
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        var handOver: (() -> Void)?
        let view = NewPasswordView(job: job, onCancel: { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            job.close()
            LastRequest.save("New password for \(host)", ["closed on the sheet"])
            self.extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
        }, onFinish: { handOver?() })
        let hostVC = UIHostingController(rootView: view)
        hostVC.view.backgroundColor = UIColor(Brand.bg)
        addChild(hostVC)
        hostVC.view.frame = self.view.bounds
        hostVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(hostVC.view)
        hostVC.didMove(toParent: self)
        watch = job.$phase.sink { [weak self] p in
            guard let self, case .done(let change) = p, let r = job.result, !self.closed else { return }
            self.closed = true
            let fill = job.fillFirst
            LastRequest.save("New password for \(host)", [(change ? "changed on the KEY, old one kept; " : "new login saved on the KEY; ") + (fill ? "filled and copied for a confirm box" : "copied only, to paste")])
            NewPassword.recordFill(site: host, user: r.user, password: r.password)   // iOS's own save afterwards is skipped
            // The sheet stays until the owner has read where the second box's copy
            // is and taps the button (2 Dec), or 20 s pass; then the login goes to iOS.
            var handed = false
            handOver = {
                guard !handed else { return }
                handed = true
                if fill {
                    self.extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: r.user, password: r.password))
                } else {
                    // Copied only: the sheet goes and the owner pastes into the boxes they choose.
                    self.extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { handOver?() }
        }
        // The KEY's picker takes a moment to clear after the cancel.
        Task { try? await Task.sleep(nanoseconds: 500_000_000); await job.load() }
    }

    // A box iOS hands over as plain text: AutoFill > Passwords > Favilla on any
    // box, and (21 Dec 2026 bench, firmware issue #129) the key icon > Favilla on
    // a code box in an app's own browser, which iOS does not send as a one-time
    // code request. Favilla is not told which box it is, so it asks: the 2FA
    // code, or the login just sent again (the retype box of 17 Nov). Until
    // 21 Dec this sent the last password straight away, into a code box too.
    @available(iOS 18.0, *)
    override func prepareInterfaceForUserChoosingTextToInsert() {
        lastForText = NewPassword.lastFill(within: 600)
        LastRequest.save("Text for a box (AutoFill > Passwords)", [lastForText == nil ? "no login filled in the last 10 minutes: asking what goes in" : "asking what goes in: a one-time code, or the login just sent"])
        choosingText = true
        show()
    }

    /// The 2FA code as text: for the site just signed in to, else the owner types the name.
    @available(iOS 18.0, *)
    private func textCode() {
        choosingText = false
        let site = lastForText?.site ?? ""
        // The last fill keeps a site or an app's name, not which: a name the KEY
        // can't take as a site goes as an app name.
        let isApp = !site.isEmpty && KeyLink.siteBytes(site: site, appName: false) == nil
        oneTimeCode(site: site, isApp: isApp, insertText: true)
    }

    /// A new bunker link from the KEY, as text (firmware issue #189). The link holds the secret:
    /// it goes to iOS for the box and nowhere else.
    @available(iOS 18.0, *)
    private func textBunkerLink() {
        choosingText = false
        let run = BunkerLinkRun()
        run.onLink = { [weak self, weak run] link in
            guard let self, !self.closed else { return }
            LastRequest.save("Sign-in link for a Nostr app", (run?.lines ?? []) + ["Handed to iOS for the box"])
            self.closed = true
            self.extensionContext.completeRequest(withTextToInsert: link, completionHandler: nil)
        }
        bunkerRun = run
        show()
    }

    private func textPassword() {
        guard let last = lastForText else { return }
        choosingText = false
        fillPassword(site: last.site, user: last.user, insertText: true)
    }

    private func fillPassword(site: String, user wanted: String, isApp: Bool = false, insertText: Bool = false) {
        purpose = .password
        offerPassword = false
        user = wanted
        link.site = site
        link.siteIsAppName = isApp
        link.fillUser = wanted
        // Nothing the KEY can take (an app iOS names nothing for): ask the owner
        // for the app's name and send that, as an app name (27 Nov).
        let nameless = KeyLink.siteBytes(site: site, appName: isApp) == nil
        onName = nameless ? { [weak self] name in self?.fillPassword(site: name, user: "", isApp: true, insertText: insertText) } : nil
        show()
        if nameless { return }
        let host = (isApp ? KeyLink.cleanAppName(site) : KeyLink.cleanSite(site)) ?? site
        watch = link.$outcome.sink { [weak self] o in
            guard let self, case .answer(let body)? = o else { return }
            defer { self.link.clearAnswer() }   // the password is not kept past here
            do {
                let login = try Ctap.parseFill(body)
                self.link.note("Login from the KEY (username \(login.user.isEmpty ? "empty" : "\(login.user.count) characters")); handing it to iOS")
                // The same login asked for again within a minute (a retype box,
                // which iOS won't fill: it refills the first box): also put the
                // password on the clipboard, this iPhone only, for 60 s.
                let again = !insertText && NewPassword.lastFill().map { $0.site == host && $0.user.lowercased() == login.user.lowercased() } == true
                if again {
                    UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: login.password]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                    self.link.note("Sent again within a minute: also copied for the retype box (this iPhone only, cleared in 60 s)")
                }
                LastRequest.save("Password for \(host)" + (again ? " (again: copied for the retype box)" : ""), self.link.lines)
                let cred = ASPasswordCredential(user: login.user, password: login.password)
                NewPassword.recordFill(site: host, user: login.user, password: login.password)   // iOS's save of this same login is skipped (11bi)
                self.closed = true
                if insertText, #available(iOS 18.0, *) {
                    self.extensionContext.completeRequest(withTextToInsert: login.password, completionHandler: nil)
                    return
                }
                // An app's name isn't a website iOS can list it under: list websites only.
                AccountList.record(.init(passkey: false, site: isApp ? "" : host, user: login.user)) {
                    self.extensionContext.completeRequest(withSelectedCredential: cred)
                }
            } catch Ctap.FillFailure.status(let st) {
                self.link.showFailure(Ctap.message(forFillStatus: st))
                LastRequest.save("Password for \(host)", self.link.lines)
            } catch {
                self.link.showFailure("The KEY's answer couldn't be read.")
                LastRequest.save("Password for \(host)", self.link.lines)
            }
        }
        retry = { [weak self] in self?.link.fill() }
        link.fill()
    }

    // MARK: - One-time codes

    @available(iOS 18.0, *)
    private func oneTimeCode(site: String, isApp: Bool, insertText: Bool = false) {
        purpose = .oneTimeCode
        user = ""
        link.site = site
        link.siteIsAppName = isApp
        link.fillUser = ""
        let nameless = KeyLink.siteBytes(site: site, appName: isApp) == nil
        onName = nameless ? { [weak self] name in self?.oneTimeCode(site: name, isApp: true, insertText: insertText) } : nil
        show()
        if nameless { return }
        let host = (isApp ? KeyLink.cleanAppName(site) : KeyLink.cleanSite(site)) ?? site
        watch = link.$outcome.sink { [weak self] o in
            guard let self else { return }
            if case .failed? = o { LastRequest.save("One-time code for \(host)", self.link.lines); return }
            guard case .otp(let code)? = o else { return }
            defer { self.link.clearAnswer() }   // the code is not kept past here
            self.link.note("Code from the KEY (\(code.count) digits); handing it to iOS")
            LastRequest.save("One-time code for \(host)", self.link.lines)
            self.closed = true
            if insertText {
                // The box was handed over as plain text: the digits go in as text.
                self.extensionContext.completeRequest(withTextToInsert: code, completionHandler: nil)
                return
            }
            self.extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code), completionHandler: nil)
        }
        retry = { [weak self] in self?.link.oneTimeCode() }
        link.oneTimeCode()
    }

    // MARK: - Passkeys

    private func signInWithPasskey(rp: String, user wanted: String, clientDataHash cdh: Data,
                                   uv: ASAuthorizationPublicKeyCredentialUserVerificationPreference, allow: [Data],
                                   handle known: Data = Data()) {
        purpose = .passkeySignIn(rp: rp)
        user = wanted
        link.site = rp
        show()
        let request = Ctap.getAssertion(rpId: rp, clientDataHash: cdh, allow: allow, uv: uv != .discouraged)
        let title = "Passkey sign-in for \(rp)"
        watch = link.$outcome.sink { [weak self] o in
            guard let self, case .ctap(let body)? = o else { return }
            do {
                let a = try Ctap.parseAssertion(body)
                guard self.passes(authData: a.authenticatorData, rp: rp, uvRequired: uv == .required, creating: false, title: title) else { return }
                // With an allow list the KEY names no user (CTAP2), but a site that
                // was given no username finds the account by the user handle alone,
                // so give it the one iOS or the account list holds (29 Nov).
                var handle = a.userHandle
                if handle.isEmpty { handle = known }
                if handle.isEmpty {
                    handle = AccountList.entries.first { $0.passkey && $0.site == rp && $0.credentialID == a.credentialID }?.userHandle ?? Data()
                }
                self.link.note(a.userHandle.isEmpty ? (handle.isEmpty ? "No user handle from the KEY or the list" : "User handle from the iPhone's list (\(handle.count) bytes)") : "User handle from the KEY (\(handle.count) bytes)")
                let cred = ASPasskeyAssertionCredential(userHandle: handle, relyingParty: rp, signature: a.signature,
                                                        clientDataHash: cdh, authenticatorData: a.authenticatorData,
                                                        credentialID: a.credentialID)
                self.link.note("Handed to iOS")
                LastRequest.save(title, self.link.lines)
                self.closed = true
                // The owner chose this account on the KEY and the list does not have it
                // (made over USB or from another phone): add it, so iOS offers it next
                // time (firmware issue #135). Only with the KEY's own name for it.
                let listed = AccountList.entries.contains { $0.passkey && $0.site == rp.lowercased() && $0.credentialID == a.credentialID }
                if allow.isEmpty, !listed, !a.userHandle.isEmpty, !a.userName.isEmpty {
                    AccountList.record(.init(passkey: true, site: rp.lowercased(), user: a.userName, credentialID: a.credentialID, userHandle: a.userHandle)) {
                        self.extensionContext.completeAssertionRequest(using: cred)
                    }
                    return
                }
                self.extensionContext.completeAssertionRequest(using: cred)
            } catch {
                // No passkey on the KEY for this site: offer its password, where iOS takes one.
                if case Ctap.Failure.status(0x2E) = error, self.passwordRoute != nil { self.offerPassword = true; self.show() }
                self.fail(error, creating: false)
                LastRequest.save(title, self.link.lines)
            }
        }
        retry = { [weak self] in self?.link.ctap(request) }
        link.ctap(request)
    }

    private func makePasskey(rp: String, user name: String, userHandle: Data, clientDataHash cdh: Data,
                             uv: ASAuthorizationPublicKeyCredentialUserVerificationPreference, algorithms: [Int]) {
        purpose = .passkeyCreate(rp: rp, user: name)
        user = name
        link.site = rp
        show()
        let request = Ctap.makeCredential(rpId: rp, clientDataHash: cdh, userHandle: userHandle, userName: name, algorithms: algorithms)
        let title = "Passkey creation for \(rp)"
        watch = link.$outcome.sink { [weak self] o in
            guard let self, case .ctap(let body)? = o else { return }
            do {
                let r = try Ctap.parseRegistration(body)
                self.link.note("KEY attestation \(r.fmt), handed to iOS as none; credential id \(r.credentialID.count) bytes")
                guard self.passes(authData: r.authenticatorData, rp: rp, uvRequired: uv == .required, creating: true, title: title) else { return }
                let cred = ASPasskeyRegistrationCredential(relyingParty: rp, clientDataHash: cdh,
                                                           credentialID: r.credentialID, attestationObject: r.attestationObject)
                self.link.note("Handed to iOS")
                LastRequest.save(title, self.link.lines)
                self.closed = true
                AccountList.record(.init(passkey: true, site: rp, user: name, credentialID: r.credentialID, userHandle: userHandle)) {
                    self.extensionContext.completeRegistrationRequest(using: cred)
                }
            } catch {
                self.fail(error, creating: true)
                LastRequest.save(title, self.link.lines)
            }
        }
        retry = { [weak self] in self?.context(); self?.link.ctap(request) }
        // Bluetooth is started once the sheet is on the screen, not from prepareInterface (issue #151).
        whenAppeared { [weak self] in self?.link.ctap(request) }
    }

    // MARK: -

    /// Check the KEY's authenticator data before iOS sees it. On a problem the
    /// sheet stays open and says why instead of handing iOS something it refuses.
    private func passes(authData: Data, rp: String, uvRequired: Bool, creating: Bool, title: String) -> Bool {
        guard let c = Ctap.check(authData: authData, rpId: rp) else {
            link.showFailure("The KEY's reply was too short to use.")
            LastRequest.save(title, link.lines)
            return false
        }
        link.note("Checked: " + c.summary + (uvRequired ? ", UV required" : ""))
        let problems = c.problems(uvRequired: uvRequired, creating: creating)
        guard problems.isEmpty else {
            link.showFailure("Not handed to iOS: " + problems.joined(separator: "; ") + ".")
            LastRequest.save(title, link.lines)
            return false
        }
        return true
    }

    /// A reply came back but it's a refusal or unreadable: say so on the sheet.
    private func fail(_ error: Error, creating: Bool) {
        let why: String
        switch error {
        case Ctap.Failure.status(let s): why = Ctap.message(forStatus: s, creating: creating)
        default: why = "The KEY's reply couldn't be used (\(error))."
        }
        link.showFailure(why)
    }

    private func close() {
        guard !closed else { return }
        closed = true
        pending = nil
        link.cancel()
        if configuring { extensionContext.completeExtensionConfigurationRequest(); return }
        if let r = bunkerRun { r.leave(); LastRequest.save("Sign-in link: closed on the sheet", r.lines) } else {
            LastRequest.save("Request closed on the sheet", link.lines)
        }
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain,
                                                          code: ASExtensionError.userCanceled.rawValue))
    }
}
