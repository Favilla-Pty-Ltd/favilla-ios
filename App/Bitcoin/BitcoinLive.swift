// BitcoinLive.swift - live wallet updates (6 Dec 2026, firmware issue #118), the way Sparrow does it.
//
// While BITCOIN is on the screen one line to the Electrum server stays open. Every wallet is read once, then
// every address it watches is subscribed to (blockchain.scripthash.subscribe) and so are new blocks
// (blockchain.headers.subscribe). When the server says an address changed, that address alone is read again
// (WalletSync.refresh); a fresh address used widens the watch. A dropped line is dialled again: read once,
// subscribe again. The same server choice and certificate rule as every other read.
//
// In the background there is no line. iOS is asked for a background refresh (BGAppRefreshTask), which it
// grants when it chooses, often hours apart: then each wallet is read once and a local notification says a
// payment arrived or confirmed. No outside server watches the owner's addresses for this.
import Foundation
import BackgroundTasks
import UserNotifications
import UIKit

@MainActor
final class BitcoinLive {
    static let shared = BitcoinLive()
    private var task: Task<Void, Never>?
    private var conn: ElectrumConnection?

    /// Start watching (BITCOIN came on the screen, or the app came back). Does nothing if it already is.
    func start() {
        guard task == nil, Demo.mode == nil else { return }
        task = Task { await run() }
    }

    func stop() {
        task?.cancel(); task = nil
        conn?.close(); conn = nil
        BitcoinStore.shared.live = false
    }

    /// The wallets changed (one added or removed, or a batch of addresses): watch from the start again.
    func restart() { if task != nil { stop(); start() } }

    private func run() async {
        let store = BitcoinStore.shared
        var wait: UInt64 = 2
        while !Task.isCancelled {
            if store.wallets.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000_000); continue }
            do {
                let c = try await store.connect()
                conn = c
                let notes = c.notifications()
                if let h = try await c.call("blockchain.headers.subscribe", []) as? [String: Any], let height = h["height"] as? Int { store.liveTip(height) }
                var status = [UUID: [String: String]]()
                for w in store.wallets { status[w.id] = try await store.liveRead(w.id, c) }
                store.live = true; wait = 2
                Bunker.log("bitcoin live: watching \(status.values.reduce(0) { $0 + $1.count }) addresses on \(c.server.host)")
                // A quiet line can die without a word: a ping every 50 seconds finds out.
                let ping = Task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000_000); if (try? await c.call("server.ping", [])) == nil { c.close(); break } } }
                defer { ping.cancel() }
                for await note in notes {
                    if Task.isCancelled { break }
                    if note.method == "blockchain.headers.subscribe", let h = note.params.first as? [String: Any], let height = h["height"] as? Int {
                        store.liveTip(height)
                    } else if note.method == "blockchain.scripthash.subscribe", note.params.count >= 2, let hash = note.params[0] as? String {
                        let now = note.params[1] as? String ?? ""
                        for w in store.wallets where status[w.id]?[hash] != nil && status[w.id]?[hash] != now {
                            if try await store.liveChanged(w.id, hash, c) { status[w.id] = try await store.liveRead(w.id, c) }     // a fresh address: read it all, watch the wider set
                            else { status[w.id]?[hash] = now }
                        }
                    }
                }
            } catch {
                Bunker.log("bitcoin live: \((error as? ElectrumFailure)?.text ?? "\(error)")")
            }
            store.live = false
            conn?.close(); conn = nil
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            wait = min(60, wait * 2)
        }
    }
}

