import Foundation
import AVFoundation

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

    var bitrateLimit: Int {
        switch self {
        case .standard: return 6_000_000
        case .compact720p: return 1_200_000
        case .tiny: return 650_000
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
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: path) {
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
        let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first
        let sourceRate = try? await track?.load(.estimatedDataRate)
        let fraction: Double = preset == .standard ? 0.68 : (preset == .compact720p ? 0.48 : 0.32)
        var ceiling = preset.bitrateLimit
        if preset == .standard, let size = try? await track?.load(.naturalSize) {
            // Avoid spending the 4K budget on a small clip.
            let pixels = size.width * size.height
            if pixels.isFinite, pixels > 0 { ceiling = Int(min(CGFloat(ceiling), max(400_000, pixels * 2))) }
        }
        let target = sourceRate.flatMap { rate -> Int? in
            guard rate.isFinite, rate > 0 else { return nil }
            return Int(min(Double(ceiling), Double(rate) * fraction))
        } ?? ceiling
        let scale = preset.maxHeight.map { short in
            let long = short == 720 ? 1280 : 854
            return "scale=w='min(iw,if(gte(iw,ih),\(long),\(short)))':h='min(ih,if(gte(iw,ih),\(short),\(long)))':force_original_aspect_ratio=decrease:force_divisible_by=2"
        } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
        let base = ["-y", "-i", url.path, "-map", "0:v:0", "-sn", "-vf", scale, "-pix_fmt", "yuv420p"]
        let audio = mute ? ["-an"] : ["-map", "0:a?", "-c:a", "aac", "-b:a", preset == .standard ? "128k" : "96k"]
        let end = audio + ["-movflags", "+faststart", outURL.path]
        let fast = preset == .standard ? ["-c:v", "h264_videotoolbox"] : ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"]
        let bitrate = ["-b:v", String(max(80_000, target))]
        do {
            try await encodeVideo(ffmpeg, base: base, preferred: fast + bitrate, fallback: ["-c:v", "libx264", "-preset", "fast"] + bitrate, end: end, progress: progress)
            try Task.checkCancellation()
            if !mute, CodecTools.bytes(url) > 0, CodecTools.bytes(outURL) >= CodecTools.bytes(url) {
                throw FileProcessError.processFailed("原视频已较小，未生成更大的副本。可尝试更小的档位。")
            }
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
    }

    private static func encodeVideo(_ executable: String, base: [String], preferred: [String],
                                    fallback: [String], end: [String],
                                    progress: @escaping @Sendable (Double) -> Void) async throws {
        do {
            try await runTool(executable: executable, arguments: base + preferred + end, progress: progress)
        } catch FileProcessError.processFailed {
            try Task.checkCancellation()
            try await runTool(executable: executable, arguments: base + fallback + end, progress: progress)
        }
    }

    nonisolated static func convertToMP4(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_converted", ext: "mp4")
        let base = ["-y", "-i", url.path, "-map", "0:v:0", "-map", "0:a?", "-sn"]
        let end = ["-movflags", "+faststart", outURL.path]
        do {
            // Compatible streams can be repackaged without another lossy encode.
            let asset = AVURLAsset(url: url)
            let video = try? await asset.loadTracks(withMediaType: .video).first
            let subtype = try? await video?.load(.formatDescriptions).first?.mediaSubType.rawValue
            if subtype == kCMVideoCodecType_H264 || subtype == kCMVideoCodecType_HEVC {
                var audioCompatible = true
                for audio in try await asset.loadTracks(withMediaType: .audio) {
                    let type = try? await audio.load(.formatDescriptions).first?.mediaSubType.rawValue
                    if type != kAudioFormatMPEG4AAC { audioCompatible = false }
                }
                let audio = audioCompatible ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "160k"]
                let tag = subtype == kCMVideoCodecType_HEVC ? ["-tag:v", "hvc1"] : []
                do {
                    try await runTool(executable: ffmpeg, arguments: base + ["-c:v", "copy"] + tag + audio + end, progress: progress)
                    return outURL
                } catch FileProcessError.processFailed { try Task.checkCancellation() }
            }
            try await encodeVideo(ffmpeg, base: base + ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-pix_fmt", "yuv420p"],
                                  preferred: ["-c:v", "h264_videotoolbox", "-q:v", "65"],
                                  fallback: ["-c:v", "libx264", "-crf", "19", "-preset", "fast"],
                                  end: ["-c:a", "aac", "-b:a", "160k"] + end, progress: progress)
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
    }

    nonisolated static func videoToGIF(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem, ext: "gif")
        let paletteURL = FileProcessorCache.uniqueURL(baseName: ".tmp_palette_\(UUID().uuidString)", ext: "png")
        defer { try? FileManager.default.removeItem(at: paletteURL) }
        let baseFilter = "fps=12,scale='min(640,iw)':-1:flags=lanczos"
        do {
            try await runTool(
                executable: ffmpeg,
                arguments: ["-y", "-i", url.path, "-vf", "\(baseFilter),palettegen=stats_mode=diff", "-update", "1", paletteURL.path],
                progress: { p in progress(p * 0.45) }
            )
            try await runTool(
                executable: ffmpeg,
                arguments: ["-y", "-i", url.path, "-i", paletteURL.path, "-lavfi", "\(baseFilter)[x];[x][1:v]paletteuse=dither=bayer:diff_mode=rectangle", "-loop", "0", outURL.path],
                progress: { p in progress(0.45 + p * 0.55) }
            )
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
    }

    nonisolated static func extractAudio(
        url: URL,
        format: AudioOutputFormat,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let ffmpeg = try requireFFmpeg()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_audio", ext: format.rawValue)
        var args = ["-y", "-i", url.path, "-map", "0:a:0", "-vn"]
        let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first
        let description = try? await track?.load(.formatDescriptions).first
        switch format {
        case .mp3:
            if description?.mediaSubType.rawValue == kAudioFormatMPEGLayer3 {
                args += ["-c:a", "copy"]
            } else {
                args += ["-c:a", "libmp3lame", "-q:a", "2"]
            }
        case .wav:
            let bits = description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mBitsPerChannel } ?? 0
            args += ["-c:a", bits > 24 ? "pcm_s32le" : (bits > 16 ? "pcm_s24le" : "pcm_s16le")]
        }
        do {
            try await runTool(executable: ffmpeg, arguments: args + [outURL.path], progress: progress)
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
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
        try await runTool(executable: ffmpeg, arguments: args, progress: progress)
        return outURL
    }

    nonisolated static func encodeWebP(
        from inputURL: URL,
        to outputURL: URL,
        quality: Double
    ) async throws {
        let q = Int((min(1.0, max(0.05, quality)) * 100).rounded())
        if let cwebp = CodecTools.path("cwebp") {
            try await runTool(executable: cwebp, arguments: ["-quiet", "-mt", "-m", "5", "-sharp_yuv", "-metadata", "icc", "-q", String(q), inputURL.path, "-o", outputURL.path], progress: { _ in })
            return
        }
        let ffmpeg = try requireFFmpeg()
        let args = ["-y", "-i", inputURL.path, "-c:v", "libwebp", "-compression_level", "5", "-quality", "\(q)", outputURL.path]
        try await runTool(executable: ffmpeg, arguments: args, progress: { _ in })
    }

    nonisolated private static func requireFFmpeg() throws -> String {
        guard let path = resolveFFmpegPath() else {
            throw FileProcessError.ffmpegNotFound
        }
        return path
    }

    nonisolated static func runTool(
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
                    let pid = proc.processIdentifier
                    proc.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                        if proc.isRunning && pid > 0 {
                            kill(pid, SIGKILL)
                        }
                    }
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
            var buffer = Data()
            var recentLines: [String] = []

            func processChunk(_ chunk: Data, flushRemainder: Bool) -> Double? {
                lock.lock()
                defer { lock.unlock() }
                buffer.append(chunk)
                var reported: Double?

                while let splitIdx = buffer.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
                    let lineData = buffer[..<splitIdx]
                    buffer.removeSubrange(...splitIdx)
                    if let r = handleLine(String(decoding: lineData, as: UTF8.self)) {
                        reported = r
                    }
                }
                if flushRemainder && !buffer.isEmpty {
                    let tail = String(decoding: buffer, as: UTF8.self)
                    buffer.removeAll()
                    if let r = handleLine(tail) {
                        reported = r
                    }
                }
                return reported
            }

            private func handleLine(_ line: String) -> Double? {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty && !trimmed.hasPrefix("frame=") && !trimmed.hasPrefix("size=") {
                    recentLines.append(trimmed)
                    if recentLines.count > 4 {
                        recentLines.removeFirst(recentLines.count - 4)
                    }
                }
                if duration == nil, let dur = MediaProcessor.parseTimestamp(after: "Duration: ", in: line) {
                    duration = dur
                }
                if let cur = MediaProcessor.parseTimestamp(after: "time=", in: line),
                   let dur = duration, dur > 0 {
                    return min(0.99, max(0.0, cur / dur))
                }
                return nil
            }

            func errorSummary() -> String {
                lock.lock()
                defer { lock.unlock() }
                return recentLines.joined(separator: " | ")
            }
        }

        let box = ProcessBox()
        let toolName = URL(fileURLWithPath: executable).lastPathComponent
        let drainQueue = DispatchQueue(label: "local.chen.mactoolkit.ffmpeg.stderr")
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
                    drainQueue.async {
                        if data.isEmpty {
                            handle.readabilityHandler = nil
                            return
                        }
                        if let reported = state.processChunk(data, flushRemainder: false) {
                            progress(reported)
                        }
                    }
                }

                process.terminationHandler = { proc in
                    readHandle.readabilityHandler = nil
                    drainQueue.async {
                        let remaining = (try? readHandle.readToEnd()) ?? Data()
                        try? readHandle.close()
                        if let reported = state.processChunk(remaining, flushRemainder: true) {
                            progress(reported)
                        }
                        guard box.tryResume() else { return }
                        if box.isCancelled() {
                            continuation.resume(throwing: CancellationError())
                        } else if proc.terminationStatus == 0 {
                            progress(1.0)
                            continuation.resume()
                        } else {
                            let msg = state.errorSummary()
                            continuation.resume(throwing: FileProcessError.processFailed(
                                msg.isEmpty ? "\(toolName) 处理失败（退出码 \(proc.terminationStatus)）" : "\(toolName) 失败：\(msg)"
                            ))
                        }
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
                        continuation.resume(throwing: FileProcessError.processFailed("无法启动 \(toolName)：\(error.localizedDescription)"))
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
