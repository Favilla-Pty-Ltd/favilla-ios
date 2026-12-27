// SimpleParts.swift - the shared parts of the simpler Home and Bitcoin pages
// (the owner's design, 26 Dec 2026; firmware issue #164, sections 3 and 4).
//
// The rule for every page: a title, the thing to do, one short line at most.
// Longer words sit behind an (i) (InfoSheet: up to three short points with an
// icon each) or a heading that opens (DropHeader).
//
// Wherever a Bitcoin page sends someone to the KEY it shows OnYourKey: one icon
// tile a menu step, in the KEY's own order, with the KEY's own row name under
// each. The steps and names come from KeyMenu (BitcoinCore, tested), never from
// a string written on the page. The icons are the KEY's own
// (favilla-key-firmware docs/brand/menu; scripts/make_menu_icons.py).

import SwiftUI

enum Simple {
    /// The strip is a black card in both appearances, like the KEY's own screen.
    static let stripGround = Color.black
    static let stripEdge = Color(hex: 0x3A3732)
    static let stripTile = Color(hex: 0x1A1817)
    static let stripLine = Color(hex: 0x2A2725)
    static let stripGrey = Color(hex: 0xA8A29A)
    static let stripInk = Color(hex: 0xF4F2EE)
    /// A page's title.
    static let title: Font = Brand.font(26, .bold)
}

/// An icon by the name the KEY's icon files have ("wallets", "sign"...), or an SF Symbol as "sf:name".
/// bitcoin, receive, key, keyshield, keyring and info are symbols the app already had.
struct MenuIcon: View {
    let name: String
    var size: CGFloat = 26

