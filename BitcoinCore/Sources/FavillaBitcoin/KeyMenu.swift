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

    /// The KEY shows its key for a multisig (the first of its pages is the one to scan).
    public static var shareThisKey: String { path(guided: guided, .share) }
    /// The KEY scans the wallet the app shows, and keeps it.
    public static var addTheWallet: String { path(guided: guided, .add) }
    /// The KEY shows its single-sig account key (xpub).
    public static var watchOnlyKey: String { path(guided: guided, .watch) }
    /// Unchanged by #163.
    public static let sendAddresses = "Bitcoin > Wallets > Single-sig > Send addresses"

    /// The last single-sig receive address the KEY's own Receive page goes to (Receive #99).
    public static let lastReceiveOnKey: UInt32 = 99

    /// How to check a receive address on the KEY (firmware issue #164 section 4, 26 Dec 2026).
    /// `index` is the wallet's own, from 0: the app shows it as "Address index+1", the KEY as
    /// "Receive #index". Until this the app sent everyone to Receive > Verify address, a row the
    /// KEY has only once a multisig wallet is added, and which refuses a single-sig address
    /// ("Not a P2WSH address", msVerifyAddress). Nil where the KEY cannot show the address. The multisig line names no words from
    /// the KEY's answer: it reads "Yours: Receive #5" before #163 and "It matches / Receive address #5 of" with it;
    /// both show a tick, or a cross for an address that is not the wallet's.
    public static func receiveCheck(multisig: Bool, index: UInt32) -> String? {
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
    public static func steps(_ r: Route, guided: Bool) -> [Step] {
        let btc = Step("Bitcoin", "bitcoin"), wallets = Step("Wallets", "wallets"), single = Step("Single-sig", "key")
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
    public static func then(_ r: Route, batch: String = "0 to 99", receive: UInt32 = 0) -> String? {
        switch r {
        case .scanPrivate: return "choose " + batch
        case .receiveMultisig: return "scan this address"
        case .receiveSingle: return "find Receive #\(receive) and compare"
        case .sign: return "scan this code"
        default: return nil
        }
    }

    /// The whole strip as one sentence, for VoiceOver and TalkBack.
    public static func spoken(_ r: Route, batch: String = "0 to 99", receive: UInt32 = 0) -> String {
        var s = "On your KEY: " + steps(r).map { $0.name }.joined(separator: ", then ")
        if let t = then(r, batch: batch, receive: receive) { s += ". Then " + t }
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
        case .folder: return [Step("SEALED FOLDER", "lock"), Step("Press ENTER", "enter")]      // the KEY's page: SEALED FOLDER, Open it?
        case .backup: return [Step("VAULT", "modevault"), Step("PIN in", "pin")]
        case .computer: return [Step("Favilla button", "puzzle"), Step("Its code", "qr")]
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
