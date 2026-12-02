import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The pairing QR code (DESIGN.md, pairing code panel): black modules on white, whatever the appearance, with a
/// quiet zone of 4 modules. The text is the `tether://pair` URI, which holds the one-time code: never log it.
public enum PairingQRCode {
    /// Quiet zone around the symbol, in modules (ISO/IEC 18004 minimum).
    public static let quietZone = 4

    /// The symbol's modules, row by row (`true` is dark), without any margin; `nil` if CoreImage cannot encode.
    public static func modules(for text: String) -> [[Bool]]? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, width == height else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        context.render(output, toBitmap: &pixels, rowBytes: width, bounds: extent, format: .L8,
                       colorSpace: CGColorSpace(name: CGColorSpace.linearGray))
        // CoreImage adds its own light margin; keep the dark bounding box only (the finder patterns sit on its
        // corners, so the box is exactly the symbol).
        var rows: [[Bool]] = (0..<height).map { y in (0..<width).map { x in pixels[y * width + x] < 128 } }
        guard let top = rows.firstIndex(where: { $0.contains(true) }),
              let bottom = rows.lastIndex(where: { $0.contains(true) }),
              let left = (0..<width).first(where: { x in rows.contains { $0[x] } }),
              let right = (0..<width).last(where: { x in rows.contains { $0[x] } }) else { return nil }
        rows = rows[top...bottom].map { Array($0[left...right]) }
        return rows
    }

    /// A grey-scale image of the code, `moduleSize` points per module, quiet zone included.
    public static func image(for text: String, moduleSize: Int = 8) -> CGImage? {
        guard let modules = modules(for: text), moduleSize > 0 else { return nil }
        let count = modules.count + 2 * quietZone
        let side = count * moduleSize
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(gray: 0, alpha: 1)
        for (row, line) in modules.enumerated() {
            for (column, dark) in line.enumerated() where dark {
                // Core Graphics has its origin at the bottom left.
                let x = (column + quietZone) * moduleSize
                let y = side - (row + quietZone + 1) * moduleSize
                context.fill(CGRect(x: x, y: y, width: moduleSize, height: moduleSize))
            }
        }
        return context.makeImage()
    }
}
