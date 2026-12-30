// AccountsView.swift - the accounts page: every password entry on the KEY with
// its health, a breach check that never sends a password, and tap-to-fix
// (KEY 11s, firmware issue #15, 10 Nov 2026).
//
// The KEY scores each password when it holds it anyway (seal, sign-in, a slow
// backfill on a quiet screen) and keeps one health byte per entry in the clear.
// The breach check is k-anonymity against Have I Been Pwned: the KEY hands out
// 5-hex-digit SHA-1 prefixes with no account attached, this iPhone fetches the
// buckets (padded), the KEY matches. Neither a password nor its full hash
// leaves the KEY.
//
// Transport: a KeySession on the app channel (the KEY in VAULT mode with the
// PIN in). LIST with the flags byte, SHOW 0x43, HEALTH 0x44.
//
// 11ax (issue #30, 12 Nov 2026): add, edit and delete here too, so the owner
// never switches the KEY to NOSTR mode for it: PW_SAVE 0x47 (its body crosses
// encrypted), PW_DELETE 0x48 (up to 20), PW_RESULT 0x49 polled while the KEY
// asks, each confirmed on the KEY with a held ENTER; ASSESS_ONE 0x4A scores one
// entry now, and its prefix comes back among the others, unlinked.

import CryptoKit
import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor
final class AccountsModel: ObservableObject, VaultHost {
    @Published private(set) var entries: [AppChannel.ListEntry] = []
    @Published private(set) var busy = ""
    /// While the list is being read: entries in hand, and the KEY's total (issue #59).
    @Published private(set) var reading: (got: Int, total: Int)?
    @Published private(set) var status = ""
    /// The KEY's list has been read in this sitting (so an empty list means an empty vault).
    @Published private(set) var listRead = false
    @Published private(set) var oldFirmware = false
    @Published private(set) var listOff = false     // codes on the KEY, but the keyboard list is off: iOS can't offer them
    @Published private(set) var log: [String] = []
    private var session: KeySession?

    private func note(_ s: String) {
        log.insert(s, at: 0)
        if log.count > 30 { log.removeLast() }
    }

    private func open() async throws -> KeySession {
        // A quiet check has the link for a moment: let it finish first.
        for _ in 0..<140 where peeking { try? await Task.sleep(nanoseconds: 50_000_000) }
        if let s = session { return s }
        guard let c = Credentials.load() else { throw KeySession.Failure("Pair the app with the KEY first (PAIR THE APP on the home screen).") }
        let s = KeySession(c)
        try await s.open()
        session = s
        return s
    }

    func close() { session?.close(); session = nil; healthShort = true }

    // MARK: The vault backup courier (firmware issue #131, 19 Dec 2026)

    /// The courier borrows this page's VAULT session: it waits for the page's own
    /// work to end, then holds `busy` so no list read or quiet check goes between
    /// its requests (the KEY serves one at a time).
    func withKey<T>(_ label: String, wait: TimeInterval, _ work: @escaping (KeySession) async -> T) async throws -> T {
        var left = wait
        while (!busy.isEmpty || peeking) && left > 0 { try? await Task.sleep(nanoseconds: 100_000_000); left -= 0.1 }
        guard busy.isEmpty, !peeking else { throw KeySession.Failure("The KEY is busy with the Accounts page. Try again in a moment.") }
        busy = label
        defer { busy = "" }
        let had = session != nil
        let s = try await open()
        let out = await work(s)
        if !had { close() }
        return out
    }

    // MARK: The sealed folder (firmware issue #111, 3 Dec 2026)

    private var folderGot: [Data]?

    /// FOLDER_OPEN: one ENTER on the KEY answers the challenges (one or two).
    /// The answers, or why there are none as a sentence.
    func folderAnswers(_ challenges: [Data]) async -> (answers: [Data]?, why: String?) {
        guard let body = SealedFolder.openBody(challenges) else { return (nil, "The folder's challenge is damaged.") }
        if Demo.mode != nil { return (challenges.map { Data(SHA256.hash(data: $0)) }, nil) }   // sample run: no KEY
        folderGot = nil
        let why = await job("Asking the KEY") { s in
            let a = try await s.request(SealedFolder.cOpen, body, timeout: 8)
            let st = a.body.first ?? 0xFF
            if a.rsp == AppChannel.rErr, st == 0x07 { return ("This KEY's firmware has no sealed folder yet. It needs KEY 11ic or later, with G0 v28.", false) }
            guard st == 0x00 else {
                self.note(String(format: "FOLDER_OPEN refused at once, 0x%02X", st))
                return (a.rsp == AppChannel.rErr ? KeySession.refusal(st) : SealedFolder.openStatusText(st), false)
            }
            self.asking = "Press ENTER on the KEY to open the sealed folder"
            for _ in 0..<165 {      // the KEY waits up to 90 s to show the question and 60 s for the press
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let r = try await s.request(SealedFolder.cResult, Data(), timeout: 6)
                guard r.rsp == SealedFolder.rResult, let res = SealedFolder.parseResult(r.body) else {
                    self.note("FOLDER_RESULT unreadable: type \(String(r.rsp, radix: 16)), \(r.body.count) bytes")
                    return ("The KEY's answer couldn't be read.", false)
                }
                switch res {
                case .asking: continue
                case .done(let got):
                    guard got.count == challenges.count else { return ("The KEY answered for a different number of challenges.", false) }
                    self.folderGot = got
                    return (nil, false)
                case .refused: return ("Not opened: DECLINE was pressed on the KEY, or the KEY locked.", false)
                case .timedOut: return ("Not opened: the KEY stopped waiting for ENTER.", false)
                case .nothing: return ("The KEY has no answer waiting. Try again.", false)
                }
            }
            return ("The KEY did not answer in time.", false)
        }
        let got = folderGot
        folderGot = nil
        return (got, got == nil ? (why ?? "The KEY gave no answer.") : nil)
    }

    // MARK: Tidy duplicates (KEY 11hl, issue #107)

    /// The list has been asked for with dates in this run of the app.
    static var askedDated = false

    /// What the KEY counted last. nil: not asked yet, or an older KEY.
    @Published private(set) var dup: AppChannel.DupCount?
    /// The logins saved with different passwords, in the KEY's groups.
    @Published private(set) var dupGroups: [[Data]] = []
    var dupIds: Set<Data> { Set(dupGroups.joined()) }
    @Published var tidyNote = ""
    private var lastDeleted = 0
    private var counting = false

