// Bunker.swift - the Bluetooth bunker (9 Nov 2026, firmware issue #11).
//
// The KEY in Bluetooth mode runs its own NIP-46 bunker but has no internet. The
// phone carries it: the push bridge on relay.favillakey.io (server/push-bridge)
// wakes the notification extension when a request arrives; the extension
// fetches the waiting requests, hands each to the KEY over the paired app
// channel, collects the KEY's replies and publishes them to the relays.
//
// Bytes as proposed in issue #11 (the firmware chat's doc is final):
//   0x3B NIP46       body: one kind-24133 event, JSON          -> 0xB9
//   0x3C NIP46_POLL  empty                                     -> 0xB9
//   0x3D BUNKER_INFO empty                                     -> 0xBA
//   0xB9 (MAC'd, not encrypted): [flags 1: bit0 more to come][count 1] per reply [len u16 LE][relay message]
//   0xBA (not encrypted): [pubkey 32][relay count 1] per relay [len 1][host]

import Foundation

/// Something that can send one app-channel request and return the answer:
/// KeySession in the notification extension, NostrLink in the app.
protocol ChannelCaller {
    func request(_ cmd: UInt8, _ body: Data, timeout: TimeInterval) async throws -> AppChannel.Answer
}

extension KeySession: ChannelCaller {}

enum Bunker {
    static let cNip46: UInt8 = 0x3B
    static let cPoll: UInt8 = 0x3C
    static let cInfo: UInt8 = 0x3D
    static let rNip46: UInt8 = 0xB9
    static let rInfo: UInt8 = 0xBA
    // 11i, path B: the KEY wakes the app over Bluetooth.
    static let cNudgeSet: UInt8 = 0x3E     // body [seconds 1] (0 off, at most 60) -> 0xB1 [0x00]; per connection
    static let rNudge: UInt8 = 0xBB        // unsolicited, macced, counter 0: [seq u32 LE][replies waiting 1]
    static let nudgeSeconds: UInt8 = 3

    static let bridge = URL(string: "https://relay.favillakey.io/push")!
    private static let group = "group.io.favillakey.app"
    static var store: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    // MARK: - Bytes

    struct Replies: Equatable {
        var more: Bool
        var messages: [Data]      // relay messages: ["EVENT",{...}]
        /// KEY 11gj (issue #52): requests the KEY took and dropped without a reply.
        var drops: [Drop] = []
    }
    struct Drop: Equatable {
        var id: Data              // the first 8 bytes of the request event's id
        var reason: UInt8
        var text: String {
            switch reason {
            case 1: return "unpaired"
            case 2: return "unauthorised"
            case 3: return "duplicate"
            case 4: return "stale"
            case 5: return "throttled"
            case 6: return "bad"
            case 7: return "low memory: send it again later"
            default: return "reason \(reason)"
            }
        }
    }

    static func decodeReplies(_ b: Data) -> Replies? {
        let v = [UInt8](b)
        guard v.count >= 2 else { return nil }
        var off = 2, out: [Data] = []
        for _ in 0..<Int(v[1]) {
            guard off + 2 <= v.count else { return nil }
            let n = Int(v[off]) | Int(v[off + 1]) << 8
            off += 2
            guard n > 0, off + n <= v.count else { return nil }
            out.append(Data(v[off..<(off + n)]))
            off += n
        }
        // flags bit1 (KEY 11gj): [n] then [id 8][reason 1] per drop, after the replies.
        var drops: [Drop] = []
        if v[0] & 2 != 0 {
            guard off < v.count else { return nil }
            let n = Int(v[off]); off += 1
            guard off + 9 * n <= v.count else { return nil }
            for _ in 0..<n { drops.append(Drop(id: Data(v[off..<(off + 8)]), reason: v[off + 8])); off += 9 }
        }
        guard off == v.count else { return nil }
        return Replies(more: v[0] & 1 != 0, messages: out, drops: drops)
    }

    struct Info: Codable, Equatable {
        var pubkey: String        // hex
        var relays: [String]      // wss:// URLs
        /// KEY 11hf (issue #103): the bunker keys, one per bunker link, hex.
        /// Requests to any of them are the KEY's to answer. nil: an older KEY.
        var keys: [String]? = nil
        /// Every pubkey to listen for: the Nostr key, then the bunker keys.
        var all: [String] { [pubkey] + (keys ?? []).filter { $0 != pubkey } }

