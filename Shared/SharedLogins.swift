// Sites that share one sign-in (firmware issue #109, 2 Dec 2026).
//
// Apple publishes which domains are known to share a credential backend
// (apple/password-manager-resources, MIT; the copy is App/shared-logins.json,
// its licence beside it). The app only ever PROPOSES from it: two logins with
// the same username on domains the list joins are offered as "Same account?",
// and nothing joins without the owner's ENTER on the KEY (PW_MERGE).

import Foundation

struct SharedLogins {
    private var group: [String: Int] = [:]          // registrable name -> group
    private var moved: [String: Set<String>] = [:]  // old name -> the names its logins now belong to

    init() {}
    /// From the bundled file's bytes. Unreadable: an empty list (no proposals).
    init(json: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return }
        for (i, g) in ((o["groups"] as? [[String]]) ?? []).enumerated() {
            for d in g { group[NewPassword.family(d)] = i }
        }
        for m in (o["moves"] as? [[String: [String]]]) ?? [] {
            let to = Set((m["to"] ?? []).map(NewPassword.family))
            for f in m["from"] ?? [] { moved[NewPassword.family(f), default: []].formUnion(to) }
        }
    }
    static let bundled: SharedLogins = {
        guard let u = Bundle.main.url(forResource: "shared-logins", withExtension: "json"), let d = try? Data(contentsOf: u) else { return SharedLogins() }
        return SharedLogins(json: d)
    }()

    /// Whether the list says these two sites share a sign-in. The same family
    /// is not a proposal: the KEY already treats that as one login.
    func joins(_ a: String, _ b: String) -> Bool {
        let x = NewPassword.family(a), y = NewPassword.family(b)
        guard x != y else { return false }
        if let g = group[x], g == group[y] { return true }
        return moved[x]?.contains(y) == true || moved[y]?.contains(x) == true
    }

    /// A close name: the same first label on another ending ("telstra.com"
    /// and "telstra.com.au"). Offered only on a login's own page, where the
    /// owner picks it.
    static func closeName(_ a: String, _ b: String) -> Bool {
        let x = NewPassword.family(a), y = NewPassword.family(b)
        guard x != y, let p = x.split(separator: ".").first, let q = y.split(separator: ".").first else { return false }
        return p == q && p.count >= 3
    }

    struct Proposal: Equatable {
        var keep: AppChannel.ListEntry
        var other: AppChannel.ListEntry
        var key: String { [keep.id, other.id].compactMap { $0?.map { String(format: "%02x", $0) }.joined() }.sorted().joined(separator: "+") }
    }

    /// Pairs of logins the list joins: the same username (both set), on sites
    /// or websites the list puts together. The one kept is the one with a code,
    /// else the one saved last.
    func proposals(_ entries: [AppChannel.ListEntry]) -> [Proposal] {
        let live = entries.filter { !$0.passkey && $0.id != nil && !$0.site.hasSuffix(" (old)") && !$0.user.isEmpty }
        var out: [Proposal] = []
        for i in live.indices {
            for j in live.indices where j > i {
                let a = live[i], b = live[j]
                guard a.user.lowercased() == b.user.lowercased() else { continue }
                let sa = [a.site] + (a.websites ?? []), sb = [b.site] + (b.websites ?? [])
                guard sa.contains(where: { x in sb.contains { joins(x, $0) } }) else { continue }
                let aFirst = (a.health?.hasCode == true) != (b.health?.hasCode == true) ? a.health?.hasCode == true : a.updated >= b.updated
                out.append(aFirst ? Proposal(keep: a, other: b) : Proposal(keep: b, other: a))
            }
        }
        return out
    }
}
