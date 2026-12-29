// ImportView.swift - another manager's export onto the KEY, in VAULT mode
// (KEY 11bf, firmware issue #36, 16 Nov 2026). The reading is in
// Shared/VaultImport.swift, the KEY's window in AccountsModel.runImport.
//
// One sheet (firmware issue #177, 30 Dec 2026: "Bring your passwords"): what
// the KEY needs is said first and the KEY's list is read before anything is
// chosen; then the direct way from another app (Apple makes the old app start
// it, so the page shows the steps) or, second, a CSV file; then the numbers
// (how many go, how many are there already, how many do not fit), the passkey
// PIN on the KEY, the count, and at the end what is still in the old app.
// Nothing is written on the phone: the file is read into memory and dropped
// when the sheet goes.

import SwiftUI
import UniformTypeIdentifiers

struct ImportFlowView: View {
    @ObservedObject var model: AccountsModel
    /// Rows already in hand (the iOS 26 hand-over); nil: choose a file.
    var preset: (source: String, rows: [VaultImport.Row])?
    /// The sites that had a passkey in the hand-over: listed at the end, each with a way to open it.
    var passkeySites: [String] = []
    var onClose: () -> Void

    @State private var rows: [VaultImport.Row] = []
    @State private var source = ""
    @State private var plan: VaultImport.Plan?
    @State private var picking = false
    @State private var readError = ""
    @State private var listReady = false
    @State private var showSkipped = false
    @State private var showFailed = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                switch model.importPhase {
                case .idle: chooseOrPlan
                case .pin: pinCard
                case .sending(let done, let of): sendingCard(done, of)
                case .finished(let saved, let kept, let failed, let note): finishedCard(saved, kept, failed, note)
                case .failed(let why): failedCard(why)
                }
            }
            .padding(20)
        }
        .background(Brand.bg.ignoresSafeArea())
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .plainText, .text, .data]) { r in read(r) }
        .onAppear {
            model.importPhase = .idle
            if let p = preset { source = p.source; rows = p.rows }
            if let d = Demo.mode, d.hasPrefix("vault-import-") {
                // Sample runs: the numbers before sending, and the end. Made-up logins.
                source = "Old Manager"
                rows = [VaultImport.Row(url: "https://github.example/login", name: "GitHub", user: "you", pass: "sample-password-1", otp: "otpauth://totp/you?secret=JBSWY3DPEHPK3PXP"),
                        VaultImport.Row(url: "https://bank.example", name: "Bank", user: "you@example.com", pass: "sample-password-2", note: "Joint account"),
                        VaultImport.Row(url: "https://mail.example.com", name: "Mail", user: "you@example.com", pass: "sample-password-3"),
                        VaultImport.Row(url: "https://travel.example", name: "Travel", user: "you", pass: "sample-password-4"),
                        VaultImport.Row(url: "https://old.example", name: "Old forum", user: "you", pass: "p\u{7}")]
                listReady = true
                if d == "vault-import-done" { model.importPhase = .finished(saved: 4, kept: [], failed: [], note: "") }
            }
            if model.entries.isEmpty && model.busy.isEmpty { model.load() } else if model.busy.isEmpty { listReady = true }
            replan()
        }
        .onChange(of: model.busy) { _, b in if b.isEmpty && !listReady { listReady = true; replan() } }
        .onDisappear {
            rows = []; plan = nil
            if isRunning { model.stopImport("the import sheet was closed") } else { model.importPhase = .idle }
        }
    }

    private var isRunning: Bool {
        switch model.importPhase { case .pin, .sending: return true; default: return false }
    }

    // MARK: Steps

    @ViewBuilder private var chooseOrPlan: some View {
        Text(KeyMenu.Import.title).font(Brand.font(24, .bold)).foregroundStyle(Brand.ink)
        if !listReady {
            // What the KEY needs comes first, before the owner exports anything.
            OnYourKey(prompt: .backup)
            card {
                Text("Reading what's on the KEY…").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text("So nothing already there is added twice.").font(Brand.small).foregroundStyle(Brand.grey)
                ProgressView().tint(Brand.brass)
            }
        } else if model.entries.isEmpty && !model.status.isEmpty {
            OnYourKey(prompt: .backup)
            card {
                Text(KeyMenu.Import.needVault).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                Text(model.status).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "TRY AGAIN", filled: false) { listReady = false; model.load() }
            }
        } else if rows.isEmpty {
            Text(KeyMenu.Import.line).font(Brand.font(15)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true).padding(.top, -12)
            card {
                Text(KeyMenu.Import.fromApp).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                ForEach(Array(KeyMenu.Import.iphoneSteps.enumerated()), id: \.offset) { i, step in
                    HStack(spacing: 12) {
                        Text("\(i + 1)").font(Brand.font(13, .bold)).foregroundStyle(Brand.bg)
                            .frame(width: 24, height: 24).background(Brand.brass).clipShape(Circle())
                        Group {
                            if i == 3 { EmberMark(size: 18) } else { Image(systemName: ["key.fill", "ellipsis.circle", "square.and.arrow.up"][i]).font(.system(size: 17, weight: .medium)).foregroundStyle(Brand.ink) }
                        }
                        .frame(width: 26)
                        Text(step).font(Brand.font(16)).foregroundStyle(Brand.ink)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 30)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Step \(i + 1). \(step)")
                }
                Text(KeyMenu.Import.appLine(android: false)).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                Text(KeyMenu.Import.iphoneOthers).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            card {
                Text(KeyMenu.Import.fromFile).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text(KeyMenu.Import.fileLine + ": 1Password, Bitwarden, Apple Passwords, Chrome, Edge, Firefox or KeePassXC. Sign-in codes in it come across too.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                BrandButton(title: "CHOOSE FILE", filled: false) { picking = true }
                if !readError.isEmpty { Text(readError).font(Brand.small).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
            }
            Text(KeyMenu.Import.passkeys).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
        } else if let p = plan {
            planCards(p)
        }
    }

    @ViewBuilder private func planCards(_ p: VaultImport.Plan) -> some View {
        card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(p.items.count)").font(Brand.font(34, .bold)).monospacedDigit().foregroundStyle(Brand.ink)
                Text("to import").font(Brand.body).foregroundStyle(Brand.grey)
            }
            // Before anything is sent: how many go, how many are there already, how many do not fit.
            let k = p.counts
            Text(KeyMenu.Import.summary(passwords: k.passwords, codes: k.codes, already: k.already, noFit: k.noFit, noRoom: k.noRoom))
                .font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            Text("From \(p.source)").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            if p.cutNotes > 0 {
                Text("\(p.cutNotes) note\(p.cutNotes == 1 ? " was" : "s were") shortened to fit the KEY.").font(Brand.small).foregroundStyle(Brand.faint)
            }
        }
        if !p.skipped.isEmpty {
            card {
                Button { showSkipped.toggle() } label: {
                    HStack {
                        Text("\(p.skipped.count) not coming").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                        Spacer()
                        Image(systemName: showSkipped ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey)
                    }
                }
                Text(reasonSummary(p.skipped)).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                if showSkipped { itemList(p.skipped) }
            }
        }
        if p.items.isEmpty {
            BrandButton(title: "CHOOSE ANOTHER FILE", filled: false) { rows = []; plan = nil; picking = true }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                BrandButton(title: "IMPORT \(p.items.count) ON THE KEY") { start(p) }
                    .disabled(!model.busy.isEmpty)
                Text("The KEY asks for your passkey PIN once, then saves each one with no press, marked imported. The KEY allows one import each time it's switched on.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pinCard: some View {
        card {
            Text("Type your passkey PIN on the KEY").font(Brand.font(20, .semibold)).foregroundStyle(Brand.ink)
            Text("The KEY shows IMPORT PIN. BACK on the KEY cancels.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            ProgressView().tint(Brand.brass)
            stopButton
        }
    }

    private var stopButton: some View {
        Button { model.stopImport("stopped on this iPhone") } label: {
            Text("Stop the import").font(Brand.body).foregroundStyle(Brand.danger).frame(minHeight: 44)
        }
    }

    private func sendingCard(_ done: Int, _ of: Int) -> some View {
        card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(done)").font(Brand.font(34, .bold)).monospacedDigit().foregroundStyle(Brand.ink)
                Text("of \(of)").font(Brand.body).foregroundStyle(Brand.grey)
            }
            ProgressView(value: Double(done), total: Double(max(of, 1))).tint(Brand.brass)
            Text("Keep the app open and the KEY near. BACK on the KEY stops it; what's saved stays.")
                .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            stopButton
        }
    }

    @ViewBuilder private func finishedCard(_ saved: Int, _ kept: [String], _ failed: [VaultImport.Skipped], _ note: String) -> some View {
        card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(saved)").font(Brand.font(34, .bold)).monospacedDigit().foregroundStyle(Brand.ink)
                Text("imported").font(Brand.body).foregroundStyle(Brand.grey)
            }
            if !note.isEmpty { Text(note).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true) }
        }
        if !kept.isEmpty {
            card {
                Text("\(kept.count) already on the KEY").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text("The KEY kept its own entry for these: its password may be the newer one. To change one, open it on the Accounts page and Edit.")
                    .font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                itemList(kept.map { VaultImport.Skipped(label: $0, why: "kept") }, showWhy: false)
            }
        }
        card {
            if failed.isEmpty {
                Text("None failed").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
            } else {
                Text("\(failed.count) failed").font(Brand.font(17, .semibold)).foregroundStyle(Brand.danger)
                itemList(failed)
            }
        }
        // The old copies are still out there: said plainly, with what to do first.
        card {
            if preset == nil {
                Text(KeyMenu.Import.fileStill).font(Brand.font(17, .semibold)).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                Text("It holds them in plain text. Delete it in the Files app, then empty Recently Deleted.").font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
            }
            Text(KeyMenu.Import.stillThere).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
        }
        let passkeySites = Demo.mode == "vault-import-done" ? ["github.example", "bank.example"] : self.passkeySites      // sample run: made-up sites
        if !passkeySites.isEmpty {
            card {
                Text(KeyMenu.Import.passkeySites(passkeySites.count)).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Text(KeyMenu.Import.passkeys).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(passkeySites.prefix(100).enumerated()), id: \.offset) { _, site in
                    if let url = URL(string: "https://" + site), url.host != nil {
                        Link(destination: url) {
                            HStack {
                                Text(site).font(Brand.font(16)).foregroundStyle(Brand.ink).lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.brass)
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityLabel("Open \(site)")
                    } else {
                        Text(site).font(Brand.font(16)).foregroundStyle(Brand.ink).lineLimit(1).frame(minHeight: 44)
                    }
                }
            }
        }
        BrandButton(title: "DONE") { model.importPhase = .idle; onClose() }
    }

    @ViewBuilder private func failedCard(_ why: String) -> some View {
        card {
            Text("Nothing was imported").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
            Text(why).font(Brand.small).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
        }
        if plan.map({ !$0.items.isEmpty }) == true {
            BrandButton(title: "TRY AGAIN", filled: false) { model.importPhase = .idle }
        }
        BrandButton(title: "CLOSE", filled: false) { model.importPhase = .idle; onClose() }
    }

    // MARK: Pieces

    private func itemList(_ list: [VaultImport.Skipped], showWhy: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.prefix(200).enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.label).font(Brand.small).foregroundStyle(Brand.ink).lineLimit(1)
                    if showWhy { Text(s.why).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if list.count > 200 { Text("and \(list.count - 200) more").font(Brand.small).foregroundStyle(Brand.faint) }
        }
    }

    private func reasonSummary(_ list: [VaultImport.Skipped]) -> String {
        var counts: [(String, Int)] = []
        for s in list {
            if let i = counts.firstIndex(where: { $0.0 == s.why }) { counts[i].1 += 1 } else { counts.append((s.why, 1)) }
        }
        return counts.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { c() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Actions

    private func read(_ r: Result<URL, Error>) {
        readError = ""
        guard case .success(let url) = r else { if case .failure(let e) = r { readError = e.localizedDescription }; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else { readError = "The file couldn't be opened."; return }
        let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .utf16) ?? String(data: d, encoding: .isoLatin1) ?? ""
        guard let got = VaultImport.rows(csv: text) else {
            readError = "That doesn't look like a password export: no password column. Export as CSV from the other manager and choose that file."
            return
        }
        guard !got.rows.isEmpty else { readError = "The file has no logins in it."; return }
        source = got.source
        rows = got.rows
        replan()
    }

    private func replan() {
        guard !rows.isEmpty, listReady else { return }
        plan = VaultImport.plan(rows, source: source, onKey: VaultImport.OnKey(model.entries))
    }

    private func start(_ p: VaultImport.Plan) {
        Task {
            await model.runImport(p)
            rows = []   // the passwords are on the KEY or reported; drop the copy
        }
    }
}

/// The page's own sheet around the flow.
struct ImportSheet: View {
    @ObservedObject var model: AccountsModel
    var preset: (source: String, rows: [VaultImport.Row])? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ImportFlowView(model: model, preset: preset) { dismiss() }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }.font(Brand.button).foregroundStyle(Brand.brass).disabled(running)
                    }
                }
        }
        .interactiveDismissDisabled(running)
    }

    private var running: Bool {
        switch model.importPhase { case .pin, .sending: return true; default: return false }
    }
}
