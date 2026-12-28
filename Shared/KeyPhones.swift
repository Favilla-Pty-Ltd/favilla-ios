// KeyPhones.swift - where the KEY pairs and forgets phones, in one place.
//
// The pairing sentences are shown by the app and by the AutoFill sheet, so the
// words live here in Shared (KeyMenu is in the Bitcoin core, which the sheet
// does not have). KEY drop 11iu (firmware issue #168, 27 Dec 2026) moves both
// rows to Settings > Phones, in VAULT and in NOSTR over Bluetooth; before it
// they were under Settings > Network (NOSTR) and Settings > Bluetooth (VAULT).
//
// `renamed` is turned on with `KeyMenu.connect`, and only once the owner says
// 11iu is on his KEY. `KeyMenu.pairAPhone` and `forgetPhones` in the Android app.

enum KeyPhones {
    static let renamed = true   // 29 Dec 2026: the owner has 11iu on his KEY

    static func pairAPhone(renamed: Bool = renamed) -> String { renamed ? "Settings > Phones > Pair a phone" : "Settings > Network > Pair a phone" }
    static func forgetPhones(renamed: Bool = renamed) -> String { renamed ? "Settings > Phones > Forget phones" : "Settings > Bluetooth > Forget phones" }
    /// For a KEY that no longer has this iPhone's pairing: where Forget phones and Pair a phone are.
    static func forgetThenPair(renamed: Bool = renamed) -> String {
        renamed ? "On the KEY open Settings > Phones, then Forget phones, then Pair a phone."
                : "On the KEY open Settings, then Forget phones (under Bluetooth in VAULT mode, under Network in NOSTR mode), then Pair a phone."
    }
}
