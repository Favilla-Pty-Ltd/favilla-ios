// CredentialImport.swift - passwords handed over by Apple Passwords and other
// managers (iOS 26 credential exchange, FIDO CXF 1.0; firmware issue #16,
// 10 Nov 2026).
//
// Apple Passwords > Export Data to Another App lists every app whose AutoFill
// extension declares SupportsCredentialExchange (project.yml). When the owner
// picks Favilla, iOS opens the app with an NSUserActivity carrying an import
// token; ASCredentialImportManager turns the token into the exported data,
// decrypted by iOS, in this process's memory.
//
// What happens to it: the logins and their one-time codes go on, through the
// KEY's import window over the app channel in VAULT mode (KEY 11bf, issue #36;
// ImportFlowView): a login is IMPORT_ITEM kind 0x01 and a code kind 0x02 under
// the same site string, so the code joins its login (firmware issue #177,
// 30 Dec 2026). Duplicates of what the KEY lists are skipped, the KEY asks for
// the passkey PIN once and seals each one, marked "imported". Nothing is
// written on the phone; the logins are dropped when the sheet goes.
//
// Not imported, and said so: passkeys (CXF carries the private key; the KEY's
// passkeys are derived in its G0 from the words, and there is no path to load
// a foreign key; their sites are listed at the end so new ones can be made),
// and everything else (cards, notes, Wi-Fi, identities).
//
// The reading is VaultImport.gather (Shared/VaultImport.swift), the same rules
// as the Android app's and held to the same vector: this file only turns
// Apple's types into VaultImport.CxfItem.

import AuthenticationServices
import Foundation
import SwiftUI

@MainActor
final class CredentialImport: ObservableObject {
    static let shared = CredentialImport()

    /// The activity type iOS launches the app with. Apple's docs call the
    /// constant ASCredentialExchangeActivityType; its value is this string,
    /// and both spellings are in NSUserActivityTypes (project.yml).
    static let activityType = "ASCredentialExchangeActivity"
    static let tokenKey = "ASCredentialImportToken"
    /// Posted with the logins (JSON) when the owner taps IMPORT: NostrClientView
    /// hands them to bridge.js (`__favillaImport`).
    static let handoff = Notification.Name("CredentialImport.handoff")

    struct Login: Encodable {
        var title: String
        var url: String
        var user: String
        var pass: String
        var note: String
    }

    struct Summary {
        var from: String             // the exporting app's name
        var logins: Int              // rows with a password
        var noPassword: Int          // password items with an empty password
        var passkeys: Int
        var codes: Int               // one-time codes that come across
        var other: Int               // cards, notes, Wi-Fi, identities...
        var error: String?
        var passkeySites: [String] = []
    }

    @Published var summary: Summary?
    @Published private(set) var busy = false
    private var held: [VaultImport.Row] = []
    /// The sites that had a passkey in the last hand-over, for the end of the import. Site names only.
    private(set) var passkeySites: [String] = []

