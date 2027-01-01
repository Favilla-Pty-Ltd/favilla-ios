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
// A TEST (Parked.signInWithFavilla). NOT RUN ON A PHONE YET.

import Foundation
import SwiftUI

@MainActor
final class ScannedByKey {
    static let shared = ScannedByKey()

    /// What the page says afterwards.
    struct Outcome { let name: String; let found: Bool; let published: Bool; let turnedOn: Bool }

    private var running = false
    private var again = false
    private var lastAsk = Date.distantPast
    private var front: Task<Void, Never>?
    /// The answers already carried, by client and bunker key: the KEY gives the same answer for 5 minutes.
    private var done: Set<String> = []

    private var offered: Bool {
        Parked.signInWithFavilla && Credentials.isPaired && KeyRoute.current == .bluetooth && !PairingRun.active && Demo.mode == nil
    }

    /// Favilla came to the front, or left it.
    func appActive(_ yes: Bool) {
        front?.cancel(); front = nil
        guard yes, offered else { return }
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
        if running { again = again || why == "nudge"; return }
        guard why == "nudge" || Date().timeIntervalSince(lastAsk) > 6 else { return }
        Task { _ = await run(why) }
    }

    /// True when the KEY answered (with an app or with "nothing"): no need to look again.
    @discardableResult
    private func run(_ why: String) async -> Bool {
        guard offered, !running else { return false }
        running = true; lastAsk = Date()
        defer {
            running = false
            if again { again = false; ask("nudge") }
        }
        let link = NostrLink.shared
        let got: SignIn.Scanned
        do {
            guard let g = try await SignIn.scanned(via: link) else { return true }
            got = g
        } catch { return false }       // not in NOSTR over Bluetooth, locked or out of reach: nothing to finish
        let key = got.client + "|" + got.bunkerKey
        guard !done.contains(key) else { return true }
        done.insert(key)
        Bunker.log("scanned by the KEY: an app to finish (\(why)), \(got.relays.count) relay\(got.relays.count == 1 ? "" : "s")")
        // Where its answer goes, and where it will ask from: kept for as long as the app is paired.
        SignIn.storedRelays = SignIn.withRelays(SignIn.storedRelays, client: got.client, relays: got.relays)
        let wasOff = !Bunker.on
        // The KEY's answer: in its outbox, collected with 0x3C. Anything else there goes where it would have.
        var found = false, published = 0
        let own = Bunker.Info.load()?.allRelays ?? []
        for _ in 0..<16 {
            guard let p = try? await link.request(Bunker.cPoll, Data(), timeout: 8), let replies = try? Bunker.replies(p).get() else { break }
            var strays: [Data] = []
            for m in replies.messages {
                if SignIn.isAnswer(m, bunkerKey: got.bunkerKey, client: got.client) { found = true; published += await Bunker.publish([m], to: got.relays) }
                else { strays.append(m) }
            }
            if !strays.isEmpty, !own.isEmpty { _ = await Bunker.publish(strays, to: own) }
            if found, !replies.more { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // From now the app's requests come by relay: the bunker carries them to the KEY. Turns it on if it was off.
        BunkerService.shared.signedIn()
        Bunker.log("scanned by the KEY: " + (!found ? "no answer in the KEY's outbox" : published > 0 ? "the answer is with the app's relays" : "no relay took the answer"))
        if !found { done.remove(key) }         // ask again at the next chance
        let outcome = Outcome(name: got.name, found: found, published: published > 0, turnedOn: wasOff)
        if LinkOpener.shared.signInOpen == 0 {
            LinkOpener.shared.present(tries: 10) { close in AnyView(SignInWithFavillaView(byKey: outcome, onClose: close)) }
        }
        return true
    }
}
