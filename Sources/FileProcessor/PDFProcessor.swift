import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PDFProcessor {
    private static let maxRenderedSide = 8192
    private static let maxRenderedPixels: Int64 = 32_000_000

    nonisolated static func mergePDFs(urls: [URL]) async throws -> URL {
        let merged = PDFDocument()
        for url in urls {
            try Task.checkCancellation()
            guard let doc = PDFDocument(url: url) else {
                throw FileProcessError.pdfFailed("无法读取 \(url.lastPathComponent)")
            }
            guard !doc.isLocked else {
                throw FileProcessError.pdfFailed("\(url.lastPathComponent) 已加密，无法合并。")
            }
            for idx in 0..<doc.pageCount {
                try Task.checkCancellation()
                if let page = doc.page(at: idx) {
                    merged.insert(page, at: merged.pageCount)
                }
            }
        }
        guard merged.pageCount > 0 else {
            throw FileProcessError.pdfFailed("没有可合并的 PDF 页面。")
        }
        let outURL = FileProcessorCache.uniqueURL(baseName: "合并文档_\(urls.count)份", ext: "pdf")
        guard merged.write(to: outURL) else {
            try? FileManager.default.removeItem(at: outURL)
            throw FileProcessError.pdfFailed("保存合并 PDF 失败。")
        }
        return outURL
    }

    nonisolated static func splitPDFToImages(url: URL, scale: CGFloat = 2.0) async throws -> [URL] {
        let pages = try splitPDFToImagesSync(url: url, scale: scale)
        do {
            for page in pages {
                try Task.checkCancellation()
                try await CodecTools.optimize(page, format: .png)
            }
            return pages
        } catch {
            for page in pages { try? FileManager.default.removeItem(at: page) }
            throw error
        }
    }

    nonisolated static func splitPDFToImagesSync(url: URL, scale: CGFloat = 2.0, outputDirectory: URL? = nil) throws -> [URL] {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            throw FileProcessError.pdfFailed("无法打开 \(url.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw FileProcessError.pdfFailed("\(url.lastPathComponent) 已加密，无法导出图片。")
        }
        let stem = url.deletingPathExtension().lastPathComponent
        let shortToken = UUID().uuidString.prefix(6)
        let batchFolder = "\(FileProcessorCache.sanitizeBaseName(stem))_pages_\(Int(Date().timeIntervalSince1970))_\(shortToken)"
        let padDigits = max(2, String(doc.pageCount).count)
        var outputs: [URL] = []

        do {
            for idx in 0..<doc.pageCount {
                try Task.checkCancellation()
                let outURL = try autoreleasepool { () -> URL in
                    guard let page = doc.page(at: idx) else {
                        throw FileProcessError.pdfFailed("无法读取第 \(idx + 1) 页。")
                    }
                    let rawBounds = page.bounds(for: .cropBox)
                    let rotated = (page.rotation % 180) != 0
                    let pageW = max(1, rotated ? rawBounds.height : rawBounds.width)
                    let pageH = max(1, rotated ? rawBounds.width : rawBounds.height)

                    var effectiveScale = scale
                    let maxSideScale = CGFloat(maxRenderedSide) / max(pageW, pageH)
                    if effectiveScale > maxSideScale { effectiveScale = maxSideScale }
                    let maxPixelScale = sqrt(CGFloat(maxRenderedPixels) / (pageW * pageH))
                    if effectiveScale > maxPixelScale { effectiveScale = maxPixelScale }
                    effectiveScale = max(0.1, effectiveScale)

                    let pixelW = max(1, Int((pageW * effectiveScale).rounded()))
                    let pixelH = max(1, Int((pageH * effectiveScale).rounded()))
                    let colorSpace = CGColorSpaceCreateDeviceRGB()
                    guard let ctx = CGContext(
                        data: nil,
                        width: pixelW,
                        height: pixelH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) else {
                        throw FileProcessError.pdfFailed("第 \(idx + 1) 页渲染上下文创建失败。")
                    }
                    ctx.setFillColor(NSColor.white.cgColor)
                    ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
                    ctx.saveGState()
                    ctx.scaleBy(x: effectiveScale, y: effectiveScale)
                    page.draw(with: .cropBox, to: ctx)
                    ctx.restoreGState()

                    guard let image = ctx.makeImage() else {
                        throw FileProcessError.pdfFailed("第 \(idx + 1) 页图像生成失败。")
                    }
                    let pageNum = String(format: "%0\(padDigits)d", idx + 1)
                    let destURL: URL
                    if let outputDirectory {
                        let base = "\(FileProcessorCache.sanitizeBaseName(stem))_p\(pageNum)"
                        var candidate = outputDirectory.appendingPathComponent("\(base).png")
                        var counter = 1
                        while FileManager.default.fileExists(atPath: candidate.path) {
                            candidate = outputDirectory.appendingPathComponent("\(base)_\(counter).png")
                            counter += 1
                        }
                        destURL = candidate
                    } else {
                        destURL = FileProcessorCache.uniqueURL(
                            baseName: "\(stem)_p\(pageNum)",
                            ext: "png",
                            subdirectory: batchFolder
                        )
                    }
                    guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                        throw FileProcessError.pdfFailed("无法创建输出文件 \(destURL.lastPathComponent)")
                    }
                    CGImageDestinationAddImage(dest, image, nil)
                    guard CGImageDestinationFinalize(dest) else {
                        throw FileProcessError.pdfFailed("写入第 \(idx + 1) 页失败。")
                    }
                    return destURL
                }
                outputs.append(outURL)
            }
            return outputs
        } catch {
            for out in outputs { try? FileManager.default.removeItem(at: out) }
            throw error
        }
    }
}
