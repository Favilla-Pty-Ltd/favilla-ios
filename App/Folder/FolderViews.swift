import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The sealed folder's pages (3 Dec 2026, firmware issue #111): a place in VAULT
// for files only the KEY opens. Closed, it shows how many sealed files there
// are and one button. Open, it lists them; a PDF, a picture or a text file is
// shown from memory, anything else leaves as an exported plain copy.

private func folderCaps(_ s: String) -> some View { Text(s.uppercased()).font(Brand.label).tracking(2).foregroundStyle(Brand.grey) }
private func quiet(_ s: String) -> some View { Text(s).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
private func folderBytes(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(min(n, UInt64(Int64.max))), countStyle: .file) }

/// What came of the last thing asked: a refusal in the warning colour with a mark.
private struct FolderOutcome: View {
    let text: String
    let refused: Bool
    var body: some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: refused ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13)).foregroundStyle(refused ? Brand.danger : Brand.brass)
                Text(text).font(Brand.font(14, .semibold)).foregroundStyle(refused ? Brand.danger : Brand.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The row in VAULT that leads here.
struct SealedFolderRow: View {
    @ObservedObject private var store = FolderStore.shared
    let action: () -> Void

    private var line: String {
        let total = store.sealedCount + store.waiting
        if total == 0 { return "Documents, PDFs and photos, sealed on this iPhone" }
        let n = total == 1 ? "1 sealed file" : "\(total) sealed files"
        return store.waiting == 0 ? n : n + " · \(store.waiting) arrived since it was locked"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            folderCaps("Sealed folder")
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.doc.fill").font(.system(size: 18)).foregroundStyle(Brand.brass)
                        .frame(width: 44, height: 44).background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Files only your KEY opens").font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                        Text(line).font(Brand.small).foregroundStyle(Brand.grey)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sealed folder. Files only your KEY opens.")
        }
    }
}

private struct FolderSharedFile: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// A file's small picture in the list: the symbol until it is ready, and for kinds with none.
private struct FolderThumb: View {
    let item: FolderStore.Item
    let symbol: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Brand.brass)
            }
        }
        .frame(width: 44, height: 44).background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: item.id) { image = await FolderStore.shared.thumb(item) }
    }
}

private struct FolderShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct SealedFolderView: View {
    @ObservedObject var model: AccountsModel
    var onClose: () -> Void
    @ObservedObject private var store = FolderStore.shared
    @Environment(\.scenePhase) private var scene

    @State private var picking = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var open: FolderStore.Item?
    @State private var renaming: FolderStore.Item?
    @State private var newName = ""
    @State private var deleting: FolderStore.Item?
    @State private var exporting: FolderStore.Item?
    @State private var shared: FolderSharedFile?
    @State private var destroying = false
    @State private var byQR = Demo.mode == "vault-folder-qr"
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var deletingMany = false
    @State private var exportingMany = false

    private var picked: [FolderStore.Item] { store.items.filter { selected.contains($0.id) } }
    private func endSelecting() { selecting = false; selected = [] }
    private var allChosen: Bool { selected.count == store.items.count }
    private func chooseAllOrNone() {
        if allChosen { selected = [] } else {
            let all: [String] = store.items.map { $0.id }
            selected = Set<String>(all)
        }
    }
    private var headLine: String {
        if !selecting { return openLine }
        return selected.isEmpty ? "Tap the files to choose" : "\(selected.count) chosen"
    }
    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private var asking: Bool { !model.busy.isEmpty }

