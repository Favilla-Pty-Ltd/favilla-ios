// PushTest.swift - this iPhone's push token (9 Nov 2026). The app asks Apple
// for the token at launch and keeps it for the push bridge: call ringing and
// the bunker's wake need it. The Push test row and page that showed it were
// taken out before the App Store review (23 Dec 2026, firmware issue #149);
// the registration below is what they left behind, and it stays.

import SwiftUI
import UIKit
import UserNotifications

final class PushTest: NSObject, ObservableObject, @unchecked Sendable {
    static let shared = PushTest()
    private static let group = "group.io.favillakey.app"
    private var store: UserDefaults { UserDefaults(suiteName: PushTest.group) ?? .standard }

    @Published var token: String = ""
    @Published var status: String = ""
    @Published var results: [String] = []

    override init() {
        super.init()
        token = store.string(forKey: "pushToken") ?? ""
        reload()
    }

    func reload() {
        results = (store.stringArray(forKey: "pushProbeResults") ?? []).reversed()
    }

    func clear() {
        store.removeObject(forKey: "pushProbeResults")
        reload()
    }

    /// Ask for notifications, then register with Apple for a token.
    func enable() {
        status = "Asking iOS..."
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            DispatchQueue.main.async {
                if ok {
                    self.status = "Registering with Apple..."
                    UIApplication.shared.registerForRemoteNotifications()
                } else {
                    self.status = "Notifications are off for Favilla. Turn them on in Settings > Notifications > Favilla." + (err.map { " (\($0.localizedDescription))" } ?? "")
                }
            }
        }
    }

    func got(_ t: Data) {
        let hex = t.map { String(format: "%02x", $0) }.joined()
        store.set(hex, forKey: "pushToken")
        DispatchQueue.main.async {
            let changed = self.token != hex
            self.token = hex; self.status = "Ready. Copy the token into the Push Notifications Console."
            if changed || Bunker.on { Task { @MainActor in BunkerService.shared.tokenChanged() } }
        }
    }

    func failed(_ e: Error) {
        DispatchQueue.main.async { self.status = "Apple refused the push registration: \(e.localizedDescription)" }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // The Bluetooth bunker keeps its link to the KEY up, also when iOS
        // relaunches the app in the background to hand that link back.
        Task { @MainActor in BunkerService.shared.start() }
        // The APNs token comes without asking (only banners need permission), and
        // the push bridge needs it for calls as well as the bunker. Calls ring
        // through a VoIP token (CallRing), also asked for here.
        app.registerForRemoteNotifications()
        Task { @MainActor in CallRing.shared.start() }
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken t: Data) { PushTest.shared.got(t) }
    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError e: Error) { PushTest.shared.failed(e) }

    // A test push while the app is open still shows as a banner (the extension has already run).
    // A bunker push while the app is open is the app's own work (it listens to the relays itself): no banner.
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) {
        let bunker = n.request.content.userInfo["fv"] != nil
        Task { @MainActor in PushTest.shared.reload(); BunkerService.shared.reloadLog() }
        h(bunker ? [] : [.banner, .list, .sound])
    }
}
