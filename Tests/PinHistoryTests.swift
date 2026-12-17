import Foundation
import ImageIO

@main @MainActor
struct PinHistoryTests {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("PinRotation", isDirectory: true)
        let imports = root.appendingPathComponent("Pinterest", isDirectory: true)
        let history = PinHistory(folder: folder)
        precondition(history.recent.isEmpty)

        func photo(_ value: Int, in directory: URL) throws -> URL {
            let input = root.appendingPathComponent("input.png")
            let bitmap = CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            bitmap.setFillColor(red: Double(value) / 10, green: 0.3, blue: 0.9, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
            let image = CGImageDestinationCreateWithURL(input as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(image, bitmap.makeImage()!, nil)
            precondition(CGImageDestinationFinalize(image))
            return try PinImage.save(input, in: directory)
        }
        func exists(_ file: URL) -> Bool { files.fileExists(atPath: file.path) }
        let permanent = try photo(1, in: imports)
        let pins = try (1...5).map { i in
            let file = try photo(i, in: folder)
            history.commit(file)
            precondition(history.contains(file))
            return file
        }
        precondition(history.recent == Array(pins.reversed()))
        let pinID = "99999999999999999999"
        precondition(PinOrigin.read(pins[0]) == nil)
        PinOrigin.write(pinID, to: pins[0])
        PinOrigin.write("1/2", to: pins[0])
        precondition(PinOrigin.read(pins[0]) == pinID && PinOrigin.read(permanent) == nil)
        precondition(PinOrigin.read(PinHistory(folder: folder).recent.last!) == pinID)
        history.commit(permanent)
        history.discard(permanent)
        precondition(!history.contains(permanent) && exists(permanent))
        history.commit(pins[0])
        history.discard(pins[0])
        let expected = [pins[0], pins[4], pins[3], pins[2], pins[1]]
        precondition(history.recent == expected && exists(pins[0]))

        // A failed install and an interrupted transfer leave the prior five intact.
        let failed = try photo(6, in: folder)
        history.discard(failed)
        precondition(!exists(failed) && history.recent == expected)
        let interrupted = try photo(7, in: folder)
        let restored = PinHistory(folder: folder)
        precondition(restored.recent == expected && !exists(interrupted))
        let sixth = try photo(8, in: folder)
        restored.commit(sixth)
        precondition(!exists(pins[1]) && exists(permanent))
        let final = [sixth] + Array(expected.prefix(4))
        precondition(PinHistory(folder: folder).recent == final && final.allSatisfy(exists))

        let unrelated = folder.appendingPathComponent("Pinterest · notes.jpg")
        try Data([1]).write(to: unrelated)
        let directory = folder.appendingPathComponent("Pinterest · 123456789012345678901234.jpg")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let link = folder.appendingPathComponent("Pinterest · 012345678901234567890123.png")
        try files.createSymbolicLink(at: link, withDestinationURL: permanent)
        PinOrigin.write(pinID, to: link)
        precondition(PinOrigin.read(permanent) == nil && PinOrigin.read(link) == nil)
        for file in [unrelated, directory, link] {
            restored.commit(file)
            restored.discard(file)
            precondition(!restored.contains(file) && exists(file))
        }
        precondition(PinHistory(folder: folder).recent == final && exists(link) && exists(permanent))
        try files.moveItem(at: folder, to: root.appendingPathComponent("moved"))
        try files.createSymbolicLink(at: folder, withDestinationURL: imports)
        let alias = folder.appendingPathComponent(permanent.lastPathComponent)
        let replaced = PinHistory(folder: folder)
        replaced.commit(alias)
        replaced.discard(alias)
        restored.discard(alias)
        precondition(replaced.recent.isEmpty && !restored.contains(alias) && exists(permanent))
        print("PinHistory passed. Five photos, recency, restart, duplicate, interrupted transfer, permanent imports and symlinks.")
    }
}
