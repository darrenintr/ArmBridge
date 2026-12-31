import Darwin
import Foundation
import SwiftUI

private func check(_ condition: Bool, _ operation: String) {
    guard condition else {
        print("FAIL: \(operation)")
        exit(EXIT_FAILURE)
    }
}

private func foundationProbe() {
    check(Bundle.main.bundleIdentifier == "dev.local.ArmBridge.SwiftProbe", "guest bundle identifier")

    let input = "https://example.test/items?name=green%20tea&count=2"
    let url = URLComponents(string: input)
    check(url?.host == "example.test" && url?.path == "/items", "URL components")
    check(url?.queryItems == [URLQueryItem(name: "name", value: "green tea"),
                              URLQueryItem(name: "count", value: "2")], "decoded URL query")

    let timestamp = "2024-01-02T03:04:05Z"
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = formatter.date(from: timestamp)
    check(date?.timeIntervalSince1970 == 1_704_164_645, "parsed UTC timestamp")
    if let date {
        check(formatter.string(from: date) == timestamp, "formatted UTC timestamp")
    }
    print("PASS: Foundation bundle, URL query and UTC date")
    fflush(nil)
}

private func swiftUIProbe() {
    let proposal = ProposedViewSize(width: 320, height: nil)
    let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 240, height: 180))
    check(size == CGSize(width: 320, height: 180), "SwiftUI proposed layout size")

    let selection = Binding<Int>.constant(7)
    check(selection.wrappedValue == 7, "SwiftUI binding read")

    let tint = Color(.sRGBLinear, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5)
    let resolved = tint.resolve(in: EnvironmentValues())
    check(resolved.linearRed == 0.25 && resolved.linearGreen == 0.5 &&
          resolved.linearBlue == 0.75 && resolved.opacity == 0.5, "SwiftUI color resolution")
    print("PASS: SwiftUI layout, binding and color")
}

guard CommandLine.arguments == [CommandLine.arguments[0], "--probe"] else {
    print("Usage: Swift Probe --probe")
    exit(64)
}
foundationProbe()
swiftUIProbe()