/// The background check and its notification.
enum BitcoinBackground {
    static let taskId = "io.favillakey.app.btcrefresh"
    static let settingKey = "btcBackgroundCheck"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    /// Called once at launch, before the app has finished launching (iOS requires it there).
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            schedule()
            let work = Task { @MainActor in
                let told = await BitcoinStore.shared.backgroundRead()
                task.setTaskCompleted(success: told >= 0)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Ask iOS for the next check, no sooner than 15 minutes on. iOS decides when, and whether.
    static func schedule() {
        guard isOn else { return }
        let r = BGAppRefreshTaskRequest(identifier: taskId)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func turn(on: Bool, done: @escaping (Bool) -> Void) {
        if !on { UserDefaults.standard.set(false, forKey: settingKey); BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskId); done(false); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { UserDefaults.standard.set(ok, forKey: settingKey); if ok { schedule() }; done(ok) }
        }
    }

    /// A notification made on this iPhone. It names the wallet and what happened, never an amount or an address.
    static func tell(_ text: String) {
        let c = UNMutableNotificationContent()
        c.title = "Favilla"; c.body = text; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

extension BitcoinStore {
    /// Live: read one wallet in full on the open line and subscribe to everything it watches. Returns each script's status.
    func liveRead(_ id: UUID, _ c: ElectrumConnection) async throws -> [String: String] {
        guard let i = wallets.firstIndex(where: { $0.id == id }), let d = wallets[i].parsed else { return [:] }
        var data = wallets[i].data
        try await WalletSync.sync(d, &data, c)
        let status = try await WalletSync.subscribe(d, data, c)
        take(id, d, data)
        return status
    }

    /// Live: one watched address changed. Returns true when the wallet must be read in full and subscribed to again.
    func liveChanged(_ id: UUID, _ hash: String, _ c: ElectrumConnection) async throws -> Bool {
        guard let i = wallets.firstIndex(where: { $0.id == id }), let d = wallets[i].parsed else { return false }
        var data = wallets[i].data
        let grew = try await WalletSync.refresh(d, &data, scripthash: hash, c)
        data.syncedAt = Int(Date().timeIntervalSince1970)
        take(id, d, data)
        return grew
    }

    func liveTip(_ height: Int) {
        var moved = false
        for i in wallets.indices where wallets[i].data.tip < height { WalletSync.newTip(&wallets[i].data, height: height); moved = true }
        if moved { save() }
    }

    /// Keep a wallet's new state, and say on the page what changed.
    private func take(_ id: UUID, _ d: Descriptor, _ data: WalletData) {
        guard let i = wallets.firstIndex(where: { $0.id == id }), wallets[i].data != data else { return }
        let news = WalletSync.news(d, before: wallets[i].data, after: data)
        let first = wallets[i].data.syncedAt == 0
        wallets[i].data = data; save()
        guard !first else { return }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let at = f.string(from: Date())
        if !news.arrived.isEmpty { liveNote[id] = "A payment arrived at \(at)" }
        else if !news.confirmed.isEmpty { liveNote[id] = "Confirmed at \(at)" }
        else if !news.gone.isEmpty { liveNote[id] = "A waiting transaction was replaced or dropped at \(at)" }
    }

    /// The background check: every wallet read once, a notification for a payment that arrived or confirmed.
    /// Returns how many notifications were made, or -1 if no server could be reached.
    func backgroundRead() async -> Int {
        guard Demo.mode == nil, !wallets.isEmpty, let c = try? await connect() else { return -1 }
        defer { c.close() }
        var told = 0
        for w in wallets {
            if Task.isCancelled { break }
            guard let d = w.parsed else { continue }
            var data = w.data
            guard (try? await WalletSync.sync(d, &data, c)) != nil else { continue }
            let news = WalletSync.news(d, before: w.data, after: data)
            if let i = wallets.firstIndex(where: { $0.id == w.id }) { wallets[i].data = data }
            guard w.data.syncedAt > 0 else { continue }
            if !news.arrived.isEmpty { BitcoinBackground.tell("A payment arrived in \(w.name)."); told += 1 }
            if !news.confirmed.isEmpty { BitcoinBackground.tell("A payment in \(w.name) has confirmed."); told += 1 }
        }
        save()
        return told
    }
}
