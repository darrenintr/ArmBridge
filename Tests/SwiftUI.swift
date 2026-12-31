import AppKit
import Darwin
import SwiftUI

private func check(_ passed: Bool, _ operation: String) {
    guard passed else {
        print("FAIL: \(operation)")
        exit(EXIT_FAILURE)
    }
}

private struct Swatches: View {
    var alternate: Bool

    var body: some View {
        HStack(spacing: 2) {
            Color(red: 1, green: 0, blue: 0).frame(width: 3, height: 4)
            if alternate {
                Color(red: 0, green: 1, blue: 0).frame(width: 5, height: 4)
            } else {
                Color(red: 0, green: 0, blue: 1).frame(width: 3, height: 4)
            }
        }
    }
}

@MainActor
private func hostingProbe() {
    let hosting = NSHostingView(rootView: Swatches(alternate: false))
    let first = hosting.fittingSize
    check(first == CGSize(width: 8, height: 4), "hosting initial fitting size \(first)")
    hosting.rootView = Swatches(alternate: true)
    hosting.layoutSubtreeIfNeeded()
    let updated = hosting.fittingSize
    check(updated == CGSize(width: 10, height: 4), "hosting updated fitting size \(updated)")
    print("PASS: SwiftUI NSHostingView fitting size 8x4 -> 10x4")
}

@MainActor
private func renderingProbe() {
    let renderer = ImageRenderer(content: Swatches(alternate: false))
    renderer.scale = 1
    guard let image = renderer.cgImage else {
        check(false, "ImageRenderer produced a CGImage")
        return
    }
    check(image.width == 8 && image.height == 4, "ImageRenderer dimensions")

    var pixels = [UInt8](repeating: 0, count: 8 * 4 * 4)
    pixels.withUnsafeMutableBytes { buffer in
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.baseAddress, width: 8, height: 4,
                                      bitsPerComponent: 8, bytesPerRow: 8 * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue) else {
            check(false, "RGBA readback context")
            return
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 4))
    }

    for y in 0..<4 {
        for x in 0..<8 {
            let offset = (y * 8 + x) * 4
            let expected: [UInt8]
            switch x {
            case 0..<3: expected = [255, 0, 0, 255]
            case 5..<8: expected = [0, 0, 255, 255]
            default: expected = [0, 0, 0, 0]
            }
            check(pixels[offset..<(offset + 4)].elementsEqual(expected), "RGBA pixel \(x),\(y)")
        }
    }
    print("PASS: SwiftUI ImageRenderer matched 32 RGBA pixels")
}

@main
private struct SwiftUIProbe {
    @MainActor static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "--host": hostingProbe()
        case "--render": renderingProbe()
        default:
            print("Usage: SwiftUI --host | --render")
            exit(64)
        }
    }
}
