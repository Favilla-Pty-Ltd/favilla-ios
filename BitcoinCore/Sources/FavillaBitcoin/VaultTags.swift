import Foundation

/// A quantum vault's second lock, V2: SegWit PQSB's lock with tags over groups (8 Dec 2026, firmware issue #122,
/// the KEY's docs/PQSB_SPLIT.md section 12). This follows harness/pqsb_split/phone.py function for function:
/// `tag_events`, `tag_script_of`, `tag_run`, `tag_solve`, `tag_arrangements`, `tag_assign`. A TEST: not reviewed.
///
/// 113 entries, 8 positions opened, and three groups (A, B, C) that each name one more entry, its tag, which stays
/// unopened: only its RIPEMD-160 preimage is shown. The schedule "AllBlCllllf" says in what order the script checks
/// a group's tag (a letter), looks an opening up by the group's number ('l') or by a number of its own ('f').
/// A group's numbers, joined (4 - 2 - 2 copies: a - b + c for three, |a - b| for two), must point at its tag.
/// Nothing here needs a secret: the tags are found from the entries alone, and the KEY runs the same sums.
public enum VaultTags {
    static let schedule: [Character] = Array("AllBlCllllf")
    static let names: [Character] = ["A", "B", "C"]
    static let sizes = [3, 2, 2]                    // how many lookups each group's number is joined from
    static let N = VaultLock.tagEntries, H = VaultLock.tagPositions, G = VaultLock.tagGroups
    /// A spend is taken only if exactly this many arrangements of its openings and tags pass the script.
    public static let cap = 1

    /// One step of the schedule. kind: "T" checks a group's tag, "l" a lookup of the group on top, "f" a lookup
    /// with a number of its own. above: the copies left above the pool. position: which opening (lookups only).
    struct Event { let kind: Character; let group: Int; let above: Int; let position: Int }

    /// The events, the positions of each group's copies, and the event of each group's last lookup.
    static let plan: (events: [Event], copies: [[Int]], last: [Int]) = {
        var stack = [(g: Int, j: Int)](), events = [Event](), position = 0
        var copies = sizes.map { [Int](repeating: -1, count: $0) }
        var last = [Int](repeating: -1, count: sizes.count)
        for (i, c) in schedule.enumerated() {
            if let g = names.firstIndex(of: c) {
                for j in 0..<sizes[g] { stack.append((g, j)) }
                events.append(Event(kind: "T", group: g, above: stack.count, position: -1))
            } else if c == "l" {
                let top = stack.removeLast()
                events.append(Event(kind: "l", group: top.g, above: stack.count, position: position))
                copies[top.g][top.j] = position
                last[top.g] = i
                position += 1
            } else {
                events.append(Event(kind: "f", group: -1, above: stack.count, position: position))
                position += 1
            }
        }
        return (events, copies, last)
    }()

    /// A group's joined number from the witness numbers of its lookups.
    static func join(_ g: Int, _ w: [Int]) -> Int {
        let c = plan.copies[g]
        if sizes[g] == 3 { return w[c[0]] - w[c[1]] + w[c[2]] }
        return abs(w[c[0]] - w[c[1]])
    }

    private struct Slot: Equatable { let kind: UInt8; let i: Int }     // kind: 0 tag (i the group), 1 T, 2 A, 3 H, 4 B, 5 idx

    /// The lock script, as `tag_script_of` builds it, and where each digest's script code starts.
    public static func script(commitments coms: [Data], pub: Data, layout D: [Int]) -> (script: Data, codes: [Int]) {
        guard coms.count == N, D.count == H else { return (Data(), []) }
        var below = [Slot]()
        for g in 0..<G { below.append(Slot(kind: 0, i: g)) }
        for i in (0..<H).reversed() {
            for kind in [UInt8(1), 2, 3, 4, 5] { below.append(Slot(kind: kind, i: i)) }
        }
        var pool = N, top = 0
        func depth(_ it: Slot) -> Int { top + pool + below.count - 1 - (below.firstIndex(of: it) ?? 0) }
        func drop(_ it: Slot) { if let k = below.firstIndex(of: it) { below.remove(at: k) } }
        var s = [UInt8]()
        for j in stride(from: N, to: 0, by: -1) { s.append(20); s += [UInt8](coms[j - 1]) }
        for e in plan.events {
            if e.kind == "T" {
                let g = e.group
                for q in plan.copies[g] {
                    let idx = Slot(kind: 5, i: q)
                    s += VaultLock.num(depth(idx)); s.append(0x7a); drop(idx); top += 1
                }
                s += sizes[g] == 3 ? [0x6f, 0x94, 0x94] : [0x6e, 0x94, 0x90]
                top += 1
                s.append(0x7a); pool -= 1
                let tag = Slot(kind: 0, i: g)
                s += VaultLock.num(depth(tag)); s += [0x7a, 0xa6, 0x88]; drop(tag); top -= 1
            } else {
                if e.kind == "f" {
                    let idx = Slot(kind: 5, i: e.position)
                    s += VaultLock.num(depth(idx)); s.append(0x7a); drop(idx); top += 1
                }
                s.append(0x7a); pool -= 1
                s += VaultLock.num(depth(Slot(kind: 3, i: e.position))); s += [0x79, 0xa9, 0x88]; top -= 1
            }
        }
        guard top == 0 else { return (Data(), []) }
        return VaultLock.gatesAndKey(s, pool: pool, pub: pub, layout: D)
    }

