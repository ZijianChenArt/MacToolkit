import Foundation

enum AudioOutputFormat: String, CaseIterable, Identifiable {
    case mp3
    case wav
    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
}

enum VideoFormatTarget: String, CaseIterable, Identifiable {
    case mp4
    case gif
    case mp3
    case wav

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
}

enum VideoCompressPreset: String, CaseIterable, Identifiable {
    case standard
    case compact720p
    case tiny

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "标准"
        case .compact720p: return "紧凑 720p"
        case .tiny: return "极小"
        }
    }

    var videoBitrate: String {
        switch self {
        case .standard: return "2500k"
        case .compact720p: return "1400k"
        case .tiny: return "800k"
        }
    }

    var maxHeight: Int? {
        switch self {
        case .standard: return nil
        case .compact720p: return 720
        case .tiny: return 480
        }
    }
}

enum MediaProcessor {
    static let customFFmpegKey = "fileProcessor.ffmpegPath"

    static var customFFmpegPath: String {
        get { UserDefaults.standard.string(forKey: customFFmpegKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: customFFmpegKey) }
    }

    static func resolveFFmpegPath() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        let custom = customFFmpegPath
        if !custom.isEmpty {
            candidates.append(custom)
        }
        if let bundleRes = Bundle.main.resourceURL?.appendingPathComponent("ffmpeg").path {
            candidates.append(bundleRes)
        }
        if let bundleExec = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("ffmpeg").path {
            candidates.append(bundleExec)
        }
        candidates.append("/opt/homebrew/bin/ffmpeg")
        candidates.append("/usr/local/bin/ffmpeg")

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    nonisolated static func compressVideo(
        url: URL,
        preset: VideoCompressPreset = .standard,
        mute: Bool = false,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_compressed", ext: "mp4")
        var args = [
            "-y", "-i", url.path,
            "-c:v", "h264_videotoolbox",
            "-b:v", preset.videoBitrate,
            "-pix_fmt", "yuv420p"
        ]
        if let maxH = preset.maxHeight {
            args += ["-vf", "scale=-2:'min(\(maxH),ih)'"]
        }
        if mute {
            args += ["-an"]
        } else {
            args += ["-c:a", "aac", "-b:a", "128k"]
        }
        args += ["-movflags", "+faststart", outURL.path]
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func convertToMP4(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_converted", ext: "mp4")
        let args = [
            "-y", "-i", url.path,
            "-c:v", "h264_videotoolbox",
            "-b:v", "4000k",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "160k",
            "-movflags", "+faststart",
            outURL.path
        ]
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func videoToGIF(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem, ext: "gif")
        let filter = "fps=12,scale='min(640,iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer"
        let args = [
            "-y", "-i", url.path,
            "-vf", filter,
            "-loop", "0",
            outURL.path
        ]
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func extractAudio(
        url: URL,
        format: AudioOutputFormat,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_audio", ext: format.rawValue)
        var args = ["-y", "-i", url.path, "-vn"]
        switch format {
        case .mp3:
            args += ["-c:a", "libmp3lame", "-q:a", "2", outURL.path]
        case .wav:
            args += ["-c:a", "pcm_s16le", outURL.path]
        }
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func muteVideo(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_muted", ext: ext)
        let args = [
            "-y", "-i", url.path,
            "-c:v", "copy",
            "-an",
            outURL.path
        ]
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func encodeWebP(
        from inputURL: URL,
        to outputURL: URL,
        quality: Double
    ) async throws {
        let ffmpeg = try requireFFmpeg()
        let q = Int((min(1.0, max(0.05, quality)) * 100).rounded())
        let args = ["-y", "-i", inputURL.path, "-c:v", "libwebp", "-quality", "\(q)", outputURL.path]
        try await runFFmpeg(executable: ffmpeg, arguments: args, progress: { _ in })
    }

    nonisolated private static func requireFFmpeg() throws -> String {
        guard let path = resolveFFmpegPath() else {
            throw FileProcessError.ffmpegNotFound
        }
        return path
    }

    nonisolated private static func runFFmpeg(
        executable: String,
        arguments: [String],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        final class ProcessBox: @unchecked Sendable {
            let lock = NSLock()
            var process: Process?
            var cancelled = false
            var resumed = false

            func tryResume() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if resumed { return false }
                resumed = true
                return true
            }

            func cancel() {
                lock.lock()
                cancelled = true
                let proc = process
                lock.unlock()
                if let proc, proc.isRunning {
                    proc.terminate()
                }
            }

            func isCancelled() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return cancelled
            }
        }

        final class ParseState: @unchecked Sendable {
            let lock = NSLock()
            var duration: Double?
            var buffer = ""
            var lastErrorLine = ""

            func processChunk(_ chunk: String, flushRemainder: Bool) -> Double? {
                lock.lock()
                defer { lock.unlock() }
                buffer += chunk
                let lines = buffer.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                let complete: [String]
                if flushRemainder {
                    complete = lines
                    buffer = ""
                } else {
                    complete = Array(lines.dropLast())
                    buffer = lines.last ?? ""
                }
                var reported: Double?
                for line in complete {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { lastErrorLine = trimmed }
                    if duration == nil, let dur = MediaProcessor.parseTimestamp(after: "Duration: ", in: line) {
                        duration = dur
                    }
                    if let cur = MediaProcessor.parseTimestamp(after: "time=", in: line),
                       let dur = duration, dur > 0 {
                        reported = min(0.99, max(0.0, cur / dur))
                    }
                }
                return reported
            }

            func errorLine() -> String {
                lock.lock()
                defer { lock.unlock() }
                return lastErrorLine
            }
        }

        let box = ProcessBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if box.isCancelled() || Task.isCancelled {
                    if box.tryResume() {
                        continuation.resume(throwing: CancellationError())
                    }
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let stderrPipe = Pipe()
                process.standardError = stderrPipe
                process.standardOutput = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice

                box.lock.lock()
                box.process = process
                box.lock.unlock()

                let state = ParseState()
                let readHandle = stderrPipe.fileHandleForReading

                readHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    guard let chunk = String(data: data, encoding: .utf8) else { return }
                    if let reported = state.processChunk(chunk, flushRemainder: false) {
                        progress(reported)
                    }
                }

                process.terminationHandler = { proc in
                    readHandle.readabilityHandler = nil
                    let remaining = readHandle.readDataToEndOfFile()
                    let tail = String(data: remaining, encoding: .utf8) ?? ""
                    if let reported = state.processChunk(tail, flushRemainder: true) {
                        progress(reported)
                    }
                    guard box.tryResume() else { return }
                    if box.isCancelled() {
                        continuation.resume(throwing: CancellationError())
                    } else if proc.terminationStatus == 0 {
                        progress(1.0)
                        continuation.resume()
                    } else {
                        let msg = state.errorLine()
                        continuation.resume(throwing: FileProcessError.processFailed(
                            msg.isEmpty ? "ffmpeg 处理失败（退出码 \(proc.terminationStatus)）" : "ffmpeg 失败：\(msg)"
                        ))
                    }
                }

                do {
                    try process.run()
                    if box.isCancelled() {
                        process.terminate()
                    }
                } catch {
                    readHandle.readabilityHandler = nil
                    if box.tryResume() {
                        continuation.resume(throwing: FileProcessError.processFailed("无法启动 ffmpeg：\(error.localizedDescription)"))
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    nonisolated static func parseTimestamp(after prefix: String, in line: String) -> Double? {
        guard let range = line.range(of: prefix) else { return nil }
        let rest = line[range.upperBound...]
        let token = rest.prefix { $0.isNumber || $0 == ":" || $0 == "." }
        let parts = token.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}