    /// Ask the KEY how many extra copies it holds, once the list is in. Quiet:
    /// nothing on the KEY's screen, and nothing here unless there is something.
    func countDups() {
        if Demo.mode != nil { if Demo.mode == "vault-tidy" { dup = .init(extras: 3, choices: 1, unknown: 12) }; return }
        guard !counting else { return }
        counting = true
        Task {
            defer { counting = false }
            for _ in 0..<40 where !busy.isEmpty || peeking { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard busy.isEmpty, !peeking, session != nil, UIApplication.shared.applicationState == .active else { return }
            peeking = true
            defer { peeking = false }
            guard let s = session else { return }
            do {
                var got: AppChannel.DupCount?
                for round in 0..<2 {
                    let a = try await s.request(AppChannel.cDupCount, Data(), timeout: 8)
                    guard a.rsp == AppChannel.rDupCount, let r = AppChannel.parseDupCount(a.body) else { dup = nil; dupGroups = []; return }   // an older KEY
                    if case .success(let c) = r { got = c; break }
                    if case .failure(.status(0x06)) = r, round == 0 { try await Task.sleep(nanoseconds: 1_500_000_000); continue }
                    return
                }
                guard let c = got else { return }
                // 11hq: one login is a site and a username, the newest entry wins;
                // there are no choices left to show, so DUP_GROUPS is not asked.
                dup = c; dupGroups = []
                note("duplicates: \(c.extras) extra cop\(c.extras == 1 ? "y" : "ies")")
            } catch {
                note("duplicates: \(error)")
            }
        }
    }

    /// DUP_TIDY: one held ENTER on the KEY deletes every extra copy.
    func tidy() {
        tidyNote = ""
        Task {
            lastDeleted = 0
            let why = await job("Tidying…") { s in
                let a = try await s.request(AppChannel.cDupTidy, Data(), timeout: 10)
                guard a.rsp == AppChannel.rAck, let st = a.body.first else {
                    return ("Tidying needs KEY firmware 11hl or later.", false)
                }
                guard st == 0x00 else { return (AppChannel.dupTidyAck(st), st == 0x03) }
                self.asking = "It shows TIDY DUPLICATES with the number of extra copies. Hold ENTER there for 2 seconds to delete them, or BACK to keep them."
                self.note("tidy: asked on the KEY")
                let r = try await self.result(s)
                self.note("tidy: " + (r ?? "done, \(self.lastDeleted) deleted"))
                return (r, true)
            }
            tidyNote = why ?? (lastDeleted > 0 ? "Deleted \(lastDeleted) extra cop\(lastDeleted == 1 ? "y" : "ies")." : "Tidied.")
            if why == nil { dup = nil }       // counted again when the list is back in
        }
    }

    // MARK: Keeping the list fresh (30 Nov)

    private var peeking = false
    /// The KEY's list is changing (a restore or an import being merged): it is
    /// read once it has stopped (firmware issue #141).
    private var settle = ListSettle()
    @Published private(set) var changing = false
    /// After an import, a save, a delete or a check the KEY can take a few
    /// seconds to settle (names loading, scoring): until then the quiet check
    /// may open the link again if it dropped.
    private var settleUntil = Date.distantPast
    private func settling() { settleUntil = Date().addingTimeInterval(45) }

    /// The quiet check, every few seconds while the list is on screen: one
    /// LIST_STATE (nothing on the KEY's screen, nothing on this page). The
    /// list is read again only when the KEY says it changed, was locked, or
    /// was unlocked. Catches changes made on the KEY itself, a code added by
    /// QR, the KEY's own scoring, and names that finish loading.
    func peek() {
        guard Demo.mode == nil, busy.isEmpty, !peeking else { return }
        // Only with the app open and in front (30 Nov): from the background it
        // read the list while an AutoFill sheet was saving, which put "Sharing
        // list" on the KEY over its question. And never while a sheet is saving.
        guard UIApplication.shared.applicationState == .active, !NewPassword.keyHeld else { return }
        guard session != nil || Date() < settleUntil else { return }
        peeking = true
        Task {
            var reload = false, again = false
            do {
                let s: KeySession
                if let have = session { s = have } else {
                    guard let c = Credentials.load() else { peeking = false; return }
                    s = KeySession(c); try await s.open(); session = s
                }
                let a = try await s.request(AppChannel.cListState, Data(), timeout: 6)
                if a.rsp == AppChannel.rListState, let st = a.body.first {
                    if st == 0x00, a.body.count >= 17 {
                        // Read once the KEY's state has stopped changing, not at every change.
                        reload = settle.read(Data([UInt8](a.body)[1..<17]), known: memState)
                        again = settle.waiting
                    }
                    else if st == 0x05 { settle.clear(); reload = memState != nil || !entries.isEmpty }
                } else if a.rsp == AppChannel.rErr, a.body.first == 0x05 {
                    settle.clear()
                    reload = memState != nil || !entries.isEmpty
                }
            } catch {
                settle.clear()
                close()
            }
            peeking = false
            changing = again
            if reload, busy.isEmpty { note("the KEY's list changed: reading it again"); load() }
            else if again {
                // A change was seen: look again soon, so one change is read
                // within a few seconds and a run of them is read once.
                note("the KEY's list is changing: waiting for it to settle")
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                peek()
            }
        }
    }

    /// LIST, SHOW and HEALTH are VAULT-side commands: the KEY's NOSTR Bluetooth
    /// life answers them 0x04 (not here), which the bunker wording would read
    /// backwards.
    static func refusal(_ st: UInt8) -> String {
        if st == 0x04 { return "Your KEY is in NOSTR Bluetooth mode. Accounts need its VAULT side: on the KEY choose VAULT, enter the VAULT PIN, and leave it on its home screen." }
        return KeySession.refusal(st)
    }

    /// The KEY's LIST_STATE the list in memory was read at (11gm, issue #93).
    private var memState: Data?

    /// The sites the KEY holds a passkey for (30 Nov, issue #101).
    @Published private(set) var passkeySites: Set<String> = []
    /// A passkey for this login's site: the same host, or the passkey's site is a parent of it.
    // MARK: One account, one row (issue #110) and a login's websites (issue #109)

    /// The KEY's passkeys, as it listed them.
    @Published private(set) var passkeys: [AppChannel.ListEntry] = []

    /// Passkeys of one account: the same site and the same user handle. A
    /// passkey with no account name takes the name of another with its handle.
    struct PasskeyGroup: Identifiable, Equatable {
        var site: String
        var name: String
        var keys: [AppChannel.ListEntry]
        var id: String { site + "|" + (keys.first?.userHandle ?? Data()).map { String(format: "%02x", $0) }.joined() }
    }
    var passkeyGroups: [PasskeyGroup] {
        var order: [String] = [], by: [String: PasskeyGroup] = [:]
        for k in passkeys {
            let g = PasskeyGroup(site: NewPassword.host(k.site), name: k.user, keys: [k])
            if var have = by[g.id] {
                have.keys.append(k)
                if have.name.isEmpty { have.name = k.user }
                by[g.id] = have
            } else { by[g.id] = g; order.append(g.id) }
        }
        return order.compactMap { by[$0] }
    }
    /// Whether a login is on this site: its name or one of its websites, the
    /// same host or a parent of it.
    static func covers(_ e: AppChannel.ListEntry, site: String) -> Bool {
        let h = NewPassword.host(site)
        return ([e.site] + (e.websites ?? [])).map(NewPassword.host).contains { h == $0 || h.hasSuffix("." + $0) || $0.hasSuffix("." + h) }
    }
    /// The password login a passkey group belongs with: on the same site, and
    /// its username is the passkey's account name. Different handles stay apart.
    func login(of g: PasskeyGroup) -> AppChannel.ListEntry? {
        guard !g.name.isEmpty else { return nil }
        return entries.first { !Self.isOld($0) && $0.user.lowercased() == g.name.lowercased() && Self.covers($0, site: g.site) }
    }
    func passkeys(of e: AppChannel.ListEntry) -> [AppChannel.ListEntry] {
        guard !Self.isOld(e), !e.user.isEmpty else { return [] }
        return passkeyGroups.filter { login(of: $0).map { $0.id == e.id && $0.site == e.site && $0.user == e.user } == true }.flatMap(\.keys)
    }
    /// Passkeys with no password login beside them: an account row of their own.
    var passkeyOnly: [PasskeyGroup] { passkeyGroups.filter { login(of: $0) == nil } }

    /// Proposals from the published list of sites that share a sign-in, less
    /// the pairs the owner said are not the same.
    var proposals: [SharedLogins.Proposal] {
        let no = Set(UserDefaults.standard.stringArray(forKey: "notSameAccount") ?? [])
        return SharedLogins.bundled.proposals(entries).filter { !no.contains($0.key) }
    }
    @Published private(set) var proposalsShown = 0     // bumped to redraw after "Not the same"
    func notSame(_ p: SharedLogins.Proposal) {
        var no = UserDefaults.standard.stringArray(forKey: "notSameAccount") ?? []
        no.append(p.key)
        UserDefaults.standard.set(Array(no.suffix(200)), forKey: "notSameAccount")
        proposalsShown += 1
    }
    /// Other logins that may be this account: the list joins the sites, or the
    /// name is close; the username is the same or one of them has none.
    func sameAccountCandidates(_ e: AppChannel.ListEntry) -> [AppChannel.ListEntry] {
        guard e.id != nil, !Self.isOld(e) else { return [] }
        let mine = [e.site] + (e.websites ?? [])
        return entries.filter { o in
            guard o.id != nil, o.id != e.id, !Self.isOld(o) else { return false }
            guard o.user.isEmpty || e.user.isEmpty || o.user.lowercased() == e.user.lowercased() else { return false }
            let theirs = [o.site] + (o.websites ?? [])
            return mine.contains { x in theirs.contains { SharedLogins.bundled.joins(x, $0) || SharedLogins.closeName(x, $0) } }
        }
    }

    /// PW_ALSO: add a website to a login, or take one away. A 1 s hold on the KEY.
    func also(add: Bool, _ e: AppChannel.ListEntry, website: String) async -> String? {
        guard let id = e.id, let body = AppChannel.pwAlsoBody(add: add, id: id, website: website) else {
            return AppChannel.pwAlsoAck(0x07, add: add)
        }
        let domain = NewPassword.family(website)
        if add {
            // What the KEY would refuse is said here, without asking it (issue #109, 3 Dec).
            if let by = NewPassword.covering([e.site] + (e.websites ?? []), website: website) { return AppChannel.pwAlsoCovered(by: by, domain: domain) }
            if (e.websites?.count ?? 0) >= 8 { return AppChannel.pwAlsoAck(0x12, add: true) }
        }
        return await job(add ? "Adding the website…" : "Removing the website…") { s in
            let a = try await s.request(AppChannel.cPwAlso, body, timeout: 10)
            guard a.rsp == AppChannel.rAck, let st = a.body.first else { return ("Websites need KEY firmware 11ht or later.", false) }
            guard st == 0x00 else {
                self.note(String(format: "PW_ALSO refused at once, 0x%02X", st))
                return (st == 0x17 && add ? AppChannel.pwAlsoCovered(by: nil, domain: domain) : AppChannel.pwAlsoAck(st, add: add), false)
            }
            self.asking = add ? "It shows ADD WEBSITE with this login and the address. Hold ENTER there." : "It shows REMOVE WEBSITE with this login and the address. Hold ENTER there."
            return (try await self.result(s), true)
        }
    }

    /// PW_MERGE: two entries are one account. A 2 s hold on the KEY.
    func merge(keep: AppChannel.ListEntry, other: AppChannel.ListEntry) async -> String? {
        guard let k = keep.id, let o = other.id, let body = AppChannel.pwMergeBody(keep: k, other: o) else { return "The KEY can't join these two." }
        return await job("Joining the two logins…") { s in
            let a = try await s.request(AppChannel.cPwMerge, body, timeout: 10)
            guard a.rsp == AppChannel.rAck, let st = a.body.first else { return ("Joining logins needs KEY firmware 11ht or later.", false) }
            guard st == 0x00 else { self.note(String(format: "PW_MERGE refused at once, 0x%02X", st)); return (AppChannel.pwMergeAck(st), false) }
            self.asking = "It shows SAME ACCOUNT? with \(keep.site) and \(other.site). Hold ENTER there for 2 seconds."
            return (try await self.result(s), true)
        }
    }

    /// The logins whose new password is waiting for an answer, each with the old copy the KEY kept.
    var waitingChanges: [(login: AppChannel.ListEntry, old: AppChannel.ListEntry)] {
        entries.compactMap { e in oldCopy(of: e).map { (login: e, old: $0) } }
    }

    /// "No": the site refused the new password, so the old one goes back into the login and the new one is
    /// removed (PW_PUT_BACK 0x60, KEY 11jk, firmware issue #184; a held ENTER). The KEY has the old
    /// password; the app never sees it. `only`: the copy's login is gone, so on a KEY before 11jk (0x07)
    /// an ordinary edit takes the tag off instead (PW_SAVE on the copy's id, no password, an empty note).
    func putBack(_ old: AppChannel.ListEntry, only: Bool = false) async -> String? {
        guard let id = old.id, let body = AppChannel.pwPutBackBody(id) else { return "This entry has no id." }
        let site = KeyMenu.OldCopy.siteOf(old.site)
        var older = false
        let why = await job("Putting it back…") { s in
            let a = try await s.request(AppChannel.cPwPutBack, body, timeout: 10)
            let st = a.body.first ?? 0xFF
            if st == 0x07 { older = true; return (KeyMenu.OldCopy.needsUpdate, false) }
            if a.rsp == AppChannel.rErr { return (AppChannel.pwStatusText(st), false) }
            guard a.rsp == AppChannel.rAck else { return ("The KEY's answer couldn't be read.", false) }
            guard st == 0x00 else { return (st == 0x03 ? "The KEY no longer has that old password. The list has been read again." : AppChannel.pwStatusText(st), st == 0x03) }
            self.asking = KeyMenu.OldCopy.backOnKey(site)
            self.note("put back \(site): asked on the KEY")
            let r = try await self.result(s)
            self.note("put back \(site): " + (r ?? "done"))
            return (r, true)
        }
        if only, older { return await save(id: id, site: site, user: old.user, pass: "", note: "", flags: nil) }
        return why
    }

    func hasPasskey(_ e: AppChannel.ListEntry) -> Bool {
        guard !passkeySites.isEmpty, !Self.isOld(e) else { return false }
        let h = NewPassword.host(e.site)
        return passkeySites.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    private func show(_ got: [AppChannel.ListEntry], keyboard: Bool) {
        entries = got.filter { !$0.passkey }
        passkeySites = Set(got.filter { $0.passkey }.map { NewPassword.host($0.site) })
        passkeys = got.filter { $0.passkey }
        countDups()
        oldFirmware = !entries.isEmpty && entries.allSatisfy { $0.health == nil }
        // The list above the keyboard (when on) follows the KEY's: this is
        // where iOS learns which sites have a code, so Favilla shows on
        // their code fields.
        // Firmware issue #135: every read, also one served from this iPhone's copy,
        // leaves iOS's list the same as the KEY's (nothing is sent when they agree).
        _ = keyboard
        if AccountList.isOn { AccountList.sync(with: got) { n, changed in if changed { Bunker.log("accounts: iOS's list matched to the KEY, \(n) listed") } } }
        listOff = !AccountList.isOn && got.contains { $0.health?.hasCode == true }
    }

    /// The list: from this iPhone's copy when the KEY says nothing changed
    /// (LIST_STATE, 11gm), else LIST with health, all pages.
    func load() {
        if Demo.mode != nil {
            let empty = Demo.mode == "vault-empty"      // sample run: a new owner's vault
            entries = empty ? [] : (Demo.mode?.hasPrefix("vault-old") == true ? Demo.accountsOld : Demo.accounts); passkeySites = empty ? [] : Demo.passkeySites; passkeys = empty ? [] : Demo.passkeys; listRead = true; countDups(); return
        }
        guard busy.isEmpty else { return }
        busy = "Reading the KEY's list…"
        status = ""
        if entries.isEmpty { reading = (0, 0) }
        Task {
            defer { busy = ""; reading = nil }
            do {
                let s = try await open()
                var now: Data?
                switch try await ListCache.state(s) {
                case .old:
                    break                                   // a KEY before 11gm: LIST as before
                case .locked:
                    entries = []; memState = nil            // the list leaves memory; the copy on disk stays wrapped
                    status = "Your KEY is locked. Enter the VAULT PIN on the KEY."
                    note("list: the KEY is locked")
                    return
                case .refused(let st):
                    if st == 0x04 { KeyLife.inferred(3, from: "LIST_STATE refused 0x04: not a VAULT life") }
                    throw KeySession.Failure(AccountsModel.refusal(st))
                case .state(let d):
                    now = d
                    KeyLife.inferred(2, from: "LIST_STATE answered: a VAULT life")
                    // A VAULT session with the PIN in: VAULT_INFO once (issue #131), after this read.
                    VaultService.shared.sessionUp(s)
                    if d == memState { return }             // nothing changed since it was read
                    if let kept = ListCache.load(), let ans = try await ListCache.answer(s, kept.challenge) {
                        if let opened = ListCache.open(kept, answer: ans) {
                            // A copy read before 11hq has no dates: read once more to get them.
                            let cached = ListCache.entries(opened.pages)
                            let dated = !cached.contains { !$0.passkey && $0.id != nil && !$0.sited }   // 11ht: and the websites
                            if kept.state == d, dated || AccountsModel.askedDated {
                                show(cached, keyboard: false)
                                listRead = true
                                memState = d
                                note("list: \(entries.count) accounts, unchanged on the KEY")
                                await ListCache.rewrap(s, kept, key: opened.key)
                                return
                            }
                        } else {
                            // A restore, a new setup or another KEY: no message, read fresh.
                            ListCache.delete()
                            Bunker.log("accounts: this iPhone's copy of the list did not open; deleted, reading fresh")
                        }
                    }
                }
                reading = (0, 0)
                var got: [AppChannel.ListEntry] = [], start = 0
                var raw: [Data] = []
                while true {
                    let a = try await s.request(AppChannel.cList, AppChannel.listBody(start: start, health: true, dated: true, websites: true), timeout: 35)
                    AccountsModel.askedDated = true
                    if a.rsp == AppChannel.rErr {
                        if a.body.first == 0x04 { KeyLife.inferred(3, from: "LIST refused 0x04: not a VAULT life") }
                        throw KeySession.Failure(AccountsModel.refusal(a.body.first ?? 0xFF))
                    }
                    if start == 0 { KeyLife.inferred(2, from: "LIST answered: a VAULT life") }
                    guard a.rsp == AppChannel.rList else { throw KeySession.Failure("The KEY answered the list with type \(String(format: "%02x", a.rsp)).") }
                    let page: AppChannel.ListPage
                    do { page = try AppChannel.parseList(a.body) } catch AppChannel.BodyFailure.status(let st) { throw KeySession.Failure(KeyLink.listMessage(st)) }
                    got += page.entries
                    raw.append(a.body)
                    reading = (got.count, max(page.total, got.count))
                    if !page.more || page.entries.isEmpty || got.count >= 2000 { break }
                    start += page.entries.count
                }
                show(got, keyboard: true)
                listRead = true
                note("list: \(entries.count) accounts" + (oldFirmware ? " (no health: KEY before 11s)" : ""))
                if let now { memState = now; await ListCache.store(s, pages: raw, state: now) }
            } catch {
                status = "\(error)"
                note("list failed: \(error)")
                close()   // a link the KEY dropped (a restart into another mode) is opened afresh next time
            }
        }
    }

    /// The breach check: prefixes from the KEY, buckets from HIBP, back to the KEY.
    /// How far the breach check is, 0 to 1; nil when none runs (28 Nov).
    @Published var checkFraction: Double?
    private var checkStop = false
    /// The owner's Stop: the check ends after the bucket it is on.
    func stopCheck() { if checkFraction != nil { checkStop = true } }

    /// The app went to the background: close the link unless a job is running.
    func leave() { if busy.isEmpty, !peeking { close() } }

    func checkBreaches() {
        guard busy.isEmpty else { return }
        busy = "Checking breaches…"
        status = ""
        checkStop = false
        checkFraction = 0
        Task {
            var reload = false
            defer { busy = ""; checkFraction = nil; if reload { settling(); load() } }   // load() needs busy clear: called inside the work it did nothing
            do {
                let s = try await open()
                // 11ab: have the KEY score the entries it has never assessed (24
                // per unlock), then wait for its loop before asking for prefixes.
                var opening = 0, unseen = 0
                let ar = try await s.request(AppChannel.cAssess, Data([24]), timeout: 10)
                if ar.rsp == AppChannel.rAck, ar.body.count >= 4, ar.body[0] == 0x00 {
                    opening = Int(ar.body[1]); unseen = Int(ar.body[2]) | Int(ar.body[3]) << 8
                    note("assess: opening \(opening), never assessed \(unseen)")
                    if opening > 0 {
                        busy = "Scoring \(opening)…"
                        try await Task.sleep(nanoseconds: UInt64(opening) * 300_000_000)
                    }
                } else if ar.rsp == AppChannel.rErr, let st = ar.body.first, st != 0x07, st != 0x04 {
                    throw KeySession.Failure(AccountsModel.refusal(st))
                } else {
                    note("assess: not on this KEY (before 11ab); checking what it has scored")
                }
                busy = "Checking breaches…"
                let (buckets, pending) = try await healthRounds(s)
                if checkStop {
                    status = "Stopped after \(buckets) bucket\(buckets == 1 ? "" : "s"). Tap Check breaches to carry on."
                    note("breach check stopped by the owner after \(buckets) buckets")
                    reload = true
                    return
                }
                status = pending == 0 ? "Checked \(buckets) bucket\(buckets == 1 ? "" : "s"). Every password the KEY has seen this sitting is checked."
                    : "Checked \(buckets) bucket\(buckets == 1 ? "" : "s"). \(pending) account\(pending == 1 ? "" : "s") not scored yet" + (unseen > opening ? ": the KEY scores 24 per unlock. Lock and unlock the KEY and check again." : ". Check again in a moment.")
                reload = true
            } catch {
                status = "\(error)"
                reload = true                       // verdicts taken before it failed still show
                note("breach check failed: \(error)")
            }
        }
    }

    /// HEALTH rounds until the KEY wants no more buckets: (buckets sent, still pending).
    private func healthRounds(_ s: KeySession) async throws -> (Int, Int) {
        var buckets = 0, rounds = 0, lastPending = -1, first = -1
        while rounds < 40 {
            rounds += 1
            if checkStop { return (buckets, max(lastPending, 0)) }
            let page = try await health(s, body: Data())
            if first < 0 { first = page.pending }
            // How far: the accounts with a verdict since the start, or the
            // buckets done of this round, whichever is further (30 Nov: it
            // only moved between rounds, and one round is the whole check).
            let roundStart = checkFraction ?? 0
            func progress(_ pending: Int, done: Int) {
                var f = roundStart
                if first > 0 { f = max(f, Double(first - pending) / Double(first)) }
                if !page.prefixes.isEmpty { f = max(f, roundStart + (1 - roundStart) * Double(done) / Double(page.prefixes.count)) }
                checkFraction = min(1, max(checkFraction ?? 0, f))
            }
            progress(page.pending, done: 0)
            if page.prefixes.isEmpty { return (buckets, page.pending) }
            if page.pending == lastPending, page.prefixes.isEmpty { return (buckets, page.pending) }
            lastPending = page.pending
            let doneBefore = buckets
            // Issue #143: the next few lists are fetched while one is being
            // sent. A fetch that failed is met only at its own turn, so a list
            // in the middle of being sent is always finished first.
            var fetches: [Int: Task<[String], Error>] = [:]
            func ahead(_ i: Int) {
                let end = min(i + AppChannel.healthAhead, page.prefixes.count)
                guard i < end else { return }
                for j in i..<end where fetches[j] == nil {
                    let p = page.prefixes[j]
                    fetches[j] = Task { try await AccountsModel.hibp(p) }
                }
            }
            defer { for t in fetches.values { t.cancel() } }
            for (i, prefix) in page.prefixes.enumerated() {
                if checkStop { return (buckets, page.pending) }
                ahead(i)
                let suffixes = try await fetches[i]!.value
                fetches[i] = nil
                ahead(i + 1)
                let (left, parts) = try await sendBucket(s, prefix: prefix, suffixes: suffixes)
                buckets += 1
                progress(left, done: buckets - doneBefore)
                note("bucket \(prefix): \(suffixes.count) hashes to the KEY in \(parts) part\(parts == 1 ? "" : "s")\(healthShort ? ", 5 bytes a line" : "")")
            }
        }
        return (buckets, lastPending)
    }

    // MARK: 11bf: import in VAULT mode (issue #36)

    enum ImportPhase: Equatable {
        case idle
        case pin                         // the KEY asks for the passkey PIN
        case sending(done: Int, of: Int)
        case finished(saved: Int, kept: [String], failed: [VaultImport.Skipped], note: String)
        case failed(String)
    }
    @Published var importPhase: ImportPhase = .idle
    /// Set to stop an import (the sheet closed, the app went to the
    /// background): the loop sends IMPORT_END at its next step.
    private var importStop: String?
    func stopImport(_ why: String) {
        switch importPhase { case .pin, .sending: importStop = why; default: break }
    }

    /// Drive the KEY's import window: BEGIN, the PIN on the KEY, the items back
    /// to back (11bh: up to 8 wait on the KEY, sealed under one passkey
    /// window), results by position from IMPORT_STATUS, and IMPORT_END
    /// whenever it stops, for any reason.
    func runImport(_ plan: VaultImport.Plan) async {
        guard busy.isEmpty else { importPhase = .failed("The page is still talking to the KEY. Try again in a moment."); return }
        busy = "Importing…"
        importPhase = .pin
        importStop = nil
        let hold = BackgroundHold()
        hold.id = UIApplication.shared.beginBackgroundTask(withName: "import") { [weak self] in
            MainActor.assumeIsolated { self?.importStop = "the app went to the background"; hold.end() }
        }
        let bgObs = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopImport("the app went to the background") }
        }
        await importSteps(plan.items)
        NotificationCenter.default.removeObserver(bgObs)
        hold.end()
        busy = ""
        settling()
        load()
    }

