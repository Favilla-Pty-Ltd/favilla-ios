// KeyMenu.swift - where things are on the KEY's BITCOIN menu, in one place.
//
// The app sends people to KEY menus by name, and a wrong name is a dead end:
// until 26 Dec 2026 both apps said "Export cosigner key", a row the KEY has
// not had since 29 Oct (firmware issue #164). Every page that names one of
// these rows takes the words from here, and the tests hold them to the KEY's
// own row titles (src/multisig_ui.inc).
//
// `guided` chooses between the two menus a KEY can have:
//   true   the KEY with firmware issue #163 (branch bitcoin-menus): Wallets >
//          Set up multisig > 1 Share this KEY / 2 Add the wallet / 3 Check it,
//          and Single-sig > Watch-only key
//   false  the KEY before it: Wallets > Join a multisig / Import multisig,
//          and Single-sig > Export watch-only
// A build must not reach anyone whose KEY has the other menu.

public enum KeyMenu {
    public static let guided = true

    /// KEY drop 11iu (firmware issue #168, 27 Dec 2026): Settings > Phones, Receive > Check an address (any
    /// wallet, single-sig too), Wallets > Connect the app > Addresses only / Watch-only key. False: the names
    /// KEYs have before it. Turn it on only once the owner says 11iu is on his KEY, and never let a build with
    /// it on reach anyone whose KEY has the other menus. `KeyPhones.renamed` (Shared/KeyPhones.swift, for the
    /// pairing sentences the AutoFill sheet also shows) is turned on with it. `KeyMenu.IU11` in the Android app.
    public static let connect = true   // 29 Dec 2026: the owner has 11iu (c04f51e6) on his KEY

    /// The KEY's Check an address looks through the first 1000 addresses of each wallet (index 0 to 999).
    public static let lastCheckedOnKey: UInt32 = 999
    /// The last receive address of a single-sig wallet the app can send someone to the KEY to check.
    public static func lastReceive(connect: Bool = connect) -> UInt32 { connect ? lastCheckedOnKey : lastReceiveOnKey }

    /// The KEY shows its key for a multisig (the first of its pages is the one to scan).
    public static var shareThisKey: String { path(guided: guided, .share) }
    /// The KEY scans the wallet the app shows, and keeps it.
    public static var addTheWallet: String { path(guided: guided, .add) }
    /// The KEY shows its single-sig account key (xpub).
    public static var watchOnlyKey: String { connect ? "Bitcoin > Wallets > Connect the app > Watch-only key" : path(guided: guided, .watch) }
    /// Unchanged by #163; renamed by 11iu.
    public static func sendAddresses(connect: Bool = connect) -> String { connect ? "Bitcoin > Wallets > Connect the app > Addresses only" : "Bitcoin > Wallets > Single-sig > Send addresses" }
    /// The row's own name, for a sentence.
    public static func sendAddressesRow(connect: Bool = connect) -> String { connect ? "Connect the app > Addresses only" : "Send addresses" }

    /// The last single-sig receive address the KEY's own Receive page goes to (Receive #99).
    public static let lastReceiveOnKey: UInt32 = 99