        static let key = "bunkerInfo"
        static func load() -> Info? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(Info.self, from: $0) } }
        func save() { Bunker.store.set(try? JSONEncoder().encode(self), forKey: Info.key) }
    }

    /// R_NUDGE body: (seq, replies waiting in the KEY's outbox, vault asks).
    /// 5 bytes up to KEY 11p; 11q adds the vault byte (bit0 back up, bit1 restore).
    /// 11bx adds a seventh byte, the lock state: bit0 the NOSTR PIN is in now,
    /// bit1 the lock state changed since the last nudge (issue #25). nil: an
    /// older KEY that doesn't say.
    static func decodeNudge(_ b: Data) -> (seq: UInt32, waiting: Int, vault: UInt8, lock: UInt8?)? {
        let v = [UInt8](b)
        guard v.count >= 5 else { return nil }
        return (UInt32(v[0]) | UInt32(v[1]) << 8 | UInt32(v[2]) << 16 | UInt32(v[3]) << 24, Int(v[4]), v.count >= 6 ? v[5] : 0, v.count >= 7 ? v[6] : nil)
    }
    static let lockUnlocked: UInt8 = 0x01, lockChanged: UInt8 = 0x02

    static func decodeInfo(_ b: Data) -> Info? {
        let v = [UInt8](b)
        guard v.count >= 33 else { return nil }
        let pk = v[0..<32].map { String(format: "%02x", $0) }.joined()
        var off = 33, relays: [String] = []
        for _ in 0..<Int(v[32]) {
            guard off < v.count else { return nil }
            let n = Int(v[off]); off += 1
            guard n > 0, off + n <= v.count, let h = String(bytes: v[off..<(off + n)], encoding: .utf8),
                  h.range(of: #"^[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$"#, options: .regularExpression) != nil else { return nil }
            relays.append("wss://" + h)
            off += n
        }
        guard !relays.isEmpty else { return nil }
        if off == v.count { return Info(pubkey: pk, relays: relays) }
        // 11hf: [key count 1] then [pubkey 32] per key, only when asked with bit 0.
        let n = Int(v[off]); off += 1
        guard off + n * 32 == v.count else { return nil }
        var keys: [String] = []
        for i in 0..<n { keys.append(v[(off + i * 32)..<(off + (i + 1) * 32)].map { String(format: "%02x", $0) }.joined()) }
        return Info(pubkey: pk, relays: relays, keys: keys)
    }

    /// BUNKER_INFO's request body: bit 0, this app listens for the bunker keys (11hf).
    static let infoWithKeys = Data([0x01])

    // MARK: - Requests already handled (app and extension share this)

    static func seen(_ id: String) -> Bool { (store.dictionary(forKey: "bunkerSeen") as? [String: Double])?[id] != nil }

    static func markSeen(_ ids: [String]) {
        var d = (store.dictionary(forKey: "bunkerSeen") as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        for id in ids { d[id] = now }
        d = d.filter { now - $0.value < 600 }          // requests live 2 minutes at the bridge
        store.set(d, forKey: "bunkerSeen")
    }

    // MARK: - Who handles a request

    /// The app, while open with the bunker on, listens to the relays itself and
    /// beats this every few seconds; the extension then leaves the KEY to it.
    static func beat() { store.set(Date().timeIntervalSince1970, forKey: "bunkerAppAt") }
    static func stopBeat() { store.removeObject(forKey: "bunkerAppAt") }
    static var appActive: Bool { Date().timeIntervalSince1970 - store.double(forKey: "bunkerAppAt") < 8 }

    static var on: Bool {
        get { store.bool(forKey: "bunkerOn") }
        set { store.set(newValue, forKey: "bunkerOn") }
    }

    /// One line for the log the app shows (Settings > This iPhone > Bunker).
    static func log(_ line: String) {
        var all = store.stringArray(forKey: "bunkerLog") ?? []
        all.append(ISO8601DateFormatter().string(from: Date()) + " " + line)
        store.set(Array(all.suffix(120)), forKey: "bunkerLog")
        #if targetEnvironment(simulator)
        if Demo.mode != nil { NSLog("FVLOG %@", line) }   // sample runs in CI read the log from the system log
        #endif
    }

    /// The client page's secure-chat lines ([mmx]), kept apart so the bunker's
    /// own lines don't push them out: the last 120 (bench, 24 Nov).
    static func chatLog(_ line: String) {
        var all = store.stringArray(forKey: "chatLog") ?? []
        all.append(ISO8601DateFormatter().string(from: Date()) + " " + line)
        store.set(Array(all.suffix(120)), forKey: "chatLog")
    }

    /// The 0xB9 answer, or a sentence saying why not.
    static func replies(_ a: AppChannel.Answer) -> Result<Replies, KeySession.Failure> {
        if a.rsp == rNip46, let r = decodeReplies(a.body) { return .success(r) }
        if a.rsp == rNip46 { return .failure(KeySession.Failure("The KEY's answer couldn't be read (type b9, \(a.body.count) bytes). Its replies were not published.")) }
        if a.rsp == AppChannel.rErr { return .failure(KeySession.Failure(refusal(a.body.first ?? 0xFF))) }
        return .failure(KeySession.Failure(String(format: "The KEY answered type %02x (needs the bunker drop, issue #11).", a.rsp)))
    }

    static func refusal(_ st: UInt8) -> String {
        switch st {
        case 0x04: return "Your KEY isn't in Bluetooth mode. On the KEY: Settings > Network > Change mode > Bluetooth."   // S_NOT_HERE
        case 0x05: return "Your KEY is locked. Enter the NOSTR PIN on the KEY."                                              // S_LOCKED
        case 0x06: return "An approval is on the KEY's screen, or it has 8 requests waiting. Trying again shortly."   // S_BUSY
        case 0x07: return "The KEY couldn't read that request."                                                         // S_BAD_REQUEST
        default: return AppChannel.statusText(st)
        }
    }

    // MARK: - Serving requests through the KEY

    struct Outcome: Equatable {
        var taken = 0          // requests the KEY took
        var sent = 0           // replies a relay accepted
        var replies = 0        // replies the KEY gave
        var waiting = false    // the KEY still had more to come (an approval on the KEY) when time ran out
        var error: String?
        var shared: [String] = []          // ids of kind-1888 events (a CIPHER run) a relay accepted
        var sharedRefused = false          // a run came out of the KEY and no relay took it
        var later: [(String, Data)] = []   // refused busy (S_BUSY): not taken, try again

        static func == (a: Outcome, b: Outcome) -> Bool {
            a.taken == b.taken && a.sent == b.sent && a.replies == b.replies && a.waiting == b.waiting && a.error == b.error && a.later.map { $0.0 } == b.later.map { $0.0 }
        }
    }

    static let sBusy: UInt8 = 0x06, sBadRequest: UInt8 = 0x07

    /// Hand each request to the KEY, publish its replies as they come, and poll
    /// while the KEY says more is coming (a request waiting for approval on the
    /// KEY, or encrypt/decrypt on its worker), until `deadline`.
    // MARK: - The nudge that a reply is ready (KEY 11gl, issue #52)
    // The KEY sends one nudge as each NIP-46 reply enters its outbox. A serve
    // that is polling for that reply waits here between polls, and the nudge
    // ends the wait at once: one poll, by the request that is already running,
    // not a second poll beside it. Without a nudge (an older KEY) the wait
    // runs its 250 ms as before.
    private static let waitLock = NSLock()
    private static var waiter: CheckedContinuation<Void, Never>?
    private static var waitGen = 0
    private static var polling = 0
    private static var readyEarly = false

    /// A nudge with replies waiting. True when a running serve takes it (it
    /// polls now, or straight after the poll it has in flight).
    static func replyReady() -> Bool {
        waitLock.lock(); defer { waitLock.unlock() }
        guard polling > 0 else { return false }
        if let w = waiter { waiter = nil; w.resume() } else { readyEarly = true }
        return true
    }

    static func pollBegan() { waitLock.lock(); polling += 1; waitLock.unlock() }
    static func pollEnded() {
        waitLock.lock()
        polling = max(0, polling - 1)
        if polling == 0 { readyEarly = false }
        waitLock.unlock()
    }

    /// The wait between two polls: `s` seconds, or until replyReady().
    static func waitForReply(_ s: TimeInterval) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            waitLock.lock()
            if readyEarly { readyEarly = false; waitLock.unlock(); k.resume(); return }
            let old = waiter            // two serves at once: neither is left hanging
            waiter = k
            waitGen += 1
            let g = waitGen
            waitLock.unlock()
            old?.resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + s) {
                waitLock.lock()
                let mine = waitGen == g ? waiter : nil
                if mine != nil { waiter = nil }
                waitLock.unlock()
                mine?.resume()
            }
        }
    }

    static func serve(_ reqs: [(String, Data)], via k: ChannelCaller, relays: [String], until deadline: Date,
                      poll: Bool = false, note: ((Outcome) -> Void)? = nil) async -> Outcome {
        var o = Outcome()
        var more = poll
        var handed: Date?          // when the KEY got the oldest request it hasn't answered (for the log's timings)
        func take(_ a: AppChannel.Answer) async -> Bool {
            switch replies(a) {
            case .failure(let e): o.error = e.description; return false
            case .success(let got):
                // A sign-in's answer that a run is waiting for is put aside for that run, and a copy
                // the KEY gives again later is dropped (firmware issue #183, the bench of 1 Jan 2027:
                // this poll took the answer, the run found the outbox empty and said it had failed).
                var r = got
                r.messages = SignIn.Answers.sift(r.messages)
                more = r.more
                o.replies += r.messages.count
                for d in r.drops {
                    let id = d.id.map { String(format: "%02x", $0) }.joined()
                    log("request " + id + " dropped by the KEY: " + d.text)
                }
                if !r.messages.isEmpty {
                    // The KEY's own events (KEY 11o: a CIPHER run, kind 1888, and its note,
                    // kind 1) go to every relay and wait for each: relay.favillakey.io is
                    // the one that keeps 1888. NIP-46 replies are done at the first OK.
                    let own = r.messages.filter { kind(of: $0) != 24133 }
                    let keyTook = handed.map { Date().timeIntervalSince($0) }; handed = nil
                    let t0 = Date()
                    // A reply to an app signed in with relays of its own goes to every relay (issue #183).
                    let lines = SignIn.storedRelays
                    let theirs = own.isEmpty && !lines.isEmpty && r.messages.contains { SignIn.forSignedInApp($0, lines: lines) }
                    let n = await publish(r.messages, to: relays, timeout: max(1, min(own.isEmpty ? 5 : 8, deadline.timeIntervalSinceNow + (own.isEmpty ? 0 : 6))), all: !own.isEmpty, linger: theirs ? 1.5 : 0)
                    o.sent += n
                    let runs = own.filter { kind(of: $0) == 1888 }.compactMap { eventId(of: $0) }
                    if !runs.isEmpty { if n >= r.messages.count { o.shared += runs } else { o.sharedRefused = true } }
                    log("published \(r.messages.count) repl\(r.messages.count == 1 ? "y" : "ies"), \(n) accepted ("
                        + (keyTook.map { String(format: "KEY %.1f s, ", $0) } ?? "") + String(format: "relays %.1f s)", Date().timeIntervalSince(t0)))
                }
                note?(o)
                return true
            }
        }
        var pending = reqs
        while true {
            o.later = []
            for (i, (id, ev)) in pending.enumerated() {
                guard ev.count <= 32_768 else { log("request \(id.prefix(8)) too large, skipped"); markSeen([id]); continue }
                do {
                    if handed == nil { handed = Date() }
                    let a = try await k.request(cNip46, ev, timeout: min(12, max(6, deadline.timeIntervalSinceNow)))   // the KEY may hold it 4 s
                    if a.rsp == AppChannel.rErr, let st = a.body.first, st == sBusy {
                        // An approval on the KEY's screen, or its queue is full: this and the rest wait.
                        o.later = Array(pending[i...])
                        more = true
                        log("KEY busy: \(o.later.count) request\(o.later.count == 1 ? "" : "s") wait")
                        break
                    }
                    if a.rsp == AppChannel.rErr, let st = a.body.first, st == sBadRequest {
                        markSeen([id]); log("request \(id.prefix(8)) refused as unreadable"); continue
                    }
                    guard await take(a) else { break }
                    markSeen([id])
                    o.taken += 1
                    log("request \(id.prefix(8)) taken by the KEY")
                } catch {
                    o.error = "\(error)"; break
                }
            }
            // Replies the KEY finishes later (an approval, encrypt/decrypt on its worker).
            pollBegan()
            while more, o.error == nil, deadline.timeIntervalSinceNow > 0.6 {
                await waitForReply(0.25)      // or at once, on the KEY's nudge (11gl)
                do { guard await take(try await k.request(cPoll, Data(), timeout: min(12, max(1, deadline.timeIntervalSinceNow)))) else { break } } catch { o.error = "\(error)"; break }
            }
            pollEnded()
            // The KEY is free again: the requests it was too busy for, once more.
            guard !o.later.isEmpty, !more, o.error == nil, deadline.timeIntervalSinceNow > 2 else { break }
            pending = o.later
        }
        o.waiting = more && o.error == nil
        return o
    }

    // MARK: - The push bridge

    /// "Ring for calls when Favilla is closed" (Settings; 24 Dec 2026, firmware issue #157).
    /// On unless the owner turned it off. Off: this iPhone is not registered with the
    /// push bridge for calls, and what was registered for calls is taken back.
    static var ringClosed: Bool {
        get { store.object(forKey: "ringClosed") as? Bool ?? true }
        set { store.set(newValue, forKey: "ringClosed") }
    }

    /// What goes to the push bridge: one registration per entry (pubkey, relays, and
    /// whether the call-ring token goes with it). Nothing for calls while `calls` is
    /// off; nothing for the bunker unless it is on and the app is paired with a KEY.
    struct PushEntry: Equatable { var pubkey: String; var relays: [String]; var ring: Bool }
    static func pushPlan(bunkerOn: Bool, paired: Bool, calls: Bool, info: Info?, client: ClientInfo?) -> [PushEntry] {
        let bunker = bunkerOn && paired ? info : nil
        let caller = calls ? client : nil
        guard let pk = bunker?.pubkey ?? caller?.pubkey else { return [] }
        // The call relays only when calls are on, and only for the key calls come to.
        let ring = caller != nil && (bunker == nil || caller?.pubkey == pk)
        var relays = ring ? caller?.relays ?? [] : []
        if let b = bunker { for r in b.relays where !relays.contains(r) { relays.append(r) } }
        if relays.isEmpty { relays = ["wss://relay.favillakey.io"] }
        var out = [PushEntry(pubkey: pk, relays: relays, ring: ring)]
        if let b = bunker { for k in b.all where k != pk { out.append(PushEntry(pubkey: k, relays: b.relays, ring: false)) } }
        // Calls come to the client's own key: if that is not the bunker's, it has its own entry.
        if let c = caller, !ring, !out.contains(where: { $0.pubkey == c.pubkey }) {
            out.append(PushEntry(pubkey: c.pubkey, relays: c.relays.isEmpty ? ["wss://relay.favillakey.io"] : c.relays, ring: true))
        }
        return out
    }

    /// The order registrations go in (2 Jan 2027, firmware issue #189: a new key came last and was
    /// never reached while the bridge was refusing): the key the owner is waiting on first, then the
    /// app keys newest first (the KEY lists them oldest first), then the rest as planned.
    static func registerOrder(_ plan: [PushEntry], first: String) -> [PushEntry] {
        let waited = plan.filter { $0.pubkey == first && !first.isEmpty }
        let rest = plan.filter { !($0.pubkey == first && !first.isEmpty) }
        let own = plan.first?.pubkey ?? ""                         // the KEY's own key, as planned
        let head = rest.filter { $0.pubkey == own }
        let apps = rest.filter { $0.pubkey != own && !$0.ring }.reversed()
        let rings = rest.filter { $0.pubkey != own && $0.ring }
        return waited + head + Array(apps) + rings
    }

    /// One call for several keys with the same phone and relays (the bridge from 2 Jan 2027 on).
    /// An older bridge answers 400: the caller then sends one key a call.
    static func registerMany(token: String, env: String, pubkeys: [String], relays: [String]) async throws {
        var q = URLRequest(url: bridge.appendingPathComponent("register"), timeoutInterval: 15)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try JSONSerialization.data(withJSONObject: ["pubkeys": pubkeys, "token": token, "env": env, "relays": relays] as [String: Any])
        let (d, r) = try await URLSession.shared.data(for: q)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "bunker", code: (r as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: "The push bridge refused the registration: " + (String(data: d, encoding: .utf8) ?? "")])
        }
    }

    /// Every key's waiting requests in one call. nil: the bridge does not take a list (an older one).
    static func pending(pubkeys: [String], link: Bool = false) async -> [(String, Data)]? {
        var c = URLComponents(url: bridge.appendingPathComponent("pending"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "pubkeys", value: pubkeys.joined(separator: ","))] + (link ? [URLQueryItem(name: "via", value: "link")] : [])
        guard let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: c.url!, timeoutInterval: 8)) else { return [] }
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if code == 400 { return nil }
        guard code == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let evs = j["events"] as? [[String: Any]] else { return [] }
        return evs.compactMap { e in
            guard let id = e["id"] as? String, !seen(id), let data = try? JSONSerialization.data(withJSONObject: e) else { return nil }
            return (id, data)
        }
    }

    /// Unregistrations the bridge has not confirmed yet ("token|pubkey"): tried again when the app opens.
    static var unregisterDue: [String] {
        get { store.stringArray(forKey: "unregisterDue") ?? [] }
        set { store.set(Array(newValue.suffix(40)), forKey: "unregisterDue") }
    }

    /// The identity and call relays the Nostr client reported (bridge.js, from the
    /// PWA): calls ring for this pubkey, on these relays, with or without the bunker.
    struct ClientInfo: Codable, Equatable {
        var pubkey: String
        var relays: [String]
        static let key = "clientInfo"
        static func load() -> ClientInfo? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(ClientInfo.self, from: $0) } }
        func save() { Bunker.store.set(try? JSONEncoder().encode(self), forKey: ClientInfo.key) }
    }

    static func register(token: String, env: String, info: Info, voip: String? = nil) async throws {
        var q = URLRequest(url: bridge.appendingPathComponent("register"), timeoutInterval: 15)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var b: [String: Any] = ["pubkey": info.pubkey, "token": token, "env": env, "relays": info.relays]
        if let voip, !voip.isEmpty { b["voip"] = voip }
        q.httpBody = try JSONSerialization.data(withJSONObject: b)
        let (d, r) = try await URLSession.shared.data(for: q)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "bunker", code: (r as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: "The push bridge refused the registration: " + (String(data: d, encoding: .utf8) ?? "")])
        }
    }

    /// Calls: the recent call wraps the bridge saw for this pubkey, as JSON event objects.
    static func callWraps(pubkey: String) async -> [[String: Any]] {
        var c = URLComponents(url: bridge.appendingPathComponent("calls"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "pubkey", value: pubkey)]
        guard let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: c.url!, timeoutInterval: 6)),
              (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return j["events"] as? [[String: Any]] ?? []
    }

    /// Calls: tell the bridge a call is live (no VoIP pushes meanwhile) or over.
    static func inCall(_ live: Bool) async {
        guard let pk = ClientInfo.load()?.pubkey ?? Info.load()?.pubkey else { return }
        var q = URLRequest(url: bridge.appendingPathComponent("incall"), timeoutInterval: 5)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try? JSONSerialization.data(withJSONObject: ["pubkey": pk, "live": live])
        _ = try? await URLSession.shared.data(for: q)
    }

    static let againMax = 6

    /// Ask the bridge to wake this iPhone again in a few seconds (the KEY is
    /// still waiting for an approval). False if it won't (too soon, too many).
    static func again(pubkey: String, round: Int, delay: Double? = nil) async -> Bool {
        let tok = store.string(forKey: "pushToken") ?? ""
        guard !tok.isEmpty else { return false }
        var q = URLRequest(url: bridge.appendingPathComponent("again"), timeoutInterval: 4)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var b: [String: Any] = ["pubkey": pubkey, "token": tok, "round": round]
        if let delay { b["delay"] = delay }
        q.httpBody = try? JSONSerialization.data(withJSONObject: b)
        guard let (d, r) = try? await URLSession.shared.data(for: q), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        return j["ok"] as? Bool == true
    }

    /// True when the bridge answered 200: it has forgotten this token for this pubkey.
    @discardableResult
    static func unregister(token: String, pubkey: String) async -> Bool {
        var q = URLRequest(url: bridge.appendingPathComponent("unregister"), timeoutInterval: 10)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try? JSONSerialization.data(withJSONObject: ["pubkey": pubkey, "token": token])
        guard let (_, r) = try? await URLSession.shared.data(for: q) else { return false }
        return (r as? HTTPURLResponse)?.statusCode == 200
    }

    /// The requests waiting at the bridge that haven't been handled here yet: (id, event JSON).
    /// `link`: asked on a KEY nudge (path B). The bridge then holds its push back
    /// for a few seconds, since this phone is taking requests itself.
    static func pending(pubkey: String, link: Bool = false) async throws -> [(String, Data)] {
        var c = URLComponents(url: bridge.appendingPathComponent("pending"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "pubkey", value: pubkey)] + (link ? [URLQueryItem(name: "via", value: "link")] : [])
        let (d, r) = try await URLSession.shared.data(for: URLRequest(url: c.url!, timeoutInterval: 8))
        guard (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let evs = j["events"] as? [[String: Any]] else { return [] }
        return evs.compactMap { e in
            guard let id = e["id"] as? String, !seen(id), let data = try? JSONSerialization.data(withJSONObject: e) else { return nil }
            return (id, data)
        }
    }

    // MARK: - Publishing replies

    /// Send each relay message to every relay; true if at least one relay took each.
    /// NIP-46 replies are ephemeral: the client is subscribed and waiting, so one
    /// relay accepting is enough.
    static func event(of m: Data) -> [String: Any]? {
        guard let j = try? JSONSerialization.jsonObject(with: m) as? [Any], j.count >= 2, j[0] as? String == "EVENT" else { return nil }
        return j[1] as? [String: Any]
    }
    static func kind(of m: Data) -> Int? { event(of: m)?["kind"] as? Int }
    static func eventId(of m: Data) -> String? { event(of: m)?["id"] as? String }

    /// `linger`: go to every relay, but once one has taken them all the rest get only this long.
    /// For a reply to an app that listens on relays of its own (firmware issue #183): the first OK
    /// may come from a relay that app is not on, and a dead relay must not hold every reply.
    static func publish(_ messages: [Data], to relays: [String], timeout: TimeInterval = 6, all: Bool = false, linger: TimeInterval = 0) async -> Int {
        guard !messages.isEmpty else { return 0 }
        if linger > 0, !all {
            let tasks: [Task<Int, Never>] = relays.compactMap { r in URL(string: r).map { u in Task { await publish(messages, to: u, timeout: timeout) } } }
            guard !tasks.isEmpty else { return 0 }
            let results = AsyncStream<Int> { c in
                let left = Countdown(tasks.count)
                for t in tasks { Task { c.yield(await t.value); if left.down() == 0 { c.finish() } } }
            }
            var best = 0
            var ender: Task<Void, Never>?
            for await n in results {
                best = max(best, n)
                if best >= messages.count, ender == nil {
                    ender = Task { try? await Task.sleep(nanoseconds: UInt64(linger * 1e9)); tasks.forEach { $0.cancel() } }
                }
            }
            ender?.cancel()
            return best
        }
        return await withTaskGroup(of: Int.self) { g in
            for r in relays {
                guard let url = URL(string: r) else { continue }
                g.addTask { await publish(messages, to: url, timeout: timeout) }
            }
            var best = 0
            for await n in g {
                best = max(best, n)
                if !all, best >= messages.count { g.cancelAll(); break }   // one relay took them all: enough
            }
            return best
        }
    }

    private final class Countdown: @unchecked Sendable {
        private var n: Int
        private let lock = NSLock()
        init(_ n: Int) { self.n = n }
        func down() -> Int { lock.lock(); defer { lock.unlock() }; n -= 1; return n }
    }

    /// One relay, bounded by `timeout` whatever it does. (9 Nov: a relay that
    /// never completes its handshake, relay.nsec.app all day, held the send and
    /// receive forever; the waits were not cancellable, so a signed reply sat
    /// unpublished until iOS stopped the extension.) Cancelling the socket is
    /// what ends a pending send or receive, so the deadline and a cancel do that.
    private static func publish(_ messages: [Data], to url: URL, timeout: TimeInterval) async -> Int {
        await publishOne(messages, to: url, timeout: timeout).taken
    }

    /// How one relay took a publish: how many events it said OK to and, when not all, why in
    /// plain words with the system's own error. Never anything of the events.
    struct RelayResult: Equatable { var relay: String; var taken: Int; var why: String }

    private final class Flag: @unchecked Sendable {
        private var on = false
        private let lock = NSLock()
        func set() { lock.lock(); on = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    /// The system's error as one line for the log: its words, its domain and its number.
    static func reason(_ e: Error) -> String {
        let n = e as NSError
        return "\(n.localizedDescription) (\(n.domain) \(n.code))"
    }

    private static func publishOne(_ messages: [Data], to url: URL, timeout: TimeInterval) async -> (taken: Int, why: String) {
        let ws = URLSession.shared.webSocketTask(with: url)
        ws.resume()
        let late = Flag(), stopped = Flag()
        let killer = Task { try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); if !Task.isCancelled { late.set() }; ws.cancel(with: .goingAway, reason: nil) }
        defer { killer.cancel(); ws.cancel(with: .goingAway, reason: nil) }
        func said(_ e: Error) -> String {
            stopped.isSet ? "stopped: another relay had taken it" : late.isSet ? "no answer in \(Int(timeout)) s" : reason(e)
        }
        return await withTaskCancellationHandler {
            var ids = Set<String>()
            for m in messages {
                guard let s = String(data: m, encoding: .utf8) else { continue }
                if let j = try? JSONSerialization.jsonObject(with: m) as? [Any], j.count >= 2,
                   let ev = j[1] as? [String: Any], let id = ev["id"] as? String { ids.insert(id) }
                do { try await ws.send(.string(s)) } catch { return (0, said(error)) }
            }
            var accepted = 0
            var why = ""
            while accepted < ids.count {
                let msg: URLSessionWebSocketTask.Message
                do { msg = try await ws.receive() } catch { why = said(error); break }
                guard case .string(let s) = msg,
                      let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], j.count >= 3,
                      j[0] as? String == "OK", let id = j[1] as? String, ids.contains(id) else { continue }
                if j[2] as? Bool == true { accepted += 1 }
                else { why = "the relay refused it: " + String(((j.count > 3 ? j[3] as? String : nil) ?? "no reason given").prefix(80)); break }
            }
            return (accepted, accepted >= ids.count ? "" : why)
        } onCancel: {
            stopped.set()
            ws.cancel(with: .goingAway, reason: nil)
        }
    }

    /// To every relay, each answering for itself (firmware issue #183, the bench of 2 Jan 2027: an
    /// app's only relay did not answer and the log could not say which or why). Once one relay has
    /// taken them all the rest get `linger` more.
    static func publishReport(_ messages: [Data], to relays: [String], timeout: TimeInterval = 6, linger: TimeInterval = 2) async -> [RelayResult] {
        guard !messages.isEmpty else { return [] }
        var out: [RelayResult] = []
        let tasks: [(String, Task<(taken: Int, why: String), Never>)] = relays.compactMap { r in
            guard let u = URL(string: r) else { out.append(RelayResult(relay: r, taken: 0, why: "not an address")); return nil }
            return (r, Task { await publishOne(messages, to: u, timeout: timeout) })
        }
        guard !tasks.isEmpty else { return out }
        let results = AsyncStream<RelayResult> { c in
            let left = Countdown(tasks.count)
            for (r, t) in tasks { Task { let v = await t.value; c.yield(RelayResult(relay: r, taken: v.taken, why: v.why)); if left.down() == 0 { c.finish() } } }
        }
        var ender: Task<Void, Never>?
        for await r in results {
            out.append(r)
            if r.taken >= messages.count, ender == nil {
                ender = Task { try? await Task.sleep(nanoseconds: UInt64(linger * 1e9)); tasks.forEach { $0.1.cancel() } }
            }
        }
        ender?.cancel()
        return out
    }
}
