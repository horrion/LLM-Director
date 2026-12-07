import Foundation
import Observation

/// Downloads Hugging Face files straight into the standard HF cache layout
/// (`hub/models--org--name/{blobs,snapshots,refs}`), so mlx-lm, mlx-vlm, vLLM, `hf` and
/// llama.cpp all see the same files without duplicates.
@Observable
final class DownloadJob: Identifiable {
    enum State: Equatable { case queued, downloading, completed, failed(String), cancelled }

    let id = UUID()
    let repoID: String
    let revision: String
    let variant: RemoteVariant
    var state: State = .queued
    var fileIndex = 0
    var completedBytes: Int64 = 0
    var currentFileBytes: Int64 = 0
    var startedAt: Date?
    @ObservationIgnored var task: URLSessionDownloadTask?

    init(repoID: String, revision: String, variant: RemoteVariant) {
        self.repoID = repoID
        self.revision = revision
        self.variant = variant
    }

    var totalBytes: Int64 { max(variant.size, 1) }
    var receivedBytes: Int64 { completedBytes + currentFileBytes }
    var fraction: Double { min(1, Double(receivedBytes) / Double(totalBytes)) }
    var currentFile: String? { fileIndex < variant.files.count ? variant.files[fileIndex].path : nil }
    var isActive: Bool { state == .queued || state == .downloading }

    var bytesPerSecond: Double? {
        guard let startedAt, state == .downloading else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        return elapsed > 1 ? Double(receivedBytes) / elapsed : nil
    }
}

@Observable
final class DownloadManager {
    var jobs: [DownloadJob] = []
    /// Called when a job finishes so the library can rescan.
    @ObservationIgnored var onJobCompleted: (() -> Void)?

    @ObservationIgnored private let delegate = DownloadDelegate()
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 60 * 60 * 48
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()
    private let maxConcurrent = 2

    var activeCount: Int { jobs.filter { $0.state == .downloading }.count }

    func enqueue(repoID: String, revision: String, variant: RemoteVariant) {
        if jobs.contains(where: { $0.repoID == repoID && $0.variant.id == variant.id && $0.isActive }) { return }
        jobs.insert(DownloadJob(repoID: repoID, revision: revision, variant: variant), at: 0)
        pump()
    }

    func cancel(_ job: DownloadJob) {
        job.task?.cancel()
        job.task = nil
        job.state = .cancelled
        pump()
    }

    func retry(_ job: DownloadJob) {
        job.state = .queued
        job.currentFileBytes = 0
        pump()
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
    }

    /// Whether every file of a variant is already present in the HF cache.
    static func isInstalled(repoID: String, revision: String?, variant: RemoteVariant) -> Bool {
        let repoDir = repoDirectory(repoID)
        return variant.files.allSatisfy { file in
            let blob = repoDir.appendingPathComponent("blobs/\(file.etag)")
            return FileManager.default.fileExists(atPath: blob.path)
        }
    }

    static func repoDirectory(_ repoID: String) -> URL {
        ModelScanner.huggingFaceHub.appendingPathComponent("models--" + repoID.replacingOccurrences(of: "/", with: "--"))
    }

    // MARK: Scheduling

    private func pump() {
        while activeCount < maxConcurrent, let next = jobs.last(where: { $0.state == .queued }) {
            next.state = .downloading
            if next.startedAt == nil { next.startedAt = Date() }
            startCurrentFile(of: next)
        }
    }

