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

// Alternate a String and a slice with nonzero indices at the same
// constructor. Keep the labels alive after the borrowed storage goes away.
@inline(never)
private func labels(_ value: String) -> (Text, Text) {
    let surrounded = "[" + value + "]"
    return (Text(value), Text(surrounded.dropFirst().dropLast()))
}

@inline(never)
private func checkTextAndStyle(_ string: NSString, _ number: Double) {
    let bridged = string as String
    let next = bridged.index(after: bridged.startIndex)
    check(bridged[bridged.startIndex] == "é" && bridged[next] == "🙂" &&
          bridged[bridged.index(after: next)] == "中", "bridged grapheme boundaries")
    check(number.description == "-1234.25", "two-word floating-point description")
    let weights: [Font.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
    let colors: [Color] = [.primary, .secondary, .red, .green, .blue, .clear, .black, .white,
                           .orange, .pink, .purple, .gray, .yellow, .indigo, .mint, .teal, .cyan, .brown, .accentColor]
    let fonts: [Font] = [.body, .callout, .caption, .caption2, .footnote, .headline, .subheadline,
                         .title, .title2, .title3, .largeTitle]
    check(Set(weights).count == 9 && Set(colors).count == colors.count && Set(fonts).count == fonts.count,
          "unique font weights, colors and text styles")
    let limits: NSHostingSizingOptions = [.minSize, .maxSize]
    check(!limits.contains(.intrinsicContentSize) && limits.union(.intrinsicContentSize) == .standardBounds,
          "indirect hosting sizing options")
    check(Edge.Set.horizontal == [.leading, .trailing] && Edge.Set.vertical == [.top, .bottom] &&
          Edge.Set.all == [.horizontal, .vertical], "edge sets")
}

private final class Owner { var changes = 0 }
// Exercise a real copy-on-write mutation. With a Bool-only observer
// the optimizing compiler can eliminate the storage for an empty class.
@inline(never) private func unique(_ value: inout Owner) -> Bool {
    guard isKnownUniquelyReferenced(&value) else { return false }
    value.changes += 1
    return true
}
@inline(never) private func unique(_ value: inout Owner?) -> Bool {
    guard isKnownUniquelyReferenced(&value) else { return false }
    value!.changes += 1
    return true
}

@inline(never)
private func checkOwnership() {
    var value = Owner()
    var optional: Owner?
    check(unique(&value) && !unique(&optional), "unique and nil references")
    optional = value
    check(!unique(&value) && !unique(&optional), "shared references")
    check(optional === value && value.changes == 1, "shared storage unchanged")
    value = Owner()
    check(unique(&optional) && unique(&value), "distinct references")
    check(optional?.changes == 2 && value.changes == 1, "independent mutations")
    let types: [Any.Type] = [Font.Design.self, NSHostingSizingOptions.self,
                             PinnedScrollableViews.self, ScrollGeometry.self]
    check(Set(types.map(ObjectIdentifier.init)).count == 4, "distinct SwiftUI type metadata")
}

@MainActor
private func hostingProbe() {
    for _ in 0..<3 { checkOwnership() }
    print("PASS: SwiftUI type metadata and nil, shared and unique Swift references")
    for _ in 0..<3 { checkTextAndStyle("e\u{301}🙂中", -1234.25) }
    print("PASS: SwiftUI grapheme boundaries, numeric text, fonts, colors, edges and hosting sizes")
    // Compare the two returned words against independent axial getters.
    // Repeat to exercise the cached call in addition to its first binding.
    for _ in 0..<3 { checkAlignments() }
    print("PASS: SwiftUI alignment getters matched both axes at nine positions")
    for size: CGFloat in [11, 13, 17, 23] {
        checkRow(size)
    }
    print("PASS: SwiftUI font, padding and frame preserve row geometry")
    for value in ["", "abc", String(repeating: "新一行🙂e\u{301}\n", count: 8)] {
        let (whole, slice) = labels(value)
        check(whole == Text(verbatim: value) && slice == whole, "generic Text String and Substring")
    }
    print("PASS: SwiftUI Text retains borrowed String and Substring values")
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
@inline(never)
private func checkRow(_ size: CGFloat) {
    let text = Text(verbatim: "新一行🙂").font(.system(size: size, weight: .semibold))
    let label = NSHostingView(rootView: text)
    let measured = label.fittingSize
    check(measured.width > 0 && measured.height >= size, "font size \(size)")
    let row = NSHostingView(rootView: text.frame(width: size * 10, height: size * 2,
                                                alignment: .bottomTrailing).padding(size))
    check(row.fittingSize == CGSize(width: size * 12, height: size * 4), "padded frame \(size)")
    print("PASS: SwiftUI label size \(size) measured \(measured)")
}

@inline(never)
private func checkAlignments() {
    let options: [Alignment] = [.topLeading, .top, .topTrailing, .leading, .center,
                                .trailing, .bottomLeading, .bottom, .bottomTrailing]
    let horizontal: [HorizontalAlignment] = [.leading, .center, .trailing]
    let vertical: [VerticalAlignment] = [.top, .center, .bottom]
    for (i, a) in options.enumerated() {
        check(a.horizontal == horizontal[i % 3] && a.vertical == vertical[i / 3], "alignment \(i)")
    }
    check(VerticalAlignment.firstTextBaseline != .lastTextBaseline, "baseline alignment")
    check(Axis.Set.horizontal != .vertical, "axis selection")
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
