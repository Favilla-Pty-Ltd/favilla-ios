// AutoFillAsk.swift - asking to turn AutoFill on (firmware issue #176, 29 Dec 2026).
//
// An iPhone does not let an app switch itself on as the password provider, so the app asks at the
// right moment: straight after pairing, on one page, and afterwards with one quiet row at the top of
// VAULT while it is still off. Never a pop-up at every start.
//
// The state is read from iOS each time the app comes to the front and never remembered: the owner
// may turn it off in Settings, and a reinstall clears it. Reading it does not touch the account list
// above the keyboard, which stays opt-in (Shared/AccountList.swift).
//
// iOS 18 and later: iOS's own question, inside the app. iOS 17: straight to the right Settings page.

import SwiftUI
import AuthenticationServices

@MainActor
final class AutoFillState: ObservableObject {
    static let shared = AutoFillState()
    private static let putAwayKey = "autofillRowPutAway"

    /// Whether Favilla is on as a password provider. nil: not read yet (nothing is shown).
    @Published var on: Bool?
    /// The owner put the VAULT row away for good. The page after pairing is still shown at the next pairing.
    @Published var putAway = UserDefaults.standard.bool(forKey: putAwayKey)
    /// The page that ends pairing is up.
    @Published var asking = false

    func refresh() {
        // Sample runs: these two show it off; every other one shows it on, so no other page gains a row.
        if let d = Demo.mode { on = !(d == "pair-autofill" || d == "vault-autofill-off"); return }
        ASCredentialIdentityStore.shared.getState { state in
            let enabled = state.isEnabled
            Task { @MainActor in AutoFillState.shared.on = enabled }
        }
    }

    /// The owner's tap. iOS answers with whether it is on now; the state is read again either way.
    func turnOn() {
        guard Demo.mode == nil else { return }
        if #available(iOS 18.0, *) {
            ASSettingsHelper.requestToTurnOnCredentialProviderExtension { _ in
                Task { @MainActor in AutoFillState.shared.refresh() }
            }
        } else {
            ASSettingsHelper.openCredentialProviderAppSettings { _ in }
        }
    }

    func hideRow() { putAway = true; UserDefaults.standard.set(true, forKey: Self.putAwayKey) }

    /// Pairing has just finished: read the state, and ask if it is off.
    func afterPairing() {
        guard Demo.mode == nil else { return }
        ASCredentialIdentityStore.shared.getState { state in
            let enabled = state.isEnabled
            Task { @MainActor in
                AutoFillState.shared.on = enabled
                if !enabled { AutoFillState.shared.asking = true }
            }
        }
    }
}

/// The last page of pairing: one main button and a quiet "Not now".
struct AutoFillAskView: View {
    @ObservedObject private var state = AutoFillState.shared
    let onClose: () -> Void

    var body: some View {
        let isOn = state.on == true
        VStack(alignment: .leading, spacing: 0) {
            TopBar(onBack: onClose)
            Text(KeyMenu.AutoFill.title).font(Simple.title).foregroundStyle(Brand.ink).padding(.top, 6)
            Text(isOn ? KeyMenu.AutoFill.done(android: false) : KeyMenu.AutoFill.line)
                .font(Brand.font(16)).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            VStack(spacing: 0) {
                ForEach(Array(KeyMenu.AutoFill.items(android: false).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 14) {
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .medium)).foregroundStyle(isOn ? Brand.good : Brand.faint).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                            Text(isOn ? "On" : item.line).font(Brand.font(14)).foregroundStyle(isOn ? Brand.good : Brand.grey)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 64)
                    .accessibilityElement(children: .combine)
                }
            }
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
            .padding(.top, 20)
            Spacer(minLength: 20)
            if isOn {
                BrandButton(title: "DONE") { onClose() }
            } else {
                BrandButton(title: KeyMenu.AutoFill.turnOn) { state.turnOn() }
                Button(action: onClose) {
                    Text(KeyMenu.AutoFill.notNow).font(Brand.font(15, .semibold)).foregroundStyle(Brand.grey)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain).padding(.top, 4)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        .background(Brand.bg.ignoresSafeArea())
        .onAppear { state.refresh() }
    }
}

/// The quiet row at the top of VAULT while AutoFill is off and the KEY is paired.
struct AutoFillRow: View {
    @ObservedObject private var state = AutoFillState.shared
    /// The page, opened from the row. Its own cover: VAULT may itself be over the home page.
    @State private var open = false

    var body: some View {
        if state.on == false, !state.putAway, KeyLink.appPaired || Demo.mode == "vault-autofill-off" {
            HStack(spacing: 12) {
                MenuIcon(name: "password", size: 20).foregroundStyle(Brand.brass).frame(width: 26)
                Text(KeyMenu.AutoFill.rowTitle).font(Brand.font(16, .semibold)).foregroundStyle(Brand.ink)
                Spacer(minLength: 0)
                Button { open = true } label: {
                    Text(KeyMenu.AutoFill.turnOn).font(Brand.font(14, .semibold)).tracking(1).foregroundStyle(Brand.brass)
                        .padding(.horizontal, 10).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                Button { state.hideRow() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.grey).frame(width: 36, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(KeyMenu.AutoFill.rowHide)
            }
            .padding(.leading, 14).padding(.trailing, 4)
            .background(Brand.card).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
            .padding(.horizontal, 16)
            .fullScreenCover(isPresented: $open) { AutoFillAskView { open = false } }
        }
    }
}
