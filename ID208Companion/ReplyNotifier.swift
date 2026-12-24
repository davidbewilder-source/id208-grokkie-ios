import Foundation
import UserNotifications
import UIKit

/// Delivers Grokkie replies as native iOS local notifications.
///
/// Why: the ID208 Plus shows real iPhone notifications (e.g. WhatsApp, 2-3 lines, full text) through
/// Apple's notification sharing (ANCS). A local notification from this app goes through that same
/// path, so long replies show in full. The direct BLE 05 03 alert only displayed short text
/// (<= 20 characters showed; a 69-character reply never appeared) and labelled the sender "Unknown".
final class ReplyNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReplyNotifier()

    /// UserDefaults key for the "ANCS notification" toggle (default on).
    static let ancsKey = "id208.ancsReplies"
    static let threadId = "grokkie.watch.replies"
    /// UserDefaults key for "Silent on iPhone (watch still alerts)" (default on).
    static let silentKey = "id208.silentOnPhone"

    static var silentOnPhone: Bool {
        if UserDefaults.standard.object(forKey: silentKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: silentKey)
    }

    private override init() { super.init() }

    static var ancsEnabled: Bool {
        if UserDefaults.standard.object(forKey: ancsKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: ancsKey)
    }

    /// Call once at app launch: become the delegate (so banners also show while the app is open)
    /// and ask for notification permission.
    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            let msg = error.map { "error: \($0.localizedDescription)" } ?? (granted ? "allowed" : "not allowed")
            DispatchQueue.main.async {
                WatchBLEManager.shared.log("INFO", "iOS notification permission: \(msg)")
                WatchBLEManager.shared.refreshNotificationStatus()
            }
        }
    }

    func authorizationStatus(_ done: @escaping (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { done(s.authorizationStatus) }
        }
    }

    /// Post a local notification titled "Grokkie" with the full reply as the body.
    /// completion(true) if iOS accepted it.
    func post(title: String = "Grokkie", body: String, completion: @escaping (Bool) -> Void) {
        let clean = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { completion(false); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = clean
        let silent = Self.silentOnPhone
        content.sound = silent ? nil : .default
        content.threadIdentifier = Self.threadId
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let req = UNNotificationRequest(identifier: "grokkie.reply.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            DispatchQueue.main.async { completion(error == nil) }
        }
    }

    // Show the banner on the phone too while the app is in the foreground.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let silent = Self.silentOnPhone
        if #available(iOS 14.0, *) {
            completionHandler(silent ? [.banner, .list] : [.banner, .list, .sound])
        } else {
            completionHandler(silent ? [.alert] : [.alert, .sound])
        }
    }
}
