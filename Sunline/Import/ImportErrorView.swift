import SwiftUI
import UIKit

/// An informative, copyable import failure. Shows which stage failed, the specific
/// error, and the locating context, in a selectable block with a one-tap Copy — the
/// raw material for fixing a parser from a screenshot.
struct ImportErrorView: View {
    let failure: ImportFailure
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(failure.stage.rawValue, systemImage: "xmark.octagon.fill")
                        .font(.headline)
                        .foregroundStyle(.red)

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    GroupBox {
                        Text(failure.report)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        UIPasteboard.general.string = failure.report
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy report", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)

                    Text(explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Import failed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// One line under the stage title. A flight transfer is not an OFP-pipeline stage, so it
    /// gets its own phrasing rather than "stopped at the transfer stage".
    private var subtitle: String {
        failure.stage == .transfer
            ? "This saved-flight file couldn’t be imported."
            : "The import stopped at the \(failure.stage.rawValue.lowercased()) stage."
    }

    /// The trailing note. OFP failures are usually fixed from a screenshot without the
    /// document; a transfer failure is almost always a version mismatch the receiver can do
    /// nothing about but understand — so each gets an apt explanation.
    private var explanation: String {
        failure.stage == .transfer
            ? "This is a Sunline flight from another device. It couldn’t be read into this library — most often because it was written by a newer version of the app. The details above say exactly why."
            : "Every OFP but the reference is new territory. The stage and the identifier above are enough to fix the parser without the document in hand."
    }
}