    static func wellFormed(_ entries: [Int]) -> Bool { entries.count == H && entries.allSatisfy { $0 >= 0 && $0 < N } }

    /// The witness number of each position for these openings and these tags' entries, or nil when an entry is not
    /// in the pool when wanted or a group's joined number does not point at its tag. The KEY runs the same.
    public static func run(_ entries: [Int], _ tags: [Int]) -> [Int]? {
        guard wellFormed(entries), tags.count == G else { return nil }
        var pool = Array(0..<N), w = [Int](repeating: 0, count: H)
        var rank = [Int](repeating: 0, count: G), aboveOf = [Int](repeating: 0, count: G)
        for (i, e) in plan.events.enumerated() {
            if e.kind == "T" {
                guard let r = pool.firstIndex(of: tags[e.group]) else { return nil }
                rank[e.group] = r; aboveOf[e.group] = e.above
                pool.remove(at: r)
            } else {
                guard let r = pool.firstIndex(of: entries[e.position]) else { return nil }
                w[e.position] = r + e.above
                pool.remove(at: r)
                if e.kind == "l" && i == plan.last[e.group] {
                    if join(e.group, w) - aboveOf[e.group] != rank[e.group] { return nil }
                }
            }
        }
        return w
    }

    /// The tags' entries (groups A, B, C) for openings by position, the first that fit, or nil. Each group's tag is
    /// an entry that stays unopened; a choice is dropped as soon as a group's last lookup shows its number misses.
    public static func solve(_ entries: [Int]) -> [Int]? {
        guard wellFormed(entries) else { return nil }
        let opens = Set(entries), events = plan.events
        func go(_ i: Int, _ pool: [Int], _ rank: [Int], _ aboveOf: [Int], _ w: [Int], _ tags: [Int]) -> [Int]? {
            if i == events.count { return tags }
            let e = events[i]
            if e.kind == "T" {
                for (r, t) in pool.enumerated() where !opens.contains(t) {
                    var p2 = pool; p2.remove(at: r)
                    var rank2 = rank, above2 = aboveOf, tags2 = tags
                    rank2[e.group] = r; above2[e.group] = e.above; tags2[e.group] = t
                    if let got = go(i + 1, p2, rank2, above2, w, tags2) { return got }
                }
                return nil
            }
            guard let r = pool.firstIndex(of: entries[e.position]) else { return nil }
            var w2 = w; w2[e.position] = r + e.above
            var p2 = pool; p2.remove(at: r)
            if e.kind == "l" && i == plan.last[e.group] {
                if join(e.group, w2) - aboveOf[e.group] != rank[e.group] { return nil }
            }
            return go(i + 1, p2, rank, aboveOf, w2, tags)
        }
        let none = [Int](repeating: 0, count: G)
        return go(0, Array(0..<N), none, none, [Int](repeating: 0, count: H), [Int](repeating: -1, count: G))
    }

    /// How many (order of the openings, aim of the tags) the script takes with only these to show, counted to cap + 1.
    public static func arrangements(_ entries: [Int], _ tags: [Int], cap: Int = VaultTags.cap) -> Int {
        guard wellFormed(entries), tags.count == G else { return 0 }
        let events = plan.events
        var found = 0
        func go(_ i: Int, _ pool: [Int], _ usedOpen: Set<Int>, _ usedTag: Set<Int>, _ rank: [Int], _ aboveOf: [Int], _ w: [Int]) {
            if found > cap { return }
            if i == events.count { found += 1; return }
            let e = events[i]
            if e.kind == "T" {
                for t in tags where !usedTag.contains(t) {
                    guard let r = pool.firstIndex(of: t) else { continue }
                    var p2 = pool; p2.remove(at: r)
                    var rank2 = rank, above2 = aboveOf
                    rank2[e.group] = r; above2[e.group] = e.above
                    go(i + 1, p2, usedOpen, usedTag.union([t]), rank2, above2, w)
                }
                return
            }
            for o in entries where !usedOpen.contains(o) {
                guard let r = pool.firstIndex(of: o) else { continue }
                var w2 = w; w2[e.position] = r + e.above
                if e.kind == "l" && i == plan.last[e.group] {
                    if join(e.group, w2) - aboveOf[e.group] != rank[e.group] { continue }
                }
                var p2 = pool; p2.remove(at: r)
                go(i + 1, p2, usedOpen.union([o]), usedTag, rank, aboveOf, w2)
            }
        }
        let none = [Int](repeating: 0, count: G)
        go(0, Array(0..<N), [], [], none, none, [Int](repeating: 0, count: H))
        return found
    }

    /// One entry a position, all distinct, with tags that fit and no more than the cap of arrangements left:
    /// the picks and the tags' entries, or nil.
    static func assign(_ cand: [[VaultSpend.Pick]]) -> (picks: [VaultSpend.Pick], tags: [Int])? {
        guard cand.count == H else { return nil }
        var out = [VaultSpend.Pick]()
        func go(_ i: Int) -> [Int]? {
            if i == H {
                let entries = out.map { $0.entry }
                guard let tags = solve(entries), arrangements(entries, tags) <= cap else { return nil }
                return tags
            }
            for c in cand[i] where !out.contains(where: { $0.entry == c.entry }) {
                out.append(c)
                if let got = go(i + 1) { return got }
                out.removeLast()
            }
            return nil
        }
        guard let tags = go(0) else { return nil }
        return (out, tags)
    }
}