    /// How to check a receive address on the KEY (firmware issue #164 section 4, 26 Dec 2026).
    /// `index` is the wallet's own, from 0: the app shows it as "Address index+1", the KEY as
    /// "Receive #index". Until this the app sent everyone to Receive > Verify address, a row the
    /// KEY has only once a multisig wallet is added, and which refuses a single-sig address
    /// ("Not a P2WSH address", msVerifyAddress). Nil where the KEY cannot show the address. The multisig line names no words from
    /// the KEY's answer: it reads "Yours: Receive #5" before #163 and "It matches / Receive address #5 of" with it;
    /// both show a tick, or a cross for an address that is not the wallet's.
    public static func receiveCheck(multisig: Bool, index: UInt32, connect: Bool = connect) -> String? {
        // 11iu: one way for every wallet. The KEY scans the address and finds the wallet itself.
        if connect {
            guard index <= lastCheckedOnKey else { return nil }
            return "Before a large payment, check this address on your KEY. On the KEY: Bitcoin > Receive > Check an address, then scan this code. The KEY should show It matches and receive address #\(index) of this wallet. If it shows Not found, do not send to it."
        }
        if multisig {
            return "Before a large payment, check this address on your KEY. On the KEY: Bitcoin > Receive > Verify address, then scan this code. The KEY should show a tick and receive address #\(index) of this wallet. If it shows a cross, do not use the address."
        }
        guard index <= lastReceiveOnKey else { return nil }
        return "Before a large payment, check this address on your KEY. On the KEY: Bitcoin > Receive (then Single-sig, if it asks). Move to Receive #\(index) and compare it with this address. The KEY counts from 0, so Address \(index + 1) here is Receive #\(index) there."
    }

    // MARK: - The "On your KEY" strip (firmware issue #164, section 4)

    /// One menu step on the KEY: the row's own name, and its icon by the name the KEY's
    /// own icon files have (firmware docs/brand/menu). The app draws one tile a step.
    public struct Step: Equatable {
        public let name: String
        public let icon: String
        public init(_ name: String, _ icon: String) { self.name = name; self.icon = icon }
    }

    /// Where a Bitcoin page sends someone on the KEY.
    public enum Route: CaseIterable {
        case scanPrivate, scanXpub, multiShare, multiAdd, multiCheck, receiveMultisig, receiveSingle, sign
    }

    /// The steps, in the KEY's own order. The last one is where the KEY is left.
    public static func steps(_ r: Route) -> [Step] { steps(r, guided: guided) }
    public static func steps(_ r: Route, guided: Bool, connect: Bool = connect) -> [Step] {
        let btc = Step("Bitcoin", "bitcoin"), wallets = Step("Wallets", "wallets"), single = Step("Single-sig", "key")
        if connect {
            let app = Step("Connect the app", "phone")
            let check = [btc, Step("Receive", "receive"), Step("Check an address", "verify")]
            switch r {
            case .scanPrivate: return [btc, wallets, app, Step("Addresses only", "keyshield")]
            case .scanXpub: return [btc, wallets, app, Step("Watch-only key", "eye")]
            case .receiveMultisig, .receiveSingle: return check
            case .multiCheck: if !guided { return check }
            default: break
            }
        }
        let setup = Step("Set up multisig", "setup"), receive = Step("Receive", "receive")
        switch r {
        case .scanPrivate: return [btc, wallets, single, Step("Send addresses", "keyshield")]
        case .scanXpub: return [btc, wallets, single, Step(guided ? "Watch-only key" : "Export watch-only", "eye")]
        case .multiShare: return guided ? [btc, wallets, setup, Step("1 Share this KEY", "qr")] : [btc, wallets, Step("Join a multisig", "qr")]
        case .multiAdd: return guided ? [btc, wallets, setup, Step("2 Add the wallet", "scan")] : [btc, wallets, Step("Import multisig", "scan")]
        case .multiCheck: return guided ? [btc, wallets, setup, Step("3 Check it", "verify")] : [btc, receive, Step("Verify address", "verify")]
        case .receiveMultisig: return [btc, receive, Step("Verify address", "verify")]
        case .receiveSingle: return [btc, receive]
        case .sign: return [btc, Step("Sign", "sign")]
        }
    }

    /// What follows "Then" under the tiles, or nil. `batch` is the KEY's own label for a batch
    /// of addresses ("0 to 99"); `receive` is the KEY's number for the address, from 0.
    public static func then(_ r: Route, batch: String = "0 to 99", receive: UInt32 = 0, connect: Bool = connect) -> String? {
        switch r {
        case .scanPrivate: return "choose " + batch
        case .receiveMultisig: return "scan this address"
        case .receiveSingle: return connect ? "scan this address" : "find Receive #\(receive) and compare"
        case .sign: return "scan this code"
        default: return nil
        }
    }