    /// The launch activity: fetch the export and summarise it for the sheet.
    func handle(_ activity: NSUserActivity) {
        guard activity.activityType == CredentialImport.activityType else { return }
        guard let token = activity.userInfo?[CredentialImport.tokenKey] as? UUID else {
            summary = Summary(from: "", logins: 0, noPassword: 0, passkeys: 0, codes: 0, other: 0, error: "The hand-over from the other app had no import token. Try the export again.")
            return
        }
        guard #available(iOS 26, *) else {
            summary = Summary(from: "", logins: 0, noPassword: 0, passkeys: 0, codes: 0, other: 0, error: "Importing from another app needs iOS 26 or later.")
            return
        }
        busy = true
        discard()
        Task {
            defer { busy = false }
            do {
                let data = try await ASCredentialImportManager().importCredentials(token: token)
                let g = CredentialImport.convert(data)
                held = g.rows
                passkeySites = g.passkeySites
                let s = Summary(from: g.exporter, logins: g.rows.filter { !$0.pass.isEmpty }.count, noPassword: g.noPassword, passkeys: g.passkeys,
                                codes: g.rows.filter { !$0.otp.isEmpty }.count, other: g.other, passkeySites: g.passkeySites)
                summary = s
                Bunker.log("import: \(s.logins) logins and \(s.codes) codes from \(s.from); \(s.passkeys) passkeys and \(s.other) other not imported")
            } catch {
                summary = Summary(from: "", logins: 0, noPassword: 0, passkeys: 0, codes: 0, other: 0, error: "The other app's export couldn't be read: \(error.localizedDescription)")
                Bunker.log("import: failed: \(error.localizedDescription)")
            }
        }
    }

    /// CXF accounts > items > credentials, as Apple's types, into the shared
    /// reading (VaultImport.gather): one row per item with a login or a code.
    @available(iOS 26, *)
    static func convert(_ data: ASExportedCredentialData) -> VaultImport.Gathered {
        var items: [VaultImport.CxfItem] = []
        for account in data.accounts {
            for item in account.items {
                var creds: [VaultImport.CxfCred] = []
                for c in item.credentials {
                    switch c {
                    case .basicAuthentication(let a):
                        creds.append(.basic(user: a.userName?.value ?? "", pass: a.password?.value ?? ""))
                    case .totp(let t):
                        // The algorithm by its name ("sha1", "sha256", "sha512"): anything but SHA-1 is refused by the planner, in words.
                        let name = String(describing: t.algorithm).lowercased()
                        let alg = name.contains("512") ? "SHA512" : name.contains("256") ? "SHA256" : name.contains("sha1") ? "SHA1" : name.uppercased()
                        creds.append(.totp(secret: VaultImport.base32Text(t.secret), digits: Int(t.digits), period: Int(t.period), algorithm: alg, user: t.userName ?? ""))
                    case .passkey(let p):
                        creds.append(.passkey(rpId: p.relyingPartyIdentifier))      // the site's name only: the key is never read
                    case .note(let n):
                        creds.append(.note(n.content.value))
                    default:
                        creds.append(.other)
                    }
                }
                items.append(VaultImport.CxfItem(title: item.title, subtitle: item.subtitle ?? "", urls: item.scope?.urls.map { $0.absoluteString } ?? [], creds: creds))
            }
        }
        return VaultImport.gather(exporter: data.exporterDisplayName, items: items)
    }

    /// The rows for the KEY's window.
    func rows() -> (source: String, rows: [VaultImport.Row]) {
        (summary?.from.isEmpty == false ? summary!.from : "another app", held)
    }

    /// IMPORT: the logins go to the Nostr client's Passwords page, and this
    /// side forgets them. (Before KEY 11bf; kept for the Wi-Fi route.)
    func send() {
        let logins = held.filter { !$0.pass.isEmpty }.map { Login(title: $0.name, url: $0.url, user: $0.user, pass: $0.pass, note: $0.note) }
        guard !logins.isEmpty, let d = try? JSONEncoder().encode(logins), let json = String(data: d, encoding: .utf8) else { discard(); return }
        let from = summary?.from ?? ""
        let note = CredentialImport.leftOut(summary)
        discard()
        NotificationCenter.default.post(name: CredentialImport.handoff, object: nil, userInfo: ["json": json, "from": from, "note": note])
    }

    /// Drop the copy held here. (Swift strings are values: this releases the
    /// buffers; nothing was written to disk.)
    func discard() {
        held.removeAll(keepingCapacity: false)
        summary = nil
    }

    /// One line for the page's status: what the hand-over had that the KEY won't take.
    static func leftOut(_ s: Summary?) -> String {
        guard let s else { return "" }
        var parts: [String] = []
        if s.passkeys > 0 { parts.append("\(s.passkeys) passkey\(s.passkeys == 1 ? "" : "s") not imported") }
        if s.noPassword > 0 { parts.append("\(s.noPassword) with no password skipped") }
        if s.other > 0 { parts.append("\(s.other) other item\(s.other == 1 ? "" : "s") (cards, notes, Wi-Fi) not imported") }
        return parts.joined(separator: ". ")
    }
}

// MARK: - The summary sheet

struct CredentialImportSheet: View {
    @ObservedObject var model = CredentialImport.shared
    @StateObject private var accounts = AccountsModel()
    @State private var flow: (source: String, rows: [VaultImport.Row])?
    @State private var sites: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let f = flow {
                ImportFlowView(model: accounts, preset: f, passkeySites: sites) { flow = nil; accounts.close(); dismiss() }
                    .navigationTitle(KeyMenu.Import.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(Brand.bg, for: .navigationBar)
            } else {
                summaryPage
            }
        }
        .interactiveDismissDisabled(model.busy || accounts.importPhase != .idle)
        .onDisappear { accounts.stopImport("the import sheet was closed"); flow = nil; if accounts.busy.isEmpty { accounts.close() } }
    }

    private var summaryPage: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let s = model.summary {
                        if let e = s.error {
                            card {
                                Text("Nothing to import").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                                Text(e).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                            }
                            BrandButton(title: "CLOSE", filled: false) { model.discard(); dismiss() }
                        } else {
                            card {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(s.logins)").font(Brand.font(34, .bold)).monospacedDigit().foregroundStyle(Brand.ink)
                                    Text(s.logins == 1 ? "login" : "logins").font(Brand.body).foregroundStyle(Brand.grey)
                                }
                                if s.codes > 0 {
                                    Text("and \(s.codes) sign-in code\(s.codes == 1 ? "" : "s")").font(Brand.body).foregroundStyle(Brand.ink)
                                }
                                Text("from " + (s.from.isEmpty ? "another app" : s.from) + ", held in Favilla's memory only")
                                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                            }
                            let left = CredentialImport.leftOut(s)
                            if !left.isEmpty {
                                card {
                                    Text("Not imported").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                                    ForEach(left.components(separatedBy: ". "), id: \.self) { line in
                                        Text("• " + line).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                                    }
                                    if s.passkeys > 0 {
                                        Text(KeyMenu.Import.passkeys)
                                            .font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            if s.logins + s.codes > 0 {
                                VStack(alignment: .leading, spacing: 12) {
                                    OnYourKey(prompt: .backup)
                                    BrandButton(title: "NEXT") { sites = model.passkeySites; flow = model.rows(); model.discard() }
                                    Text("Next: the KEY's list is read so nothing is added twice, then the KEY asks for your passkey PIN and saves each one, marked imported. The KEY must be in VAULT mode. Nothing is written on this iPhone.")
                                        .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            BrandButton(title: "DISCARD", filled: false) { model.discard(); dismiss() }
                        }
                    } else if model.busy {
                        card {
                            Text("Reading the hand-over…").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                            ProgressView().tint(Brand.brass)
                        }
                    }
                }
                .padding(20)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationTitle(KeyMenu.Import.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { c() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
