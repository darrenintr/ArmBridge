import AppKit
import Darwin
import SwiftUI

private let warmup = 24

private func require(_ condition: Bool, _ message: @autoclosure () -> String) {
    guard condition else {
        print("FAIL: \(message())")
        exit(EXIT_FAILURE)
    }
}

private func now() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
}

private func report(_ workload: String, times: [UInt64], verification: UInt64) {
    let sorted = times.sorted()
    func percentile(_ percent: Int) -> String {
        let rank = (sorted.count * percent + 99) / 100
        return String(format: "%.3f", Double(sorted[rank - 1]) / 1000)
    }
    let stalls60Hz = sorted.filter { $0 >= 16_666_667 }.count
    let stalls30Hz = sorted.filter { $0 >= 33_333_333 }.count
    print("PASS: \(workload) samples=\(times.count) verification=\(verification) " +
          "p50_us=\(percentile(50)) p95_us=\(percentile(95)) p99_us=\(percentile(99)) " +
          "max_us=\(percentile(100)) stalls_16_67ms=\(stalls60Hz) stalls_33_33ms=\(stalls30Hz)")
}

private struct Conversation: Identifiable {
    let id: Int
    let title: String
    let preview: String

    var height: CGFloat { CGFloat(29 + id % 4) }
}

private struct ConversationList: View {
    let conversations: ArraySlice<Conversation>

    var body: some View {
        VStack(spacing: 0) {
            ForEach(conversations) { conversation in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(conversation.title).font(.system(size: 12, weight: .semibold))
                        Text(conversation.preview).font(.system(size: 10)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Circle().fill(.blue).frame(width: 6, height: 6)
                        .opacity(conversation.id % 3 == 0 ? 1 : 0)
                }
                .padding(.horizontal, 8)
                .frame(width: 280, height: conversation.height)
            }
        }
    }
}

@MainActor
private func measureList(_ count: Int) {
    let visibleCount = 15
    let conversations = (0..<256).map { index in
        Conversation(id: index, title: "Conversation \(index)",
                     preview: "Generated message \(index * 17) with a recent reply")
    }
    let span = conversations.count - visibleCount
    let host = NSHostingView(rootView: ConversationList(conversations: conversations[..<visibleCount]))
    var times = [UInt64]()
    times.reserveCapacity(count)
    var heightSum: UInt64 = 0

    for update in 0..<(warmup + count) {
        let position = (update + 1) % (2 * span)
        let first = min(position, 2 * span - position)
        let last = first + visibleCount
        let start = now()
        host.rootView = ConversationList(conversations: conversations[first..<last])
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let duration = now() - start
        // Sixteen consecutive rows always total 488 points. The last is outside the viewport.
        let expectedHeight = 488 - (29 + last % 4)
        require(size == CGSize(width: 280, height: expectedHeight),
                "conversation layout at update \(update) measured \(size), expected 280x\(expectedHeight)")
        if update >= warmup {
            times.append(duration)
            heightSum += UInt64(size.height)
        }
    }
    report("list", times: times, verification: heightSum)
}

private final class EditObserver: NSObject, NSTextStorageDelegate {
    private(set) var edits = 0
    private(set) var lastRange = NSRange()
    private(set) var lastLengthChange = 0

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) {
            edits += 1
            lastRange = editedRange
            lastLengthChange = delta
        }
    }
}

@MainActor
private func measureEditor(_ count: Int) {
    let line = "Draft text with a marker and generated words for editing.\n"
    let lineCount = 48
    let lineLength = line.utf8.count
    let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 400))
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isContinuousSpellCheckingEnabled = false
    textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    textView.string = String(repeating: line, count: lineCount)

    guard let storage = textView.textStorage, let layout = textView.layoutManager,
          let container = textView.textContainer else {
        require(false, "editor TextKit layout is unavailable")
        return
    }
    layout.ensureLayout(for: container)
    let observer = EditObserver()
    storage.delegate = observer
    var expected = Array(textView.string.utf8)
    var times = [UInt64]()
    times.reserveCapacity(count)
    let firstMarker = UInt8(ascii: "Q")
    let secondMarker = UInt8(ascii: "Z")

    for update in 0..<(warmup + count) {
        let position = ((update * 11) % lineCount) * lineLength + 4
        let range = NSRange(location: position, length: 1)
        let byte = expected[position] == firstMarker ? secondMarker : firstMarker
        let replacement = byte == firstMarker ? "Q" : "Z"
        let selection = NSRange(location: position + 1, length: 0)

        let start = now()
        storage.replaceCharacters(in: range, with: replacement)
        textView.setSelectedRange(selection)
        layout.ensureLayout(forCharacterRange: range)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let duration = now() - start

        expected[position] = byte
        require(observer.edits == update + 1 && observer.lastRange == range && observer.lastLengthChange == 0,
                "editor callback at update \(update)")
        require(textView.selectedRange() == selection && !bounds.isEmpty && bounds.width.isFinite,
                "editor selection and glyph layout at update \(update)")
        if update >= warmup {
            times.append(duration)
        }
    }

    let actual = textView.string.utf8
    require(actual.elementsEqual(expected), "editor final text")
    let checksum = actual.reduce(UInt64(observer.edits)) { ($0 &* 16777619) ^ UInt64($1) }
    report("editor", times: times, verification: checksum)
}

@main
private struct InteractionPerf {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let count = Int(args[2]), (1...100_000).contains(count) else {
            print("Usage: InteractionPerf all|list|editor SAMPLE_COUNT (1...100000)")
            exit(64)
        }
        switch args[1] {
        case "all":
            measureList(count)
            measureEditor(count)
        case "list": measureList(count)
        case "editor": measureEditor(count)
        default:
            print("Unknown workload: \(args[1])")
            exit(64)
        }
    }
}
