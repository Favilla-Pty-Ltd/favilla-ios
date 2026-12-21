// VaultSettings.swift - the vault courier's app side: the KEY's asks, the
// buttons, the Backup page in Settings (10 Nov 2026).
//
// Firmware issue #131 (19 Dec 2026): backup and restore are in VAULT mode only.
// The courier runs on a VAULT session (KeySession; HELLO life 2, the VAULT PIN
// in), never on the Nostr client's link. It runs when:
//   - a 0xBB nudge with bit0 (back up) or bit1 (restore) arrives on a VAULT session,
//   - VAULT_INFO, sent once per VAULT session with the PIN in, has an asked bit set,
//   - the owner taps BACK UP NOW or RESTORE.
// Never because dirty is 1: the KEY decides when a backup is due.
// Only the main app does this; the AutoFill sheet never sets KeySession.onVaultAsk.

import Foundation
import SwiftUI
import UIKit

/// One background task, ended once whichever comes first: the run's end or iOS's expiry.
@MainActor
final class BackgroundHold {
    var id = UIBackgroundTaskIdentifier.invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id); id = .invalid
    }
}

/// Whoever holds the VAULT session on screen (the Accounts page): the courier
/// borrows that session, one request at a time, and keeps the page's own work off it.
@MainActor
protocol VaultHost: AnyObject {
    func withKey<T>(_ label: String, wait: TimeInterval, _ work: @escaping (KeySession) async -> T) async throws -> T
}

@MainActor
final class VaultService: ObservableObject {
    static let shared = VaultService()
    @Published private(set) var info: Vault.Info?
    @Published private(set) var busy = ""        // what's running, or empty
    @Published private(set) var status = ""
    /// The running step, for the page (issue #59). nil when nothing runs.
    @Published private(set) var step: Vault.Step?
    /// The run that is showing: a backup or a restore.
    @Published private(set) var runIsBackup = true
    /// A good result shows for a moment, then the steps close by themselves; a failure stays.
    @Published private(set) var doneOK = false
    @Published private(set) var log: [String] = []
    private var lastAsk: (UInt8, Date)?
    /// The Accounts page while it is on screen; nil: the courier opens its own session.
    weak var host: VaultHost?
    private var checking = false
    private var infoSession: ObjectIdentifier?

    /// One VAULT session for `work`: the Accounts page's, or one opened for this and closed after.
    /// Also used by the browser link (firmware issue #136), so one thing talks to the KEY at a time.
    func withKey<T>(_ label: String, wait: TimeInterval, _ work: @escaping (KeySession) async -> T) async throws -> T {
        if let h = host { return try await h.withKey(label, wait: wait, work) }
        guard let c = Credentials.load() else { throw Vault.Failure("Pair the app with the KEY first (PAIR THE APP on the home screen).") }
        let s = KeySession(c)       // open() sets the KEY's clock (TIME): the KEY signs the backup with it
        do { try await s.open() } catch { s.close(); throw error }
        let out = await work(s)
        s.close()
        return out
    }

    /// HELLO on the session: the KEY's life (1 VAULT, PIN not in; 2 VAULT; 3 and 4 not VAULT).
    nonisolated private static func life(_ s: KeySession) async -> UInt8? {
        guard let a = try? await s.request(AppChannel.cHello, Data(), timeout: 6), a.rsp == AppChannel.rHello, a.body.count >= 2 else { return nil }
        KeyLife.heard(helloBody: a.body, from: "vault backup")
        return a.body[a.body.startIndex + 1]
    }

    /// The Accounts page has a VAULT session with the PIN in: VAULT_INFO, once per session.
    func sessionUp(_ s: KeySession) {
        let id = ObjectIdentifier(s)
        guard infoSession != id else { return }
        infoSession = id
        refresh(wait: 90)
    }

    private func note(_ s: String) {
        log.insert(ISO8601DateFormatter().string(from: Date()) + " " + s, at: 0)
        if log.count > 40 { log.removeLast() }
        Bunker.log("vault: " + s)
    }