    private func importSteps(_ items: [VaultImport.Item]) async {
        var began = false
        var s: KeySession?
        do {
            let sess = try await open()
            s = sess
            // 2. BEGIN, then the PIN on the KEY.
            let b = try await sess.request(AppChannel.cImportBegin, Data(), timeout: 8)
            if b.rsp == AppChannel.rErr {
                let st = b.body.first ?? 0xFF
                importPhase = .failed(st == 0x04 ? "Import works in VAULT mode. On the KEY choose VAULT, enter the VAULT PIN, and leave it on its home screen."
                                      : st == 0x07 ? "This KEY can't import from the app yet: it needs firmware 11bh." : AccountsModel.refusal(st))
                return
            }
            guard b.rsp == AppChannel.rAck, let st = b.body.first else { importPhase = .failed("The KEY's answer couldn't be read."); return }
            guard st == 0x00 else { importPhase = .failed(VaultImport.beginText(st)); return }
            began = true
            note("import: asked for the PIN on the KEY")
            var opened = false
            for _ in 0..<110 {
                if let why = importStop { importPhase = .failed("Stopped: \(why)."); await endImport(sess); return }
                try await Task.sleep(nanoseconds: 1_000_000_000)
                guard let t = try await importStatus(sess) else { continue }
                if t.state == 1 { continue }
                if t.state == 2 || t.state == 3 { opened = true; break }
                importPhase = .failed(VaultImport.reasonText(t.reason, closed: t.state == 4))
                note(String(format: "import: window not opened, state %d reason %02x", t.state, t.reason))
                began = t.state == 4 ? false : began
                await endImport(sess)
                return
            }
            guard opened else { await endImport(sess); importPhase = .failed("No PIN on the KEY in time."); return }
            note("import: window open, \(items.count) items")

            // 4. The items, back to back. `order` is the queued items in the
            // order sent: result k from the KEY belongs to order[k].
            var order: [Int] = []
            var result = [UInt8?](repeating: nil, count: items.count)
            var refused: [VaultImport.Skipped] = []       // not queued: the KEY said why at once
            var stopped = ""
            var lastPoll = Date.distantPast
            var lastProgress = Date()
            var doneSeen = 0

            func absorb(_ t: VaultImport.Status) {
                guard t.ext else { return }
                let first = t.done - t.results.count
                for (i, r) in t.results.enumerated() where first + i >= 0 && first + i < order.count {
                    result[order[first + i]] = r
                }
                if t.done > doneSeen { doneSeen = t.done; lastProgress = Date() }
                importPhase = .sending(done: min(doneSeen + refused.count, items.count), of: items.count)
            }
            func poll() async throws -> VaultImport.Status? {
                lastPoll = Date()
                guard let t = try await importStatus(sess) else { return nil }
                if !t.ext { throw KeySession.Failure("This KEY's firmware is older than 11bh. Update the KEY, then import again.") }
                absorb(t)
                return t
            }

            importPhase = .sending(done: 0, of: items.count)
            itemLoop: for (n, it) in items.enumerated() {
                var tries = 0
                while true {
                    if let why = importStop { stopped = "Stopped: \(why)."; break itemLoop }
                    if Date().timeIntervalSince(lastPoll) > 0.9, let t = try await poll(), t.state == 4 || t.state == 5 {
                        stopped = VaultImport.reasonText(t.reason, closed: true); break itemLoop
                    }
                    let a = try await sess.request(AppChannel.cImportItem, it.body, timeout: 8)
                    if a.rsp == AppChannel.rErr { stopped = AccountsModel.refusal(a.body.first ?? 0xFF); break itemLoop }
                    let st = a.body.first ?? 0xFF
                    if st == 0x00 { order.append(n); break }
                    if st == 0x06 {
                        tries += 1
                        if tries > 200 { stopped = "The KEY stopped taking items."; break itemLoop }
                        try await Task.sleep(nanoseconds: 300_000_000)
                        continue
                    }
                    if st == 0x14 {
                        let t = try await poll()
                        stopped = t.map { VaultImport.reasonText($0.reason, closed: true) } ?? "The import window had closed."
                        break itemLoop
                    }
                    refused.append(VaultImport.Skipped(label: it.label + (it.kind == .code ? ", code" : ""), why: VaultImport.itemText(st)))
                    if st == 0x10 { stopped = "The KEY is full, passkeys and passwords together."; break itemLoop }
                    break
                }
            }
            // Wait for the queued ones to finish (or the window to close).
            lastProgress = Date()
            while doneSeen < order.count {
                if let why = importStop, stopped.isEmpty { stopped = "Stopped: \(why)." }
                if !stopped.isEmpty && importStop != nil { break }
                if Date().timeIntervalSince(lastProgress) > 30 { if stopped.isEmpty { stopped = "The KEY stopped answering the import." }; break }
                try await Task.sleep(nanoseconds: 700_000_000)
                if let t = try await poll(), (t.state == 4 || t.state == 5) {
                    if stopped.isEmpty { stopped = VaultImport.reasonText(t.reason, closed: true) }
                    break
                }
            }
            // 5. END, always.
            let counts = await endImport(sess)
            began = false

            var saved = 0, kept: [String] = [], failed = refused
            for (k, idx) in order.enumerated() {
                let it = items[idx], label = it.label + (it.kind == .code ? ", code" : "")
                switch result[idx] {
                case .some(0x00): saved += 1
                case .some(VaultImport.keptResult): kept.append(label)
                case .some(let r): failed.append(VaultImport.Skipped(label: label, why: VaultImport.itemText(r)))
                case .none: if k >= doneSeen { failed.append(VaultImport.Skipped(label: label, why: "not finished: the import stopped")) } else { failed.append(VaultImport.Skipped(label: label, why: "no result seen from the KEY")) }
                }
            }
            let unsent = items.count - order.count - refused.count
            if unsent > 0 { failed.append(VaultImport.Skipped(label: "\(unsent) not sent", why: stopped.isEmpty ? "the import stopped" : stopped)) }
            if let c = counts, c.saved != saved { note("import: the KEY counts \(c.saved) saved, this iPhone \(saved)") }
            note("import: \(saved) saved, \(kept.count) already on the KEY, \(failed.count) not")
            importPhase = .finished(saved: counts?.saved ?? saved, kept: kept, failed: failed, note: stopped)
        } catch {
            note("import failed: \(error)")
            if began, let sess = s { await endImport(sess) }
            importPhase = .failed("\(error)")
        }
    }

    /// IMPORT_END, retried while items are still being sealed; the KEY's counts.
    @discardableResult
    private func endImport(_ s: KeySession) async -> (saved: Int, failed: Int)? {
        for _ in 0..<30 {
            guard let e = try? await s.request(AppChannel.cImportEnd, Data(), timeout: 8) else { return nil }
            if e.rsp == AppChannel.rAck, e.body.first == 0x06 { try? await Task.sleep(nanoseconds: 1_000_000_000); continue }
            if e.rsp == AppChannel.rAck, e.body.count >= 5 {
                let v = [UInt8](e.body)
                let c = (saved: Int(v[1]) | Int(v[2]) << 8, failed: Int(v[3]) | Int(v[4]) << 8)
                note(String(format: "import: IMPORT_END %02x, the KEY counts %d saved, %d failed or kept", v[0], c.saved, c.failed))
                return c
            }
            return nil
        }
        return nil
    }

    private func importStatus(_ s: KeySession) async throws -> VaultImport.Status? {
        let a = try await s.request(AppChannel.cImportStatus, Data(), timeout: 6)
        guard a.rsp == AppChannel.rAck else { return nil }
        return VaultImport.parseStatus(a.body)
    }

    // MARK: 11az: old copies kept by CHANGE PASSWORD (issue #31)

    /// The KEY keeps the old password as an ordinary entry "<site> (old)",
    /// same username, until the owner says the site took the new one.
    static let oldSuffix = " (old)"
    static func isOld(_ e: AppChannel.ListEntry) -> Bool { e.site.hasSuffix(oldSuffix) }
    /// The old copy kept for this login, if any.
    func oldCopy(of e: AppChannel.ListEntry) -> AppChannel.ListEntry? {
        guard !Self.isOld(e) else { return nil }
        return entries.first { Self.isOld($0) && String($0.site.dropLast(Self.oldSuffix.count)) == e.site && $0.user == e.user }
    }
    /// An old copy whose login is on the list: shown under that login, not as a row.
    func isNested(_ e: AppChannel.ListEntry) -> Bool {
        guard Self.isOld(e) else { return false }
        let base = String(e.site.dropLast(Self.oldSuffix.count))
        return entries.contains { !Self.isOld($0) && $0.site == base && $0.user == e.user }
    }

    // MARK: 11ax: add, edit, delete, check one (issue #30)

    /// What the sheet shows while the KEY asks.
    @Published private(set) var asking = ""

    /// One edit job: busy while it runs, then the list read again when asked.
    /// The work returns (what to tell the owner, nil when done; reload?).
    private func job(_ label: String, _ work: (KeySession) async throws -> (String?, Bool)) async -> String? {
        guard busy.isEmpty else { return "The page is still talking to the KEY. Try again in a moment." }
        busy = label
        var out: String?, reload = false
        do { (out, reload) = try await work(try await open()) }
        catch { out = "\(error)"; note("\(label) failed: \(error)") }
        busy = ""; asking = ""
        if reload { settling(); load() }
        return out
    }

    /// Voice sign-in (KEY 11gk, issue #90): TYPE_LOGIN with the spoken name,
    /// then the KEY's one-byte outcome. The KEY does the matching and the
    /// typing; nothing of the login comes back.
    func typeLogin(_ name: String) async -> (typed: Bool, text: String) {
        guard let b = KeyLink.fillBody(site: name, appName: true) else { return (false, "That name can't be sent to the KEY.") }
        guard busy.isEmpty else { return (false, "The page is still talking to the KEY. Try again in a moment.") }
        busy = "Voice sign-in…"
        defer { busy = "" }
        do {
            let s = try await open()
            let a = try await s.request(AppChannel.cTypeLogin, Data(b.dropFirst()), timeout: 8)
            guard a.rsp == AppChannel.rAck, let st = a.body.first else {
                note("voice sign-in: not answered as TYPE_LOGIN")
                return (false, "Voice sign-in needs KEY firmware 11gk or later.")
            }
            guard st == 0x00 else {
                note(String(format: "voice sign-in: refused at once, 0x%02X", st))
                return (false, st == 0x07 ? "Voice sign-in needs KEY firmware 11gk or later, or the KEY couldn't read the name." : AppChannel.typeLoginAck(st))
            }
            note("voice sign-in: on the KEY")
            let r = try await s.later(a, timeout: 75)
            guard r.rsp == AppChannel.rLogin, let out = r.body.first else {
                note("voice sign-in: the outcome was unreadable")
                return (false, "The KEY's answer couldn't be read. Try again.")
            }
            note(String(format: "voice sign-in: outcome 0x%02X", out))
            return (out == 0x01, AppChannel.typeLoginText(out, name: name))
        } catch {
            note("voice sign-in failed: \(error)")
            return (false, "\(error)")
        }
    }

    /// PW_SAVE then PW_RESULT until the KEY is answered. nil = saved.
    /// `id` nil: a new entry.
    /// PW_RESULT's reason when the last job failed (0x17: the KEY already holds an old copy for this login).
    private(set) var lastFailReason: UInt8 = 0

    func save(id: Data?, site: String, user: String, pass: String, note text: String, flags: UInt8? = nil) async -> String? {
        lastFailReason = 0
        let body: Data
        switch AppChannel.pwSaveBody(id: id, site: site, user: user, pass: pass, note: text, flags: flags) {
        case .success(let b): body = b
        case .failure(let p): return AppChannel.pwProblemText(p)
        }
        return await job(id == nil ? "Adding…" : "Saving…") { s in
            let a = try await s.request(AppChannel.cPwSave, body, timeout: 10)
            if let why = self.immediate(a, "save") { return (why, a.body.first == 0x03) }
            self.asking = "It shows \(id == nil ? "NEW ENTRY" : "CHANGE ENTRY") for \(site)\(user.isEmpty ? "" : " as \(user)"). Hold ENTER there to save it, or BACK to cancel."
            self.note("save \(site): asked on the KEY")
            let r = try await self.result(s)
            self.note("save \(site): " + (r ?? "saved"))
            return (r, true)
        }
    }

    /// PW_DELETE (1 to 20 ids) then PW_RESULT. nil = deleted.
    func delete(_ list: [AppChannel.ListEntry]) async -> String? {
        let ids = list.compactMap { $0.id }
        guard ids.count == list.count, let body = AppChannel.pwDeleteBody(ids) else {
            return ids.count > 20 ? "Up to 20 at a time." : "This KEY can't delete from the app yet (firmware 11ax)."
        }
        return await job("Deleting…") { s in
            let a = try await s.request(AppChannel.cPwDelete, body, timeout: 10)
            if let why = self.immediate(a, "delete") { return (why, a.body.first == 0x03) }
            self.asking = list.count == 1
                ? "It shows DELETE ENTRY for \(list[0].site)\(list[0].user.isEmpty ? "" : " as \(list[0].user)"). Hold ENTER there to delete it, or BACK to keep it."
                : "It shows DELETE ENTRIES (\(list.count)). Hold ENTER there for 2 seconds to delete them, or BACK to keep them."
            self.note("delete \(list.count): asked on the KEY")
            let r = try await self.result(s)
            self.note("delete \(list.count): " + (r ?? "deleted"))
            return (r, true)
        }
    }

    /// An at-once answer to PW_SAVE / PW_DELETE: nil when the KEY is now asking.
    private func immediate(_ a: AppChannel.Answer, _ what: String) -> String? {
        if a.rsp == AppChannel.rErr {
            let st = a.body.first ?? 0xFF
            return st == 0x07 ? "This KEY can't \(what) from the app yet: it needs firmware 11ax." : AppChannel.pwStatusText(st)
        }
        guard a.rsp == AppChannel.rAck, let st = a.body.first else { return "The KEY's answer couldn't be read." }
        return st == 0x00 ? nil : AppChannel.pwStatusText(st)
    }

