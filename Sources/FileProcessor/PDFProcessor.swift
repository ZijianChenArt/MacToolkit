import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PDFProcessor {
    nonisolated static func mergePDFs(urls: [URL]) async throws -> URL {
        let merged = PDFDocument()
        for url in urls {
            try Task.checkCancellation()
            guard let doc = PDFDocument(url: url) else {
                throw FileProcessError.pdfFailed("无法读取 \(url.lastPathComponent)")
            }
            for idx in 0..<doc.pageCount {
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
            throw FileProcessError.pdfFailed("保存合并 PDF 失败。")
        }
        return outURL
    }

    nonisolated static func splitPDFToImages(url: URL, scale: CGFloat = 2.0) async throws -> [URL] {
        try splitPDFToImagesSync(url: url, scale: scale)
    }

    nonisolated static func splitPDFToImagesSync(url: URL, scale: CGFloat = 2.0, outputDirectory: URL? = nil) throws -> [URL] {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            throw FileProcessError.pdfFailed("无法打开 \(url.lastPathComponent)")
        }
        let stem = url.deletingPathExtension().lastPathComponent
        let batchFolder = "\(FileProcessorCache.sanitizeBaseName(stem))_pages_\(Int(Date().timeIntervalSince1970))"
        var outputs: [URL] = []

        for idx in 0..<doc.pageCount {
            try Task.checkCancellation()
            let outURL = try autoreleasepool { () -> URL in
                guard let page = doc.page(at: idx) else {
                    throw FileProcessError.pdfFailed("无法读取第 \(idx + 1) 页。")
                }
                let rawBounds = page.bounds(for: .cropBox)
                let rotated = (page.rotation % 180) != 0
                let pageW = rotated ? rawBounds.height : rawBounds.width
                let pageH = rotated ? rawBounds.width : rawBounds.height
                let pixelW = max(1, Int((pageW * scale).rounded()))
                let pixelH = max(1, Int((pageH * scale).rounded()))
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
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: ctx)
                ctx.restoreGState()

                guard let image = ctx.makeImage() else {
                    throw FileProcessError.pdfFailed("第 \(idx + 1) 页图像生成失败。")
                }
                let pageNum = String(format: "%02d", idx + 1)
                let destURL: URL
                if let outputDirectory {
                    destURL = outputDirectory.appendingPathComponent("\(FileProcessorCache.sanitizeBaseName(stem))_p\(pageNum).png")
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
    }
}
