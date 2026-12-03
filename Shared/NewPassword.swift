// NewPassword.swift - new passwords from iPhone AutoFill (KEY 11bi, issue #38).
//
// iOS 26.2 asks a credential manager for a strong password when the owner taps
// a new-password field, and hands it the site, username and password to save
// when the form is sent. The password is made by the KEY (GEN_PW 0x4F, its
// random source, no press, nothing stored) and saved on the KEY with a held
// ENTER (PW_SAVE 0x47, flags bit0 keeping the old one as "<site> (old)").

import CryptoKit
import Foundation

enum NewPassword {

    // MARK: Apple's password rules -> GEN_PW bytes

    static let lower: UInt8 = 0x01, upper: UInt8 = 0x02, digit: UInt8 = 0x04, special: UInt8 = 0x08

    struct Rules: Equatable {
        var minLen: UInt8 = 20
        var maxLen: UInt8 = 20
        var required: UInt8 = 0x0F
        var allowed: UInt8 = 0x0F
        var specials = ""            // "" = the KEY's default set
        var allowsSpecial: Bool { allowed & special != 0 }
    }

    /// Apple's `passwordrules` text ("required: upper; allowed: ascii-printable;
    /// minlength: 12; max-consecutive: 2"), as far as GEN_PW can say it. A
    /// `required` naming several classes ("upper, lower") means one of them;
    /// the first is required and the rest only allowed. nil or empty: the
    /// KEY's default (20 characters, all four classes).
    static func rules(_ text: String?) -> Rules {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return Rules() }
        var r = Rules(minLen: 0, maxLen: 0, required: 0, allowed: 0)
        var specials = Set<Character>(), anyPrintable = false
        for part in text.split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased(), value = kv[1]
            switch key {
            case "minlength": if let n = Int(value) { r.minLen = UInt8(clamping: max(Int(r.minLen), n)) }
            case "maxlength": if let n = Int(value) { r.maxLen = r.maxLen == 0 ? UInt8(clamping: n) : min(r.maxLen, UInt8(clamping: n)) }
            case "required", "allowed":
                var first = true
                for cls in classes(value) {
                    var bits: UInt8 = 0
                    switch cls {
                    case "lower": bits = lower
                    case "upper": bits = upper
                    case "digit": bits = digit
                    case "special": bits = special
                    case "ascii-printable", "unicode": bits = 0x0F; anyPrintable = true
                    default:
                        if cls.hasPrefix("[") {
                            for ch in cls.dropFirst().dropLast() {
                                if ch.isLowercase { bits |= lower } else if ch.isUppercase { bits |= upper }
                                else if ch.isNumber { bits |= digit }
                                else if ch.isASCII, ch != " " { bits |= special; specials.insert(ch) }
                            }
                        }
                    }
                    r.allowed |= bits
                    if key == "required", first { r.required |= (bits == 0x0F ? 0 : bits) }
                    first = false
                }
            default: break
            }
        }
        if r.allowed == 0 { r.allowed = 0x0F }
        if r.allowed & (lower | upper | digit) == 0 { r.allowed |= lower | upper | digit }
        r.required &= r.allowed
        if r.required == 0 { r.required = r.allowed & (lower | upper | digit) }
        // The range the site allows; the KEY makes 20, or the nearest in range.
        let lo = r.minLen == 0 ? 8 : max(8, min(64, Int(r.minLen)))
        let hi = max(lo, r.maxLen == 0 ? 64 : max(8, min(64, Int(r.maxLen))))
        r.minLen = UInt8(lo); r.maxLen = UInt8(hi)
        // Only the site's own specials when it named some and not "any printable".
        if r.allowed & special != 0, !anyPrintable, !specials.isEmpty {
            r.specials = String(specials.sorted().prefix(32))
        }
        return r
    }

    /// The comma-separated classes of one rule, keeping `[...]` sets whole.
    private static func classes(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inSet = false
        for ch in s {
            if ch == "[" { inSet = true }
            if ch == "]" { inSet = false }
            if ch == ",", !inSet { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(ch)
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur.trimmingCharacters(in: .whitespaces)) }
        return out.map { $0.hasPrefix("[") ? $0 : $0.lowercased() }
    }

    // MARK: A strong password made on the iPhone (18 Nov)

    /// iOS asks for its strong-password suggestion with no time to reach the
    /// KEY, so this one comes from the iPhone's own secure random generator,
    /// to the site's rules: 20 characters (or the nearest the site allows), one
    /// of every required class, no character twice in a row.
    static func make(_ r: Rules, plain: Bool = false) -> String {
        var g = SystemRandomNumberGenerator()
        let allowed = plain ? r.allowed & ~special : r.allowed
        let sets: [(UInt8, [Character])] = [
            (lower, Array("abcdefghijkmnopqrstuvwxyz")), (upper, Array("ABCDEFGHJKLMNPQRSTUVWXYZ")),
            (digit, Array("23456789")), (special, Array(r.specials.isEmpty ? "-_.!@#$%&*+=?" : r.specials))]
        let n = min(max(20, Int(r.minLen)), max(Int(r.maxLen), 8))
        let pool = sets.filter { allowed & $0.0 != 0 }.flatMap { $0.1 }
        guard !pool.isEmpty else { return "" }
        while true {
            var out: [Character] = sets.filter { r.required & allowed & $0.0 != 0 }.map { $0.1.randomElement(using: &g)! }
            while out.count < n { out.append(pool.randomElement(using: &g)!) }
            out = Array(out.prefix(n))
            out.shuffle(using: &g)
            if zip(out, out.dropFirst()).allSatisfy({ $0 != $1 }) { return String(out) }
        }
    }

    /// GEN_PW body: kind 0x01 strong, 0x02 letters and digits only.
    static func genBody(_ r: Rules, kind: UInt8) -> Data {
        var d = Data([kind, r.minLen, r.maxLen, r.required, r.allowed])
        let sp = Data(r.specials.utf8.prefix(32))
        d.append(UInt8(sp.count)); d.append(sp)
        return d
    }

    /// R_GEN_PW (decrypted): the password, or the KEY's status.
    static func parseGen(_ b: Data) -> Result<String, GenFailure> {
        let v = [UInt8](b)
        if let st = v.first, st != 0x00 { return .failure(.status(st)) }   // a refusal may carry the status alone
        guard v.count >= 2 else { return .failure(.status(0xFF)) }
        let n = Int(v[1])
        guard v.count >= 2 + n, n > 0, let s = String(bytes: v[2..<(2 + n)], encoding: .utf8) else { return .failure(.status(0xFF)) }
        return .success(s)
    }
    enum GenFailure: Error, Equatable { case status(UInt8) }

    static func genText(_ st: UInt8) -> String {
        switch st {
        case 0x04: return "Strong passwords come from the KEY in VAULT mode."
        case 0x05: return "Your KEY is locked."
        case 0x06: return "The KEY made 10 passwords in the last minute. Try again in a moment."
        case 0x07: return "The KEY couldn't follow this site's password rules."
        case 0x0E: return "The KEY's random generator didn't answer. Try again."
        case 0x11: return "Enter your PIN on the KEY, then try again."   // S_BUDGET (11eo, issue #75): no password was made, the KEY shows its PIN pad
        default: return String(format: "The KEY answered 0x%02X.", st)
        }
    }

    // MARK: A login the KEY just sent

    /// iOS's save after the KEY's own NEW LOGIN or NEW PASSWORD (or any fill)
    /// would ask the owner to save what the KEY already holds. For two minutes
    /// after a fill, a keyed hash of what was filled (never the password) is
    /// kept in the app group so that save can be skipped. iOS can ask more than
    /// once for one form (21 Nov), so the memo stays for its two minutes; key
    /// and hash go together when it is checked after that.
    private static let store = UserDefaults(suiteName: "group.io.favillakey.app") ?? .standard
    private static let memoKey = "fillMemo"

    static func recordFill(site: String, user: String, password: String) {
        var key = Data(count: 32)
        _ = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        let mac = tag(key, site, user, password)
        store.set(["k": key, "m": mac, "at": Date().timeIntervalSince1970], forKey: memoKey)
        // The site and username (not secret) for a retype box filled next.
        store.set(["site": site, "user": user, "at": Date().timeIntervalSince1970], forKey: lastKey)
    }

    private static let lastKey = "lastFill"

    /// The site and username filled from the KEY in the last minute (the KEY's
    /// "Send again?" window), for the retype box.
    static func lastFill(within: Double = 60) -> (site: String, user: String)? {
        guard let m = store.dictionary(forKey: lastKey), let site = m["site"] as? String, let user = m["user"] as? String,
              let at = m["at"] as? Double, Date().timeIntervalSince1970 - at < within else { return nil }
        return (site, user)
    }

    /// An AutoFill sheet is saving to the KEY (the KEY is asking for ENTER):
    /// the app keeps its own list reads away until it is done (30 Nov). A
    /// list read puts "Sharing list" on the KEY's screen over the question.
    static func holdKey(_ seconds: Double) { store.set(Date().timeIntervalSince1970 + seconds, forKey: "keyHeldUntil") }
    static func releaseKey() { store.removeObject(forKey: "keyHeldUntil") }
    static var keyHeld: Bool { store.double(forKey: "keyHeldUntil") > Date().timeIntervalSince1970 }

    private static let savedKey = "savedMemo"

    /// A password the KEY has just saved for this site (30 Nov): iOS asks to
    /// save a strong password when it is filled and again when the form is
    /// sent, sometimes with a different username. The second ask is skipped.
    /// Only a keyed tag is kept, never the password.
    static func recordSaved(site: String, password: String) {
        var key = Data(count: 32)
        _ = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        store.set(["k": key, "m": tag(key, site, "", password), "at": Date().timeIntervalSince1970], forKey: savedKey)
    }

    static func justSaved(site: String, password: String) -> Bool {
        guard let m = store.dictionary(forKey: savedKey), let k = m["k"] as? Data, let mac = m["m"] as? Data,
              let at = m["at"] as? Double, Date().timeIntervalSince1970 - at < 900 else {
            store.removeObject(forKey: savedKey)
            return false
        }
        return tag(k, site, "", password) == mac
    }

    /// True when this exact login was filled from the KEY in the last two minutes.
    static func justFilled(site: String, user: String, password: String) -> Bool {
        guard let m = store.dictionary(forKey: memoKey), let k = m["k"] as? Data, let mac = m["m"] as? Data,
              let at = m["at"] as? Double, Date().timeIntervalSince1970 - at < 120 else {
            store.removeObject(forKey: memoKey)
            return false
        }
        return tag(k, site, user, password) == mac
    }

    /// The name the KEY files a login under: a website's host, or an app's name
    /// as iOS gives it (case kept, as the fill asks for it).
    static func name(_ site: String, isApp: Bool) -> String {
        isApp ? (KeyLink.cleanAppName(site) ?? site) : host(site)
    }
    /// Whether a KEY entry's site is this name (a host, or an app's name whatever its case).
    static func same(_ entrySite: String, _ name: String, isApp: Bool) -> Bool {
        isApp ? entrySite.lowercased() == name.lowercased() : host(entrySite) == name
    }

    private static func tag(_ k: Data, _ site: String, _ user: String, _ pass: String) -> Data {
        var h = HMAC<SHA256>(key: SymmetricKey(data: k))
        // host(): "www.a.com", "A.com" and "https://a.com/x" are one site here.
        for part in [host(site), user.lowercased(), pass] { h.update(data: Data(part.utf8)); h.update(data: Data([0])) }
        return Data(h.finalize())
    }

    /// The registrable name of a site, by the KEY's own rule (login_qr.h
    /// savedName): "google.com" for accounts.google.com and myaccount.google.com,
    /// "bbc.co.uk" for www.bbc.co.uk. An address or a name with no dot is kept
    /// whole. One login is one family (1 Dec): a save on any of a family's
    /// hosts changes the login already there instead of adding another.
    static func family(_ s: String) -> String {
        let h = host(s)
        let lab = h.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if lab.count < 2 || lab.contains("") || h.allSatisfy({ $0.isNumber || $0 == "." }) || h.contains(":") { return h }
        var m = lab.count - 2
        if lab.count >= 3, lab[lab.count - 1].count == 2, lab[lab.count - 2].count <= 3 { m = lab.count - 3 }
        return lab[m...].joined(separator: ".")
    }
    /// The one of a login's names (its site, then its websites) that already
    /// covers a new website: the same registrable name, as the KEY's PW_ALSO
    /// rules (site_also.h ownsName). nil: the website would be new to the login.
    static func covering(_ names: [String], website: String) -> String? {
        let f = family(website)
        guard !f.isEmpty else { return nil }
        return names.first { family($0) == f }
    }
    /// Whether a KEY entry belongs to the family of the page asked about.
    static func sameFamily(_ entrySite: String, _ name: String, isApp: Bool) -> Bool {
        isApp ? same(entrySite, name, isApp: true) : family(entrySite) == family(name)
    }

    /// The host the KEY lists a site under: lower case, no scheme, no "www.".
    static func host(_ s: String) -> String {
        var h = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let u = URL(string: h.contains("://") ? h : "https://" + h), let hh = u.host { h = hh }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }
}
