import SunlineCore
import SwiftUI

/// "I saw this" — recording a crew observation of a solar event against the computed
/// time. Built for a cockpit: the time is set by large stepper buttons (no keyboard),
/// one-handed, and the running delta against the computed time — the whole point of the
/// exercise — is the screen's centrepiece. Only the optional note needs the keyboard.
struct ObservationEntryView: View {
    let kind: ObservationKind
    /// The computed event time, or `nil` when the event's timing is indeterminable
    /// (nothing to measure a delta against).
    let computedTime: Date?
    /// Takeoff — retained for context; the default now comes from ``defaultObservedTime``.
    let startTime: Date
    /// An observation already recorded against this event, if editing one.
    let existing: FlightObservation?
    /// Commit the observed time and note (trimmed, `nil` when blank).
    let onCommit: (Date, String?) -> Void
    /// Remove the existing observation, present only when editing one.
    let onDelete: (() -> Void)?

    @State private var observedTime: Date
    @State private var note: String
    @Environment(\.dismiss) private var dismiss

    /// Within this of the computed time, "now" is assumed to be a live observation.
    private static let nearEventWindow: TimeInterval = 3600  // one hour either side

    init(
        kind: ObservationKind,
        computedTime: Date?,
        startTime: Date,
        existing: FlightObservation?,
        onCommit: @escaping (Date, String?) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.kind = kind
        self.computedTime = computedTime
        self.startTime = startTime
        self.existing = existing
        self.onCommit = onCommit
        self.onDelete = onDelete
        _observedTime = State(
            initialValue: Self.defaultObservedTime(
                existing: existing, computedTime: computedTime, now: Date()))
        _note = State(initialValue: existing?.note ?? "")
    }

    /// The observed time to start from.
    ///
    /// Editing keeps the recorded time. For a **new** observation, default to *now* when
    /// the sheet is opened near the event — within an hour either side of the computed
    /// time — so the natural cockpit action (tap when you see it) records the real delta
    /// rather than a plausible-looking exact zero that may just mean "didn't adjust". Long
    /// after the fact, fall back to the computed time, where the crew is genuinely
    /// reconstructing from memory and will adjust. With no computed time to judge against,
    /// assume a live observation and use now.
    static func defaultObservedTime(
        existing: FlightObservation?, computedTime: Date?, now: Date
    ) -> Date {
        if let existing { return existing.observedTime }
        guard let computedTime else { return now }
        return abs(now.timeIntervalSince(computedTime)) <= nearEventWindow ? now : computedTime
    }

    /// Observed − computed, or `nil` when there is no computed time.
    private var delta: TimeInterval? {
        computedTime.map { observedTime.timeIntervalSince($0) }
    }

    private var title: String { kind == .sunrise ? "Sunrise" : "Sunset" }
    private var icon: String { kind == .sunrise ? "sunrise.fill" : "sunset.fill" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    computedHeader
                    observedBlock
                    deltaBlock
                    steppers
                    resetButton
                    noteField
                    if onDelete != nil { deleteButton }
                }
                .padding()
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("I Saw This")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onCommit(observedTime, note)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Header

    private var computedHeader: some View {
        VStack(spacing: 4) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.tint)
            if let computedTime {
                Text("Computed \(TimelineFormat.zulu(computedTime))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Computed time indeterminable")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Observed time

    private var observedBlock: some View {
        VStack(spacing: 4) {
            Text("Observed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(TimelineFormat.zulu(observedTime))
                .font(.system(size: 46, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Delta (the centrepiece)

    @ViewBuilder private var deltaBlock: some View {
        if let delta {
            VStack(spacing: 2) {
                Text(TimelineFormat.signedDelta(delta))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                Text(deltaCaption(delta))
                    .font(.footnote)
            }
            .foregroundStyle(.tint)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.tint.opacity(0.12), in: .rect(cornerRadius: 16))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Difference from computed: \(deltaAccessibility(delta))")
        } else {
            Text("No computed time to compare against")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private func deltaCaption(_ delta: TimeInterval) -> String {
        if abs(delta) < 0.5 { return "exactly as computed" }
        return delta > 0 ? "later than computed" : "earlier than computed"
    }

    private func deltaAccessibility(_ delta: TimeInterval) -> String {
        if abs(delta) < 0.5 { return "none, exactly as computed" }
        let magnitude = TimelineFormat.signedDelta(abs(delta)).dropFirst()  // strip the "+"
        return delta > 0 ? "\(magnitude) later" : "\(magnitude) earlier"
    }

    // MARK: - Steppers (no keyboard)

    private var steppers: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                adjust(-60, "1 min", "minus")
                adjust(60, "1 min", "plus")
            }
            GridRow {
                adjust(-10, "10 sec", "minus")
                adjust(10, "10 sec", "plus")
            }
            GridRow {
                adjust(-1, "1 sec", "minus")
                adjust(1, "1 sec", "plus")
            }
        }
    }

    private func adjust(_ seconds: TimeInterval, _ label: String, _ direction: String) -> some View
    {
        Button {
            observedTime.addTimeInterval(seconds)
        } label: {
            Label {
                Text(label).monospacedDigit()
            } icon: {
                Image(systemName: direction)
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 58)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("\(direction == "minus" ? "Subtract" : "Add") \(label)")
    }

    private var resetButton: some View {
        Button {
            observedTime = computedTime ?? startTime
        } label: {
            Label("Reset to computed", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(.secondary)
        .disabled(delta.map { abs($0) < 0.5 } ?? true)
    }

    // MARK: - Note (the only keyboard field)

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Note (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("e.g. hazy horizon, first limb", text: $note, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Delete (editing only)

    private var deleteButton: some View {
        Button(role: .destructive) {
            onDelete?()
            dismiss()
        } label: {
            Label("Delete Observation", systemImage: "trash")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .padding(.top, 4)
    }
}