    /// PW_RESULT every second until the KEY is answered: nil = done. The KEY
    /// may hold the job up to 90 s for its home screen, then 60 s on the question.
    private func result(_ s: KeySession) async throws -> String? {
        let until = Date().addingTimeInterval(170)
        while Date() < until {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let a = try await s.request(AppChannel.cPwResult, Data(), timeout: 6)
            if a.rsp == AppChannel.rErr { return AppChannel.pwStatusText(a.body.first ?? 0xFF) }
            guard a.rsp == AppChannel.rAck, let r = AppChannel.parsePwResult(a.body) else { return "The KEY's answer couldn't be read." }
            switch r.state {
            case 0x00: continue
            case 0x01: lastDeleted = r.deleted; return nil
            case 0x02: return "Cancelled on the KEY. Nothing was changed."
            case 0x03: return "No answer on the KEY in time. Nothing was changed."
            case 0x04: return "That entry changed on the KEY meanwhile. The list has been read again."
            case 0x05:
                lastFailReason = r.reason
                if r.reason == 0x06 { return "A sign-in on a website took the KEY's screen. Nothing was changed; try again." }
                if r.reason == 0x05 { return "The KEY locked while it was asking. Nothing was changed." }
                return AppChannel.pwStatusText(r.reason)
            case 0x06: return "The KEY lost the request (it restarted?). Nothing was changed."
            default: return String(format: "The KEY answered with state 0x%02X.", r.state)
            }
        }
        return "No answer on the KEY in time."
    }

    /// ASSESS_ONE, then the HEALTH rounds; the verdict comes back with the list.
    /// The KEY gives no prefix for the entry: it sits among the others, so this
    /// iPhone never learns anything about one account's password.
    func checkOne(_ e: AppChannel.ListEntry) async -> String {
        guard let id = e.id else { return "This KEY can't check one entry yet (firmware 11ax)." }
        let why = await job("Checking \(e.site)…") { s in
            let a = try await s.request(AppChannel.cAssessOne, id, timeout: 8)
            if a.rsp == AppChannel.rErr {
                let st = a.body.first ?? 0xFF
                return (st == 0x07 ? "This KEY can't check one entry yet: it needs firmware 11ax." : AppChannel.pwStatusText(st), false)
            }
            // 11ay (issue #66): the answer is encrypted (KeySession.request opens
            // it) and carries the entry's own prefix, so one bucket is fetched
            // and sent; no full HEALTH round.
            var ans = a
            for attempt in 0..<12 {
                if attempt > 0 {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    ans = try await s.request(AppChannel.cAssessOne, id, timeout: 8)
                    if ans.rsp == AppChannel.rErr { return (AppChannel.pwStatusText(ans.body.first ?? 0xFF), false) }
                }
                guard ans.rsp == AppChannel.rAck, var one = AppChannel.parseAssessOne(ans.body) else { return ("The KEY's answer couldn't be read.", false) }
                defer { one.prefix = "" }
                switch one.state {
                case 0:
                    self.note("check one \(e.site): refused, status \(one.status)")
                    return (one.status == 0x04 ? "The KEY's vault isn't open. On the KEY choose VAULT and enter the VAULT PIN, then try again." : AppChannel.pwStatusText(one.status), false)
                case 1:
                    if attempt == 0 { self.note("check one \(e.site): the KEY is opening the entry") }
                    continue
                case 2:
                    let suffixes = try await AccountsModel.hibp(one.prefix)
                    // Issue #73: a bucket that could not be fetched is never sent.
                    guard suffixes.count >= AppChannel.healthMin else { return (AppChannel.hibpUnreached, false) }
                    let (_, parts) = try await self.sendBucket(s, prefix: one.prefix, suffixes: suffixes)
                    self.note("check one \(e.site): one bucket, \(suffixes.count) hashes to the KEY in \(parts) part\(parts == 1 ? "" : "s")")
                    return (nil, true)
                case 3:
                    self.note("check one \(e.site): the KEY already has the verdict")
                    return (nil, true)
                default:
                    return ("The KEY's answer couldn't be read.", false)
                }
            }
            return ("The KEY is still opening this entry. Try again in a few seconds.", false)
        }
        if let why { return why }
        // The list is being read again: wait for it, then report this entry.
        for _ in 0..<80 where !busy.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
        guard let h = entries.first(where: { $0.id == id })?.health else { return "Checked. Refresh the list to see the result." }
        if !h.checked { return "The KEY hasn't scored this one yet. Try again in a few seconds." }
        return h.breached ? "Seen in a breach. Change this password." : "Not in any known breach."
    }

    /// 11il (issue #143): lines go as their first 5 bytes until a KEY refuses
    /// that form; then 18 bytes for the rest of the session (`close()` resets).
    private var healthShort = true
    private struct HealthNotTaken: Error {}

    /// One whole list to the KEY: (still pending, parts sent). 11bc (issue
    /// #32): parts of up to 1,000, bit 15 on all but the last. Issue #73: a
    /// list that could not be fetched is never sent.
    private func sendBucket(_ s: KeySession, prefix: String, suffixes: [String]) async throws -> (Int, Int) {
        let notTaken = KeySession.Failure("The KEY didn't accept the breach list, nothing was checked.")
        while true {
            let short = healthShort
            guard let parts = AppChannel.healthParts(prefix: prefix, suffixes: suffixes, short: short) else { throw KeySession.Failure(AppChannel.hibpUnreached) }
            var left = 0, again = false
            for (i, body) in parts.enumerated() {
                do { left = try await health(s, body: body).pending }
                catch is HealthNotTaken {
                    guard AppChannel.healthFallsBack(short: short, part: i, refused07: true) else { throw notTaken }
                    note("the KEY doesn't take short breach lines (before 11il): 18 bytes a line from here")
                    healthShort = false; again = true
                    break
                }
            }
            if !again { return (left, parts.count) }
        }
    }

    private func health(_ s: KeySession, body: Data) async throws -> AppChannel.HealthPage {
        let a = try await s.request(AppChannel.cHealth, body, timeout: 20)
        // 11eb (issue #73): 0x07 to a bucket means the KEY took no verdict from it. Not a pass.
        if a.rsp == AppChannel.rErr, a.body.first == 0x07, !body.isEmpty { throw HealthNotTaken() }
        if a.rsp == AppChannel.rErr { throw KeySession.Failure(AccountsModel.refusal(a.body.first ?? 0xFF)) }
        guard a.rsp == AppChannel.rHealth else { throw KeySession.Failure("This KEY doesn't have the breach check yet (firmware 11s).") }
        do { return try AppChannel.parseHealth(a.body) } catch AppChannel.BodyFailure.status(let st) { throw KeySession.Failure(AccountsModel.refusal(st)) }
    }

    /// The HIBP range bucket for a 5-hex-digit prefix: the suffixes seen at least once.
    static func hibp(_ prefix: String) async throws -> [String] {
        var q = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!, timeoutInterval: 15)
        q.setValue("true", forHTTPHeaderField: "Add-Padding")
        q.setValue("Favilla iOS", forHTTPHeaderField: "User-Agent")
        let d: Data, r: URLResponse
        do { (d, r) = try await URLSession.shared.data(for: q) } catch {
            LinkLog.shared.add("breach range: no answer (\(error.localizedDescription))")
            throw KeySession.Failure(AppChannel.hibpUnreached)
        }
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        let got = AppChannel.parseHibp(String(data: d, encoding: .utf8) ?? "")
        // The range itself is not logged: it would name the password's bucket.
        LinkLog.shared.add("breach range: HTTP \(status), \(d.count) bytes, \(got.lines) lines, \(got.suffixes.count) kept")
        guard status == 200, got.suffixes.count >= AppChannel.healthMin else { throw KeySession.Failure(AppChannel.hibpUnreached) }
        return got.suffixes
    }
    private func hibp(_ prefix: String) async throws -> [String] { try await AccountsModel.hibp(prefix) }

    /// OTP (11v): the code linked to this entry. The KEY shows that code alone
    /// when the ask comes within 60 s of a FILL it answered for the entry;
    /// otherwise the owner picks it on the KEY. ENTER on the KEY sends it.
    func code(_ e: AppChannel.ListEntry) async -> Result<String, KeySession.Failure> {
        guard let site = KeyLink.siteBytes(site: e.site, appName: false) else { return .failure(KeySession.Failure("That site name is too long for the KEY.")) }
        do {
            let s = try await open()
            let a = try await s.request(AppChannel.cOtp, AppChannel.otpBody(site: site), timeout: 40)
            if a.rsp == AppChannel.rErr { return .failure(KeySession.Failure(AccountsModel.refusal(a.body.first ?? 0xFF))) }
            guard a.rsp == AppChannel.rOtp else { return .failure(KeySession.Failure("The KEY answered with type \(String(format: "%02x", a.rsp)).")) }
            do { return .success(try AppChannel.parseOtp(a.body)) }
            catch AppChannel.BodyFailure.status(let st) { return .failure(KeySession.Failure(KeyLink.otpMessage(st))) }
            catch { return .failure(KeySession.Failure("The KEY's code couldn't be read.")) }
        } catch let f as KeySession.Failure { return .failure(f) }
        catch { return .failure(KeySession.Failure("\(error)")) }
    }

    /// SHOW: the entry's PASSWORD screen on the KEY, so the sign-in that follows is one press.
    func show(_ e: AppChannel.ListEntry) async -> String? {
        guard let id = e.id else { return "This KEY can't put an entry on its screen yet (firmware 11s)." }
        do {
            let s = try await open()
            let a = try await s.request(AppChannel.cShow, id, timeout: 8)
            if a.rsp == AppChannel.rErr { return AccountsModel.refusal(a.body.first ?? 0xFF) }
            guard a.rsp == AppChannel.rAck, let st = a.body.first else { return "The KEY's answer couldn't be read." }
            switch st {
            case 0x00: return nil
            case 0x03: return "The KEY has no entry with that id any more. Refresh the list."
            case 0x05: return "Your KEY is locked. Enter the VAULT PIN on the KEY."
            default: return AppChannel.statusText(st)
            }
        } catch { return "\(error)" }
    }
}

// MARK: - The page

struct AccountsView: View {
    var pushed = false                 // inside Settings' stack: no Done, no stack of its own
    /// The app's home in VAULT mode (17 Nov topology): the wordmark and a
    /// Settings button instead of Done; it re-reads the list when the KEY
    /// comes back, and so notices a restart into NOSTR mode.
    var home = false
    var onSettings: () -> Void = {}
    var modeMenu: AnyView? = nil           // the wordmark as a menu to the other modes (19 Nov)
    var onHome: (() -> Void)? = nil        // the round button at the top left goes Home (firmware issue #165)
    @State private var showing: BtcInfo?   // an (i) sheet
    @State private var plusOpen = Demo.mode == "vault-plus"
    @State private var plusMore = false
    @State private var backupOpen = Demo.mode == "vault-backup"
    @State private var computersOpen = Demo.mode == "vault-computers"
    @ObservedObject private var folderStore = FolderStore.shared
    @ObservedObject private var vault = VaultService.shared
    @ObservedObject private var browsers = BrowserStore.shared
    @ObservedObject private var life = KeyLife.shared
    @Environment(\.scenePhase) private var phase
    @StateObject private var m = AccountsModel()
    @State private var picked: PickedAccount?
    @State private var pickedKeys: AccountsModel.PasskeyGroup?
    @State private var filter = ""
    enum Scope { case all, attention, code, dups }
    @State private var scope: Scope = .all
    @State private var qr: SetupKeyQR.Prefill?
    @State private var adding = false
    @State private var dropNote = ""
    @State private var importing = false
    /// The owner said "Not now" to "Bring your passwords" on an empty vault (firmware issue #177).
    @AppStorage("importOfferPutAway") private var importOfferAway = false
    @State private var folder = Demo.mode?.hasPrefix("vault-folder") == true    // the sealed folder (3 Dec)
    @State private var linking = Demo.mode?.hasPrefix("vault-link") == true     // the browser link (firmware issue #136)
    @State private var voice = false
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var selStatus = ""
    @Environment(\.dismiss) private var dismiss

