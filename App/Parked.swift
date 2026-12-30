// Parked.swift - features left out of the first release (the owner's ruling,
// 21 and 23 Dec 2026; firmware issue #149; the KEY's docs/PARKED_FEATURES.md).
// Parked, not deleted: the code, the tests and the vectors all stay, and the
// tests keep running in CI. One switch for each, read wherever the feature is
// offered. Turning a switch to true brings everything back as it was.

enum Parked {
    /// The quantum vault (BITCOIN). While false:
    ///  - Add a wallet has no "Quantum vault", and Paste a descriptor says nothing of vaults
    ///  - a vault's code that is scanned or pasted gets the ordinary "not a wallet" answer
    ///  - the "Your computer" panel is not on the BITCOIN page
    ///  - VaultNostr does not connect, and a REMOTE search goes by QR code only
    /// A vault already added on this iPhone stays in the list and still opens, so
    /// nobody loses sight of a coin: only adding a new one is hidden. Its page says
    /// in one line that spending it needs a KEY whose firmware has the vault.
    static let quantumVault = false

    /// Sign in with Favilla (firmware issue #183): another Nostr app's nostrconnect request, scanned or
    /// opened as favillakey.io/connect/. A TEST on branch issue-183 until the owner has benched it: keep
    /// that branch off main. While false the scan row is not in Settings and a link gets one line saying
    /// this build does not have it.
    static let signInWithFavilla = true
}
