import Foundation
import Observation
import SunlineCore

/// The app's three persistent settings, and the single source of truth for each.
///
/// Deliberately small — appearance override, library sort, and the OFP time base to prefill
/// on import — with no room to grow into a pile of toggles. Every value is read and written
/// as a typed property; the raw keys and the `String`/`Bool` marshalling stay inside this
/// type. Views bind to the properties (`settings.appearance`, `settings.librarySortField`, …)
/// and never see a defaults key.
///
/// **Backing:** each property writes through a ``SettingsStore`` (local `UserDefaults` today).
/// The values are held as observed stored properties so SwiftUI updates on change; `didSet`
/// mirrors each one to the store. First-launch / unset reads fall back to the deliberate
/// defaults below rather than to a zero value. When iCloud key–value sync lands, swap the
/// store passed to ``init(store:)`` and seed these properties from a remote-change observer —
/// no call site changes.
@MainActor
@Observable
final class AppSettings {
    /// Appearance override. Defaults to `.system` (follow the device).
    var appearance: AppearancePreference {
        didSet { store.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    /// Library sort field. Defaults to `.flightDate`.
    var librarySortField: FlightSortField {
        didSet { store.set(librarySortField.rawValue, forKey: Keys.librarySortField) }
    }

    /// Library sort direction. Defaults to `false` — descending, i.e. flight date newest
    /// first, matching the pre-settings behaviour.
    var librarySortAscending: Bool {
        didSet { store.set(librarySortAscending, forKey: Keys.librarySortAscending) }
    }

    /// Which OFP time base to prefill the takeoff from on import. Defaults to `.scheduled`,
    /// as before this setting existed. The import falls back to scheduled, then to whatever
    /// base the OFP carries, when the preferred base is absent (see `OFPImportService`).
    var defaultOFPTimeBase: OFPTimeBaseKind {
        didSet { store.set(defaultOFPTimeBase.rawValue, forKey: Keys.defaultOFPTimeBase) }
    }

    private let store: SettingsStore

    /// Seed each property from the store, falling back to its documented default when the key
    /// is unset (a fresh install) or holds an unrecognised value. Property observers do not
    /// run during initialisation, so seeding here never writes back.
    init(store: SettingsStore = UserDefaults.standard) {
        self.store = store
        self.appearance =
            store.string(forKey: Keys.appearance).flatMap(AppearancePreference.init) ?? .system
        self.librarySortField =
            store.string(forKey: Keys.librarySortField).flatMap(FlightSortField.init) ?? .flightDate
        self.librarySortAscending =
            store.object(forKey: Keys.librarySortAscending) == nil
            ? false : store.bool(forKey: Keys.librarySortAscending)
        self.defaultOFPTimeBase =
            store.string(forKey: Keys.defaultOFPTimeBase).flatMap(OFPTimeBaseKind.init)
            ?? .scheduled
    }

    /// Defaults keys, namespaced so they never collide with anything else in the suite.
    private enum Keys {
        static let appearance = "settings.appearance"
        static let librarySortField = "settings.librarySortField"
        static let librarySortAscending = "settings.librarySortAscending"
        static let defaultOFPTimeBase = "settings.defaultOFPTimeBase"
    }
}