    private var shown: [AppChannel.ListEntry] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let all = m.entries.filter { !m.isNested($0) }   // old copies sit under their login (11az)
        let scoped = all.filter { e in
            switch scope {
            case .all: return true
            case .attention: return VaultHealth.needsAttention(e.health)
            case .code: return e.health?.hasCode == true
            case .dups: return e.id.map(m.dupIds.contains) == true
            }
        }
        if scope == .dups {   // the copies of one login side by side
            return scoped.sorted { a, b in
                let fa = NewPassword.family(a.site), fb = NewPassword.family(b.site)
                return fa != fb ? fa < fb : (a.user.lowercased(), a.site) < (b.user.lowercased(), b.site)
            }
        }
        let list = f.isEmpty ? scoped : scoped.filter { $0.site.lowercased().contains(f) || $0.user.lowercased().contains(f) }
        // Trouble first: breached, then reused, then weak; the rest by site.
        return list.sorted { a, b in
            let ra = rank(a.health), rb = rank(b.health)
            return ra != rb ? ra < rb : a.site.lowercased() < b.site.lowercased()
        }
    }
    private func rank(_ h: AppChannel.Health?) -> Int {
        guard let h else { return 4 }
        if h.breached { return 0 }
        if h.reused { return 1 }
        if h.strength == 1 { return 2 }
        return 3
    }

    var body: some View {
        if pushed { page } else { NavigationStack { page } }
    }

    private var page: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // The simpler page (26 Dec 2026, firmware issue #165): search, three tiles, the score, the list.
                    if home || !pushed { Text("Vault").font(Simple.title).foregroundStyle(Brand.ink).padding(.horizontal, 20) }
                    // AutoFill is off: one quiet row, with a way to put it away (firmware issue #176).
                    if !selecting { AutoFillRow() }
                    searchBar
                    if !selecting { quickTiles }
                    summary
                    if !m.status.isEmpty {
                        Text(m.status).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
                    }
                    if !selecting { tidyCard }
                    if !selecting { sameCard }
                    if !selecting { changesCard }
                    if m.entries.contains(where: { $0.health != nil }) {
                        let n = m.entries.filter { !m.isNested($0) && VaultHealth.needsAttention($0.health) }.count
                        HStack(spacing: 8) {
                            chip("All", nil, .all)
                            chip("Needs attention", n > 0 ? n : nil, .attention)
                            chip("Has a code", nil, .code)
                            if scope == .dups { chip("Different passwords", m.dupIds.isEmpty ? nil : m.dupIds.count, .dups) }
                        }
                        .padding(.horizontal, 16)
                    }
                    // A new owner's first job (firmware issue #177): offered where the vault is empty, with "Not now".
                    if m.listRead, m.entries.isEmpty, !selecting, !importOfferAway {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(KeyMenu.Import.title).font(Brand.font(20, .semibold)).foregroundStyle(Brand.ink)
                            Text(KeyMenu.Import.line).font(Brand.font(15)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true).padding(.top, 4).padding(.bottom, 14)
                            BrandButton(title: KeyMenu.Import.title.uppercased()) { importing = true }
                            Button { importOfferAway = true } label: {
                                Text(KeyMenu.Import.notNow).font(Brand.font(15, .semibold)).foregroundStyle(Brand.grey).frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(18)
                        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, e in
                            let key = PickedAccount(e: e).id
                            Button {
                                if selecting { toggle(key) } else { picked = PickedAccount(e: e) }
                            } label: { AccountRow(e: e, selecting: selecting, selected: selected.contains(key), oldKept: m.oldCopy(of: e) != nil, passkeys: m.passkeys(of: e).count) }
                            Divider().overlay(Brand.line).padding(.leading, 66)
                        }
                    }
                    .background(Brand.card)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16)
                    if !selecting, scope == .all { passkeyOnlyCard }
                    if selecting { selectionBar }
                    if m.listOff {
                        Text("To get these codes above the keyboard, turn on \"Show my accounts in the keyboard bar\" on the Settings page (it holds sites and usernames only, never a password or code), then Refresh here.")
                            .font(Brand.small).foregroundStyle(Brand.brass).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
                    }
                    if m.oldFirmware {
                        Text("Health badges need KEY firmware 11s or later.").font(Brand.small).foregroundStyle(Brand.grey).padding(.horizontal, 16)
                    }
                    if !m.log.isEmpty {
                        LogBox(lines: m.log, maxHeight: 160).padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(Demo.mode == "vault-end" ? .bottom : .top)    // sample run: the foot of the page
            .background(Brand.bg.ignoresSafeArea())
            .sheet(isPresented: $voice) { VoiceSignInSheet(model: m) { voice = false } }
            .navigationTitle("Accounts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbar {
                if home {
                    ToolbarItem(placement: .principal) { if let modeMenu { modeMenu } else { Lockup(mark: 22, word: 15) } }
                    ToolbarItem(placement: .cancellationAction) {
                        if let onHome { CircleButton(label: "Home", action: onHome) }
                        else { CircleButton(symbol: "gearshape", label: "Settings", action: onSettings) }
                    }
                } else if !pushed { ToolbarItem(placement: .cancellationAction) { Button("Done") { m.close(); dismiss() }.font(Brand.button).foregroundStyle(Brand.brass) } }
                ToolbarItem(placement: .primaryAction) {
                    if selecting {
                        Button("Cancel") { selecting = false; selected = []; selStatus = "" }
                            .font(Brand.button).foregroundStyle(Brand.brass)
                    } else {
                        CircleButton(symbol: "plus", label: "Add or sign in") { plusMore = false; plusOpen = true }
                            .disabled(!m.busy.isEmpty)
                    }
                }
            }
            .sheet(item: $picked) { p in AccountSheet(e: p.e, model: m) }
            .sheet(item: $showing) { InfoSheet(info: $0) }
            .sheet(isPresented: $plusOpen) { plusSheet }
            .sheet(isPresented: $backupOpen) { NavigationStack { VaultPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { backupOpen = false }.foregroundStyle(Brand.brass) } } } }
            .sheet(isPresented: $computersOpen) { NavigationStack { BrowsersPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { computersOpen = false }.foregroundStyle(Brand.brass) } } } }
            .sheet(item: $pickedKeys) { g in PasskeyAccountSheet(g: g) { pickedKeys = nil } }
            .sheet(isPresented: $adding) { EntryEditor(entry: nil, model: m) { adding = false } }
            .sheet(isPresented: $importing) { ImportSheet(model: m) }
            .fullScreenCover(isPresented: $folder) { SealedFolderView(model: m) { folder = false } }
            .fullScreenCover(isPresented: $linking) { BrowserLinkView { linking = false; m.load() } }
            .sheet(item: $qr) { p in SetupKeyQR(prefill: p) }
            .onAppear { if m.entries.isEmpty { m.load() } }
            .onAppear { if !pushed, Demo.mode == nil { VaultService.shared.host = m } }
            .task {
                // Sample runs in the simulator: a sheet opened for its screenshot.
                guard let d = Demo.mode else { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if d == "vault-websites" || d.hasPrefix("vault-change") || d == "vault-add-code", let e = m.entries.first { picked = PickedAccount(e: e) }
                // A login's page (firmware issue #167): one with something to fix, one with nothing to fix.
                func urgent(_ e: AppChannel.ListEntry) -> Bool { e.health.map { KeyMenu.Login.passwordState(breached: $0.breached, reused: $0.reused, strength: $0.strength).urgent } ?? false }
                if d == "vault-sheet", let e = m.entries.first(where: { urgent($0) && $0.health?.hasCode != true }) ?? m.entries.first { picked = PickedAccount(e: e) }
                if d == "vault-sheet-ok", let e = m.entries.first(where: { !urgent($0) && $0.health?.hasCode == true }) ?? m.entries.first(where: { !urgent($0) }) { picked = PickedAccount(e: e) }
                // The old password's three answers, and an old copy whose login is gone (firmware issue #184).
                if d == "vault-old-login", let e = m.entries.first(where: { $0.site == "mail.example.com" }) { picked = PickedAccount(e: e) }
                if d == "vault-old-only", let e = m.entries.first(where: { $0.site == "forum.example.net (old)" }) { picked = PickedAccount(e: e) }
                if d == "vault-add" { adding = true }
                if d.hasPrefix("vault-import") { importing = true }
                if d == "vault-voice" || d == "vault-voice-key" { voice = true }
            }
            .task {
                // The quiet check (30 Nov): the list follows the KEY without a tap.
                guard Demo.mode == nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    if phase == .active { m.peek() }
                }
            }
            .onDisappear { m.close() }
            .onChange(of: life.life) { _, l in
                // The KEY dropped the link (it may have restarted): read again in a
                // moment; the answer says which mode it came back in.
                guard home, l == nil else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if m.busy.isEmpty { m.load() } }
            }
            .onChange(of: phase) { _, p in
                // One LIST_STATE (11gm): a changed list is read, a locked KEY empties it.
                if home, p == .active, m.busy.isEmpty { m.load() }
                // Out of sight: let the KEY go, so the AutoFill sheets have it to themselves.
                if p == .background { m.leave() }
            }
    }

    /// Search, always there, with the mic for "say a login" in it (voice sign-in, issue #90).
    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.grey)
            TextField("", text: $filter, prompt: Text("Search").foregroundColor(Brand.grey))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(Brand.font(17)).foregroundStyle(Brand.ink).tint(Brand.brass)
            if !selecting, KeyLink.appPaired {
                Button { voice = true } label: {
                    Image(systemName: "mic").font(.system(size: 18, weight: .medium)).foregroundStyle(Brand.brass).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Say a login")
            }
        }
        .padding(.leading, 14).padding(.trailing, 4).frame(minHeight: 48)
        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
        .padding(.horizontal, 16)
    }

    /// Sealed folder, Backup and Computers at the top, so none is a scroll away.
    private var quickTiles: some View {
        let files: Int = folderStore.sealedCount + folderStore.waiting
        let last: String = vault.info?.lastBackup.map { Calendar.current.isDateInToday($0) ? "Today" : AccountsView.day.string(from: $0) } ?? "Open"
        let n: Int = browsers.browsers.count
        return HStack(spacing: 8) {
            quickTile("lock", "Sealed folder", files == 0 ? "Empty" : files == 1 ? "1 file" : "\(files) files") { folder = true }
            quickTile("backup", "Backup", last) { backupOpen = true }
            quickTile("sf:desktopcomputer", "Computers", n == 0 ? "None yet" : "\(n) paired") { computersOpen = true }
        }
        .padding(.horizontal, 16)
    }
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d MMM"; return f }()
    private func quickTile(_ icon: String, _ name: String, _ sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                MenuIcon(name: icon, size: 22).foregroundStyle(Brand.brass)
                VStack(spacing: 0) {
                    Text(name).font(Brand.font(14, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                    Text(sub).font(Brand.font(13)).foregroundStyle(Brand.grey).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 6).padding(.top, 12).padding(.bottom, 10).frame(maxWidth: .infinity)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name + ", " + sub)
    }

    /// The plus: the three things people add, and the rest under More.
    private var plusSheet: some View {
        let go: (@escaping () -> Void) -> () -> Void = { then in { plusOpen = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { then() } } }
        let more: Bool = plusMore
        return VStack(alignment: .leading, spacing: 8) {
            Text("Add or sign in").font(Brand.font(22, .bold)).foregroundStyle(Brand.ink).padding(.bottom, 8)
            SimpleRow(icon: "sf:plus", title: "New account", subtitle: "Save a login on your KEY", big: false, action: go { adding = true })
            SimpleRow(icon: "sf:desktopcomputer", title: "Sign in on a computer", subtitle: "Scan the browser's code", big: false, action: go { linking = true })
            SimpleRow(icon: "sf:square.and.arrow.down", title: KeyMenu.Import.title, subtitle: "From another password app", big: false, action: go { importing = true })
            DropHeader(icon: "sf:ellipsis", title: "More", open: more) { plusMore.toggle() }
            if more {
                SimpleRow(icon: "qr", title: "Setup key to QR", subtitle: "For a code the site shows as words", big: false, action: go { qr = SetupKeyQR.Prefill(site: "", account: "") })
                if m.entries.contains(where: { $0.id != nil }) {
                    SimpleRow(icon: "sf:checkmark.circle", title: "Select accounts to delete", big: false, action: go { selecting = true; selected = []; selStatus = "" })
                }
                SimpleRow(icon: "sf:arrow.clockwise", title: "Read the list again", big: false, action: go { m.load() })
                if home { SimpleRow(icon: "sf:gearshape", title: "Settings", big: false, action: go { onSettings() }) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .presentationDetents(more ? [.large] : [.height(380)])
        .presentationBackground(Brand.card)
        .presentationCornerRadius(24)
    }

    /// Password changes still holding their old copy (18 Nov): one tap to say
    /// the new one works, right at the top, instead of finding the login.
    /// "Same account?" (issue #109): two logins with one username on sites the
    /// published list says share a sign-in. Only a proposal: Join asks the KEY,
    /// and the KEY asks the owner.
    @ViewBuilder private var sameCard: some View {
        let ps = m.proposals
        if !ps.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("SAME ACCOUNT?").font(Brand.label).tracking(2).foregroundStyle(Brand.brass)
                ForEach(Array(ps.prefix(3).enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(p.keep.site) and \(p.other.site)").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(p.keep.user).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
                        HStack(spacing: 10) {
                            Button { Task { m.tidyNote = await m.merge(keep: p.keep, other: p.other) ?? "Joined \(p.keep.site) and \(p.other.site)." } } label: {
                                Text("Join").font(Brand.font(13, .semibold)).foregroundStyle(Brand.onBrass)
                                    .padding(.horizontal, 14).frame(minHeight: 36).background(Brand.brassFill).clipShape(Capsule())
                            }
                            Button { m.notSame(p) } label: {
                                Text("Not the same").font(Brand.font(13, .semibold)).foregroundStyle(Brand.brass)
                                    .padding(.horizontal, 14).frame(minHeight: 36).overlay(Capsule().stroke(Brand.brass, lineWidth: 1))
                            }
                        }
                        .disabled(!m.busy.isEmpty)
                    }
                }
                if ps.count > 3 { Text("and \(ps.count - 3) more").font(Brand.small).foregroundStyle(Brand.grey) }
                if !m.asking.isEmpty && m.busy.hasPrefix("Joining") { WaitCard(title: "Check your KEY", detail: m.asking) }
                Text("These sites are known to share one sign-in. Join makes them one login with both websites; the KEY asks you to hold ENTER first.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
            .id(m.proposalsShown)
        }
    }

    /// Accounts that are passkeys only (issue #110): no password login beside them.
    @ViewBuilder private var passkeyOnlyCard: some View {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let groups = m.passkeyOnly.filter { q.isEmpty || $0.site.lowercased().contains(q) || $0.name.lowercased().contains(q) }
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("PASSKEYS ONLY").font(Brand.label).tracking(2).foregroundStyle(Brand.grey).padding(.horizontal, 16)
                VStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                        if i > 0 { Divider().overlay(Brand.line).padding(.leading, 66) }
                        Button { pickedKeys = g } label: {
                            HStack(alignment: .center, spacing: 12) {
                                SiteTile(site: g.site)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(g.site).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                                    Text(([g.name].filter { !$0.isEmpty } + [g.keys.count == 1 ? "1 passkey" : "\(g.keys.count) passkeys"]).joined(separator: " · "))
                                        .font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14).frame(minHeight: 64)
                        }
                    }
                }
                .background(Brand.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)
            }
        }
    }

    /// Extra copies of logins (KEY 11hl, issue #107): one login saved under
    /// several of a site's addresses. The KEY compares; one held ENTER tidies.
    @ViewBuilder private var tidyCard: some View {
        if let d = m.dup, d.extras > 0 || !m.tidyNote.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("TIDY UP").font(Brand.label).tracking(2).foregroundStyle(Brand.brass)
                if d.extras > 0 {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(d.extras) extra cop\(d.extras == 1 ? "y" : "ies")").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                            Text("of logins you already have").font(Brand.small).foregroundStyle(Brand.grey)
                        }
                        Spacer()
                        Button { m.tidy() } label: {
                            Text("Tidy up").font(Brand.font(13, .semibold)).foregroundStyle(Brand.onBrass)
                                .padding(.horizontal, 14).frame(minHeight: 36)
                                .background(Brand.brassFill).clipShape(Capsule())
                        }
                        .disabled(!m.busy.isEmpty)
                    }
                }
                if !m.asking.isEmpty && m.busy == "Tidying…" { WaitCard(title: "Check your KEY", detail: m.asking) }
                if !m.tidyNote.isEmpty { Text(m.tidyNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                if d.extras > 0 {
                    Text("One login is a site and a username. Where it is saved more than once, the KEY keeps the newest, keeps the password before it as the old copy, and deletes the rest when you hold ENTER on it.")
                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private var changesCard: some View {
        // A changed password waiting for its answer: Test it, No, It works (firmware issue #184).
        let waiting = m.waitingChanges
        if !waiting.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(KeyMenu.OldCopy.cardTitle(waiting.count)).font(Brand.label).tracking(2).foregroundStyle(Brand.brass)
                ForEach(Array(waiting.enumerated()), id: \.offset) { _, w in
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.login.site).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).lineLimit(1)
                            if !w.login.user.isEmpty { Text(w.login.user).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1) }
                        }
                        ThreeAnswers(model: m, login: w.login, old: w.old, note: $dropNote)
                    }
                }
                if !m.asking.isEmpty && (m.busy == "Deleting…" || m.busy == "Putting it back…") { WaitCard(title: "Check your KEY", detail: m.asking) }
                if !dropNote.isEmpty { Text(dropNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                Text(KeyMenu.OldCopy.hint).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
        }
    }
    }

    private func toggle(_ key: String) {
        if selected.contains(key) { selected.remove(key) }
        else if selected.count < 20 { selected.insert(key) }
        else { selStatus = "Up to 20 at a time." }
    }

    /// Select mode: delete up to 20 at once, one question on the KEY.
    private var selectionBar: some View {
        let list = m.entries.filter { selected.contains(PickedAccount(e: $0).id) }
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                selStatus = ""
                Task {
                    if let why = await m.delete(list) { selStatus = why }
                    else { selStatus = ""; selected = []; selecting = false }
                }
            } label: {
                Text(m.busy == "Deleting…" ? "WAITING FOR THE KEY…" : list.isEmpty ? "SELECT ACCOUNTS TO DELETE" : "DELETE \(list.count)")
                    .font(Brand.button).tracking(2)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(list.isEmpty ? Brand.grey : Brand.danger)
                    .background(Brand.card)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(list.isEmpty || !m.busy.isEmpty)
            if !m.asking.isEmpty { WaitCard(title: "Check your KEY", detail: m.asking) }
            if !selStatus.isEmpty { Text(selStatus).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 16)
    }

    private func chip(_ title: String, _ count: Int?, _ value: Scope) -> some View {
        let on = scope == value
        return Button { scope = value } label: {
            HStack(spacing: 6) {
                Text(title).font(Brand.font(13, on ? .semibold : .regular)).foregroundStyle(on ? Brand.onBrass : Brand.ink)
                if let count { Text("\(count)").font(Brand.font(13, .bold)).foregroundStyle(on ? Brand.onBrass : Brand.danger) }
            }
            .padding(.horizontal, 14).frame(minHeight: 34)
            .background(on ? Brand.brassFill : Brand.card).clipShape(Capsule())
            .overlay(Capsule().stroke(on ? Brand.brassFill : Brand.line, lineWidth: 1))
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    /// The top of the list (28 Nov): a ring for how much of the vault is in
    /// good shape, what needs attention, and the breach check as one
    /// small button that shows how far it is and stops on a tap.
    private var summary: some View {
        let own = m.entries.filter { !m.isNested($0) }
        let v = VaultHealth(own)
        let first = m.reading != nil && m.entries.isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                if v.scored > 0 { HealthRing(strong: v.strongShare) }
                VStack(alignment: .leading, spacing: 2) {
                    if first {
                        Text("Accounts on the KEY").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                    } else if v.scored > 0 {
                        Text("\(v.strong) of \(v.total) strong").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                        if v.attention > 0 {
                            Text("\(v.attention) need\(v.attention == 1 ? "s" : "") attention").font(Brand.small).foregroundStyle(Brand.danger).lineLimit(1).minimumScaleFactor(0.8)
                        } else if v.unchecked > 0 {
                            Text("\(v.unchecked) not checked for breaches").font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    } else {
                        Text("\(v.total) account\(v.total == 1 ? "" : "s")").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                    }
                }
                Spacer(minLength: 4)
                if !first { checkButton(v) }
                InfoButton(label: "About the score") { showing = .score }
            }
            .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 10)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
            if let f = m.checkFraction { WaitBar(fraction: f) }
            // Reading the list: a turning ring and the count (issue #59).
            if let r = m.reading {
                WaitCard(title: "Reading the KEY's list", detail: r.total > 0 ? "\(r.got) of \(r.total)" : "Connecting to your KEY")
                if r.total > 0 { WaitBar(fraction: Double(r.got) / Double(r.total)) }
            } else if m.changing {
                WaitCard(title: "The KEY's list is changing", detail: "It is read once the KEY has finished.")
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private func checkButton(_ v: VaultHealth) -> some View {
        if let f = m.checkFraction {
            Button { m.stopCheck() } label: {
                HStack(spacing: 10) {
                    TurningRing(size: 22)
                    Text("\(Int((f * 100).rounded()))%").font(Brand.font(13, .semibold)).foregroundStyle(Brand.ink).monospacedDigit()
                    Rectangle().fill(Brand.line).frame(width: 1, height: 18)
                    Text("Stop").font(Brand.font(13, .semibold)).foregroundStyle(Brand.brass)
                }
                .padding(.leading, 10).padding(.trailing, 14).frame(minHeight: 44)
                .background(Brand.card).clipShape(Capsule()).overlay(Capsule().stroke(Brand.line, lineWidth: 1))
            }
            .buttonStyle(.plain).accessibilityLabel("Stop the breach check")
        } else {
            let done = v.scored > 0 && v.unchecked == 0
            Button { m.checkBreaches() } label: {
                Image(systemName: done ? "arrow.clockwise" : "shield").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Brand.brass).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!m.busy.isEmpty).opacity(m.busy.isEmpty ? 1 : 0.5)
            .accessibilityLabel(done ? "Every account is checked. Check breaches again" : "Check breaches")
        }
    }
}

/// What the top of the list counts (28 Nov). Strong is the KEY's own score of
/// Strong, on a password that is not reused, not in a breach, and has been
/// checked against breaches: an unchecked password does not count as strong.
struct VaultHealth {
    var total = 0, scored = 0, strong = 0, attention = 0, unchecked = 0
    init(_ entries: [AppChannel.ListEntry]) {
        total = entries.count
        for e in entries {
            guard let h = e.health else { continue }
            scored += 1
            if !h.checked { unchecked += 1 }
            if VaultHealth.needsAttention(h) { attention += 1 }
            if VaultHealth.isStrong(h) { strong += 1 }
        }
    }
    static func isStrong(_ h: AppChannel.Health) -> Bool { h.strength == 3 && !h.reused && !h.breached && h.checked }
    static func needsAttention(_ h: AppChannel.Health?) -> Bool {
        guard let h else { return false }
        return h.breached || h.reused || h.strength == 1
    }
    var strongShare: Double { total > 0 ? Double(strong) / Double(total) : 0 }
}

/// The ring: the share of accounts that are strong (30 Nov: one share; where a
/// password was made is no longer scored).
private struct HealthRing: View {
    let strong: Double
    var body: some View {
        ZStack {
            Circle().stroke(Brand.line, lineWidth: 5)
            Circle().trim(from: 0, to: strong).stroke(Brand.brass, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(Int((strong * 100).rounded()))%").font(Brand.font(13, .bold)).foregroundStyle(Brand.ink).monospacedDigit()
        }
        .frame(width: 52, height: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int((strong * 100).rounded())) percent of accounts are strong")
    }
}

/// The site's tile: its first letter on a quiet tint worked out from the
/// name here on the iPhone. No network: nothing learns which sites are used.
struct SiteTile: View {
    let site: String
    var size: CGFloat = 40
    private static let tints: [UInt32] = [0x3A2E24, 0x24303A, 0x2F2A3A, 0x233530, 0x363022, 0x3A2630, 0x26323A]
    private static let light: [UInt32] = [0xEBDCC8, 0xD3DFE8, 0xDCD7EA, 0xD2E4DB, 0xE9E0C6, 0xEAD4DE, 0xD5E0E6]
    static func letter(_ site: String) -> String {
        var s = site.lowercased()
        for p in ["https://", "http://", "www."] where s.hasPrefix(p) { s.removeFirst(p.count) }
        return s.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
    }
    static func tint(_ site: String) -> Color {
        var h: UInt32 = 2166136261
        for b in site.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        let i = Int(h % UInt32(tints.count))
        return Brand.two(tints[i], light[i])
    }
    var body: some View {
        Text(SiteTile.letter(site)).font(Brand.font(size * 0.45, .bold)).foregroundStyle(Brand.ink)
            .frame(width: size, height: size).background(SiteTile.tint(site))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

/// One passkey on an account's page: its account name and the end of its id.
private struct PasskeyLine: View {
    let k: AppChannel.ListEntry
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(k.user.isEmpty ? "(no account name)" : k.user).font(Brand.body).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                Text("\(NewPassword.host(k.site)) · id ends \((k.credentialID ?? Data()).suffix(3).map { String(format: "%02x", $0) }.joined())")
                    .font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 14).frame(minHeight: 56)
    }
}

/// An account that is passkeys only (issue #110).
private struct PasskeyAccountSheet: View {
    let g: AccountsModel.PasskeyGroup
    var onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Spacer(); Button("Close", action: onClose).font(Brand.body).foregroundStyle(Brand.grey) }
            HStack(alignment: .center, spacing: 14) {
                SiteTile(site: g.site, size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(g.site).font(Brand.headline).foregroundStyle(Brand.ink).lineLimit(2).minimumScaleFactor(0.7)
                    if !g.name.isEmpty { Text(g.name).font(Brand.body).foregroundStyle(Brand.grey).lineLimit(1) }
                }
            }
            Text(g.keys.count == 1 ? "PASSKEY" : "PASSKEYS").font(Brand.label).tracking(2).foregroundStyle(Brand.grey)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(g.keys.enumerated()), id: \.offset) { i, k in
                    if i > 0 { Divider().overlay(Brand.line) }
                    PasskeyLine(k: k)
                }
            }
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            Text("This account has no password on the KEY, only passkeys. Sign in with a passkey where the site offers it. A passkey is deleted on the KEY itself: VAULT, PASSKEYS.")
                .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Brand.bg)
    }
}

