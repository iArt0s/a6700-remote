import CoreGraphics
import Foundation
import ImageIO
import SonyRemote
import Vision

/// Reads the camera's menu screen (640 × 480, English) from its image.
struct MenuReader: Sendable {
    enum Failure: Error { case unreadable }

    func warmUp() async {
        let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = context?.makeImage() else { return }
        _ = try? await Task.detached { try Self.texts(in: image) }.value
    }

    func read(_ png: Data) async throws -> MenuScreen {
        try await Task.detached { try Self.screen(from: png) }.value
    }

    private static func texts(in image: CGImage) throws -> [(box: CGRect, text: String)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { result in
            result.topCandidates(1).first.map { (result.boundingBox, $0.string) }
        }
    }

    /// What a click needs to know: whether a menu covers the picture, and
    /// where its orange highlight is.
    static func highlight(in image: CGImage) -> (isMenu: Bool, box: CGRect?) {
        let width = image.width, height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (false, nil) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return (false, nil) }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var opaque = 0
        var orange = [Int](repeating: 0, count: height)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                if pixels[p + 3] > 127 { opaque += 1 }
                if pixels[p] > 150, (20..<90).contains(pixels[p + 1]), pixels[p + 2] < 40 { orange[y] += 1 }
            }
        }
        // The longest run of rows with a good stretch of orange.
        var best = 0..<0, start: Int?
        for y in 0...height {
            if y < height, orange[y] > 40 {
                start = start ?? y
            } else if let first = start {
                if y - first > best.count { best = first..<y }
                start = nil
            }
        }
        let isMenu = opaque > width * height * 4 / 10
        guard best.count >= 20 else { return (isMenu, nil) }
        let columns = (0..<width).filter { x in
            best.count { y in
                let p = (y * width + x) * 4
                return pixels[p] > 150 && (20..<90).contains(pixels[p + 1]) && pixels[p + 2] < 40
            } > best.count / 3
        }
        guard let left = columns.first, let right = columns.last else { return (isMenu, nil) }
        return (isMenu, CGRect(x: left, y: best.lowerBound, width: right - left, height: best.count))
    }

    /// Whether the camera shows the icons down its sides: each is framed by
    /// a thin line with nothing around it, unlike a menu or a list.
    static func showsIcons(in image: CGImage) -> Bool {
        let (width, height) = (640, 480)
        guard image.width == width, image.height == height,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return false }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int) -> UInt8 { pixels[(104 * width + x) * 4 + 3] }
        return alpha(3) > 200 && alpha(0) < 60 && alpha(6) < 60
            && alpha(567) > 200 && alpha(564) < 60 && alpha(570) < 60
    }

    static func screen(from png: Data) throws -> MenuScreen {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure.unreadable }
        let width = image.width, height = image.height
        // Drawn on black: the overlay is transparent where the picture is.
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.unreadable }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let flat = context.makeImage(), let data = context.data else { throw Failure.unreadable }
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // The highlighted row: the only wide orange band.
        func isOrange(_ x: Int, _ y: Int) -> Bool {
            let p = (y * width + x) * 4
            return pixels[p] > 150 && (20..<90).contains(pixels[p + 1]) && pixels[p + 2] < 40
        }
        let band = (0..<height).filter { y in (0..<width).count { isOrange($0, y) } > 180 }

        let texts = try texts(in: flat)
            .map { (x: $0.box.minX * Double(width), y: (1 - $0.box.midY) * Double(height), text: $0.text) }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        // The title bar, or a dialog's own title under it. The page number
        // is on the same line, at the right.
        let dialog = texts.first { $0.text.lowercased() == "log shooting" && (35..<62).contains($0.y) && $0.x < 100 }
        guard let title = dialog ?? texts.first(where: { $0.y < 35 && $0.x < 60 }) else {
            return MenuScreen(title: "", rows: [], selected: nil)
        }
        // A dialog shows the dimmed page around itself.
        let columns = dialog == nil ? 0..<Double(width) : 64..<560
        let rows = texts.filter {
            $0.y > title.y + 20 && $0.y < Double(height) - 55 && columns.contains($0.x)
        }
        var selected: Int?
        if let first = band.first, let last = band.last, last - first < 70,
            let left = (0..<width).first(where: { isOrange($0, first + 3) && $0 + 2 < width && isOrange($0 + 2, first + 3) })
        {
            // The label starts inside the band; the value is further right.
            selected = rows.indices
                .filter { (Double(first)...Double(last)).contains(rows[$0].y) && rows[$0].x >= Double(left) - 8 }
                .min { rows[$0].x < rows[$1].x }
        }
        return MenuScreen(title: title.text, rows: rows.map(\.text), selected: selected)
    }
}