    /// The whole strip as one sentence, for VoiceOver and TalkBack.
    public static func spoken(_ r: Route, batch: String = "0 to 99", receive: UInt32 = 0, connect: Bool = connect) -> String {
        var s = "On your KEY: " + steps(r, guided: guided, connect: connect).map { $0.name }.joined(separator: ", then ")
        if let t = then(r, batch: batch, receive: receive, connect: connect) { s += ". Then " + t }
        return s + "."
    }

    // MARK: VAULT (firmware issue #165)

    /// What a VAULT page shows of the KEY: not a menu path, the page the KEY puts up and the press it
    /// waits for. The names are the app's own earlier words for those pages; the icons are stand-ins
    /// until the KEY has VAULT icons of its own.
    public enum Prompt: CaseIterable { case changeEntry, newEntry, folder, backup, computer }

    /// The strip's label: most are "ON YOUR KEY".
    public static func label(_ p: Prompt) -> String {
        switch p {
        case .backup: return "YOUR KEY NEEDS"
        case .computer: return "ON THE COMPUTER"
        default: return "ON YOUR KEY"
        }
    }
    public static func steps(_ p: Prompt) -> [Step] {
        switch p {
        case .changeEntry: return [Step("CHANGE ENTRY", "pencil"), Step("Hold ENTER", "enter")]
        case .newEntry: return [Step("NEW ENTRY", "plus"), Step("Hold ENTER", "enter")]
        case .folder: return [Step("SEALED FOLDER", "modevault"), Step("Press ENTER", "enter")]      // the KEY's page: SEALED FOLDER, Open it?
        // VAULT itself is the Favilla vault symbol, never a padlock (firmware issue #173, KEY 11jb): the
        // padlock is kept for what is locked or sealed. The Sealed folder page comes up in VAULT, so its step too.
        case .backup: return [Step("VAULT", "modevault"), Step("PIN in", "pin")]
        case .computer: return [Step("Favilla button", "browser"), Step("Its code", "qr")]
        }
    }
    /// What follows "Then", or nil. `site` is the site the KEY's page should name.
    public static func then(_ p: Prompt, site: String = "") -> String? {
        switch p {
        case .changeEntry, .newEntry: return site.isEmpty ? "check the site it shows" : "check it shows " + site
        default: return nil
        }
    }
    public static func spoken(_ p: Prompt, site: String = "") -> String {
        let head: String = p == .computer ? "On the computer: " : p == .backup ? "Your KEY needs: " : "On your KEY: "
        var s = head + steps(p).map { $0.name }.joined(separator: ", then ")
        if let t = then(p, site: site) { s += ". Then " + t }
        return s + "."
    }

    // MARK: Settings (firmware issue #180)

    /// The words of the Settings page and the two pages under its top and its foot, the same in both apps.
    public enum Settings {
        public static let title = "Settings"
        public static let done = "Done"
        // The KEY card.
        public static let keyName = "Favilla KEY"
        public static let paired = "Paired with this phone"
        public static let noKey = "No KEY yet"
        public static let noKeyLine = "Pair one to get started"
        public static let pair = "PAIR MY KEY"
        // The groups and their rows.
        public static let passwords = "PASSWORDS", nostr = "NOSTR", help = "HELP"
        public static let autofill = "AutoFill", backup = "Vault backup", computers = "Computers"
        public static let connection = "Connection", connectApps = "Connect apps", ring = "Ring for calls"
        public static let guide = "Setup guide", troubleshooting = "Troubleshooting", privacy = "Privacy policy"
        public static let guideUrl = "https://favillakey.io/start/"
        // The states at the right.
        public static let on = "On", off = "Off", turnOn = "Turn on", never = "Never", none = "None"
        public static func computers(_ n: Int) -> String { n <= 0 ? none : "\(n)" }
        // Your KEY.
        public static let yourKey = "Your KEY"
        public static let find = "Find my KEY", switchMode = "Switch mode"
        public static let lockedLink = "Everything goes over the app's own locked link. Other apps on this phone can't ask your KEY for anything."
        public static let forget = "Forget this KEY"
        public static let forgetLine = "Your logins stay on the KEY. You can pair it again any time."
        public static let forgetAsk = "Forget this KEY?"
        public static let forgetAskLine = "This phone will no longer reach your KEY until you pair it again."
        public static let forgetAgain = "Tap again to forget"
        // Troubleshooting.
        public static let troubleLine = "If something isn't working, send these to support. They never hold a password or a message."
        public static let logs = "LOGS"
        public static let lastSignIn = "Last sign-in", bluetoothLog = "Bluetooth", appsLog = "Connect apps and calls", chatLog = "Secure chat"
        public static let copyAll = "COPY ALL LOGS", copied = "COPIED", email = "EMAIL SUPPORT"
        public static let support = "support@favillakey.io"
        public static let emailLine = "The logs are not put in the email. To send them, copy them first and paste them in."
        public static let emailSubject = "Favilla app: help"
    }

