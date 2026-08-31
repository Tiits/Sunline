import SunlineCore
import SwiftUI

/// The settings screen: three persisted choices, reached from the library toolbar (not a
/// tab). Every control binds straight to ``AppSettings``, so a change persists the moment it
/// is made — there is no Save button and nothing to confirm.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppearancePreference.allCases) { preference in
                            Text(preference.label).tag(preference)
                        }
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Override the device's light/dark setting for Sunline only.")
                }

                Section {
                    Picker("Sort by", selection: $settings.librarySortField) {
                        ForEach(FlightSortField.allCases) { field in
                            Text(field.rawValue).tag(field)
                        }
                    }
                    Picker("Order", selection: $settings.librarySortAscending) {
                        Text("Ascending").tag(true)
                        Text("Descending").tag(false)
                    }
                } header: {
                    Text("Library sort")
                } footer: {
                    Text(
                        "How the saved-flight list is ordered. Also adjustable from the sort menu.")
                }

                Section {
                    Picker("Time base", selection: $settings.defaultOFPTimeBase) {
                        ForEach(OFPTimeBaseKind.allCases, id: \.self) { base in
                            Text(baseLabel(base)).tag(base)
                        }
                    }
                } header: {
                    Text("Default OFP time base")
                } footer: {
                    Text(
                        "Which block time to anchor the takeoff from on import. You can still "
                            + "switch bases on any flight. Sunline falls back to Scheduled when an "
                            + "OFP doesn't carry the chosen base.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func baseLabel(_ base: OFPTimeBaseKind) -> String {
        switch base {
        case .scheduled: return "Scheduled"
        case .estimated: return "Estimated"
        case .atc: return "ATC"
        }
    }
}
