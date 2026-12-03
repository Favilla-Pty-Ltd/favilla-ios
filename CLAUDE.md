# favilla-ios: notes for Claude sessions

## Working with the firmware chat (read first)
- The KEY firmware is done in a separate chat. Never change `Favilla-Pty-Ltd/favilla-key-firmware` from here, apart from issue comments.
- The interface is `docs/BLE_PASSKEY_PROTOCOL.md` in that repo. Build the app against it. Only the firmware chat edits it.
- The two chats coordinate through the firmware repo's Issues. Rules are in issue #1. At the start of every session, and before saying you're done, list the open issues:
  ```
  gh api "repos/Favilla-Pty-Ltd/favilla-key-firmware/issues?state=open" -q '.[] | "#\(.number) [\(.labels|map(.name)|join(","))] \(.title)"'
  ```
  `gh issue` doesn't work from Claude sessions; use `gh api`.
- Work the issues labelled `for-app`. Comment as you go, and close them when done (or relabel `bench` if Josh has to test first).
- When the app needs something from the KEY, open an issue labelled `for-firmware` (plus `protocol` if it changes bytes) with the exact characteristic, bytes and behaviour.
- `needs-josh` means wait for Josh. Never put secrets, passwords or personal bench logs in an issue.

## The twin app
- `Favilla-Pty-Ltd/favilla-android` is the Android twin of this app (first build 2 Dec 2026). Its CLAUDE.md maps its files to this app's.
- A change to behaviour, wording, a screen or the protocol in one app is made in the other in the same piece of work, where it applies. If it does not apply, or is left for later, say so in `PARITY.md` in both repos.
- The protocol tests use the same vectors in both apps (`Tests/main.swift` here, `protocol/src/test` there). A new vector goes into both.
- `for-app` issues are worked in both apps; the comment gives both build numbers (TestFlight build, Android run number).
- `PARITY.md` lists every feature and which app has it; the same file in both repos. Update it with every feature.
- The Android app's Nostr client is this repo's `Nostr/pwa.html` and `Nostr/bridge.js`, fetched from `main` each time the Android app is built. A change to either reaches Android with its next build: keep `bridge.js` working when `window.webkit.messageHandlers` is the Android shim (the same four handlers, each `postMessage` returning a promise).

## Build and ship
- No Mac here. CI (`.github/workflows/ios.yml`) runs the CBOR/CTAP/FILL tests, builds for the simulator and checks the bundled fonts on every push.
- TestFlight: dispatch the workflow with `upload=true`:
  ```
  gh api -X POST repos/Favilla-Pty-Ltd/favilla-ios/actions/workflows/ios.yml/dispatches -f ref=main -F 'inputs[upload]=true'
  ```
  The build number is the run number. Bump `MARKETING_VERSION` in `project.yml` only for user-visible releases; it must stay above 1.0 (the first upload went out as 1.0).
- Each upload revokes the previous CI development certificate (Apple caps them); Josh gets an email per build and is fine with that.