struct PickedAccount: Identifiable {
    let e: AppChannel.ListEntry
    var id: String { e.id.map { $0.map { String(format: "%02x", $0) }.joined() } ?? (e.site + "|" + e.user) }
}

private struct AccountRow: View {
    let e: AppChannel.ListEntry
    var selecting = false
    var selected = false
    var oldKept = false
    var passkeys = 0
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundStyle(selected ? Brand.brass : Brand.faint)
            }
            SiteTile(site: e.site)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.site).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).lineLimit(1)
                // The username gives way first, so "Password · 2 passkeys" is never cut off.
                if !e.user.isEmpty || !facts.isEmpty {
                    HStack(spacing: 0) {
                        if !e.user.isEmpty { Text(e.user).lineLimit(1).truncationMode(.middle) }
                        if !facts.isEmpty { Text((e.user.isEmpty ? "" : " · ") + facts).lineLimit(1).fixedSize().layoutPriority(1) }
                    }
                    .font(Brand.small).foregroundStyle(Brand.grey)
                }
                if oldKept || AccountsModel.isOld(e) {
                    HStack(spacing: 6) {
                        if oldKept { Pill("Old password kept", tone: .warn) }
                        if AccountsModel.isOld(e) { Pill("OLD", tone: .quiet) }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
            status
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
    /// What is worth knowing at a glance, after the username.
    private var facts: String {
        var parts: [String] = []
        if passkeys > 0 { parts.append("Password") ; parts.append(passkeys == 1 ? "1 passkey" : "\(passkeys) passkeys") }
        if e.health?.hasCode == true { parts.append("2FA code linked") }
        return parts.joined(separator: " · ")
    }
    /// One status, the worst one; the rest is on the account's page.
    @ViewBuilder private var status: some View {
        if let h = e.health {
            if h.breached { Pill("Breached", tone: .bad) }
            else if h.reused { Pill("Reused", tone: .warn) }
            else if h.strength == 1 { Pill("Weak", tone: .warn) }
            else if !h.checked { Pill("Not checked", tone: .quiet) }
            else if h.strength == 3 {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Brand.good)
                    .accessibilityLabel("Strong, nothing to fix")
            }
            else if h.strength == 2 { Pill("Fair", tone: .quiet) }
        }
    }
}

/// Open a login's site in the in-app browser, over whatever is on screen.
@MainActor private func openSiteInApp(_ site: String) {
    guard let url = URL(string: site.hasPrefix("http") ? site : "https://\(site)"),
          let top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
    var t = top
    while let p = t.presentedViewController { t = p }
    let sf = SFSafariViewController(url: url)
    sf.preferredBarTintColor = UIColor(Brand.bg)
    sf.preferredControlTintColor = UIColor(Brand.brass)
    t.present(sf, animated: true)
}

/// "Did the new password work?": Test it on its own row, outlined; No and It works side by side under it
/// (firmware issue #184). Test it readies the NEW login on the KEY and opens the site, never the old copy.
/// No asks once before the KEY is asked.
private struct ThreeAnswers: View {
    @ObservedObject var model: AccountsModel
    let login: AppChannel.ListEntry
    let old: AppChannel.ListEntry
    @Binding var note: String
    /// The login's own page passes its SIGN IN ON THE SITE; the Vault page's card has none of its own.
    var test: (() -> Void)? = nil
    @State private var askBack = false
    @State private var askWorks = false

    var body: some View {
        VStack(spacing: 10) {
            BrandButton(title: KeyMenu.OldCopy.test.uppercased(), filled: false) {
                if let test { test(); return }
                note = ""
                Task {
                    if let why = await model.show(login) { note = why; return }
                    note = "On the KEY's screen. Opening \(login.site)…"
                    openSiteInApp(login.site)
                }
            }
            HStack(spacing: 10) {
                BrandButton(title: KeyMenu.OldCopy.no.uppercased(), filled: false) { askBack = true }
                BrandButton(title: KeyMenu.OldCopy.works.uppercased(), filled: true) { askWorks = true }
            }
        }
        .disabled(!model.busy.isEmpty || old.id == nil)
        .confirmationDialog(KeyMenu.OldCopy.askBack, isPresented: $askBack, titleVisibility: .visible) {
            Button(KeyMenu.OldCopy.askBackYes, role: .destructive) {
                note = ""
                Task { note = await model.putBack(old) ?? KeyMenu.OldCopy.backDone }
            }
            Button("Keep the new one", role: .cancel) {}
        } message: {
            Text(KeyMenu.OldCopy.askBackMore + " The KEY asks too.")
        }
        .confirmationDialog("Delete the old password?", isPresented: $askWorks, titleVisibility: .visible) {
            Button("The new one works: delete the old copy", role: .destructive) {
                note = ""
                Task { note = await model.delete([old]) ?? KeyMenu.OldCopy.worksDone }
            }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("Only once you've signed in to \(login.site) with the new password. The KEY asks too.")
        }
    }
}

private struct Pill: View {
    enum Tone { case bad, warn, good, quiet }
    let text: String
    let tone: Tone
    init(_ t: String, tone: Tone) { text = t; self.tone = tone }
    var body: some View {
        let c: Color = { switch tone { case .bad: return Brand.danger; case .warn: return Brand.brass; case .good: return Brand.good; case .quiet: return Brand.grey } }()
        Text(text).font(Brand.font(12, .semibold)).foregroundStyle(c).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(c.opacity(0.14)).clipShape(Capsule())
    }
}

// MARK: - One account: tap-to-fix

private struct AccountSheet: View {
    /// The login as it was tapped; the page shows it as the list has it now
    /// (30 Nov: a check or an edit showed the old health until reopened).
    private let tapped: AppChannel.ListEntry
    @ObservedObject var model: AccountsModel
    init(e: AppChannel.ListEntry, model: AccountsModel) { tapped = e; _model = ObservedObject(wrappedValue: model) }
    private var e: AppChannel.ListEntry {
        guard let id = tapped.id else { return tapped }
        return model.entries.first { $0.id == id } ?? tapped
    }
    @Environment(\.dismiss) private var dismiss
    @State private var status = ""
    @State private var working = false
    @State private var codeWorking = false
    @State private var code = ""
    @State private var codeNote = ""
    @State private var qr: SetupKeyQR.Prefill?
    @State private var editing = false
    @State private var changing = Demo.mode == "vault-change" || Demo.mode == "vault-change-key"     // Change password (firmware issue #133)
    @State private var manageNote = ""
    @State private var checkNote = ""
    @State private var confirmDelete = false
    @State private var oldNote = ""
    @State private var openStep = 0          // the Fix it step that is open; 0 = none
    @State private var webOpen = Demo.mode == "vault-websites"      // the Websites drop-down (firmware issue #165)
    @State private var moreOpen = false                             // the Details drop-down