    var body: some View {
        Group {
            if let s = MenuIcon.system(name) {
                Image(systemName: s).font(.system(size: size * 0.78, weight: .medium))
            } else {
                Image(MenuIcon.asset(name)).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func system(_ n: String) -> String? {
        if n.hasPrefix("sf:") { return String(n.dropFirst(3)) }
        if n == "receive" { return "arrow.down.left" }
        if n == "info" { return "info.circle" }
        // Stand-ins for the KEY's VAULT pages, until the KEY has icons of its own (firmware issue #165).
        // lock, browser and the rest of the VAULT set are the KEY's own now (firmware issue #168, docs/brand/menu).
        if let s = ["pencil": "pencil", "enter": "return", "plus": "plus", "pin": "ellipsis.rectangle", "puzzle": "puzzlepiece.extension"][n] { return s }
        return nil
    }

    static func asset(_ n: String) -> String {
        switch n {
        case "bitcoin": return "ModeBitcoin"
        case "key": return "BtcKey"
        case "keyshield": return "BtcKeyShield"
        case "keyring": return "BtcKeyRing"
        case "vault": return "BtcVault"
        case "modevault": return "ModeVault"
        default: return "Menu" + n.prefix(1).uppercased() + n.dropFirst()
        }
    }
}

/// "ON YOUR KEY": where to go on the KEY, as the KEY's own icons and row names.
struct OnYourKey: View {
    var route: KeyMenu.Route? = nil
    var batch: String = "0 to 99"
    var receive: UInt32 = 0
    /// VAULT's strips (firmware issue #165): the page the KEY shows and the press it waits for.
    var prompt: KeyMenu.Prompt? = nil
    var site: String = ""

    init(route: KeyMenu.Route, batch: String = "0 to 99", receive: UInt32 = 0) { self.route = route; self.batch = batch; self.receive = receive }
    init(prompt: KeyMenu.Prompt, site: String = "") { self.prompt = prompt; self.site = site }

    var body: some View {
        let steps: [KeyMenu.Step] = prompt.map { KeyMenu.steps($0) } ?? route.map { KeyMenu.steps($0) } ?? []
        let then: String? = prompt.map { KeyMenu.then($0, site: site) } ?? route.flatMap { KeyMenu.then($0, batch: batch, receive: receive) }
        let label: String = prompt.map { KeyMenu.label($0) } ?? "ON YOUR KEY"
        let spoken: String = prompt.map { KeyMenu.spoken($0, site: site) } ?? route.map { KeyMenu.spoken($0, batch: batch, receive: receive) } ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Text(label).font(Brand.font(13, .semibold)).tracking(1.5).foregroundStyle(Brand.brassFill).padding(.leading, 4)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    if i > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Simple.stripGrey).frame(width: 12, height: 52)
                    }
                    tile(s, last: i == steps.count - 1)
                }
            }
            if let then {
                Rectangle().fill(Simple.stripLine).frame(height: 1)
                (Text("Then  ").font(Brand.font(15)).foregroundColor(Simple.stripGrey)
                 + Text(then).font(Brand.font(15, .semibold)).foregroundColor(Simple.stripInk))
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Simple.stripGround)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Simple.stripEdge, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func tile(_ s: KeyMenu.Step, last: Bool) -> some View {
        VStack(spacing: 8) {
            MenuIcon(name: s.icon, size: 26)
                .foregroundStyle(last ? Brand.onBrass : Brand.brassFill)
                .frame(width: 52, height: 52)
                .background(last ? Brand.brassFill : Simple.stripTile)
                .clipShape(RoundedRectangle(cornerRadius: 13))
            // A word joiner after a hyphen, so "Watch-only key" breaks at its space as the picture has it.
            Text(s.name.replacingOccurrences(of: "-", with: "-\u{2060}")).font(Brand.font(13, last ? .bold : .regular))
                .foregroundStyle(last ? Simple.stripInk : Simple.stripGrey)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// What sits behind an (i): a title and up to three short points, an icon each.
enum BtcInfo: String, Identifiable {
    case priv, xpub, multi, sign, server, updates
    case score, spare, computer, pairing, folder, backup      // VAULT (firmware issue #165)
    var id: String { rawValue }

    var title: String {
        switch self {
        case .priv: return "Private"
        case .xpub: return "Xpub"
        case .multi: return "Multisig"
        case .sign: return "Signing"
        case .server: return "Public server"
        case .updates: return "Updates"
        case .score: return "Your score"
        case .spare: return "The spare copy"
        case .computer: return "On a computer"
        case .pairing: return "Pairing a browser"
        case .folder: return "Sealed folder"
        case .backup: return "Backup"
        }
    }

    /// (icon, words). The words are the approved ones (docs/design/app-simpler on the firmware's app-design branch).
    var points: [(String, String)] {
        switch self {
        case .priv: return [("sf:list.bullet", "This iPhone gets 100 addresses, to show your balance."),
                            ("sf:lock", "It gets no key. It cannot spend."),
                            ("sf:arrow.clockwise", "Running low? Scan the next 100.")]
        case .xpub: return [("eye", "This iPhone sees every address the wallet will ever have."),
                            ("sf:lock", "It cannot spend."),
                            ("sf:desktopcomputer", "The kind Sparrow uses.")]
        case .multi: return [("keyring", "You choose how many KEYs must sign, like 2 of 3."),
                             ("sf:shield", "One lost or stolen KEY cannot spend alone."),
                             ("sf:checkmark.circle", "Each KEY is added once.")]
        case .sign: return [("key", "KEY asleep? Wake it, choose BITCOIN and enter your PIN."),
                            ("scan", "Hold its camera to the code until it has read it all."),
                            ("eye", "What the KEY shows is what you sign. If it differs from this iPhone, do not sign.")]
        case .server: return [("sf:magnifyingglass", "It looks up your balance and history."),
                              ("eye", "It can see which addresses are yours. Never a key."),
                              ("sf:server.rack", "Your own server keeps that to yourself.")]
        case .updates: return [("sf:bolt", "Payments show at once while Favilla is open."),
                               ("sf:clock", "Closed, the iPhone decides when to check. It can be hours.")]
        case .score: return [("sf:shield", "Strong: long, used once, and in no known breach."),
                             ("sf:person.badge.key", "A code or a passkey on a login lifts it."),
                             ("sf:arrow.clockwise", "The breach check sends 5 characters of a hash. Never a password.")]
        case .spare: return [("sf:clock.arrow.circlepath", "The KEY keeps the old password in case the site refuses the new one."),
                             ("sf:checkmark.circle", "Signed in with the new one? Tap It works on the Vault page."),
                             ("sf:arrow.uturn.backward", "To go back, open the login and choose the old copy.")]
        case .computer: return [("puzzle", "Open the Favilla button in your browser. It shows a code."),
                                ("scan", "Scan it here. Both show the same six digits."),
                                ("enter", "The KEY shows the site. ENTER there sends it.")]
        case .pairing: return [("sf:desktopcomputer", "A paired browser is one you set up yourself."),
                               ("sf:exclamationmark.triangle", "A web page can draw a code that looks the same."),
                               ("sf:hand.raised", "Not sure? Stop. Nothing is sent.")]
        case .folder: return [("sf:lock.doc", "Files are kept encrypted on this iPhone. It holds no key."),
                              ("modevault", "Your KEY opens the folder each time, in VAULT with its PIN in."),
                              ("sf:clock", "It locks when you leave, and after 5 minutes.")]
        case .backup: return [("sf:icloud.and.arrow.up", "The KEY seals its passkeys and passwords and sends them through this iPhone."),
                              ("sf:lock", "This iPhone and the relay see only sealed data."),
                              ("sf:arrow.counterclockwise", "Restore puts a backup back on a KEY set up from the same words.")]
        }
    }
}

struct InfoSheet: View {
    let info: BtcInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let points: [(String, String)] = info.points
        // The sheet is as tall as its words: a point's lines are counted at 28 letters a line, which errs tall.
        let rows: [CGFloat] = points.map { max(52, CGFloat(($0.1.count + 27) / 28) * 24) }
        let tall: CGFloat = 170 + rows.reduce(0, +) + CGFloat(points.count) * 16
        VStack(alignment: .leading, spacing: 16) {
            Text(info.title).font(Brand.font(22, .bold)).foregroundStyle(Brand.ink)
            ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .center, spacing: 14) {
                    MenuIcon(name: p.0, size: 22).foregroundStyle(Brand.brass)
                        .frame(width: 44, height: 44).background(Brand.bg)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                    Text(p.1).font(Brand.font(16)).foregroundStyle(Brand.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            BrandButton(title: "GOT IT") { dismiss() }.padding(.top, 6)
        }
        .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .presentationDetents([.height(tall)])
        .presentationBackground(Brand.card)
        .presentationCornerRadius(24)
        .presentationDragIndicator(.hidden)
    }
}

/// The round button at a page's top left.
struct CircleButton: View {
    var symbol = "chevron.left"
    var label = "Back"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.brass)
                .frame(width: 44, height: 44).background(Brand.card).clipShape(Circle())
                .overlay(Circle().stroke(Brand.line, lineWidth: 1))
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// A page's top row where there is no navigation bar: back, the lockup, and an (i) if the page has one.
struct TopBar: View {
    var onBack: () -> Void
    var info: (() -> Void)? = nil

    var body: some View {
        HStack {
            CircleButton(action: onBack)
            Spacer()
            Lockup(mark: 20, word: 15)
            Spacer()
            if let info { InfoButton(action: info) } else { Color.clear.frame(width: 44, height: 44) }
        }
        .frame(height: 44)
    }
}

struct InfoButton: View {
    var label = "About this"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "info.circle").font(.system(size: 20, weight: .regular)).foregroundStyle(Brand.brass)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// The bar of steps at the top of a guided page: `at` of `count`, counted from 1.
struct StepBar: View {
    let count: Int
    let at: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i < at ? Brand.brassFill : Brand.line).frame(height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(at) of \(count)")
    }
}

/// One row: an icon tile, a name, one short line, and an (i) or a chevron.
struct SimpleRow: View {
    let icon: String
    let title: String
    var badge: String? = nil
    var subtitle: String? = nil
    var big = true
    var info: (() -> Void)? = nil
    var infoLabel = "About this"
    var action: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 14) {
                    MenuIcon(name: icon, size: big ? 26 : 22).foregroundStyle(Brand.brass)
                        .frame(width: big ? 48 : 40, height: big ? 48 : 40).background(Brand.bg)
                        .clipShape(RoundedRectangle(cornerRadius: big ? 12 : 10))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(title).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                            if let badge {
                                Text(badge).font(Brand.font(13, .semibold)).foregroundStyle(Brand.onBrass)
                                    .padding(.horizontal, 8).padding(.vertical, 3).background(Brand.brassFill).clipShape(Capsule())
                            }
                        }
                        if let subtitle {
                            Text(subtitle).font(Brand.font(14)).foregroundStyle(Brand.grey).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                    Spacer(minLength: 0)
                    if info == nil {
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey).padding(.trailing, 8)
                    }
                }
                .padding(big ? 14 : 8).frame(minHeight: big ? 76 : 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let info { InfoButton(label: infoLabel, action: info).padding(.trailing, 4) }
        }
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
    }
}

