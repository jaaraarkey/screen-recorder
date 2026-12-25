import SwiftUI

/// Progress of the export, and what came out of it.
struct ExportView: View {
    @EnvironmentObject private var editor: EditorModel

    var body: some View {
        VStack(spacing: 16) {
            switch editor.export {
            case .running(let progress):
                Text("Exporting your video").font(.headline)
                ProgressView(value: progress)
                    .accessibilityLabel("Export progress")
                Text(progress < 1 ? progress.formatted(.percent.precision(.fractionLength(0))) : "Finishing…")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) { editor.cancelExport() }
                    .keyboardShortcut(.cancelAction)
            case .done(let file, let size):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.green)
                Text("Your video is ready").font(.headline)
                Text("\(file.lastPathComponent), \(size.formatted(.byteCount(style: .file)))")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Show in Finder") { editor.showExportedFile() }
                    Button("Done") { editor.closeExport() }
                        .keyboardShortcut(.defaultAction)
                }
            case .failed(let text):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)
                Text("The video was not exported").font(.headline)
                Text(text)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("OK") { editor.closeExport() }
                    .keyboardShortcut(.defaultAction)
            case nil:
                EmptyView()
            }
        }
        .padding(24)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}
