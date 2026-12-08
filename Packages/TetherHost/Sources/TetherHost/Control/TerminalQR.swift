import Foundation
#if canImport(CoreImage)
import CoreImage
import CoreImage.CIFilterBuiltins
#endif

/// A QR code drawn with block characters, for `tetherd pair` in a terminal. A Mac draws it with CoreImage (no
/// qrencode there); elsewhere it comes from `qrencode` when installed. `nil`: no QR, the caller prints the link alone.
public enum TerminalQR {
    public static func render(_ text: String) -> String? {
        #if canImport(CoreImage)
        if let art = coreImage(text) { return art }
        #endif
        return qrencode(text)
    }

    #if canImport(CoreImage)
    /// Two modules per character row (▀ ▄ █). Every row is wrapped in black-on-white colours, so a dark terminal theme
    /// still shows dark modules on a light ground, which is what a camera reads; CoreImage adds a one-module margin and three more make the four-module quiet zone the QR spec asks for.
    static func coreImage(_ text: String) -> String? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage else { return nil }
        let width = Int(image.extent.width), height = Int(image.extent.height)
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        CIContext().render(image, toBitmap: &pixels, rowBytes: width * 4,
                           bounds: image.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let quiet = 3
        let size = width + 2 * quiet, rows = height + 2 * quiet
        // CoreImage's origin is bottom-left: row 0 of the bitmap is the top of the image.
        func dark(_ x: Int, _ y: Int) -> Bool {
            let px = x - quiet, py = y - quiet
            guard px >= 0, px < width, py >= 0, py < height else { return false }
            return pixels[(py * width + px) * 4] < 128
        }
        var lines: [String] = []
        for y in stride(from: 0, to: rows, by: 2) {
            var line = "\u{1B}[30;47m"
            for x in 0..<size {
                switch (dark(x, y), dark(x, y + 1)) {
                case (true, true): line += "█"
                case (true, false): line += "▀"
                case (false, true): line += "▄"
                case (false, false): line += " "
                }
            }
            lines.append(line + "\u{1B}[0m")
        }
        return lines.joined(separator: "\n")
    }
    #endif

    /// `qrencode -t ansiutf8`, when it is installed.
    static func qrencode(_ text: String) -> String? {
        let candidates = ["/usr/bin/qrencode", "/usr/local/bin/qrencode", "/opt/homebrew/bin/qrencode"]
        guard let tool = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = ["-t", "ansiutf8", "-m", "2", text]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
        } catch {
            return nil
        }
    }
}
