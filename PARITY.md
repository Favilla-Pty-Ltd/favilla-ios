# iPhone and Android: what each app has

The two apps are twins (see "The twin app" in CLAUDE.md). This list is kept the same in both repos. Update it with every feature.

| Feature | iPhone | Android | Note |
|---|---|---|---|
| App channel: pairing, MAC, counter, encrypted bodies, reports | yes | yes | Same test vectors in both |
| TIME after every connect, HELLO, the KEY's mode | yes | yes | |
| Trust only a KEY whose answer passed the MAC; stay with its address | yes | yes | |
| A pairing run has the KEY to itself | yes | yes | |
| Home page of modes | yes | yes | |
| Pairing page with the 6-digit code | yes | yes | Android: first bench run 10 Dec 2026 found nothing in the search; it looked for the Favilla service only, and now also for the keyboard service the KEY advertises in "App and keyboard", as the iPhone app does (run 20). Not yet seen to pair |
| Pairing by the KEY's camera (QR) | no (KEY side not wired) | no | |
| VAULT accounts list, health ring, filters | yes | yes | |
| One account, one row (passkeys beside the password) | yes | yes | Same rule, same sample data in tests |
| A login's page: facts, updated date, passkeys, websites | yes | yes | |
| Add or remove a login's websites (PW_ALSO), join two logins (PW_MERGE) | yes | add/remove yes; join wired, no picker yet | Android's WEBSITES card now adds (field) and removes (per row); an address already covered, and the 8-website cap, are said on the phone before the KEY is asked (3 Dec), same as iPhone. PW_MERGE has an AppModel method; its two-login picker comes with the account-list work |
| VAULT: the sealed folder (files, PDFs and photos sealed on the phone, opened by the KEY with its PIN in and ENTER, over Bluetooth or by QR code; firmware issue #111) | yes (Bluetooth: KEY 11ic with G0 v28; the KEY's QR side is not built yet). Thumbnails, select several to delete or export, and files shared from other apps sealed on arrival even while locked (3 Dec) | no | Android has the bytes, the sealing, the way in while locked and the vectors in its protocol module (`SealedFolder.kt`); its pages come once the iPhone side has been run against a KEY |
| Proposals from Apple's shared-credentials list | yes | no | |
| Add a login from the app (PW_SAVE, PW_RESULT, GEN_PW) | yes | yes | |
| Edit a login's site, username, password or note | yes | yes | Android: "Edit this login" on the account page; blank password or note keeps the current one |
| Delete a login (PW_DELETE) | yes | yes | Android one at a time |
| Show a login on the KEY (SHOW) | yes | yes | |
| Sign in on the site (ready the login on the KEY, open the site in an in-app browser) | yes | yes | Android uses Chrome Custom Tabs, tinted to the brand; the login stays on the KEY and is never sent to the phone. Not run on a phone yet |
| One-time code to the clipboard (OTP) | yes | yes | |
| One-time code filled into a site's or app's code box | yes (iOS 18 AutoFill) | yes, Android Autofill (10 Dec 2026, run 22) | Android: a code box gets its own row, "One-time code for (site) from the KEY"; the sheet asks the KEY and fills it, one digit a box where a page uses single-digit boxes. A box is taken as a code box when the page or app says so, or when a page with no password box draws 6 to 8 boxes of one character each (firmware issue #126). Does not apply on iPhone: iOS decides which box is a code box. Not run on a phone yet |
| Tidy extra copies (DUP_COUNT, DUP_TIDY) | yes | yes | |
| Breach check (HEALTH, ASSESS, ASSESS_ONE) | yes | yes (ASSESS_ONE not wired) | Android: CHECK BREACHES on the VAULT list runs ASSESS then the HEALTH rounds against Have I Been Pwned (k-anonymity), same packing and vectors as iPhone (HealthTest). Per-entry rescore (ASSESS_ONE) still to wire |
| Quiet LIST_STATE check every 8 s with the app in front | yes | no | |
| Import passwords (IMPORT) | yes | no | |
| Old copy card ("Did the new passwords work?") | yes | no | Firmware issue #106 may replace it |
| Voice sign-in (TYPE_LOGIN) | yes | no | |
| Vault backup courier (VAULT_INFO, GET, DONE, PUT) | yes | yes | Android: Settings > Vault backup, BACK UP NOW / RESTORE. The relay WebSocket is OkHttp; the courier loop and byte helpers match the iPhone app (VaultCourierTest). Needs the KEY in NOSTR Bluetooth mode; not run against a KEY yet |
| Sign in with a password from the KEY (FILL) | yes, AutoFill | yes, Credential Manager and Autofill | Android has two systems; Favilla is in both since run 21 |
| Ordinary password boxes in browsers and apps | yes (iOS has one system) | yes, Android Autofill (10 Dec 2026, run 21) | Android: one row, "Favilla KEY", opens the sheet; the login goes into the two boxes. A page's address only from a browser on the published list, checked by its certificate. The owner chooses Favilla KEY as the phone's service, and in Chrome turns on "Autofill using another service". No suggestion on the keyboard's own strip yet (the row shows under the box). New passwords are not offered from a form on Android yet. Passwords and passkeys filled on the owner's Pixel, 10 Dec 2026 |
| Passkey sign-in and creation (CTAP2, "none" attestation) | yes | yes | Android not run on a phone yet |
| "Use a password instead" when there is no passkey | yes | no | |
| Save a password the site offers (FIND, PW_SAVE with keep-old, 0x17 retry) | yes | yes | |
| New password from the sign-in sheet (fill or paste rule) | yes | no | Android's Credential Manager has no such sheet; to be designed |
| iOS strong-password suggestion saved when filled | yes | does not apply | |
| Account list above the keyboard (opt-in cache) | yes | no | |
| NOSTR client: the KEY's PWA in a web view with bridge.js | yes | yes | Android takes the page and the bridge from the iPhone repo at build time; not run on a phone yet |
| NOSTR routes: Bluetooth (API 0x3A) and Wi-Fi (local addresses only) | yes | yes | Android not run on a phone yet |
| NOSTR: client's device pairing cleared after the app is paired again | yes | yes | |
| NOSTR: pictures from the phone into a post (file chooser) | yes | yes | |
| NOSTR: Sign for other apps (the bunker), nudges, lock nudge to the page | yes | no | Android next; needs a background service. The 0xB9 answer with its drops list (3 Dec) is read and tested in both; only the iPhone app uses it |
| NOSTR: calls (call window, ringing, push), camera and microphone in the page | yes | no | |
| NOSTR: link preview cards, in-app browser, YouTube player | yes | no | Android opens links and videos outside the app |
| NOSTR: hand-over page when the KEY is in the other mode | yes | no | |
| NOSTR: client kept running under Home and VAULT | yes, 10 minutes | yes, while the app is open | Android lets the Bluetooth link go when the app leaves the screen |
| BITCOIN: watch-only wallet, single-sig from the KEY by QR | yes | no | iPhone first (2 Dec 2026); not run against a KEY yet. Android follows; the core's tests and vectors carry over |
| BITCOIN: multisig coordinator (create, register on each KEY, collect signatures) | yes | no | |
| BITCOIN: send with coin control and fee choice, PSBT by animated QR, signatures checked before broadcast | yes | no | |
| BITCOIN: Electrum server (own, or public with a warning), certificate pinned on first use | yes | no | |
| BITCOIN: exposed keys (coins on an address already spent from are marked, with a move to a fresh address; 5 Dec 2026) | yes | no | Comes to Android with its BITCOIN mode; the check is in the wallet core, which carries over |
| BITCOIN: address-only wallet (batches of addresses from the KEY instead of the xpub; firmware issue #113, KEY d1be7e0) | yes | no | Comes to Android with its BITCOIN mode; the batch reader, the hint and their vectors are in the wallet core, which carries over |
| BITCOIN: symbols and names (5 Dec 2026): Single sig (private) = key in a shield, Single sig (xpub) = key, Multisig = keys on a ring; icon tabs History, Receive, Send, Coins; addresses-left and coins-exposed chips under the balance that open their panels | yes | no | Comes to Android with its BITCOIN mode: same names, same symbols (scripts/make_btc_icons.py in the iPhone repo draws them) |
| BITCOIN: quantum-safe vault, stage 1 (6 Dec 2026, firmware #115 and #116; a TEST): scan the KEY's public lock (FVPL), rebuild the script and take it only if SHA256(script) is the program, show the one address with "One deposit only", watch it; the same vault scanned again is the same wallet | yes | bytes only | Android: `protocol/.../Vault.kt` reads and proves the lock with the same vector (`VaultTest`); its pages come with Android's BITCOIN mode. Spending is the next row |
| BITCOIN: quantum-safe vault, stage 3 (6 Dec 2026; a TEST): spend one coin to one or two outputs, the search on the graphics chip (a sieve, checked against the processor first), the request with its deposit transaction (FVPS v2, firmware 87503c3) as an animated code of plain parts and kept, the KEY's answer (FVPW) proved opening by opening and then sent at once | yes | no | iPhone build 414 (412 sent the old request, which the KEY now refuses); not run against a KEY or on a phone's chip before that build. Android needs BITCOIN mode and a Vulkan or NEON search |
| BITCOIN: bump fee (6 Dec 2026, firmware #117): replace one of the wallet's own waiting payments at a higher rate, the extra fee from the change (dropped under dust, a confirmed coin added if it cannot cover it), BIP-125 rules, old and new fee shown, signed on the KEY by QR | yes | no | Comes to Android with its BITCOIN mode; the rules and their tests are in the wallet core, which carries over. Speed up (child pays for parent) is not built in either app yet |
| BITCOIN: live updates (6 Dec 2026, firmware #118): every watched address and new blocks subscribed to while BITCOIN is open, a changed address read alone, reconnect and resubscribe; an optional background check with a local notification (no outside server) | yes | no | Comes to Android with its BITCOIN mode (WorkManager for the background check); the per-address refresh and its tests are in the wallet core |
| BITCOIN: quantum-safe vault at level 88 as well as 80 (7 Dec 2026, firmware 7d098c9): taken from the KEY, the level shown, the search timed on this phone first with the expected hours said, and a search that carries on after an interruption; copy a vault's public lock for the proof | yes | bytes only | Android reads a lock at 80 or 88 in `Vault.kt`; its pages and search come with BITCOIN mode |
| BITCOIN: quantum-safe vault, "Search on my computer" (7 Dec 2026, firmware #120; a TEST): the search job (FVSJ: the public lock and the payment) shown as an animated code of plain parts for the vault page on a computer, the computer's answer (FVSR, 35 bytes) scanned and checked against the phone's own payment (this vault, no time lock, the phone's exact check gives exactly those picks) before the request is made and kept as after the phone's own search; not offered while a request is kept | yes | no | Android has no vault spend yet (the check needs it); comes with BITCOIN mode. iPhone tests reproduce the vector's FVPS v2 from the vector's answer and refuse each kind of wrong answer |
| BITCOIN: quantum-safe vault, the REMOTE search over the Nostr link (7 Dec 2026, firmware #120; a TEST): FIND THE SPEND is LOCAL or REMOTE; REMOTE sends the job by NOSTR LINK or QR CODE. The phone has its own random link key (kept on the phone, not the KEY's Nostr key, not a wallet key); the computer is linked once from the vault page's link code (scan or paste, also from the BITCOIN page before there is a payment); the job goes as a gift wrap (NIP-59, NIP-44 v2) of a kind 8333 rumor on the relays (nos.lol, relay.damus.io, relay.primal.net; editable on the BITCOIN page); only the linked computer is listened to and only for the job sent; its status lines are shown and its answer goes through the same check as a scanned one; the pending job is kept so a late answer is still taken | yes | no | Android has no vault spend yet; comes with BITCOIN mode. The link's bytes are tested on Linux against the vault page's own vectors (`BitcoinCore/Vectors/link_vectors.json`, nostr-tools 2.26.0); the official NIP-44 vectors are not in the tests yet |
| BITCOIN: quantum-safe vault V2, the lock with tags over groups (8 Dec 2026, firmware #122, the KEY's docs/PQSB_SPLIT.md section 12; a TEST): the level byte with 0x80 (0xD0 level 80, 0xD8 level 88), 113 entries, 8 positions, about 20 times fewer tries (2^27.46 at level 80, 2^35.46 at 88). The public lock is read and its script rebuilt and proved; the level is shown as byte & 0x7F and the lock as V1 or V2. Taken from a KEY on iPhone since 8 Dec 2026 on the owner's word, for his bench (0xD0 and 0xD8 only; never a test level). A vault's lock can also be pasted as its UR:BYTES lines (iPhone). The spend (tags fit, one arrangement left, the three tags' entries in the request, the 44-item answer, the 33-byte search answer) | yes | lock only, in the tests | the same vector in both (`BitcoinCore/Vectors/pqsb_tags.json` = `protocol/src/test/resources/pqsb_tags.json`, the KEY's `vectors_tags.json`). Android has no vault spend or pages yet. Not run against a real KEY yet |
| BITCOIN: an address-only wallet checks and watches every address it holds, no gap stop; change on an address not held is said plainly (6 Dec 2026, firmware #119) | yes | no | Comes to Android with its BITCOIN mode; the rule and its test are in the wallet core |
| BITCOIN: speed up a waiting payment by child pays for parent (firmware #117 part 2), taproot, several recipients, labels, Tor | no | no | |
| Sample mode with screenshots in CI | yes | yes | |
| Settings: find my KEY, forget pairing, Bluetooth log | yes | yes | |
