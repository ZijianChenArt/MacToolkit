import Darwin
import Foundation

enum CodecTools {
    static func path(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var webPAvailable: Bool {
        path("cwebp") != nil || MediaProcessor.resolveFFmpegPath() != nil
    }

    static func bytes(_ url: URL) -> Int {
        // Atomic replacement can leave cached URL resource values pointing to the old size.
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    // Optional lossless pass. Keep the original encoder's output on failure or no gain.
    static func optimize(_ url: URL, format: ImageOutputFormat) async throws {
        let tool: String
        let args: [String]
        let candidate = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(format.rawValue)")
        switch format {
        case .png:
            tool = "oxipng"
            args = ["-o", "2", "--threads", "2", "--out", candidate.path, url.path]
        case .jpeg:
            tool = "jpegtran"
            args = ["-copy", "all", "-optimize", "-progressive", "-outfile", candidate.path, url.path]
        default: return
        }
        guard let executable = path(tool) else { return }
        defer { try? FileManager.default.removeItem(at: candidate) }
        do {
            try await MediaProcessor.runTool(executable: executable, arguments: args, progress: { _ in })
            try Task.checkCancellation()
            let size = bytes(candidate)
            if size > 0, size < bytes(url) {
                _ = rename(candidate.path, url.path)
            }
        } catch {
            try Task.checkCancellation()
        }
    }
}