    private var page: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.phase == .open { openPage } else { closedPage }
                }
                .padding(20)
            }
            .background(Brand.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) { Lockup(mark: 22, word: 15) }
                ToolbarItem(placement: .cancellationAction) {
                    Button("VAULT") { store.lock(); onClose() }.font(Brand.button).foregroundStyle(Brand.brass)
                }
                if store.phase == .open {
                    ToolbarItem(placement: .primaryAction) {
                        Button { store.lock() } label: { Label("Lock", systemImage: "lock.fill").labelStyle(.titleAndIcon).font(Brand.button) }
                            .foregroundStyle(Brand.brass).accessibilityLabel("Lock the folder now")
                    }
                }
            }
            .navigationDestination(item: $open) { item in
                FolderFileView(item: item) { exporting = item }
            }
        }
        .tint(Brand.brass)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await store.add(urls) } }
        }
        .onChange(of: photos) { _, picks in Task { await addPhotos(picks) } }
        .onChange(of: scene) { _, now in if now == .background { store.lock() } }
        .onChange(of: store.phase) { _, now in if now != .open { open = nil; shared = nil; endSelecting() } }
        .safeAreaInset(edge: .bottom) { if selecting, store.phase == .open { selectionBar } }
    }

    private var deleteManyTitle: String {
        picked.count == 1 ? "Delete the 1 chosen file from the folder? It cannot be brought back."
                          : "Delete the \(picked.count) chosen files from the folder? They cannot be brought back."
    }
    private var destroyTitle: String {
        store.sealedCount == 1 ? "Delete the 1 sealed file for good? Without the KEY that sealed it, it cannot be opened, and after this it cannot be brought back."
                               : "Delete the \(store.sealedCount) sealed files for good? Without the KEY that sealed them they cannot be opened, and after this they cannot be brought back."
    }
    private var deleteOneTitle: String { "Delete \(deleting?.name ?? "this file") from the folder? It cannot be brought back." }

    private var deleteManyButton: String { picked.count == 1 ? "Delete 1 file" : "Delete \(picked.count) files" }
    private var exportManyButton: String { picked.count == 1 ? "Export 1 plain copy" : "Export \(picked.count) plain copies" }
    private var makeOrOpen: String { store.phase == .absent ? "MAKE THE FOLDER" : "OPEN WITH THE KEY" }
    private var byQRTitle: String { store.phase == .absent ? "Make it by QR code instead" : "Open by QR code instead" }
    private var exportBarTitle: String { selected.isEmpty ? "EXPORT" : "EXPORT \(selected.count)" }
    private var deleteBarTitle: String { selected.isEmpty ? "DELETE" : "DELETE \(selected.count)" }

    private var pageWithManyQuestions: some View {
        page
        .confirmationDialog(deleteManyTitle, isPresented: $deletingMany, titleVisibility: .visible) {
            Button(deleteManyButton, role: .destructive) { store.delete(picked); endSelecting() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Exported copies are plain: they are no longer sealed, and whoever holds them can read them.",
                            isPresented: $exportingMany, titleVisibility: .visible) {
            Button(exportManyButton) {
                let many = picked
                Task { let urls = await store.export(many); if !urls.isEmpty { shared = FolderSharedFile(urls: urls); endSelecting() } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    var body: some View {
        pageWithManyQuestions
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") { if let r = renaming { store.rename(r, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleteOneTitle,
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { store.delete(d) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        }
        .confirmationDialog("An exported copy is plain: it is no longer sealed, and whoever holds it can read it.",
                            isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }), titleVisibility: .visible) {
            Button("Export a plain copy") {
                guard let e = exporting else { return }
                exporting = nil
                Task { if let u = await store.export(e) { shared = FolderSharedFile(urls: [u]) } }
            }
            Button("Cancel", role: .cancel) { exporting = nil }
        }
        .confirmationDialog(destroyTitle, isPresented: $destroying, titleVisibility: .visible) {
            Button("Delete the folder", role: .destructive) { store.destroy() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $byQR) { FolderQRSheet { byQR = false } }
        .sheet(item: $shared, onDismiss: { FolderStore.cleanExports() }) { f in FolderShareSheet(urls: f.urls) }
        .task { await started() }
    }

    private func started() async {
        // Sample runs in the simulator: the folder open, and one file shown.
        let sample: String = Demo.mode ?? ""
        let opens: [String] = ["vault-folder", "vault-folder-file", "vault-folder-select"]
        if opens.contains(sample) {
            await store.unlock(model)
            if sample == "vault-folder-file" { open = store.items.first { $0.kind == .pdf } }
            if sample == "vault-folder-select" {
                let firstTwo: [String] = store.items.prefix(2).map { $0.id }
                selecting = true
                selected = Set<String>(firstTwo)
            }
        }
        // The folder does not stay open unattended.
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            store.lockIfIdle()
        }
    }

    private var closedLine: String {
        if store.phase == .absent { return "Your KEY makes it" }
        if store.sealedCount == 0 { return "Empty" }
        let n = store.sealedCount == 1 ? "1 sealed file" : "\(store.sealedCount) sealed files"
        return n + " · " + folderBytes(store.sealedBytes)
    }

    private var openLine: String {
        if store.items.isEmpty { return "Open, and empty." }
        let total: UInt64 = store.items.reduce(0) { $0 + $1.size }
        let n = store.items.count == 1 ? "Open · 1 file" : "Open · \(store.items.count) files"
        return n + " · " + folderBytes(total)
    }

    // MARK: Closed

    private var closedPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sealed folder").font(Brand.headline).foregroundStyle(Brand.ink)
                quiet("Documents, PDFs and photos kept encrypted on this iPhone. The iPhone holds no key for them: your KEY opens the folder, each time.")
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.doc.fill").font(.system(size: 22)).foregroundStyle(Brand.brass)
                        .frame(width: 52, height: 52).background(Brand.bg).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.phase == .absent ? "No folder yet" : "Locked").font(Brand.font(18, .bold)).foregroundStyle(Brand.ink)
                        Text(closedLine).font(Brand.small).foregroundStyle(Brand.grey)
                    }
                }
                step(1, "On the KEY: VAULT, with its PIN entered.")
                step(2, store.phase == .absent ? "Here: tap MAKE THE FOLDER." : "Here: tap OPEN WITH THE KEY.")
                step(3, "On the KEY: press ENTER when it asks.")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))

            if asking {
                WaitCard(title: model.asking.isEmpty ? model.busy : model.asking,
                         detail: model.asking.isEmpty ? nil : "The KEY shows SEALED FOLDER, Open it? ENTER opens, BACK declines. It waits 60 seconds.")
            } else {
                BrandButton(title: makeOrOpen) { Task { await store.unlock(model) } }
                Button(byQRTitle) { byQR = true }
                    .font(Brand.font(15, .semibold)).foregroundStyle(Brand.brass).frame(maxWidth: .infinity, minHeight: 44)
            }
            FolderOutcome(text: store.note, refused: store.refused)
            if store.waiting > 0 {
                quiet(store.waiting == 1 ? "1 file has arrived since the folder was locked. It is sealed, and shows at the next open."
                      : "\(store.waiting) files have arrived since the folder was locked. They are sealed, and show at the next open.")
            }
            if store.foreign {
                Button("Delete this folder and start a new one") { destroying = true }
                    .font(Brand.font(15, .semibold)).foregroundStyle(Brand.danger).frame(minHeight: 44)
            }
            quiet("The sealed files are part of this iPhone's backup, still sealed. A KEY restored from its words opens them again; a KEY set up with new words does not.")
            quiet("To put a file in from another app (an email attachment, a download): share it, choose Favilla, and it is sealed on arrival, even while the folder is locked.")
        }
    }

    private func step(_ n: Int, _ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(Brand.font(13, .bold)).foregroundStyle(Brand.brass).frame(width: 16, alignment: .leading)
            Text(s).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Open

    private var openPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sealed folder").font(Brand.headline).foregroundStyle(Brand.ink)
                    quiet(headLine)
                }
                Spacer(minLength: 8)
                if selecting {
                    Button(allChosen ? "None" : "All") { chooseAllOrNone() }
                    .font(Brand.button).foregroundStyle(Brand.brass).frame(minWidth: 44, minHeight: 44)
                    Button("Done") { endSelecting() }.font(Brand.button).foregroundStyle(Brand.brass).frame(minWidth: 44, minHeight: 44)
                } else if store.items.count > 1 {
                    Button("Select") { selecting = true }.font(Brand.button).foregroundStyle(Brand.brass).frame(minWidth: 44, minHeight: 44)
                }
            }
            if !selecting {
            HStack(spacing: 10) {
                BrandButton(title: "ADD FILES") { picking = true }
                PhotosPicker(selection: $photos, maxSelectionCount: 20, matching: .images) {
                    Text("ADD PHOTOS").font(Brand.button).tracking(2)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Brand.card).foregroundStyle(Brand.ink)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.line, lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .disabled(!store.working.isEmpty)
            }
            if !store.working.isEmpty { WaitCard(title: store.working) }
            FolderOutcome(text: store.note, refused: store.refused)

            if store.items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nothing sealed yet").font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                    quiet("Add a file from Files or a photo from your library. It is encrypted as it is copied in.")
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(store.items.enumerated()), id: \.element.id) { i, item in
                        if i > 0 { Rectangle().fill(Brand.line).frame(height: 1).padding(.leading, 70) }
                        row(item)
                    }
                }
                .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if store.strangers > 0 {
                quiet(store.strangers == 1 ? "1 sealed file here was sealed by another folder key and is not shown."
                      : "\(store.strangers) sealed files here were sealed by another folder key and are not shown.")
            }
            quiet("A file added here is a sealed copy: the original stays where it was until you delete it there. The folder locks when Favilla leaves the screen, and after 5 minutes unused.")
        }
    }

    private func symbol(_ k: FolderStore.Kind) -> String {
        switch k {
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .text: return "doc.plaintext"
        case .other: return "doc"
        }
    }

    private func row(_ item: FolderStore.Item) -> some View {
        HStack(spacing: 0) {
            Button {
                store.touch()
                if selecting { toggle(item.id) } else { open = item }
            } label: {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22)).foregroundStyle(selected.contains(item.id) ? Brand.brass : Brand.faint)
                    }
                    FolderThumb(item: item, symbol: symbol(item.kind))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).truncationMode(.middle)
                        Text(folderBytes(item.size) + " · " + item.added.formatted(date: .abbreviated, time: .omitted))
                            .font(Brand.small).foregroundStyle(Brand.grey)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selecting && selected.contains(item.id) ? .isSelected : [])
            if selecting { Color.clear.frame(width: 14, height: 56) } else {
            Menu {
                Button { newName = item.name; renaming = item } label: { Label("Rename", systemImage: "pencil") }
                Button { exporting = item } label: { Label("Export a plain copy", systemImage: "square.and.arrow.up") }
                Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.grey)
                    .frame(width: 48, height: 56).contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(item.name)")
            }
        }
    }

    /// With files chosen: what to do with the lot.
    private var selectionBar: some View {
        HStack(spacing: 10) {
            BrandButton(title: exportBarTitle, filled: false) { exportingMany = true }
            Button { deletingMany = true } label: {
                Text(deleteBarTitle).font(Brand.button).tracking(2)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Brand.card).foregroundStyle(Brand.danger)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.danger.opacity(0.6), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .disabled(selected.isEmpty || !store.working.isEmpty)
        .opacity(selected.isEmpty ? 0.45 : 1)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
        .background(Brand.bg)
    }

    private func addPhotos(_ picks: [PhotosPickerItem]) async {
        guard !picks.isEmpty else { return }
        photos = []
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let at = stamp.string(from: Date())
        var done = 0, failed: [String] = []
        for (i, p) in picks.enumerated() {
            store.began(picks.count == 1 ? "Sealing the photo" : "Sealing photo \(i + 1) of \(picks.count)")
            let ext = p.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = "Photo \(at)" + (picks.count > 1 ? " \(i + 1)" : "") + ".\(ext)"
            var ok = false
            if let d = try? await p.loadTransferable(type: Data.self) { ok = await store.add(d, name: name) }
            if ok { done += 1 } else { failed.append(name) }
        }
        await store.ended(done: done, failed: failed)
    }
}