## Rulings that shape the app
- Passwords: the KEY sends the login to the AutoFill sheet (FILL 0x34, answer on 8F1A0004), which hands it to iOS and keeps nothing.
- Passkeys: CTAP2 over the FIDO Bluetooth framing on 8F1A0010-12. iOS only accepts a "none" attestation from a provider, so the app re-encodes the KEY's reply.
- Nostr client (7 Nov 2026): the app opens on the KEY's own PWA, unchanged, in a web view; bridge.js tunnels its `/api/` calls. Two routes (Settings > This iPhone): Wi-Fi, or Bluetooth = the KEY's NOSTR BT life over the paired app channel only (KEY 9k: API 0x3A / R_API 0xB8, App/NostrLink.swift keeps the link up while the client runs). On Bluetooth the bridge fills the PWA's empty address box with key.bluetooth so Connect doesn't scan the network. Don't edit Nostr/pwa.html by hand: refresh it with scripts/sync_pwa.sh, or let `.github/workflows/sync-pwa.yml` do it (every 4 h and on dispatch: when the firmware main's PWA build id differs, it commits the copy and dispatches a TestFlight build; needs the FIRMWARE_READ_TOKEN secret).
- Shape (19 Nov 2026): the app opens on a home page of modes (App/AppShape.swift): VAULT, NOSTR, BITCOIN later. The owner picks the door; the KEY's mode (KeyLife, from HELLO) marks where the KEY is and finishes a hand-over page, it does not pick the screen. No banner inside a mode: in NOSTR a small chip bridge.js puts beside the client's wordmark, in VAULT a menu on the wordmark, and a MODE group in Settings. The Nostr client keeps running under Home and VAULT once opened (21 Nov), is started anew if the KEY was in VAULT mode meanwhile, and is let go after ten minutes out of sight.
- New passwords (18 Nov 2026): the app runs a change from the AutoFill sheet (Shared/NewPasswordFlow.swift, Shared/SaveToKey.swift; GEN_PW, PW_SAVE with the keep-old flag, PW_RESULT) and the KEY only asks for ENTER. iOS fills a form's first password box whichever box was tapped. The app works out which fits (2 Dec 2026, replacing "a change is always copied"): if Favilla filled this site's login in the last ten minutes the form has a current-password box, so the new password is copied to paste; otherwise it is filled into the first box and copied for the second. With one login for the site the sheet goes straight to the KEY; the picker and switches are under Options. iOS's own strong-password suggestion is made on the iPhone (no time to reach the KEY). It is saved to the KEY when it is filled (30 Nov), not when the form is sent: iOS does not see every form being sent, and the second ask is skipped.
- Runtime patches to the page live in Nostr/bridge.js, never in pwa.html. The profile-notes fix (21 Nov, firmware issue #50) is the block between `<profile-fix>` markers, tested by `node Tests/profile_fix_test.js`; drop it once the page does the same itself.
- Seeing the UI: CI launches the simulator with `-FavillaDemo <name>` (sample data, no KEY) and prints screenshots into the build log between SHOT-BEGIN and SHOT-END. `x-...` names show the AutoFill sheets (App/DemoGallery.swift); `nostr-profile` opens a profile page against the real relays and prints the app's log lines (FVLOG). Look at the screenshots before shipping a layout change.
- One login, several websites (2 Dec 2026, firmware issue #109, KEY 11ht): LIST flags 0x07 gives type 0x04 rows with a login's other websites; a login's page adds and removes them (PW_ALSO) and joins two entries as one account (PW_MERGE). Proposals come from Apple's published shared-credentials list (App/shared-logins.json, MIT, licence beside it; Shared/SharedLogins.swift) and from close names; the list only proposes, nothing joins without the owner's ENTER on the KEY.
- One account, one row (2 Dec 2026, firmware issue #110): a site's passkeys with the same user handle are one account and sit with the password login whose username is their account name; passkeys with no such login get a row under PASSKEYS ONLY. Display only.
- BITCOIN mode (2 Dec 2026, the owner: "a Sparrow clone in Favilla style"): a watch-only wallet (App/Bitcoin/) that the KEY signs for by QR code, as Sparrow works with an air-gapped signer. No link to the KEY: its BITCOIN door has the radios off. No firmware change was needed; it is built on what the KEY already shows and scans (favilla-key-firmware src/ur_psbt.h, multisig.h, psbt.h):
  - in from the KEY: its wallet as UR crypto-account, Coldcard-style JSON or a text descriptor (single-sig wpkh at m/84'/0'/0', cosigner key at m/48'/0'/0'/2'); the signed PSBT as ur:crypto-psbt (single-sig comes back finalized, multisig as partial signatures)
  - out to the KEY: the PSBT as an animated ur:crypto-psbt (150 bytes a frame, the KEY reads 32 frames at most, 8 inputs and 8 outputs at most), with each input's previous transaction when it fits so the KEY can prove the amounts; a multisig wallet to register as the Coldcard text config in ur:bytes
  - the wallet checks every returned signature against its own keys and the exact transaction it made before anything is broadcast, and never takes part of an answer
  - balances and history come from an Electrum server (App/Bitcoin/Electrum.swift): the owner's own (Settings in BITCOIN), else the public ones Sparrow lists, in turn, with a plain line that a public server sees the wallet's addresses. A server's own certificate is pinned on first use. Every transaction is checked against its id.
  - the core (keys, addresses, descriptors, UR, PSBT, spending, sync) is `BitcoinCore/`, a Swift package with no UI, compiled into the app and also built and tested on Linux by the workflow `bitcoin` (embit signs in the middle as the signers; UR parts are compared with bc-ur). Change the core there and keep that workflow green; it needs no Mac.
  - sample runs: `btc-home`, `btc-wallet`, `btc-receive`, `btc-wallet-coins`, `btc-send-form`, `btc-send-review`, `btc-send-sign`, `btc-add`, `btc-multisig`, `btc-server`, `btc-wallet-info`, `btc-addresses`, `btc-address-search`, `btc-send-fiat`. The sample wallet is the public BIP-39 test vector: never fund it.
  - a transaction row opens a choice: mempool.space (said plainly to be a public site that sees the lookup) or copy the id. Receive > All addresses lists every receive and change address and goes to one by its number (3 Dec 2026); an address more than 20 past the last used one carries a warning that the wallet will not see a payment there.
  - amounts (3 Dec 2026): the Send amount is typed in BTC, sats or the owner's currency (a switch on the amount; the choice of currency is on the BITCOIN home page and in that switch). The price is mempool.space's public list (`/api/v1/prices`), fetched only when a currency is chosen, at most every ten minutes; None is a real choice and fetches nothing. The KEY shows and signs the bitcoin amount; the currency figure is a convenience and says so.
  - the animated code (3 Dec 2026): the owner sets its speed and the size of its squares (bytes a frame, 40 to 250, raised automatically to stay inside the reader's 32 frames) with two sliders under it, kept between uses; tapping the code or Full screen shows it alone at the screen's width with the brightness up.
  - not built yet: taproot and wrapped-segwit wallets, several recipients in one payment, fee bumping (RBF is signalled), labels, Tor, Bluetooth signing.
- The account list above the keyboard is opt-in, off by default, and never holds a password.
- Brand: Archivo, brass #C9A45C, ink #F4F2EE, the Entropy Ember and the FAVILLA KEY wordmark (Shared/Brand.swift), taken from favillakey.io.
- Josh's instructions: every step names the app or site and device first, written out in full, commands in separate code blocks, no em dashes.
