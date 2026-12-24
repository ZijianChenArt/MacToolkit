import AppKit
import CoreImage
import Darwin
import Foundation
import Network

struct BatchRenameOptions {
    var prefix: String = ""
    var suffix: String = ""
    var findText: String = ""
    var replaceText: String = ""
    var useSequentialNumber: Bool = false
    var startNumber: Int = 1
    var zeroPadDigits: Int = 2
}

enum ArchiveFormat: String, CaseIterable, Identifiable {
    case zip
    case sevenZip
    case tarGz
    case tarXz

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .tarGz: return "TAR.GZ"
        case .tarXz: return "TAR.XZ"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .tarGz: return "tar.gz"
        case .tarXz: return "tar.xz"
        }
    }

    var hint: String {
        switch self {
        case .zip: return "打包为干净的 ZIP（通用兼容）"
        case .sevenZip: return "打包为 7Z（高压缩率）"
        case .tarGz: return "打包为 TAR.GZ（macOS / Linux 常用）"
        case .tarXz: return "打包为 TAR.XZ（极高压缩率）"
        }
    }
}

enum GeneralFileProcessor {
    nonisolated static func cleanZip(urls: [URL]) async throws -> URL {
        try await createArchive(urls: urls, format: .zip)
    }

    nonisolated static func createArchive(urls: [URL], format: ArchiveFormat) async throws -> URL {
        guard !urls.isEmpty else {
            throw FileProcessError.unsupportedInput("没有可打包的文件。")
        }
        let archiveName = urls.count == 1
            ? urls[0].deletingPathExtension().lastPathComponent
            : "打包文件_\(urls.count)项"
        let outURL = FileProcessorCache.uniqueURL(baseName: archiveName, ext: format.fileExtension)

        let fm = FileManager.default
        let stagingDir = FileProcessorCache.processedDirectory
            .appendingPathComponent(".archive_stage_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        var entryNames: [String] = []
        var usedNames = Set<String>()
        for url in urls {
            var name = url.lastPathComponent
            if usedNames.contains(name) {
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                var idx = 2
                repeat {
                    name = ext.isEmpty ? "\(stem)_\(idx)" : "\(stem)_\(idx).\(ext)"
                    idx += 1
                } while usedNames.contains(name)
            }
            usedNames.insert(name)
            let dest = stagingDir.appendingPathComponent(name)
            try fm.copyItem(at: url, to: dest)
            entryNames.append(name)
        }

        let executablePath: String
        let arguments: [String]
        let extraEnv: [String: String]

        switch format {
        case .zip:
            executablePath = "/usr/bin/zip"
            let safeEntries = entryNames.map { "./\($0)" }
            arguments = ["-r", "-X", "-q", outURL.path] + safeEntries + [
                "-x", "*.DS_Store", "*/.DS_Store", "__MACOSX/*", "*/__MACOSX/*"
            ]
            extraEnv = [:]
        case .sevenZip:
            if let sevenZipBin = ["/opt/homebrew/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7zz", "/usr/local/bin/7z"]
                .first(where: { fm.isExecutableFile(atPath: $0) }) {
                executablePath = sevenZipBin
                arguments = ["a", "-t7z", "-xr!.DS_Store", "-xr!__MACOSX", outURL.path] + entryNames
                extraEnv = [:]
            } else {
                executablePath = "/usr/bin/tar"
                arguments = [
                    "--format", "7zip",
                    "--exclude=.DS_Store", "--exclude=._*", "--exclude=__MACOSX",
                    "-cf", outURL.path
                ] + entryNames
                extraEnv = ["COPYFILE_DISABLE": "1"]
            }
        case .tarGz:
            executablePath = "/usr/bin/tar"
            arguments = [
                "--exclude=.DS_Store", "--exclude=._*", "--exclude=__MACOSX",
                "-czf", outURL.path
            ] + entryNames
            extraEnv = ["COPYFILE_DISABLE": "1"]
        case .tarXz:
            executablePath = "/usr/bin/tar"
            arguments = [
                "--exclude=.DS_Store", "--exclude=._*", "--exclude=__MACOSX",
                "-cJf", outURL.path
            ] + entryNames
            extraEnv = ["COPYFILE_DISABLE": "1"]
        }

        final class ArchiveProcessBox: @unchecked Sendable {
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

        let box = ArchiveProcessBox()
        let formatLabel = format.displayName
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if box.isCancelled() || Task.isCancelled {
                    if box.tryResume() {
                        continuation.resume(throwing: CancellationError())
                    }
                    return
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.currentDirectoryURL = stagingDir
                process.arguments = arguments
                if !extraEnv.isEmpty {
                    var env = ProcessInfo.processInfo.environment
                    for (k, v) in extraEnv { env[k] = v }
                    process.environment = env
                }
                let errPipe = Pipe()
                process.standardError = errPipe
                process.standardOutput = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice

                box.lock.lock()
                box.process = process
                box.lock.unlock()

                process.terminationHandler = { proc in
                    guard box.tryResume() else { return }
                    if box.isCancelled() {
                        continuation.resume(throwing: CancellationError())
                    } else if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        continuation.resume(throwing: FileProcessError.processFailed(
                            msg.isEmpty ? "\(formatLabel) 打包失败（退出码 \(proc.terminationStatus)）" : "\(formatLabel) 打包失败：\(msg)"
                        ))
                    }
                }
                do {
                    try process.run()
                    if box.isCancelled() {
                        process.terminate()
                    }
                } catch {
                    if box.tryResume() {
                        continuation.resume(throwing: FileProcessError.processFailed("无法启动压缩工具：\(error.localizedDescription)"))
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
        return outURL
    }

    nonisolated static func batchRename(urls: [URL], options: BatchRenameOptions) async throws -> [URL] {
        guard !urls.isEmpty else {
            throw FileProcessError.unsupportedInput("没有可重命名的文件。")
        }
        let fm = FileManager.default
        let batchFolder = "renamed_\(Int(Date().timeIntervalSince1970))"
        var outputs: [URL] = []

        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let ext = url.pathExtension
            var stem = url.deletingPathExtension().lastPathComponent
            if !options.findText.isEmpty {
                stem = stem.replacingOccurrences(of: options.findText, with: options.replaceText)
            }
            if options.useSequentialNumber {
                let num = options.startNumber + index
                let formatted = String(format: "%0\(max(1, options.zeroPadDigits))d", num)
                stem = "\(options.prefix)\(stem)\(options.suffix)_\(formatted)"
            } else {
                stem = "\(options.prefix)\(stem)\(options.suffix)"
            }
            if stem.isEmpty { stem = "file_\(index + 1)" }
            let outURL = FileProcessorCache.uniqueURL(baseName: stem, ext: ext, subdirectory: batchFolder)
            try fm.copyItem(at: url, to: outURL)
            outputs.append(outURL)
        }
        return outputs
    }
}

@MainActor
final class LANShareServer: ObservableObject {
    static let shared = LANShareServer()
    @Published private(set) var shareURL: String?
    @Published private(set) var fileName: String = ""
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isActive = false

    nonisolated private static let streamChunkSize = 262_144
    private static let qrContext = CIContext(options: [.useSoftwareRenderer: true])

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var servedFileURL: URL?
    private var encodedPathComponent: String = ""
    private let queue = DispatchQueue(label: "local.chen.mactoolkit.lanshare")

    private init() {}

    func start(serving fileURL: URL) {
        stop()
        errorMessage = nil
        guard let ip = Self.localLANIPv4() else {
            errorMessage = "未检测到局域网 Wi-Fi / 以太网 IP 地址，请检查网络连接。"
            return
        }
        do {
            let nwListener = try NWListener(using: .tcp, on: .any)
            self.listener = nwListener
            self.servedFileURL = fileURL
            self.fileName = fileURL.lastPathComponent
            let encodedName = fileURL.lastPathComponent
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "download"
            self.encodedPathComponent = "/" + encodedName
            self.isActive = true

            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.listener === nwListener else { return }
                    switch state {
                    case .ready:
                        if let port = nwListener.port?.rawValue {
                            let urlStr = "http://\(ip):\(port)/\(encodedName)"
                            self.shareURL = urlStr
                            self.qrImage = Self.generateQRCode(for: urlStr)
                        }
                    case .failed(let error):
                        self.errorMessage = "局域网服务启动失败：\(error.localizedDescription)"
                        self.stop()
                    default:
                        break
                    }
                }
            }

            nwListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    guard let self, let fileURL = self.servedFileURL else {
                        conn.cancel()
                        return
                    }
                    let expectedPath = self.encodedPathComponent
                    self.connections.append(conn)
                    self.handleConnection(conn, fileURL: fileURL, expectedPath: expectedPath)
                }
            }

            nwListener.start(queue: queue)
        } catch {
            isActive = false
            errorMessage = "无法创建局域网监听：\(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for conn in connections {
            conn.cancel()
        }
        connections.removeAll()
        servedFileURL = nil
        encodedPathComponent = ""
        shareURL = nil
        qrImage = nil
        isActive = false
    }

    nonisolated static func parseHTTPRequestLine(_ data: Data) -> (method: String, path: String)? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii),
              let firstLine = text.components(separatedBy: "\r\n").first ?? text.components(separatedBy: "\n").first else {
            return nil
        }
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget
        return (method, path)
    }

    nonisolated static func contentDispositionHeader(for fileName: String) -> String {
        let asciiSafe = fileName.unicodeScalars.map { scalar -> String in
            if scalar.value == 0x0D || scalar.value == 0x0A || scalar == "\"" || scalar == "\\" {
                return "_"
            }
            if scalar.isASCII && scalar.value >= 0x20 && scalar.value < 0x7F {
                return String(scalar)
            }
            return "_"
        }.joined()
        let fallback = asciiSafe.isEmpty ? "file" : asciiSafe
        let rfc5987Allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = fileName.addingPercentEncoding(withAllowedCharacters: rfc5987Allowed) ?? "file"
        return "Content-Disposition: attachment; filename=\"\(fallback)\"; filename*=UTF-8''\(encoded)"
    }

    private func handleConnection(_ conn: NWConnection, fileURL: URL, expectedPath: String) {
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            if case .cancelled = state {
                Task { @MainActor [weak self, weak conn] in
                    guard let conn else { return }
                    self?.connections.removeAll { $0 === conn }
                }
            } else if case .failed = state {
                Task { @MainActor [weak self, weak conn] in
                    guard let conn else { return }
                    self?.connections.removeAll { $0 === conn }
                }
            }
        }
        let streamQueue = self.queue
        conn.start(queue: streamQueue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
            if error != nil {
                conn.cancel()
                return
            }
            guard let data, let req = Self.parseHTTPRequestLine(data) else {
                let badRequest = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(badRequest.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            guard req.path == "/" || req.path == expectedPath else {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            guard req.method == "GET" || req.method == "HEAD" else {
                let notAllowed = "HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notAllowed.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
                  let handle = try? FileHandle(forReadingFrom: fileURL) else {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let header = [
                "HTTP/1.1 200 OK",
                "Content-Type: application/octet-stream",
                "Content-Length: \(fileSize)",
                Self.contentDispositionHeader(for: fileURL.lastPathComponent),
                "Connection: close",
                "", ""
            ].joined(separator: "\r\n")

            if req.method == "HEAD" {
                try? handle.close()
                conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }

            conn.send(content: Data(header.utf8), completion: .contentProcessed { sendError in
                if sendError != nil {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                Self.streamNextChunk(conn: conn, handle: handle, queue: streamQueue)
            })
        }
    }

    nonisolated private static func streamNextChunk(conn: NWConnection, handle: FileHandle, queue: DispatchQueue) {
        queue.async {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: streamChunkSize)
            } catch {
                chunk = nil
            }
            guard let data = chunk, !data.isEmpty else {
                try? handle.close()
                conn.cancel()
                return
            }
            conn.send(content: data, completion: .contentProcessed { sendError in
                if sendError != nil {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                streamNextChunk(conn: conn, handle: handle, queue: queue)
            })
        }
    }

    static func generateQRCode(for string: String, dimension: CGFloat = 220) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, dimension / max(1, output.extent.width))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if let cgImage = qrContext.createCGImage(transformed, from: transformed.extent) {
            return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
        }
        let rep = NSCIImageRep(ciImage: transformed)
        let img = NSImage(size: NSSize(width: dimension, height: dimension))
        img.addRepresentation(rep)
        return img
    }

    static func localLANIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let res = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard res == 0 else { continue }
            let ip = String(cString: host)
            guard !ip.hasPrefix("169.254.") else { continue }
            let name = String(cString: current.pointee.ifa_name)
            if name == "en0" { return ip }
            if fallback == nil && name.hasPrefix("en") { fallback = ip }
        }
        return fallback
    }
}
