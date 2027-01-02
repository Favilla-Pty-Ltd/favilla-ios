// BunkerLinkView.swift - the AutoFill sheet's run and page for a bunker:// link
// (firmware issue #189). The bytes and the rules are in BunkerLink.swift.

import Foundation
import SwiftUI

// MARK: - The run and the sheet's page

@MainActor
final class BunkerLinkRun: ObservableObject {
    enum Phase: Equatable { case name, working, openFirst, failed }
    @Published var phase: Phase = .name
    @Published var name = ""
    @Published private(set) var line = ""
    @Published private(set) var failure = ""
    /// Steps for the sheet's own log (LastRequest): never the link, never the secret.
    private(set) var lines: [String] = []
    /// The finished link, held only until it is filled. Never logged, never stored.
    private var link: String?
    private var task: Task<Void, Never>?
    /// Called with the link when it may go into the box.
    var onLink: ((String) -> Void)?

    private func note(_ s: String) { lines.append(s) }

    func sample(_ m: String) {
        name = "coracle.social"
        switch m {
        case "x-bunker-key": phase = .working; line = BunkerLink.Words.press
        case "x-bunker-open": phase = .openFirst
        case "x-bunker-failed": phase = .failed; failure = BunkerLink.Words.notNostr
        default: phase = .name
        }
    }

    func start() {
        guard task == nil else { return }
        let label = BunkerLink.label(name)
        failure = ""; phase = .working; line = BunkerLink.Words.connecting
        note("Sign-in link asked for (name shown on the KEY: \(label))")
        task = Task { [weak self] in
            defer { Task { @MainActor in self?.task = nil } }
            guard Bunker.on else { self?.fail(BunkerLink.Words.turnOn, "Sign for other apps is off"); return }
            guard let creds = Credentials.load() else { self?.fail("This iPhone isn't paired with your KEY. Open Favilla to pair.", "not paired"); return }
            let s = KeySession(creds)
            // The relays are asked while the KEY waits for ENTER, so the link gets the three that answer best.
            let known = Bunker.Info.load()?.relays ?? []
            let checking = Task { await BunkerLink.checkAll(known) }
            do {
                try await s.open()
                self?.note("Connected; asking the KEY")
                self?.line = BunkerLink.Words.press
                // One connection from 0x5C to 0x5D: a disconnect wipes the held link.
                let got = try await BunkerLink.mint(name: label, via: s) { shown in
                    Task { @MainActor in self?.line = shown ? BunkerLink.Words.press : BunkerLink.Words.pressMenu }
                }
                s.close()
                var found = await checking.value
                let unasked = got.info.relays.filter { found[$0] == nil }
                if !unasked.isEmpty { for (r, c) in await BunkerLink.checkAll(unasked) { found[r] = c } }
                self?.note("Relays: " + BunkerLink.checkLine(found))
                // The best three that answer. Never none: with nothing answering, the KEY's first three go in.
                let chosen = BunkerLink.pick(got.info.relays, checks: BunkerLink.storedChecks)
                guard let url = BunkerLink.url(bunkerKey: got.bunkerKey, relays: chosen, secret: got.secret) else {
                    self?.fail("The KEY's link couldn't be put together. Try again.", "link not built (\(got.info.relays.count) relays)"); return
                }
                self?.note("Allowed on the KEY; in the link: " + chosen.map { $0.replacingOccurrences(of: "wss://", with: "") }.joined(separator: ", "))
                self?.line = BunkerLink.Words.listening
                // Listen before the text goes in: Continue can be pressed a second later with Favilla behind.
                let why = await BunkerLink.makeHeardWhy(got.info, bunkerKey: got.bunkerKey)
                let heard = why.isEmpty
                self?.note(heard ? "Push bridge: the new key is registered" : "Push bridge: not confirmed (\(why)); asking the owner to open Favilla")
                if heard { self?.onLink?(url) } else { self?.link = url; self?.phase = .openFirst }
            } catch {
                s.close()
                checking.cancel()
                self?.fail((error as? KeySession.Failure)?.description ?? "Couldn't reach your KEY. Check it's on and near this iPhone.", "failed: \(error)")
            }
        }
    }

    private func fail(_ text: String, _ log: String) { note(log); failure = text; phase = .failed }

    /// The owner read "Open Favilla, then press Continue" and fills the link.
    func fillAnyway() { if let l = link { link = nil; onLink?(l) } }
    func again() { failure = ""; phase = .name }
    func leave() { task?.cancel(); task = nil; link = nil }
}

struct BunkerLinkView: View {
    @ObservedObject var run: BunkerLinkRun
    var onClose: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Lockup(mark: 22, word: 15)
                Spacer()
                Button("Close", action: onClose).font(Brand.body).foregroundStyle(Brand.grey).frame(minHeight: 44)
            }
            Text(BunkerLink.Words.title).font(Brand.headline).foregroundStyle(Brand.ink)
            switch run.phase {
            case .name:
                Text("What is the app called? Your KEY shows this name when it asks.").font(Brand.body).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                TextField("coracle.social", text: $run.name)
                    .font(Brand.font(20, .semibold)).foregroundStyle(Brand.ink)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                    .focused($typing)
                    .onSubmit { run.start() }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Brand.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.brass.opacity(0.5), lineWidth: 1))
                Text(BunkerLink.Words.whatItIs).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "ASK MY KEY") { typing = false; run.start() }
            case .working:
                let asking = run.line == BunkerLink.Words.press || run.line == BunkerLink.Words.pressMenu
                let listening = run.line == BunkerLink.Words.listening
                VStack(alignment: .leading, spacing: 14) {
                    StepRow(text: asking || listening ? "Connected to your KEY" : BunkerLink.Words.connecting, state: asking || listening ? 2 : 1)
                    StepRow(text: asking ? run.line : listening ? "Allowed on your KEY" : BunkerLink.Words.press, state: listening ? 2 : asking ? 1 : 0)
                    StepRow(text: BunkerLink.Words.listening, state: listening ? 1 : 0)
                    StepRow(text: "The link goes into the box", state: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("NEW APP").font(Brand.label).tracking(2).foregroundStyle(Brand.grey)
                    Text(BunkerLink.label(run.name)).font(Brand.font(26, .bold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.6)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                Text(BunkerLink.Words.keyShows).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            case .openFirst:
                Text(BunkerLink.Words.openFirst).font(Brand.font(22, .bold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text(BunkerLink.Words.openFirstWhy(device: "iPhone")).font(Brand.body).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: BunkerLink.Words.fill) { run.fillAnyway() }
            case .failed:
                Text("No link made").font(Brand.font(22, .bold)).foregroundStyle(Brand.ink)
                Text(run.failure).font(Brand.body).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "TRY AGAIN") { run.again() }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Brand.bg)
        .onDisappear { run.leave() }
    }
}
