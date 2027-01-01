// ScannedByKey.swift - a Nostr app's sign-in code that the KEY scanned itself
// (firmware issue #183, KEY 11js, 1 Jan 2027). In Bluetooth mode the KEY has
// no relay, so after the owner's ENTER the iPhone finishes it: it asks
// BUNKER_SCANNED (0x62) for the app's name, client key, bunker key and relays,
// collects the KEY's answer with 0x3C and publishes it on those relays, keeps
// the relays so the bunker listens there, and turns "Sign for other apps" on
// if it was off, saying so.
//
// When it asks: when a nudge says so (bit3 of its third byte, before the next
// poll), once after each connect, and when Favilla comes to the front (the
// KEY's scan stops Bluetooth, and its screen says "Now open Favilla"). With
// Sign for other apps on, the link is kept up and dialled again by itself.
// With it off and no Nostr client running there is no link, so coming to the
// front looks for the KEY over Bluetooth, three tries at most.
//
// The order of work (the bench of 1 Jan 2027: the other app sends its first
// request the moment it has the answer, and nobody was listening): listen on
// the app's relays for its new bunker key, with the subscriptions up, and tell
// the push bridge the key; only then collect the KEY's answer and publish it,
// on every relay named. The page says "Signed in" only once the app has asked
// the KEY something. All of it carries on with Favilla behind another app.
//
// A TEST (Parked.signInWithFavilla).

import Foundation
import SwiftUI
import UIKit

@MainActor
final class ScannedByKey: ObservableObject {
    static let shared = ScannedByKey()

    enum Stage { case sending, waiting, signedIn, silent, notCollected, notTaken }
    /// What the page shows. One at a time: a new scan replaces the last.
    struct Outcome: Equatable {
        var name: String; var stage: Stage; var turnedOn: Bool; var at: Date
        /// notTaken: the relays that did not take the answer, how many tries, and until when it is tried again.
        var faults: [String] = []
        var tries = 0
        var until: Date?
    }
    @Published private(set) var outcome: Outcome?

    private var running = false
    private var lastAsk = Date.distantPast
    private var front: Task<Void, Never>?
    private var closePage: (() -> Void)?
    private var pageOpen = 0
    private var presented = Date.distantPast
    /// The page says when it is on screen.
    func page(open: Bool) { pageOpen = max(0, pageOpen + (open ? 1 : -1)); if !open, pageOpen == 0 { pageClosed() } }
    /// The answers already carried, by client and bunker key: the KEY gives the same answer for 5 minutes.
    private var done: Set<String> = []

    private var offered: Bool {
        Parked.signInWithFavilla && Credentials.isPaired && KeyRoute.current == .bluetooth && !PairingRun.active && Demo.mode == nil
    }

    /// Favilla came to the front, or left it.
    func appActive(_ yes: Bool) {
        front?.cancel(); front = nil
        guard yes, offered else { return }
        // A result from more than a minute ago is not what the owner came for: the page goes.
        if let o = outcome, o.stage != .sending, o.stage != .waiting, o.until == nil, Date().timeIntervalSince(o.at) > 60 { dismiss() }
        // Sign for other apps on: the link is kept up, and every connect asks.
        if Bunker.on { ask("Favilla opened"); return }
        front = Task { [weak self] in
            for pause in [0.0, 6, 8] {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if await self.run("Favilla opened") { return }
            }
        }
    }

    /// Ask the KEY whether it scanned a code. Quiet when there is nothing, or the KEY is not there.
    func ask(_ why: String) {
        guard offered else { return }
        // One at a time. A scan made meanwhile is not lost: the KEY nudges every 3 s until it is asked.
        if running { return }
        guard why == "nudge" || Date().timeIntervalSince(lastAsk) > 6 else { return }
        Task { _ = await run(why) }
    }

    /// The page is gone.
    private func pageClosed() {
        closePage = nil
        if let o = outcome, o.stage != .sending, o.stage != .waiting { outcome = nil; pending = nil; retry?.cancel(); retry = nil }
    }

    private func dismiss() { let c = closePage; closePage = nil; outcome = nil; c?() }

    private func show(_ o: Outcome) {
        outcome = o
        // The page is up (or on its way): it follows `outcome`, so the newest scan replaces the last.
        guard pageOpen == 0, Date().timeIntervalSince(presented) > 4 else { return }
        presented = Date()
        LinkOpener.shared.present(tries: 10) { [weak self] close in
            self?.closePage = close
            return AnyView(SignInWithFavillaView(byKey: true, onClose: close))
        }
    }