    private func startCurrentFile(of job: DownloadJob) {
        guard job.state == .downloading else { return }
        guard job.fileIndex < job.variant.files.count else {
            finish(job)
            return
        }
        let file = job.variant.files[job.fileIndex]
        let repoDir = Self.repoDirectory(job.repoID)
        let blob = repoDir.appendingPathComponent("blobs/\(file.etag)")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            job.state = .failed(error.localizedDescription); pump(); return
        }
        if fm.fileExists(atPath: blob.path) {
            linkSnapshot(job: job, file: file, blob: blob)
            advance(job, by: file.size)
            return
        }
        let url = HuggingFaceClient.resolveURL(repoID: job.repoID, revision: job.revision, path: file.path)
        let task = session.downloadTask(with: HuggingFaceClient.request(url))
        delegate.register(task: task, destination: blob,
            progress: { written in
                Task { @MainActor in job.currentFileBytes = written }
            },
            completion: { result in
                Task { @MainActor in
                    guard job.state == .downloading else { return }
                    switch result {
                    case .success:
                        self.linkSnapshot(job: job, file: file, blob: blob)
                        self.advance(job, by: file.size)
                    case .failure(let error):
                        job.state = .failed("\(file.path): \(error.localizedDescription)")
                        job.task = nil
                        self.pump()
                    }
                }
            })
        job.task = task
        job.currentFileBytes = 0
        task.resume()
    }

    private func advance(_ job: DownloadJob, by bytes: Int64) {
        job.completedBytes += bytes
        job.currentFileBytes = 0
        job.fileIndex += 1
        startCurrentFile(of: job)
    }

    private func finish(_ job: DownloadJob) {
        let refs = Self.repoDirectory(job.repoID).appendingPathComponent("refs")
        try? FileManager.default.createDirectory(at: refs, withIntermediateDirectories: true)
        try? job.revision.write(to: refs.appendingPathComponent("main"), atomically: true, encoding: .utf8)
        job.state = .completed
        job.task = nil
        onJobCompleted?()
        pump()
    }

    /// Creates `snapshots/<rev>/<path>` → `../../blobs/<etag>` like huggingface_hub does.
    private func linkSnapshot(job: DownloadJob, file: RemoteFile, blob: URL) {
        let fm = FileManager.default
        let snapshot = Self.repoDirectory(job.repoID).appendingPathComponent("snapshots/\(job.revision)")
        let link = snapshot.appendingPathComponent(file.path)
        try? fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let depth = file.path.split(separator: "/").count - 1
        let relative = String(repeating: "../", count: depth + 2) + "blobs/\(file.etag)"
        try? fm.removeItem(at: link)
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: relative)
    }
}

/// URLSession delegate that reports progress and moves finished files to their blob path.
nonisolated final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Entry {
        var destination: URL
        var progress: @Sendable (Int64) -> Void
        var completion: @Sendable (Result<Void, Error>) -> Void
        var moved = false
        var error: Error?
    }
    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    func register(task: URLSessionTask, destination: URL,
                  progress: @escaping @Sendable (Int64) -> Void,
                  completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        lock.lock(); defer { lock.unlock() }
        entries[task.taskIdentifier] = Entry(destination: destination, progress: progress, completion: completion)
    }

    private func entry(_ id: Int) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[id]
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        entry(downloadTask.taskIdentifier)?.progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock(); defer { lock.unlock() }
        guard var e = entries[downloadTask.taskIdentifier] else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let hint = (http.statusCode == 401 || http.statusCode == 403)
                ? " — this repo may be gated; accept its license on huggingface.co and add a token in Settings." : ""
            e.error = HFError(message: "HTTP \(http.statusCode)\(hint)")
        } else {
            do {
                let partial = e.destination.appendingPathExtension("incomplete")
                try? FileManager.default.removeItem(at: partial)
                try FileManager.default.moveItem(at: location, to: partial)
                try FileManager.default.moveItem(at: partial, to: e.destination)
                e.moved = true
            } catch {
                e.error = error
            }
        }
        entries[downloadTask.taskIdentifier] = e
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let e = entries.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let e else { return }
        if let error = error ?? e.error {
            e.completion(.failure(error))
        } else if e.moved {
            e.completion(.success(()))
        } else {
            e.completion(.failure(HFError(message: "Download finished without data.")))
        }
    }
}
