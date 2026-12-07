import SwiftUI

struct DownloadsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        List {
            ForEach(state.downloads.jobs) { job in
                DownloadRow(job: job)
            }
        }
        .overlay {
            if state.downloads.jobs.isEmpty {
                EmptyStateView(title: "No downloads", symbol: "arrow.down.circle",
                               message: "Downloads from Discover go into the Hugging Face cache (\(ModelScanner.huggingFaceHub.path)) so every engine can use them.")
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            Button("Clear Finished") { state.downloads.clearFinished() }
                .disabled(!state.downloads.jobs.contains { !$0.isActive })
        }
    }
}

struct DownloadRow: View {
    @Environment(AppState.self) private var state
    var job: DownloadJob

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(job.repoID).font(.body.weight(.medium))
                Pill(text: job.variant.label, color: .accentColor)
                Spacer()
                switch job.state {
                case .queued: Text("Queued").foregroundStyle(.secondary)
                case .downloading:
                    Button("Cancel") { state.downloads.cancel(job) }
                case .completed:
                    Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed:
                    Button("Retry") { state.downloads.retry(job) }
                case .cancelled:
                    Button("Resume") { state.downloads.retry(job) }
                }
            }
            ProgressView(value: job.fraction)
            HStack {
                Text("\(Format.bytes(job.receivedBytes)) of \(Format.bytes(job.totalBytes))")
                if let speed = job.bytesPerSecond { Text("· \(Format.bytes(Int64(speed)))/s") }
                if let f = job.currentFile, job.state == .downloading {
                    Text("· file \(job.fileIndex + 1)/\(job.variant.files.count): \(f)").lineLimit(1).truncationMode(.middle)
                }
                Spacer()
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if case .failed(let msg) = job.state {
                Text(msg).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }
}