    /// True when the KEY answered (with an app or with "nothing"): no need to look again.
    @discardableResult
    private func run(_ why: String) async -> Bool {
        guard offered, !running else { return false }
        running = true; lastAsk = Date()
        defer { running = false }
        let link = NostrLink.shared
        let got: SignIn.Scanned
        do {
            guard let g = try await SignIn.scanned(via: link) else { return true }
            got = g
        } catch { return false }       // not in NOSTR over Bluetooth, locked or out of reach: nothing to finish
        let key = got.client + "|" + got.bunkerKey
        guard !done.contains(key) else { return true }
        done.insert(key)
        // From here every poll of the KEY's outbox keeps this app's answer for this run.
        SignIn.Answers.expect(client: got.client, bunkerKey: got.bunkerKey)
        defer { SignIn.Answers.settle(client: got.client, bunkerKey: got.bunkerKey) }
        // The rest goes on with Favilla behind another app (the code may be on this iPhone).
        let bg = UIApplication.shared.beginBackgroundTask(withName: "scanned") {}
        defer { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }
        Bunker.log("scanned by the KEY: an app to finish (\(why)), \(got.relays.count) relay\(got.relays.count == 1 ? "" : "s")")
        let wasOff = !Bunker.on
        var o = Outcome(name: got.name, stage: .sending, turnedOn: wasOff, at: Date())
        show(o)                                         // the newest scan is the one on screen
        // Where its answer goes, and where it will ask from: kept for as long as the app is paired.
        SignIn.storedRelays = SignIn.withRelays(SignIn.storedRelays, client: got.client, relays: got.relays)
        // Listen before answering: subscribed on its relays for the new bunker key, the push bridge told.
        let service = BunkerService.shared
        _ = await service.hold(client: got.client, bunkerKey: got.bunkerKey, relays: got.relays)
        // The KEY's answer: in its outbox, collected with 0x3C, asked for 20 s. Anything else there goes where it would have.
        let own = Bunker.Info.load()?.allRelays ?? []
        var strays: [Data] = []
        let answer = await SignIn.collect(bunkerKey: got.bunkerKey, client: got.client, via: link) { strays.append($0) }
        if !strays.isEmpty, !own.isEmpty { Task { _ = await Bunker.publish(strays, to: own) } }
        if let answer {
            // Kept in memory for as long as the KEY holds it (5 minutes), so a relay that did not
            // answer can be tried again without asking the KEY. Never logged, never stored.
            pending = Pending(got: got, answer: answer, until: Date().addingTimeInterval(SignIn.Words.holds), turnedOn: wasOff)
            retry?.cancel(); retry = nil
            await send()
            return true
        } else if service.heldAsks > 0 {
            // The app is asking already, so its answer reached it (an earlier poll carried it).
            Bunker.log("scanned by the KEY: no answer left to collect, and the app is already asking")
        } else {
            // Never asked again by itself: the KEY gives the same answer for 5 minutes, and asking
            // in a loop sent it to the app over and over (the bench of 1 Jan 2027).
            Bunker.log("scanned by the KEY: no answer in the KEY's outbox in 20 s")
            service.endHold()
            o.stage = .notCollected; o.at = Date(); outcome = o
            return true
        }
        await finish(o)
        return true
    }

    // MARK: - A relay that did not answer (the bench of 2 Jan 2027)

    private struct Pending { let got: SignIn.Scanned; let answer: Data; let until: Date; let turnedOn: Bool; var tries = 0 }
    private var pending: Pending?
    private var retry: Task<Void, Never>?
    private var sending = false

    /// The owner's TRY AGAIN: now, not at the next try.
    func tryAgain() {
        guard pending != nil, !sending else { return }
        retry?.cancel()
        retry = Task { await self.send() }
    }

    /// The answer to every relay the code named. None took it: the page names them, and it goes
    /// again every 20 s until the 5 minutes are up or the owner closes the page.
    private func send() async {
        guard var p = pending, !sending else { return }
        sending = true
        defer { sending = false }
        p.tries += 1; pending = p
        let name = p.got.name
        let mine = { [weak self] in self?.outcome?.name == name }
        var o = Outcome(name: p.got.name, stage: .sending, turnedOn: p.turnedOn, at: Date())
        o.tries = p.tries
        if p.tries == 1 || mine() { outcome = o }
        let bg = UIApplication.shared.beginBackgroundTask(withName: "scanned-send") {}
        defer { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }
        let faults = await BunkerService.shared.deliver(p.answer, client: p.got.client, bunkerKey: p.got.bunkerKey, relays: p.got.relays,
                                                        what: p.tries == 1 ? "scanned by the KEY" : "scanned by the KEY, try \(p.tries)")
        guard !Task.isCancelled else { return }
        if faults.isEmpty {
            pending = nil; retry = nil
            await finish(o)
            return
        }
        let more = Date().addingTimeInterval(SignIn.Words.retryEvery) < p.until
        o.stage = .notTaken; o.faults = faults.map { $0.relay }; o.until = more ? p.until : nil; o.at = Date()
        if p.tries == 1 || mine() { outcome = o }
        guard more, mine() else { pending = more ? pending : nil; return }
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SignIn.Words.retryEvery * 1e9))
            guard !Task.isCancelled else { return }
            await self?.send()
        }
    }

    /// The answer is with a relay: "Signed in" only once the app has asked the KEY something.
    private func finish(_ from: Outcome) async {
        var o = from
        o.faults = []; o.until = nil
        o.stage = .waiting; o.at = Date(); outcome = o
        let service = BunkerService.shared
        let asked = await service.firstAsk(within: SignIn.Words.patience)
        Bunker.log("scanned by the KEY: " + (asked ? "the app has asked its first question" : "the app has not asked anything in \(Int(SignIn.Words.patience)) s"))
        o.stage = asked ? .signedIn : .silent; o.at = Date()
        if outcome?.name == o.name, outcome?.stage == .waiting { outcome = o }
    }
}
