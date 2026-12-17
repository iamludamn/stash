import AppKit
import AVFoundation

@MainActor
final class ScreenRecorder {
    private var process: Process?
    private var stopping = false
    var active: Bool { process != nil }
    var onFinish: ((URL?) -> Void)?

    func start(display: Int, directory: URL) throws {
        guard !active else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("Eaty \(stamp) \(UUID().uuidString.prefix(6)).mov")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-v", "-D\(display)", url.path]
        capture.standardInput = FileHandle.nullDevice
        capture.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                let asset = AVURLAsset(url: url)
                let duration = try? await asset.load(.duration)
                self?.process = nil
                self?.stopping = false
                self?.onFinish?((duration?.seconds ?? 0) > 0 ? url : nil)
            }
        }
        try capture.run()
        process = capture
    }

    func stop() {
        guard let process, !stopping else { return }
        stopping = true
        // SIGINT lets screencapture finalize the movie container.
        if process.isRunning { process.interrupt() }
    }
}