    /// The KEY asked, on a nudge or in VAULT_INFO (bit0 back up, bit1 restore).
    /// The KEY keeps an ask for 2 minutes; one run per ask.
    func asked(_ bits: UInt8) {
        guard busy.isEmpty else { return }
        if let (b, at) = lastAsk, b == bits, Date().timeIntervalSince(at) < 120 { return }
        lastAsk = (bits, Date())
        if bits & 1 != 0 { run(backup: true, why: "the KEY asked") } else if bits & 2 != 0 { run(backup: false, why: "the KEY asked") }
    }

    /// VAULT_INFO: the last backup, "changes since", and whether the KEY is asking.
    func refresh(wait: TimeInterval = 10) {
        guard busy.isEmpty, !checking, Credentials.isPaired else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                let r: Result<Vault.Info, Vault.Failure> = try await withKey("Asking the KEY about its backup…", wait: wait) { s in
                    let l = await VaultService.life(s)
                    if let why = Vault.gate(life: l) { return .failure(Vault.Failure(why)) }
                    do { return .success(try await Vault.info(s)) } catch { return .failure(Vault.Failure(Vault.said("\(error)", life: l))) }
                }
                switch r {
                case .success(let i):
                    info = i; status = ""
                    // An asked bit, never dirty alone (issue #131): the KEY decides when a backup is due.
                    if i.asked & 3 != 0 { note(String(format: "VAULT_INFO: the KEY asks %02x", i.asked & 3)); asked(i.asked & 3) }
                case .failure(let f):
                    status = f.description
                }
            } catch { status = "\(error)" }
        }
    }

    func run(backup: Bool, why: String) {
        guard busy.isEmpty else { return }
        guard Credentials.isPaired else { status = "Pair the app with the KEY first (PAIR THE APP on the home screen)."; return }
        busy = backup ? "Backing up…" : "Restoring…"
        status = ""
        runIsBackup = backup; doneOK = false; step = .checking(0)
        // Issue #35: say whether iOS had the app in front.
        let where_ = UIApplication.shared.applicationState == .active ? "foreground" : "background"
        note((backup ? "backup" : "restore") + " started (\(why), app in the \(where_))")
        // Held from the KEY's ask until VAULT_DONE is sent (or the restore ends),
        // so iOS doesn't suspend the app between VAULT_GET and VAULT_DONE.
        let bg = BackgroundHold()
        bg.id = UIApplication.shared.beginBackgroundTask(withName: "vault") { [weak self] in
            MainActor.assumeIsolated {      // iOS calls this on the main thread
                self?.note("iOS ended the background time before the \(backup ? "backup" : "restore") finished")
                bg.end()
            }
        }
        if where_ == "background" {
            // In front, iOS gives the largest number there is instead of a time.
            let left = UIApplication.shared.backgroundTimeRemaining
            note(left > 86_400 ? "background time: none counted, iOS has the app in front" : String(format: "background time left: %.0f s", left))
        }
        Task {
            defer { busy = ""; bg.end() }
            let log: (String) -> Void = { [weak self] s in Task { @MainActor in self?.note(s) } }
            let at: (Vault.Step) -> Void = { [weak self] s in Task { @MainActor in if self?.busy.isEmpty == false { self?.step = s } } }
            let out: Vault.Outcome
            do {
                out = try await withKey(backup ? "Backing up…" : "Restoring…", wait: 90) { s in
                    let l = await VaultService.life(s)
                    if let why = Vault.gate(life: l) { return Vault.Outcome.failed(why) }
                    let o = backup ? await Vault.backup(s, log: log, step: at) : await Vault.restoreOnly(s, log: log, step: at)
                    if case .failed(let w) = o { return Vault.Outcome.failed(Vault.said(w, life: l)) }
                    return o
                }
            } catch { out = .failed("\(error)") }
            step = nil
            if case .failed = out {} else {
                doneOK = true
                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); if self.busy.isEmpty { self.doneOK = false } }
            }
            switch out {
            case .backedUp(let i):
                info = i ?? info
                status = "Backed up to \(i?.host ?? info?.host ?? "the vault relay")."
                note("backed up")
            case .restored(let added, let removed, let result):
                status = result == 0 ? "Restored: \(added) added, \(removed) removed." : Vault.words(result)
                note("restored: result \(result), \(added) added, \(removed) removed")
                refresh()
            case .failed(let why):
                status = Vault.cutShort(why, backup: backup)
                note("failed: \(why)")
            }
        }
    }
}

