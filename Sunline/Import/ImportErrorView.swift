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

                    Text("The import stopped at the \(failure.stage.rawValue.lowercased()) stage.")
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

                    Text(
                        "Every OFP but the reference is new territory. The stage and the identifier above are enough to fix the parser without the document in hand."
                    )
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
}