    // MARK: The connection to the KEY for NOSTR (firmware issue #180)

    /// Bluetooth is the default; these are the words when the KEY turns out to be on Wi-Fi.
    public enum Connection {
        public static let bluetooth = "Bluetooth"
        public static let wifi = "Wi-Fi"
        /// The KEY answered on the local network.
        public static let onWifi = "Your KEY is on Wi-Fi."
        /// Not found over Bluetooth, and the app cannot tell where it is.
        public static let maybeWifi = "Not found over Bluetooth. Is your KEY on Wi-Fi?"
        public static let useWifi = "USE WI-FI"
        /// The answer of the KEY's own heartbeat (`/api/link`): only that counts as the KEY.
        public static func isKey(status: Int, body: String) -> Bool {
            status == 200 && body.count < 400 && body.contains("\"ok\":true") && body.contains("\"unlocked\":")
        }
    }

    // MARK: Bringing passwords over from another app (firmware issue #177)

    /// The words of "Bring your passwords", the same in both apps.
    public enum Import {
        public static let title = "Bring your passwords"
        public static let line = "Straight from the password app you use now. No files."
        public static let notNow = "Not now"
        public static let fromApp = "From another app"
        public static let fromFile = "From a file"
        public static let fileLine = "A CSV export from the other app"
        /// Said first, before the owner exports anything.
        public static let needVault = "First put your KEY in VAULT, with its PIN in."
        public static let passkeys = "Passkeys do not come across. Your KEY makes its own: sign in with the password, then add a new passkey on the site."
        public static let stillThere = "Your passwords are still in the old app. Check a few on your KEY and make a vault backup before you delete them there."
        public static let fileStill = "The file still has every password in it. Delete it."
        public static let noApp = "No app on this phone offers its passwords this way. Use a file instead."
        /// The iPhone's way in: Apple makes the old app start it.
        public static let iphoneSteps = ["Open Passwords", "Tap the three dots", "Export Data to Another App", "Choose Favilla"]
        public static let iphoneOthers = "1Password, Bitwarden and Chrome have their own export: look for Export in their settings."
        public static func appLine(android: Bool) -> String {
            android ? "Pick the app and approve. Your KEY asks for its PIN once." : "The old app hands them to Favilla. Your KEY asks for its PIN once."
        }
        private static func n(_ k: Int, _ one: String, _ many: String) -> String { "\(k) " + (k == 1 ? one : many) }
        /// What is about to go, in one or two sentences, before anything is sent.
        public static func summary(passwords: Int, codes: Int, already: Int, noFit: Int, noRoom: Int) -> String {
            var s = n(passwords, "login", "logins") + (codes > 0 ? " and " + n(codes, "sign-in code", "sign-in codes") : "") + " to bring."
            if already > 0 { s += " \(already) already on your KEY." }
            if noFit > 0 { s += " " + (noFit == 1 ? "1 does not fit." : "\(noFit) do not fit.") }
            if noRoom > 0 { s += " No room for \(noRoom): your KEY holds 400." }
            return s
        }
        public static func passkeySites(_ k: Int) -> String { k == 1 ? "1 site had a passkey" : "\(k) sites had a passkey" }
    }

