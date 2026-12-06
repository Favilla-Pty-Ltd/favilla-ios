// Electrum.swift - the wallet's line to an Electrum server: JSON-RPC, one
// request per line, over TLS (as Sparrow connects). The server sees which
// addresses the wallet asks about, never a key.
//
// Certificates: a server whose certificate the iPhone trusts is accepted. Many
// Electrum servers (the owner's own node among them) sign their own; like
// Sparrow, the app remembers such a certificate the first time and refuses the
// server if it ever shows a different one.
import CryptoKit
import Foundation
import Network

struct ElectrumServer: Codable, Equatable {
    var host: String
    var port: Int
    var tls = true
    var text: String { "\(host):\(port)" }

    /// The public servers Sparrow lists (its PublicElectrumServer, read 2 Dec 2026).
    static let publicServers = [
        ElectrumServer(host: "electrum.blockstream.info", port: 50002), ElectrumServer(host: "electrum.emzy.de", port: 50002),
        ElectrumServer(host: "bitcoin.lu.ke", port: 50002), ElectrumServer(host: "electrum.bitaroo.net", port: 50002),
        ElectrumServer(host: "fulcrum.sethforprivacy.com", port: 50002), ElectrumServer(host: "electrum.diynodes.com", port: 50022),
    ]

    /// "host", "host:50002", "ssl://host:50002", "tcp://host:50001".
    init?(parse s: String) {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var tls = true
        if t.hasPrefix("ssl://") { t.removeFirst(6) } else if t.hasPrefix("tcp://") { t.removeFirst(6); tls = false }
        let parts = t.split(separator: ":")
        guard let h = parts.first, !h.isEmpty, parts.count <= 2, !h.contains("/"), !h.contains(" ") else { return nil }
        let p = parts.count == 2 ? Int(parts[1]) : (tls ? 50002 : 50001)
        guard let port = p, (1...65535).contains(port) else { return nil }
        host = String(h); self.port = port; self.tls = tls
    }
    init(host: String, port: Int, tls: Bool = true) { self.host = host; self.port = port; self.tls = tls }
}

final class ElectrumConnection: ElectrumTransport, @unchecked Sendable {
    let server: ElectrumServer
    private let q = DispatchQueue(label: "io.favillakey.electrum")
    private var conn: NWConnection?
    private var buffer = Data()
    private var nextId = 1
    private var waiting = [Int: CheckedContinuation<Any, Error>]()
    private var opening: CheckedContinuation<Void, Error>?
    private var closedWhy: String?
    /// What the server sends unasked once something is subscribed to (an address changed, a new block).
    private var notes: AsyncStream<(method: String, params: [Any])>.Continuation?
    /// True when the server's certificate is its own (not one the iPhone trusts) and was accepted by remembering it.
    private(set) var pinned = false

    init(_ s: ElectrumServer) { server = s }

    private static func pinKey(_ s: ElectrumServer) -> String { "electrumPin." + s.text }

    func open(timeout: TimeInterval = 10) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            q.async {
                let params: NWParameters
                if self.server.tls {
                    let tls = NWProtocolTLS.Options()
                    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, done in
                        let t = sec_trust_copy_ref(trust).takeRetainedValue()
                        if SecTrustEvaluateWithError(t, nil) { done(true); return }
                        // Its own certificate: remembered the first time, compared ever after.
                        guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { done(false); return }
                        let print = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)).map { String(format: "%02x", $0) }.joined()
                        let key = ElectrumConnection.pinKey(self.server)
                        if let have = UserDefaults.standard.string(forKey: key) { self.pinned = have == print; done(have == print) }
                        else { UserDefaults.standard.set(print, forKey: key); self.pinned = true; done(true) }
                    }, self.q)
                    params = NWParameters(tls: tls)
                } else { params = .tcp }
                guard let port = NWEndpoint.Port(rawValue: UInt16(self.server.port)) else { k.resume(throwing: ElectrumFailure("Bad port.")); return }
                let c = NWConnection(host: NWEndpoint.Host(self.server.host), port: port, using: params)
                self.conn = c; self.opening = k
                c.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready: self.opening?.resume(); self.opening = nil; self.read()
                    case .failed(let e): self.fail("Couldn't reach \(self.server.host): \(e.localizedDescription)")
                    case .waiting(let e): self.fail("Couldn't reach \(self.server.host): \(e.localizedDescription)")
                    case .cancelled: self.fail("The connection to \(self.server.host) closed.")
                    default: break
                    }
                }
                c.start(queue: self.q)
                self.q.asyncAfter(deadline: .now() + timeout) { if self.opening != nil { self.fail("\(self.server.host) didn't answer in time.") } }
            }
        }
        try await WalletSync.handshake(self)
    }

    private func fail(_ why: String) {
        if closedWhy == nil { closedWhy = why }
        opening?.resume(throwing: ElectrumFailure(why)); opening = nil
        for (_, k) in waiting { k.resume(throwing: ElectrumFailure(why)) }
        waiting.removeAll()
        notes?.finish(); notes = nil
        conn?.stateUpdateHandler = nil
        conn?.cancel(); conn = nil
    }

    func close() { q.async { self.fail("closed") } }

    /// The server's notifications, until the connection ends (then the stream ends too). One listener at a time.
    func notifications() -> AsyncStream<(method: String, params: [Any])> {
        AsyncStream { k in q.async { if self.closedWhy != nil { k.finish() } else { self.notes?.finish(); self.notes = k } } }
    }

    private func read() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, err in
            guard let self else { return }
            if let d = data { self.buffer.append(d); self.drain() }
            if let e = err { self.fail("The connection to \(self.server.host) dropped: \(e.localizedDescription)"); return }
            if done { self.fail("\(self.server.host) closed the connection."); return }
            if self.buffer.count > 64 << 20 { self.fail("\(self.server.host) sent too much."); return }
            self.read()
        }
    }

    private func drain() {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            guard let o = try? JSONSerialization.jsonObject(with: Data(line), options: [.fragmentsAllowed]) as? [String: Any] else { continue }
            if o["id"] == nil || o["id"] is NSNull, let method = o["method"] as? String { notes?.yield((method, o["params"] as? [Any] ?? [])); continue }
            guard let id = o["id"] as? Int, let k = waiting.removeValue(forKey: id) else { continue }
            if let e = o["error"], !(e is NSNull) {
                let msg = (e as? [String: Any])?["message"] as? String ?? (e as? String) ?? "\(e)"
                k.resume(throwing: ElectrumFailure(msg))
            } else { k.resume(returning: o["result"] ?? NSNull()) }
        }
    }

    func call(_ method: String, _ params: [Any]) async throws -> Any {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Any, Error>) in
            q.async {
                guard let c = self.conn, self.closedWhy == nil else { k.resume(throwing: ElectrumFailure(self.closedWhy ?? "Not connected.")); return }
                let id = self.nextId; self.nextId += 1
                guard var line = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else {
                    k.resume(throwing: ElectrumFailure("Couldn't write the request.")); return
                }
                line.append(0x0A)
                self.waiting[id] = k
                c.send(content: line, completion: .contentProcessed { [weak self] e in if let e { self?.fail("Couldn't send to the server: \(e.localizedDescription)") } })
                self.q.asyncAfter(deadline: .now() + 30) { [weak self] in
                    if let k = self?.waiting.removeValue(forKey: id) { k.resume(throwing: ElectrumFailure("The server didn't answer in time.")) }
                }
            }
        }
    }
}