/// A heading that opens: closed it is one row; what it holds is drawn under it by the page.
struct DropHeader: View {
    let icon: String
    let title: String
    let open: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                MenuIcon(name: icon, size: 22).foregroundStyle(Brand.brass)
                Text(title).font(Brand.font(17, .semibold)).foregroundStyle(Brand.ink)
                Spacer(minLength: 0)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.grey)
            }
            .padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityHint(open ? "Closes" : "Opens")
    }
}

/// A small button with an icon and a word (Copy, Next, All).
struct ChipButton: View {
    let icon: String
    let title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MenuIcon(name: icon, size: 18).foregroundStyle(Brand.brass)
                Text(title).font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Brand.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The four corner marks over the camera.
struct CornerMarks: Shape {
    var arm: CGFloat = 36
    var r: CGFloat = 8

    func path(in a: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: a.minX, y: a.minY + arm)); p.addLine(to: CGPoint(x: a.minX, y: a.minY + r))
        p.addQuadCurve(to: CGPoint(x: a.minX + r, y: a.minY), control: CGPoint(x: a.minX, y: a.minY)); p.addLine(to: CGPoint(x: a.minX + arm, y: a.minY))
        p.move(to: CGPoint(x: a.maxX - arm, y: a.minY)); p.addLine(to: CGPoint(x: a.maxX - r, y: a.minY))
        p.addQuadCurve(to: CGPoint(x: a.maxX, y: a.minY + r), control: CGPoint(x: a.maxX, y: a.minY)); p.addLine(to: CGPoint(x: a.maxX, y: a.minY + arm))
        p.move(to: CGPoint(x: a.maxX, y: a.maxY - arm)); p.addLine(to: CGPoint(x: a.maxX, y: a.maxY - r))
        p.addQuadCurve(to: CGPoint(x: a.maxX - r, y: a.maxY), control: CGPoint(x: a.maxX, y: a.maxY)); p.addLine(to: CGPoint(x: a.maxX - arm, y: a.maxY))
        p.move(to: CGPoint(x: a.minX + arm, y: a.maxY)); p.addLine(to: CGPoint(x: a.minX + r, y: a.maxY))
        p.addQuadCurve(to: CGPoint(x: a.minX, y: a.maxY - r), control: CGPoint(x: a.minX, y: a.maxY)); p.addLine(to: CGPoint(x: a.minX, y: a.maxY - arm))
        return p
    }
}


/// The KEY's step as a page of its own (firmware issue #165): what the KEY shows, that the app is waiting,
/// and the one line that stays in plain view.
struct KeyWait: View {
    let prompt: KeyMenu.Prompt
    var site: String = ""
    var asking: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnYourKey(prompt: prompt, site: site)
            WaitCard(title: "Waiting for your KEY", detail: asking.isEmpty ? nil : asking)
            HStack(spacing: 10) {
                MenuIcon(name: "eye", size: 18).foregroundStyle(Brand.brass)
                Text("Nothing changes until you hold ENTER").font(Brand.font(15, .semibold)).foregroundStyle(Brand.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }
}