    // MARK: Asking to turn AutoFill on (firmware issue #176)

    /// The words of the page that ends pairing and of the row in VAULT, the same in both apps.
    public enum AutoFill {
        public static let title = "Let Favilla fill passwords"
        public static let line = "A sign-in box then offers Favilla, and a press on your KEY fills it."
        public static let turnOn = "TURN ON"
        public static let notNow = "Not now"
        public static func done(android: Bool) -> String { "Favilla fills passwords on this " + (android ? "phone." : "iPhone.") }
        /// The row at the top of VAULT while it is off.
        public static let rowTitle = "AutoFill is off"
        public static let rowHide = "Don't show this again"
        /// What there is to turn on, in order. The iPhone has one thing; Android has up to three.
        public static func items(android: Bool) -> [(title: String, line: String)] {
            android ? [("Password boxes", "In apps and browsers"), ("Passkeys", "Sign in without a password"), ("Chrome", "Autofill using another service")]
                    : [("Passwords and passkeys", "In apps and in Safari")]
        }
    }

    // MARK: A login's page (firmware issue #167)

    /// The words of a login's page and the two pages under it, the same in both apps.
    /// The old password the KEY keeps after a change, until the owner says whether the site took the new one
    /// (firmware issue #184). The same words in both apps.
    public enum OldCopy {
        public static func cardTitle(_ count: Int) -> String { count == 1 ? "DID THE NEW PASSWORD WORK?" : "DID THE NEW PASSWORDS WORK?" }
        public static let test = "Test it"
        public static let no = "No"
        public static let works = "It works"
        public static let hint = "Test it first. If the site takes the new password, tap It works. If not, tap No and the old one goes back."
        public static let askBack = "Go back to the old password?"
        public static let askBackMore = "The new one is removed from the KEY."
        public static let askBackYes = "Go back to the old one"
        public static func backOnKey(_ site: String) -> String { "The KEY shows OLD PASSWORD for \(site), \"Use the old password again\". Hold ENTER there." }
        public static let backDone = "The old password is back on your KEY. The new one is gone."
        public static func worksOnKey(_ site: String) -> String { "The KEY shows DELETE ENTRY for \(site). Hold ENTER there to let the old password go." }
        public static let worksDone = "The old password is gone from your KEY."
        /// A KEY before 11jk has no PW_PUT_BACK.
        public static let needsUpdate = "Update your KEY to do this from the phone. On the KEY: open the old login in PASSWORDS, press DOWN for MORE, then PUT THIS ONE BACK."
        /// An old copy whose login is gone: it holds the only password.
        public static let onlyOne = "This is the only password left for this site."
        public static let putItBack = "PUT IT BACK"
        public static let onlyOneMore = "The login it was kept for has been deleted. Put it back and it is the login for this site again, without the \"(old)\"."
        public static let putBackDone = "It is the login for this site again."
        /// Said before a login that still has an old copy is deleted.
        public static let deleteKeepsOld = "The old password stays on the KEY, marked old."
        /// The site of an old copy, less the tag.
        public static func siteOf(_ old: String) -> String { old.hasSuffix(" (old)") ? String(old.dropLast(6)) : old }
    }

