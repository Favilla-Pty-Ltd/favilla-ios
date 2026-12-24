// PrivacyPolicy.swift - the privacy policy, one tap from Settings and from the
// first page (24 Dec 2026, firmware issue #157). It opens in the in-app browser
// and needs no KEY: both stores want it easy to reach inside the app.

import SafariServices
import SwiftUI

enum PrivacyPolicy {
    static let url = URL(string: "https://favillakey.io/privacy/")!
    static let shown = "favillakey.io/privacy"

    /// Over whatever is on the screen, sheets included.
    static func open() {
        guard var t = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else {
            UIApplication.shared.open(url); return
        }
        while let p = t.presentedViewController { t = p }
        let sf = SFSafariViewController(url: url)
        sf.preferredBarTintColor = UIColor(Brand.bg)
        sf.preferredControlTintColor = UIColor(Brand.brass)
        sf.dismissButtonStyle = .done
        t.present(sf, animated: true)
    }
}

/// The small link under the first page.
struct PrivacyLink: View {
    var body: some View {
        Button { PrivacyPolicy.open() } label: {
            Text("Privacy policy").font(Brand.small).foregroundStyle(Brand.grey).underline()
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens \(PrivacyPolicy.shown)")
    }
}

/// Settings: a row with a switch in place of the chevron.
struct SettingsSwitch: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Brand.brass)
                .frame(width: 32, height: 32)
                .background(Brand.brass.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Brand.body).foregroundStyle(Brand.ink)
                    Text(subtitle).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
            }
            .tint(Brand.brass)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
