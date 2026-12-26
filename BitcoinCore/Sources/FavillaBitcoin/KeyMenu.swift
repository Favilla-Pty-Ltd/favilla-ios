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