    /// A warning that stays in plain view: what is wrong, in a line.
    private func warning(_ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 18, weight: .medium)).foregroundStyle(Brand.danger).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.font(17, .semibold)).foregroundStyle(Brand.danger)
                Text(text).font(Brand.font(14)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.danger.opacity(0.45), lineWidth: 1))
    }

    private func fact(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Brand.label).tracking(1.5).foregroundStyle(Brand.grey)
            Text(value).font(Brand.font(15, .semibold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: the page (firmware issue #167: every action a row in plain view, its state under it)

    @State private var changeOpen = Demo.mode == "vault-change-site"     // Change password, through the site first
    @State private var codeOpen = Demo.mode == "vault-add-code"          // Add a sign-in code
    @State private var opening = false

    /// One action: its icon, its name, its state under it.
    private func row(_ icon: String, _ title: String, _ sub: String? = nil, subColor: Color = Brand.grey, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                // "menu:" names one of the KEY's own icons (firmware issue #168); anything else is a system symbol.
                Group {
                    if icon.hasPrefix("menu:") { MenuIcon(name: String(icon.dropFirst(5)), size: 22) }
                    else { Image(systemName: icon).font(.system(size: 19, weight: .medium)) }
                }
                .foregroundStyle(danger ? Brand.danger : Brand.brass).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Brand.font(17, .semibold)).foregroundStyle(danger ? Brand.danger : Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                    if let sub { Text(sub).font(Brand.font(14)).foregroundStyle(subColor).lineLimit(2).minimumScaleFactor(0.85) }
                }
                Spacer(minLength: 0)
                if !danger || sub != nil { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey) }
            }
            .padding(.horizontal, 16).frame(minHeight: 64).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func group<C: View>(urgent: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(urgent ? Brand.danger : Brand.line, lineWidth: 1))
    }
    private var rule: some View { Divider().overlay(Brand.line) }

    private func numbered(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, t in
                HStack(alignment: .center, spacing: 14) {
                    Text("\(i + 1)").font(Brand.font(16, .semibold)).foregroundStyle(Brand.brass)
                        .frame(width: 32, height: 32).overlay(Circle().stroke(Brand.brass, lineWidth: 1))
                    Text(t).font(Brand.font(16)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The row at the foot of a page under the login's: another way, in a card.
    private func footRow(_ icon: String, _ title: String, _ sub: String, action: @escaping () -> Void) -> some View {
        group { row(icon, title, sub, action: action) }
    }

    private var passwordState: (text: String, urgent: Bool) {
        guard let h = e.health else { return ("Not scored", false) }
        return KeyMenu.Login.passwordState(breached: h.breached, reused: h.reused, strength: h.strength)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        TopBar(onBack: { dismiss() })
                        HStack(alignment: .center, spacing: 14) {
                            SiteTile(site: e.site, size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.site).font(Simple.title).foregroundStyle(Brand.ink).lineLimit(2).minimumScaleFactor(0.7)
                                if !e.user.isEmpty { Text(e.user).font(Brand.font(16)).foregroundStyle(Brand.grey).lineLimit(1) }
                            }
                        }
                        BrandButton(title: working ? "ASKING THE KEY…" : "SIGN IN ON THE SITE", filled: !working) { signIn() }
                            .disabled(working)
                        if !status.isEmpty { Text(status).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                        if let old = model.oldCopy(of: e) { oldSection(old) }
                        else if AccountsModel.isOld(e) {
                            onlyOneSection
                        } else if !oldNote.isEmpty {
                            Text(oldNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                        }
                        let state = passwordState
                        let old = AccountsModel.isOld(e)
                        if e.id != nil, !old {
                            // Something to fix: Change password moves above the rest, with a red edge, and says which.
                            if state.urgent {
                                group(urgent: true) { row("exclamationmark.triangle", "Change password", state.text, subColor: Brand.danger) { changeOpen = true } }
                            }
                            group {
                                if e.health?.hasCode == true {
                                    row("menu:code", "Get sign-in code", codeWorking ? "Press ENTER on the KEY when it shows the code" : "From the KEY") { getCode() }
                                        .disabled(codeWorking || working)
                                } else {
                                    row("menu:code", "Add a sign-in code", "For sites with two-factor") { codeOpen = true }
                                }
                                if !state.urgent {
                                    rule
                                    row("menu:password", "Change password", state.text, subColor: state.text == "Strong" ? Brand.good : Brand.grey) { changeOpen = true }
                                }
                                rule
                                row("checkmark.shield", "Check for breaches",
                                    model.busy.hasPrefix("Checking") ? "Checking…" : e.health.map { KeyMenu.Login.breachState(breached: $0.breached, checked: $0.checked) } ?? "Not checked",
                                    subColor: e.health?.breached == true ? Brand.danger : e.health?.checked == true ? Brand.good : Brand.grey) { checkOne() }
                                    .disabled(!model.busy.isEmpty)
                            }
                            if !code.isEmpty {
                                HStack(spacing: 14) {
                                    Text(code.count == 6 ? code.prefix(3) + " " + code.suffix(3) : code)
                                        .font(.system(size: 34, weight: .semibold, design: .monospaced)).foregroundStyle(Brand.ink)
                                    Spacer()
                                    Button("Copy") {
                                        UIPasteboard.general.setItems([[UTType.plainText.identifier: code]], options: [.expirationDate: Date().addingTimeInterval(60)])
                                        codeNote = "Copied. The clipboard forgets it in a minute."
                                    }.font(Brand.button).foregroundStyle(Brand.brass)
                                }
                                .padding(16).background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                            }
                            if !codeNote.isEmpty { Text(codeNote).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
                            if !checkNote.isEmpty { Text(checkNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                        }
                        if e.id != nil {
                            group {
                                if !old {
                                    let keys = model.passkeys(of: e).count
                                    row("globe", keys == 0 ? "Websites" : "Websites and passkeys",
                                        KeyMenu.Login.websitesState(site: e.site, websites: 1 + (e.websites?.count ?? 0), passkeys: keys)) { webOpen = true }
                                    rule
                                    row("pencil", "Edit details", "Site, username, note") { editing = true }.disabled(!model.busy.isEmpty)
                                    rule
                                }
                                row("trash", model.busy == "Deleting…" ? "Waiting for the KEY…" : "Delete from the KEY", danger: true) { askDelete() }
                                    .disabled(!model.busy.isEmpty)
                            }
                            if !model.asking.isEmpty && model.busy == "Deleting…" { WaitCard(title: "Check your KEY", detail: model.asking) }
                            if !manageNote.isEmpty { Text(manageNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
                }
                HStack(spacing: 8) {
                    Image(systemName: "lock").font(.system(size: 13, weight: .medium))
                    Text(KeyMenu.Login.foot).font(Brand.font(14))
                }
                .foregroundStyle(Brand.grey).frame(maxWidth: .infinity).padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
            .background(Brand.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $changeOpen) { changePage }
            .navigationDestination(isPresented: $codeOpen) { codePage }
            .navigationDestination(isPresented: $webOpen) { websitesPage }
            .sheet(item: $qr) { p in SetupKeyQR(prefill: p) }
            .confirmationDialog(AccountsModel.isOld(e) ? KeyMenu.OldCopy.onlyOne : "Delete this login?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete from the KEY", role: .destructive) { deleteIt() }
                Button("Keep it", role: .cancel) {}
            } message: {
                Text(AccountsModel.isOld(e) ? "Deleting it leaves no password for \(KeyMenu.OldCopy.siteOf(e.site)) on your KEY. The KEY asks too." : KeyMenu.OldCopy.deleteKeepsOld + " The KEY asks too.")
            }
            .sheet(isPresented: $editing) { EntryEditor(entry: e, model: model) { editing = false; dismiss() } }
            .sheet(isPresented: $changing) { ChangePasswordView(entry: e, model: model) { changing = false; dismiss() } }
        }
        .onDisappear { code = "" }
    }

    /// Change password goes through the site first (the owner: the real way is through the site's account).
    private var changePage: some View {
        let host = KeyMenu.ChangeLink.host(e.site) ?? e.websites?.first.flatMap { KeyMenu.ChangeLink.host($0) }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TopBar(onBack: { changeOpen = false })
                    Text("Change password").font(Simple.title).foregroundStyle(Brand.ink)
                    numbered(KeyMenu.Login.changeSteps(android: false))
                    if let host {
                        BrandButton(title: opening ? "OPENING…" : "OPEN " + host.uppercased()) { open(host) }.disabled(opening)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium))
                        Text(KeyMenu.Login.keepsOld).font(Brand.font(14))
                    }
                    .foregroundStyle(Brand.grey).accessibilityElement(children: .combine)
                }
                .padding(.horizontal, 20).padding(.top, 8)
            }
            footRow("checkmark", "Already changed it on the site?", "Save the new password to your KEY") { changing = true }
                .disabled(!model.busy.isEmpty)
                .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    /// OPEN: the site's own change-password address where it serves one, else the site itself. A site that
    /// answers "found" to a made-up path is not believed. Asked only on this tap, of the site about to be opened.
    private func open(_ host: String) {
        opening = true
        Task {
            func status(_ address: String) async -> Int? {
                guard let u = URL(string: address) else { return nil }
                var r = URLRequest(url: u, timeoutInterval: 4)
                r.httpMethod = "GET"
                let session = URLSession(configuration: .ephemeral)      // no cookies, nothing kept
                return ((try? await session.data(for: r))?.1 as? HTTPURLResponse)?.statusCode
            }
            async let real = status(KeyMenu.ChangeLink.wellKnown(host))
            async let fake = status(KeyMenu.ChangeLink.madeUp(host))
            let served = KeyMenu.ChangeLink.served(wellKnown: await real, madeUp: await fake)
            opening = false
            if let u = URL(string: served ? KeyMenu.ChangeLink.wellKnown(host) : KeyMenu.ChangeLink.site(host)) { _ = await UIApplication.shared.open(u) }
        }
    }

    /// Add a sign-in code: the KEY scans the site's QR. The path is the KEY's own (VAULT > CODES > ADD A CODE > SCAN QR).
    private var codePage: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TopBar(onBack: { codeOpen = false })
                    Text("Add a sign-in code").font(Simple.title).foregroundStyle(Brand.ink)
                    numbered(KeyMenu.Login.addCodeSteps)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("ON YOUR KEY").font(Brand.font(13, .semibold)).tracking(1.5).foregroundStyle(Brand.brass)
                        HStack(spacing: 0) {
                            let path = KeyMenu.Login.addCodePath
                            ForEach(Array(path.enumerated()), id: \.offset) { i, name in
                                if i > 0 { Spacer(minLength: 2); Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Brand.faint); Spacer(minLength: 2) }
                                Text(name).font(Brand.font(14, .semibold)).lineLimit(1).fixedSize()
                                    .foregroundStyle(i == path.count - 1 ? Brand.onBrass : Brand.ink)
                                    .padding(.horizontal, 9).padding(.vertical, 8)
                                    .background(i == path.count - 1 ? Brand.brassFill : Brand.card).clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Simple.stripLine, lineWidth: 1))
                    .accessibilityElement(children: .ignore).accessibilityLabel(KeyMenu.Login.addCodeSpoken)
                }
                .padding(.horizontal, 20).padding(.top, 8)
            }
            footRow("qrcode", "No QR code on the site?", "Type its setup key, and this iPhone makes one") { qr = SetupKeyQR.Prefill(site: e.site, account: e.user) }
                .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    /// Websites, and passkeys when there are any: what the drop-down held, on its own page.
    private var websitesPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TopBar(onBack: { webOpen = false })
                    Text(model.passkeys(of: e).isEmpty ? "Websites" : "Websites and passkeys").font(Simple.title).foregroundStyle(Brand.ink)
                    accountParts
                    HStack(spacing: 8) {
                        Image(systemName: "lock").font(.system(size: 13, weight: .medium))
                        Text(KeyMenu.Login.foot).font(Brand.font(14))
                    }
                    .foregroundStyle(Brand.grey).frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
                .task {
                    // Sample run: an address the login already covers, refused on the page.
                    guard Demo.mode == "vault-websites" else { return }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    newSite = "signon." + NewPassword.family(e.websites?.first ?? e.site)
                    addSite()
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    proxy.scrollTo("websites", anchor: .center)
                }
            }
        }
        .background(Brand.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    /// 11az: the login's old copy, kept until the owner says the new one works.
    @State private var newSite = ""
    @State private var siteNote = ""          // what came of Add or Remove, under WEBSITES
    @State private var siteRefused = false
    @State private var joinNote = ""          // what came of Join, under SAME ACCOUNT?
    @State private var joinRefused = false
    @FocusState private var siteFocus: Bool

    /// An outcome where the owner is looking: a refusal in the warning colour with a mark.
    @ViewBuilder private func outcome(_ text: String, refused: Bool) -> some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: refused ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13)).foregroundStyle(refused ? Brand.danger : Brand.brass)
                Text(text).font(Brand.font(14, .semibold)).foregroundStyle(refused ? Brand.danger : Brand.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
    }
    private func addSite() {
        let w = newSite.trimmingCharacters(in: .whitespaces)
        siteFocus = false                     // the keyboard would sit on the answer
        Task {
            let why = await model.also(add: true, e, website: w)
            siteNote = why ?? "Added \(w)."; siteRefused = why != nil
            if why == nil { newSite = "" }
        }
    }

    private func sectionLabel(_ t: String) -> some View {
        Text(t).font(Brand.label).tracking(2).foregroundStyle(Brand.grey).padding(.top, 6)
    }
    private func pill(_ title: String, danger: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Text(title).font(Brand.font(13, .semibold)).foregroundStyle(danger ? Brand.danger : Brand.brass)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .overlay(Capsule().stroke(danger ? Brand.danger : Brand.brass, lineWidth: 1))
        }
        .disabled(!model.busy.isEmpty)
    }

    /// The account's other parts (issues #109 and #110): its websites, its
    /// passkeys, and logins that may be the same account.
    @ViewBuilder private var accountParts: some View {
        if !AccountsModel.isOld(e), e.id != nil {
            let keys = model.passkeys(of: e)
            if !keys.isEmpty {
                sectionLabel(keys.count == 1 ? "PASSKEY" : "PASSKEYS")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(keys.enumerated()), id: \.offset) { i, k in
                        if i > 0 { Divider().overlay(Brand.line) }
                        PasskeyLine(k: k)
                    }
                }
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if e.sited {
                sectionLabel("WEBSITES")
                VStack(alignment: .leading, spacing: 0) {
                    HStack { Text(e.site).font(Brand.body).foregroundStyle(Brand.ink).lineLimit(1); Spacer(); Text("Its name").font(Brand.small).foregroundStyle(Brand.grey) }
                        .padding(.horizontal, 14).frame(minHeight: 48)
                    ForEach(e.websites ?? [], id: \.self) { w in
                        Divider().overlay(Brand.line)
                        HStack {
                            Text(w).font(Brand.body).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer()
                            pill("Remove", danger: true) { Task { let why = await model.also(add: false, e, website: w); siteNote = why ?? "Removed \(w)."; siteRefused = why != nil } }
                        }
                        .padding(.horizontal, 14).frame(minHeight: 48)
                    }
                    Divider().overlay(Brand.line)
                    HStack(spacing: 10) {
                        TextField("Add a website, like my.example.com", text: $newSite)
                            .font(Brand.body).foregroundStyle(Brand.ink)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .focused($siteFocus).submitLabel(.done)
                            .onSubmit { if newSite.trimmingCharacters(in: .whitespaces).count >= 3 { addSite() } }
                            .onChange(of: newSite) { _, _ in if siteRefused { siteNote = ""; siteRefused = false } }
                        pill("Add") { addSite() }
                        .disabled(newSite.trimmingCharacters(in: .whitespaces).count < 3)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 52)
                }
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                outcome(siteNote, refused: siteRefused).id("websites")
                if e.websites == nil {
                    Text("The KEY has not read this login's websites since it was unlocked. They show after the next sign-in or list read.")
                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("The KEY offers this login on its name and on each website here, on every address of that site.")
                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
            }
            let same = model.sameAccountCandidates(e)
            if !same.isEmpty {
                sectionLabel("SAME ACCOUNT?")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(same.enumerated()), id: \.offset) { i, o in
                        if i > 0 { Divider().overlay(Brand.line) }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.site).font(Brand.body).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                                Text(o.user.isEmpty ? "(no username)" : o.user).font(Brand.small).foregroundStyle(Brand.grey).lineLimit(1)
                            }
                            Spacer()
                            pill("Join") { Task { let why = await model.merge(keep: e, other: o); joinNote = why ?? "Joined: \(o.site) is now one of this login's websites."; joinRefused = why != nil } }
                        }
                        .padding(.horizontal, 14).frame(minHeight: 56)
                    }
                }
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                outcome(joinNote, refused: joinRefused)
                Text("Join makes them one login with both websites. The KEY keeps the newer password and the other as the old copy, and asks you to hold ENTER first.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            if !model.asking.isEmpty, model.busy.hasPrefix("Adding") || model.busy.hasPrefix("Removing") || model.busy.hasPrefix("Joining") {
                WaitCard(title: "Check your KEY", detail: model.asking)
            }
            // A join takes the other login off the list, and its card with it: say so here.
            if same.isEmpty { outcome(joinNote, refused: joinRefused) }
        }
    }

    private func oldSection(_ old: AppChannel.ListEntry) -> some View {
        // The same three answers as the Vault page's card (firmware issue #184).
        VStack(alignment: .leading, spacing: 12) {
            Text(KeyMenu.OldCopy.cardTitle(1)).font(Brand.label).tracking(2).foregroundStyle(Brand.brass)
            Text("You changed this password. The KEY is keeping the old one until you say whether the site took the new one.")
                .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            if let h = old.health, h.breached || h.reused {
                HStack(spacing: 6) {
                    if h.breached { Pill("Old one seen in a breach", tone: .bad) }
                    if h.reused { Pill("Old one reused", tone: .warn) }
                }
            }
            ThreeAnswers(model: model, login: e, old: old, note: $oldNote, test: { signIn() })
            if !model.asking.isEmpty && (model.busy == "Deleting…" || model.busy == "Putting it back…") { WaitCard(title: "Check your KEY", detail: model.asking) }
            if !oldNote.isEmpty { Text(oldNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
            Text(KeyMenu.OldCopy.hint).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// An old copy whose login is gone (firmware issue #184): it is the only password for its site.
    private var onlyOneSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(KeyMenu.OldCopy.onlyOne).font(Brand.font(17, .semibold)).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            Text(KeyMenu.OldCopy.onlyOneMore).font(Brand.font(14)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            BrandButton(title: model.busy == "Putting it back…" || model.busy == "Saving…" ? "WAITING FOR THE KEY…" : KeyMenu.OldCopy.putItBack, filled: true) {
                oldNote = ""
                Task { if let why = await model.putBack(e, only: true) { oldNote = why } else { dismiss() } }
            }
            .disabled(!model.busy.isEmpty || e.id == nil)
            if !model.asking.isEmpty && (model.busy == "Putting it back…" || model.busy == "Saving…") { WaitCard(title: "Check your KEY", detail: model.asking) }
            if !oldNote.isEmpty { Text(oldNote).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(16)
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.danger.opacity(0.5), lineWidth: 1))
    }

    /// Delete says first what it leaves or takes: an old copy stays behind a deleted login, and an old
    /// copy with no login is the only password for its site (firmware issue #184).
    private func askDelete() {
        if model.oldCopy(of: e) != nil || (AccountsModel.isOld(e) && !model.isNested(e)) { confirmDelete = true } else { deleteIt() }
    }

    private func deleteIt() {
        manageNote = ""
        Task {
            if let why = await model.delete([e]) { manageNote = why } else { dismiss() }
        }
    }

    private func checkOne() {
        checkNote = ""
        Task { checkNote = await model.checkOne(e) }
    }

    private func getCode() {
        codeWorking = true
        code = ""; codeNote = ""
        Task {
            switch await model.code(e) {
            case .success(let c): code = c; codeNote = ""
            case .failure(let f): codeNote = f.description
            }
            codeWorking = false
        }
    }

    private func signIn() {
        working = true
        status = ""
        Task {
            let why = await model.show(e)
            working = false
            if let why { status = why; return }
            status = "On the KEY's screen. Opening \(e.site)…"
            guard let url = URL(string: e.site.hasPrefix("http") ? e.site : "https://\(e.site)"),
                  let top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
            var t = top
            while let p = t.presentedViewController { t = p }
            let sf = SFSafariViewController(url: url)
            sf.preferredBarTintColor = UIColor(Brand.bg)
            sf.preferredControlTintColor = UIColor(Brand.brass)
            t.present(sf, animated: true)
        }
    }

    private struct Line: View {
        let title: String, text: String, bad: Bool
        init(_ t: String, _ x: String, bad: Bool) { title = t; text = x; self.bad = bad }
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.font(14, .semibold)).foregroundStyle(bad ? Brand.danger : Brand.ink)
                Text(text).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    /// A Fix it step: a row that opens to say how (28 Nov).
    private struct Step: View {
        let n: Int
        @Binding var open: Int
        let urgent: Bool
        let title: String, short: String, text: String
        var body: some View {
            Button { open = open == n ? 0 : n } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text("\(n)").font(Brand.font(13, .bold)).foregroundStyle(urgent ? Brand.danger : Brand.ink)
                        .frame(width: 28, height: 28).background((urgent ? Brand.danger : Brand.ink).opacity(0.14)).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                        Text(open == n ? text : short).font(Brand.small).foregroundStyle(Brand.grey)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: open == n ? "chevron.down" : "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey).padding(.top, 6)
                }
                .padding(14).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Add or edit an entry (11ax, issue #30)

/// The KEY shows the entry (NEW ENTRY or CHANGE ENTRY) and saves it on a held
/// ENTER. The password goes to the KEY encrypted on the app channel and is
/// never shown back: an edit with the password box empty keeps the old one.
struct EntryEditor: View {
    let entry: AppChannel.ListEntry?          // nil: a new entry
    @ObservedObject var model: AccountsModel
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var site = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var note = ""
    @State private var reveal = false
    @State private var status = ""
    @State private var working = false
    @State private var made = false           // the password in the box was made here
    @State private var pastedAt: Int?         // the clipboard's change count when PASTE put its text in the box

    @State private var noteOpen = false       // "Add a note" is a drop-down (firmware issue #165)
    private var blocked: Bool { working || site.trimmingCharacters(in: .whitespaces).isEmpty || (entry == nil && pass.isEmpty) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(working ? "Hold ENTER on your KEY" : entry == nil ? "New account" : "Edit account").font(Simple.title).foregroundStyle(Brand.ink)
                        if working {
                            // The KEY's step is the whole page: what it shows, and that nothing changes without ENTER.
                            KeyWait(prompt: entry == nil ? .newEntry : .changeEntry, site: site.trimmingCharacters(in: .whitespaces), asking: model.asking)
                        } else {
                            field("SITE", text: $site, hint: "example.com", kind: .URL)
                            field("USERNAME", text: $user, hint: "you@example.com", kind: .emailAddress)
                            if entry != nil && (entry?.user ?? "").isEmpty {
                                Text("The KEY listed no username for this entry. What you type here replaces it; leave it empty only if the entry has none.")
                                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                            }
                            if entry == nil {
                                PasswordBox(pass: $pass, reveal: $reveal, pastedAt: $pastedAt, made: $made, hint: "Type or paste it", working: working)
                                if made {
                                    Text("Copied for 2 minutes once the KEY saves it, to paste into the site.")
                                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                Text("To change the password, use Change password on the login's page.")
                                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                            }
                            DropHeader(icon: "sf:text.alignleft", title: entry == nil ? "Add a note" : "Note", open: noteOpen) { noteOpen.toggle() }
                            // Where the password came from, and its date (firmware issue #167: these were on the login's page).
                            if let e = entry {
                                let from = e.health?.origin == 3 ? "Imported from another password manager" : e.health?.origin == 1 ? "Made on this KEY" : nil
                                let when = e.updatedText.map { "Updated " + $0 }
                                if let line = [from, when].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                                    Text(line).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if noteOpen { field(nil, text: $note, hint: entry == nil ? "Optional" : "Leave empty to keep it", kind: .default) }
                            if noteOpen || overLimit { Text(sizeLine).font(Brand.small).foregroundStyle(overLimit ? Brand.danger : Brand.faint) }
                        }
                        if !status.isEmpty { Text(status).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                    }
                    .padding(20)
                }
                if !working {
                    BrandButton(title: entry == nil ? "ADD TO THE KEY" : "SAVE ON THE KEY") { save() }
                        .disabled(blocked).padding(.horizontal, 20).padding(.bottom, 20)
                }
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { CircleButton(action: { dismiss() }).disabled(working) } }
        }
        .interactiveDismissDisabled(working)
        .onAppear { if let e = entry, site.isEmpty { site = e.site; user = e.user } }
        .onDisappear { pass = "" }
    }

    private var bytes: Int { [site, user, pass, note].reduce(0) { $0 + $1.utf8.count } }
    private var overLimit: Bool { bytes > AppChannel.pwAllMax }
    private var sizeLine: String { "\(bytes) of \(AppChannel.pwAllMax) bytes the KEY holds per entry" }

    private func field(_ label: String?, text: Binding<String>, hint: String, kind: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label { Text(label).font(Brand.font(13, .semibold)).tracking(1.5).foregroundStyle(Brand.grey) }
            TextField("", text: text, prompt: Text(hint).foregroundColor(Brand.grey))
                .keyboardType(kind).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(Brand.font(17)).foregroundStyle(Brand.ink).tint(Brand.brass)
                .padding(.horizontal, 16).frame(minHeight: 54)
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
                .accessibilityLabel(label ?? "Note")
        }
    }

    private func save() {
        working = true
        status = ""
        let s = site.trimmingCharacters(in: .whitespaces), u = user.trimmingCharacters(in: .whitespaces)
        Task {
            // An edit never carries a password (firmware issue #133): Change password does that, keeping the old one.
            let why = await model.save(id: entry?.id, site: s, user: u, pass: entry == nil ? pass : "", note: note, flags: nil)
            working = false
            if let why { status = why; return }
            if entry == nil, made, !pass.isEmpty {
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: pass]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            } else if entry == nil {
                PasswordBox.clearIfStill(pastedAt)
            }
            pass = ""
            done()
        }
    }
}


// MARK: - A password the owner brings (firmware issue #133, 21 Dec 2026)

/// The password box of New account and Change password: typed, pasted with the system's Paste button
/// (no "Allow Paste" question), or made here. Nothing in it is kept past the page.
struct PasswordBox: View {
    @Binding var pass: String
    @Binding var reveal: Bool
    @Binding var pastedAt: Int?
    @Binding var made: Bool
    var hint: String
    var working: Bool

    var label = "PASSWORD"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(Brand.font(13, .semibold)).tracking(1.5).foregroundStyle(Brand.grey)
            HStack(spacing: 0) {
                Group {
                    if reveal { TextField("", text: $pass, prompt: Text(hint).foregroundColor(Brand.grey)) } else { SecureField("", text: $pass, prompt: Text(hint).foregroundColor(Brand.grey)) }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(Brand.font(17)).foregroundStyle(Brand.ink).tint(Brand.brass)
                .onChange(of: pass) { _, _ in if typedSince { pastedAt = nil; made = false }; typedSince = true }
                .accessibilityLabel(label.capitalized)
                Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye").font(.system(size: 18)).foregroundStyle(Brand.brass).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel(reveal ? "Hide password" : "Show password")
            }
            .padding(.leading, 16).padding(.trailing, 4).frame(minHeight: 54)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
            HStack(spacing: 8) {
                // The system's own Paste button, so iOS asks nothing (firmware issue #133).
                PasteButton(payloadType: String.self) { got in
                    let text = (got.first ?? "").trimmingCharacters(in: .newlines)
                    DispatchQueue.main.async {
                        guard !text.isEmpty else { return }
                        typedSince = false
                        pass = text; made = false
                        pastedAt = UIPasteboard.general.changeCount
                    }
                }
                .labelStyle(.titleAndIcon).buttonBorderShape(.roundedRectangle(radius: 14)).tint(Brand.brassFill)
                .frame(minHeight: 48)
                .disabled(working)
                ChipButton(icon: "sf:wand.and.stars", title: made ? "Make another" : "Make a strong one") {
                    typedSince = false
                    pass = NewPassword.make(NewPassword.Rules()); made = true; reveal = true; pastedAt = nil
                }
                .disabled(working)
            }
            if pastedAt != nil {
                Text("Pasted. Cleared from the clipboard once the KEY saves it.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    @State private var typedSince = true

    /// After a save: clear the clipboard if it still holds what PASTE took (nothing was copied since). true if cleared.
    @discardableResult
    static func clearIfStill(_ pastedAt: Int?) -> Bool {
        guard let at = pastedAt, UIPasteboard.general.changeCount == at else { return false }
        UIPasteboard.general.items = []
        return true
    }
}

/// A login's page > Change password: one box, the old password kept until the new one works.
struct ChangePasswordView: View {
    let entry: AppChannel.ListEntry
    @ObservedObject var model: AccountsModel
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pass = ""
    @State private var reveal = false
    @State private var pastedAt: Int?
    @State private var made = false
    @State private var keepOld = true
    @State private var working = Demo.mode == "vault-change-key"      // sample run: the KEY's step
    @State private var status = ""
    @State private var saved: String?

    @State private var showing: BtcInfo?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(saved != nil ? "Changed on the KEY" : working ? "Hold ENTER on your KEY" : "Change password").font(Simple.title).foregroundStyle(Brand.ink)
                        if let saved {
                            Text(saved).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                        } else if working {
                            KeyWait(prompt: .changeEntry, site: entry.site, asking: model.asking)
                        } else {
                            HStack(spacing: 12) {
                                SiteTile(site: entry.site, size: 36)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(entry.site).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.7)
                                    Text(entry.user.isEmpty ? "No username" : entry.user).font(Brand.font(14)).foregroundStyle(Brand.grey).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
                            PasswordBox(pass: $pass, reveal: $reveal, pastedAt: $pastedAt, made: $made, hint: "Type or paste it", working: working, label: "NEW PASSWORD")
                            HStack(spacing: 4) {
                                Text("Keep the old one as a spare").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                InfoButton(label: "About the spare copy") { showing = .spare }
                                Toggle("Keep the old one as a spare", isOn: $keepOld).labelsHidden().tint(Brand.brass)
                            }
                            .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 6)
                            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
                            if tooLong { Text(sizeLine).font(Brand.small).foregroundStyle(Brand.danger) }
                        }
                        if !status.isEmpty { Text(status).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
                    }
                    .padding(20)
                }
                if saved != nil {
                    BrandButton(title: "DONE", filled: true) { done() }.padding(.horizontal, 20).padding(.bottom, 20)
                } else if !working {
                    BrandButton(title: "CHANGE ON THE KEY") { change() }
                        .disabled(pass.isEmpty || tooLong).padding(.horizontal, 20).padding(.bottom, 20)
                }
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { CircleButton(action: { saved == nil ? dismiss() : done() }).disabled(working) } }
            .sheet(item: $showing) { InfoSheet(info: $0) }
        }
        .interactiveDismissDisabled(working)
        .onDisappear { pass = "" }
    }

    private var bytes: Int { pass.utf8.count }
    private var tooLong: Bool { bytes > 128 }
    private var sizeLine: String { "\(bytes) of 128 bytes the KEY holds for a password" }

    private func change() {
        working = true
        status = ""
        Task {
            // Keep-old is PW_SAVE's flag 0x01. If the KEY already holds an old copy for this login (0x17: an
            // earlier change not yet confirmed), the change is asked again without a second copy.
            var why = await model.save(id: entry.id, site: entry.site, user: entry.user, pass: pass, note: "", flags: keepOld ? 0x01 : nil)
            var second = false
            if why != nil, keepOld, model.lastFailReason == 0x17 {
                second = true
                status = "The KEY is already keeping an old copy for this login, so it asks once more to save this one without a second copy. Hold ENTER again."
                why = await model.save(id: entry.id, site: entry.site, user: entry.user, pass: pass, note: "", flags: nil)
            }
            working = false
            if let why { status = why; return }
            var lines = "The KEY has the new password for \(entry.site)."
            if keepOld { lines += second ? " The old copy it was already keeping is still there until you tap It works." : " It is keeping the old one until you tap It works on the Accounts page." }
            if made {
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: pass]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                lines += " The new password is copied for 2 minutes (this iPhone only) to paste into the site's form."
            } else if PasswordBox.clearIfStill(pastedAt) {
                lines += " The pasted password has been cleared from this iPhone's clipboard."
            }
            pass = ""
            saved = lines
        }
    }
}

/// Pills that wrap onto the next line instead of squeezing (17 Nov).
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > w { y += line + spacing; x = 0; line = 0 }
            x += s.width + spacing; line = max(line, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, w), height: y + line)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > b.minX, x + s.width > b.maxX { y += line + spacing; x = b.minX; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; line = max(line, s.height)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
