import Foundation

/// The narrow key–value surface ``AppSettings`` writes through — deliberately the common
/// subset of `UserDefaults` and `NSUbiquitousKeyValueStore`, so the backing can be swapped
/// for iCloud key–value storage later **without touching any call site**. Today it is local
/// `UserDefaults` (iCloud needs a paid developer account we don't have yet); when that lands,
/// conform `NSUbiquitousKeyValueStore` to this protocol and change the one construction site
/// in ``AppSettings/init(store:)``.
///
/// `object(forKey:)` exists purely to distinguish *unset* from a stored value — a first-launch
/// read must fall back to the deliberate default rather than to `bool`'s zero value.
protocol SettingsStore: AnyObject {
    func string(forKey key: String) -> String?
    func bool(forKey key: String) -> Bool
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

/// Local, on-device backing. `UserDefaults` already exposes every method in the protocol,
/// so the conformance is empty — no shim, no copy of the values.
///
/// **Privacy manifest:** `UserDefaults` is a "required reason" API under Apple's rules, so
/// this file is what makes a `PrivacyInfo.xcprivacy` declaration necessary (category
/// `CA92.1` — app functionality). See the task report; it must be added before the first
/// TestFlight upload.
extension UserDefaults: SettingsStore {}