// MARK: - By QR code: no Bluetooth, no pairing

/// The iPhone shows a code, the KEY scans it and shows one back, the iPhone
/// scans that. The KEY's answers cross sealed to a key made for this one
/// exchange (Shared/SealedFolder.swift), so a photo of either screen opens nothing.
struct FolderQRSheet: View {
    var onDone: () -> Void
    @ObservedObject private var store = FolderStore.shared
    @State private var pending: FolderStore.Pending?
    @State private var ask: SealedFolder.QRAsk?
    @State private var scanning = false
    @State private var why = ""

    var body: some View {
        Group {
            if scanning {
                QRScanner(hint: "Scan the code the KEY shows after ENTER.", onResult: got, onCancel: { scanning = false })
                    .padding(20)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Lockup(mark: 22, word: 15)
                            Spacer()
                            Button("Close", action: onDone).font(Brand.body).foregroundStyle(Brand.grey)
                        }
                        Text(pending?.wrap == nil ? "Make the folder by QR code" : "Open by QR code").font(Brand.headline).foregroundStyle(Brand.ink)
                        if let ask { QRCard(text: ask.text, inset: 12) }
                        VStack(alignment: .leading, spacing: 10) {
                            qrStep(1, "On the KEY, in VAULT with its PIN entered: choose the sealed folder and scan this code.")
                            qrStep(2, "On the KEY: press ENTER when it asks. It then shows a code of its own.")
                            qrStep(3, "Here: scan the KEY's code.")
                        }
                        BrandButton(title: "SCAN THE KEY'S CODE") { why = ""; scanning = true }
                        FolderOutcome(text: why, refused: true)
                        quiet("Nothing here needs Bluetooth or a paired iPhone. The KEY's code is sealed to this one request: a photo of either screen opens nothing.")
                        quiet("The KEY's side of the QR way comes in a later firmware drop than the Bluetooth way (KEY 11ic).")
                    }
                    .padding(20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.bg.ignoresSafeArea())
        .onAppear {
            guard pending == nil else { return }
            let p = store.begin()
            pending = p
            ask = SealedFolder.qrAsk(p.challenges)
        }
    }