    public enum Login {
        /// Where the KEY scans a site's two-factor QR. Until #167 the app named a row the KEY does not have ("ADD BY QR").
        public static let addCodePath = ["Vault", "Codes", "Add a code", "Scan QR"]
        public static var addCodeSpoken: String { "On your KEY: " + addCodePath.joined(separator: ", then ") + "." }
        public static let addCodeSteps = ["On the site, turn on two-factor with an authenticator app.", "Scan the QR code it shows with your KEY."]
        /// Change password goes through the site first. The iPhone's way in is its sign-in sheet. The Android app
        /// has no new password from a form yet (PARITY.md), so its steps go by the app: the KEY makes the password,
        /// the app copies it, the owner pastes it into the site.
        public static func changeSteps(android: Bool) -> [String] {
            android ? ["Sign in on the site and open its change password page.",
                       "Come back to Favilla and choose Make the new password. Hold ENTER on your KEY: it makes the new password and saves it.",
                       "Paste it into the site's new password box. Favilla copies it for 2 minutes."]
                    : ["Sign in on the site and open its change password page.",
                       "Tap the new password box. Choose Favilla, then New password for this site.",
                       "Hold ENTER on your KEY. It makes the new password and saves it."]
        }
        public static let keepsOld = "The KEY keeps the old one until the new one works"
        public static let foot = "Nothing changes until you hold ENTER on the KEY"
        /// Under "Change password": what is wrong, or how good it is. `strength` is the KEY's 0 to 3.
        public static func passwordState(breached: Bool, reused: Bool, strength: Int) -> (text: String, urgent: Bool) {
            if breached { return ("Seen in a breach", true) }
            if reused { return ("Reused on another login", true) }
            if strength == 1 { return ("Weak", true) }
            return (strength == 3 ? "Strong" : strength == 2 ? "Fair" : "Not scored", false)
        }
        public static func breachState(breached: Bool, checked: Bool) -> String { breached ? "Seen in one" : checked ? "None found" : "Not checked" }
        /// Under "Websites": "Only example.com", "2 websites", "2 websites, 1 passkey".
        public static func websitesState(site: String, websites: Int, passkeys: Int) -> String {
            let w = websites <= 1 ? (passkeys == 0 ? "Only " + site : "1 website") : "\(websites) websites"
            return passkeys == 0 ? w : w + ", \(passkeys) passkey" + (passkeys == 1 ? "" : "s")
        }
    }

    /// OPEN on the Change password page (firmware issue #167): the site's own change-password address where it
    /// serves one (https://<site>/.well-known/change-password), else the site itself.
    public enum ChangeLink {
        /// The host of a login's site, or nil when it is not a web address (an app's name, say).
        public static func host(_ site: String) -> String? {
            var s = site.trimmingCharacters(in: .whitespaces).lowercased()
            for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
            s = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
            if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
            guard s.contains("."), !s.hasPrefix("."), !s.hasSuffix("."),
                  s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" }) else { return nil }
            return s
        }
        public static func site(_ host: String) -> String { "https://" + host + "/" }
        public static func wellKnown(_ host: String) -> String { "https://" + host + "/.well-known/change-password" }
        /// A path no site has. A site that answers "found" to it answers "found" to anything, so its answer for
        /// the real one proves nothing (the test the W3C's change-password note gives).
        public static func madeUp(_ host: String) -> String { "https://" + host + "/.well-known/resource-that-should-not-exist-whose-status-code-should-not-be-200" }
        /// The two answers' status codes after redirects; nil for no answer. True: open the well-known address.
        public static func served(wellKnown: Int?, madeUp: Int?) -> Bool {
            guard let w = wellKnown, let m = madeUp else { return false }
            return (200..<300).contains(w) && !(200..<300).contains(m)
        }
    }

    public enum Row { case share, add, watch }
    public static func path(guided: Bool, _ row: Row) -> String {
        switch (row, guided) {
        case (.share, true): return "Bitcoin > Wallets > Set up multisig > 1 Share this KEY"
        case (.add, true): return "Bitcoin > Wallets > Set up multisig > 2 Add the wallet"
        case (.watch, true): return "Bitcoin > Wallets > Single-sig > Watch-only key"
        case (.share, false): return "Bitcoin > Wallets > Join a multisig"
        case (.add, false): return "Bitcoin > Wallets > Import multisig"
        case (.watch, false): return "Bitcoin > Wallets > Single-sig > Export watch-only"
        }
    }
}