    private func qrStep(_ n: Int, _ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(Brand.font(13, .bold)).foregroundStyle(Brand.brass).frame(width: 16, alignment: .leading)
            Text(s).font(Brand.body).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func got(_ s: Scanned) {
        scanning = false
        guard case .text(let t) = s, let ask, let pending, let answers = SealedFolder.qrOpen(t, ask: ask) else {
            why = "That is not the KEY's answer to this code. Scan the code the KEY shows after ENTER."
            return
        }
        Task { if await store.finish(pending, answers: answers) { onDone() } else { why = store.note } }
    }
}

// MARK: - One file, shown from memory

private struct FolderPDF: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.backgroundColor = .clear
        v.document = PDFDocument(data: data)
        return v
    }
    func updateUIView(_ v: PDFView, context: Context) {}
}

struct FolderFileView: View {
    let item: FolderStore.Item
    var onExport: () -> Void
    @ObservedObject private var store = FolderStore.shared
    @State private var data: Data?
    @State private var why = ""
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1

    var body: some View {
        Group {
            if item.kind == .other {
                message("Favilla can't show this kind of file. Export a plain copy to open it in another app.", export: true)
            } else if let data {
                shown(data)
            } else if !why.isEmpty {
                message(why, export: true)
            } else {
                VStack { WaitCard(title: "Opening \(item.name)").padding(20); Spacer() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.bg.ignoresSafeArea())
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Brand.bg, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onExport) { Image(systemName: "square.and.arrow.up") }
                    .foregroundStyle(Brand.brass).accessibilityLabel("Export a plain copy")
            }
        }
        .task {
            guard item.kind != .other, data == nil else { return }
            do { data = try await store.plain(item) } catch { why = "\(error)" }
        }
    }

    @ViewBuilder private func shown(_ d: Data) -> some View {
        switch item.kind {
        case .pdf:
            FolderPDF(data: d).ignoresSafeArea(edges: .bottom)
        case .image:
            if let img = UIImage(data: d) {
                Image(uiImage: img).resizable().scaledToFit()
                    .scaleEffect(zoom)
                    .gesture(MagnificationGesture()
                        .onChanged { zoom = max(1, min(6, zoomBase * $0)) }
                        .onEnded { _ in zoomBase = zoom })
                    .onTapGesture(count: 2) { zoom = 1; zoomBase = 1 }
                    .accessibilityLabel(item.name)
            } else {
                message("This picture could not be read. Export a plain copy to open it in another app.", export: true)
            }
        default:
            ScrollView {
                Text(String(decoding: d.prefix(400_000), as: UTF8.self))
                    .font(Brand.body).foregroundStyle(Brand.ink)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    .textSelection(.enabled)
            }
        }
    }

    private func message(_ s: String, export: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.name).font(Brand.font(18, .bold)).foregroundStyle(Brand.ink)
            quiet(s)
            if export { BrandButton(title: "EXPORT A PLAIN COPY", action: onExport) }
            Spacer()
        }
        .padding(20)
    }
}
