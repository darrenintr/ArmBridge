import AppKit
import Darwin
import SwiftUI

private let warmup = 24
private let stallThreshold: UInt64 = 16_666_667

private func require(_ condition: Bool, _ message: @autoclosure () -> String) {
    guard condition else {
        print("FAIL: \(message())")
        exit(EXIT_FAILURE)
    }
}

private func now() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
}

private func report(_ workload: String, times: [UInt64], verification: UInt64, detail: String = "") {
    let sorted = times.sorted()
    func percentile(_ percent: Int) -> String {
        let rank = (sorted.count * percent + 99) / 100
        return String(format: "%.3f", Double(sorted[rank - 1]) / 1000)
    }
    let stalls60Hz = sorted.filter { $0 >= stallThreshold }.count
    let stalls30Hz = sorted.filter { $0 >= 33_333_333 }.count
    let under100 = sorted.firstIndex { $0 >= 100_000 } ?? sorted.endIndex
    print("PASS: \(workload) samples=\(times.count) verification=\(verification) " +
          "p50_us=\(percentile(50)) p95_us=\(percentile(95)) p99_us=\(percentile(99)) " +
          "max_us=\(percentile(100)) stalls_16_67ms=\(stalls60Hz) stalls_33_33ms=\(stalls30Hz) " +
          "under_100us=\(under100)\(detail)")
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

private struct Draft: View {
    let text: String

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Text(verbatim: text)
                .font(.system(size: 12, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 715, alignment: .leading)
            Circle().fill(.blue).frame(width: 12, height: 12)
        }
    }
}

// Alternate one insertion and one deletion at the line boundary. Discover
// the wrap point outside the timed interval for the current font metrics.
@MainActor
private func measureReflow(_ count: Int, newline: Bool) {
    let host = NSHostingView(rootView: Draft(text: "a"))
    @MainActor func layout(_ text: String) -> CGSize {
        host.rootView = Draft(text: text)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    var draft = newline ? "ab" : "a"
    let short = layout(draft)
    if !newline {
        while draft.count < 256 && layout(draft + "a").height == short.height {
            draft.append("a")
        }
    }
    let offset = newline ? 1 : draft.count
    let tall = layout(newline ? "a\nb" : draft + "a")
    require(tall.height > short.height && tall.width == short.width, "draft line boundary")
    let original = draft
    var times = [UInt64]()
    times.reserveCapacity(count)
    var heightSum: UInt64 = 0
    for update in 0..<(warmup + count) {
        let insert = update.isMultiple(of: 2)
        let start = now()
        let index = draft.index(draft.startIndex, offsetBy: offset)
        if insert {
            draft.insert(newline ? "\n" : "a", at: index)
        } else {
            draft.remove(at: index)
        }
        let size = layout(draft)
        let duration = now() - start
        require(size == (insert ? tall : short), "draft layout at update \(update)")
        require(insert || draft == original, "draft deletion at update \(update)")
        if update >= warmup {
            times.append(duration)
            heightSum += UInt64(size.height)
        }
    }
    report(newline ? "newline" : "wrap", times: times, verification: heightSum)
}

// Measure elapsed time and main-thread CPU separately. Keep the first
// interaction (including first-use translation) out of the warm percentiles.
private struct InteractionSamples {
    let trace = CommandLine.arguments.contains("--trace-stalls")
    private let drainPools = CommandLine.arguments.contains("--drain-pools")
    private let startRole: Int32?
    private var elapsed = [UInt64]()
    private var cpu = [UInt64]()
    private var phases = [(input: UInt64, update: UInt64, layout: UInt64, history: Bool)]()
    private var stalls = [(index: Int, start: UInt64, input: UInt64?, update: UInt64?)]()
    private var first: UInt64 = 0
    private var firstCPU: UInt64 = 0
    private var firstEdit: (insert: UInt64, update: UInt64)?

    init(count: Int) {
        let simulate = CommandLine.arguments.contains("--app-role")
        // Test-only simulation after offscreen view creation. The real
        // host requires a visible key window in the active application.
        startRole = (trace || simulate) ? hao_app_role() : nil
        if simulate && startRole == TASK_NONUI_APPLICATION.rawValue {
            require(hao_adopt_app_role(), "unable to simulate app role")
        }
        elapsed.reserveCapacity(count)
        cpu.reserveCapacity(count)
        if trace { phases.reserveCapacity(count) }
    }

    // The offscreen loop never returns to AppKit between steps. For long
    // runs, include the cost of draining temporary objects in the sample.
    func performStep<Result>(_ body: () -> Result) -> Result {
        if drainPools { return autoreleasepool(invoking: body) }
        return body()
    }

    mutating func record(_ step: Int, _ start: UInt64, _ threadStart: UInt64,
                         inserted: UInt64? = nil, updated: UInt64? = nil, history: Bool = false) {
        let duration = now() - start
        let cost = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
        if step == 0 {
            first = duration
            firstCPU = cost
            if let inserted, let updated { firstEdit = (inserted - start, updated - inserted) }
        }
        if step >= warmup {
            if trace, let inserted, let updated {
                phases.append((inserted - start, updated - inserted, duration - (updated - start), history))
            }
            if trace && duration >= stallThreshold {
                stalls.append((elapsed.count, start, inserted, updated))
            }
            elapsed.append(duration)
            cpu.append(cost)
        }
    }

    func finish(_ name: String, _ checksum: UInt64, preparation: UInt64? = nil) {
        let sorted = cpu.sorted()
        func us(_ ns: UInt64) -> String { String(format: "%.3f", Double(ns) / 1000) }
        func percentile(_ p: Int) -> String { us(sorted[(p * sorted.count + 99) / 100 - 1]) }
        var detail = " first_us=\(us(first)) cpu_p50_us=\(percentile(50)) cpu_p95_us=\(percentile(95)) cpu_p99_us=\(percentile(99))"
        detail += " first_cpu_us=\(us(firstCPU))"
        if let preparation {
            detail += " prepare_input_us=\(us(preparation)) prepare_plus_first_us=\(us(preparation + first))"
        }
        if let edit = firstEdit, name != "scroll" {
            detail += " first_insert_us=\(us(edit.insert)) first_update_us=\(us(edit.update))"
            detail += " first_layout_us=\(us(first - edit.insert - edit.update))"
        }
        // Include short hitches in the phase breakdown. The old slow-step
        // threshold is substantially above a typical typing P99.
        if trace && phases.count == elapsed.count {
            func p99(_ values: [UInt64]) -> String {
                us(values.sorted()[(values.count * 99 + 99) / 100 - 1])
            }
            detail += " input_p99_us=\(p99(phases.map { $0.input })) update_p99_us=\(p99(phases.map { $0.update }))"
            detail += " layout_p99_us=\(p99(phases.map { $0.layout }))"
            let changes = phases.indices.filter { phases[$0].history }
            if !changes.isEmpty {
                detail += " history_steps=\(changes.count) history_p99_us=\(p99(changes.map { elapsed[$0] }))"
                detail += " history_cpu_p99_us=\(p99(changes.map { cpu[$0] }))"
                detail += " history_layout_p99_us=\(p99(changes.map { phases[$0].layout }))"
            }
        }
        if let worst = elapsed.indices.max(by: { elapsed[$0] < elapsed[$1] }) {
            detail += " slow_step=\(worst + warmup) slow_cpu_us=\(us(cpu[worst]))"
            detail += " cpu_stalls=\(cpu.filter { $0 >= stallThreshold }.count)"
            // The two clocks bracket slightly different intervals. A large
            // gap can be blocking or descheduling. It doesn't identify a lock.
            let lowCPU = elapsed.indices.count { elapsed[$0] >= stallThreshold && cpu[$0] * 2 < elapsed[$0] }
            detail += " low_cpu_stalls=\(lowCPU)"
        }
        if drainPools { detail += " drain_pools=1" }
        if name == "mixed" {
            detail += CommandLine.arguments.contains("--intrinsic") ? " sizing=intrinsic" : " sizing=default"
        }
        if let startRole {
            detail += " role_before=\(startRole) role_end=\(hao_app_role())"
        }
        report(name, times: elapsed, verification: checksum, detail: detail)
        // Keep formatting and I/O outside the entire measured loop.
        for (i, start, input, update) in stalls {
            var line = "STALL: \(name) step=\(warmup + i) start_ns=\(start) wall_us=\(us(elapsed[i])) cpu_us=\(us(cpu[i]))"
            if let input, let update {
                line += " input_us=\(us(input - start)) update_us=\(us(update - input)) layout_us=\(us(start + elapsed[i] - update))"
            }
            print(line)
        }
    }
}

private final class ScrollProbe {
    var offset: CGFloat = -1
    var lastRow = -1
}

private struct ScrollRow: View {
    let row: Conversation
    let probe: ScrollProbe

    var body: some View {
        // A non-observable test probe. It must not invalidate the row.
        let _ = probe.lastRow = max(probe.lastRow, row.id)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.title).font(.system(size: 12, weight: .semibold))
                Text(verbatim: row.preview).font(.system(size: 10)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Circle().fill(.blue).frame(width: 6, height: 6).opacity(row.id % 3 == 0 ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(width: 310, height: 36)
    }
}

private struct ScrollFeed: View {
    let rows: [Conversation]
    let probe: ScrollProbe

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in ScrollRow(row: row, probe: probe) }
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            probe.offset = y
        }
        .frame(width: 310, height: 432)
    }
}

@MainActor
private func findScroll(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for sub in view.subviews { if let s = findScroll(sub) { return s } }
    return nil
}

@MainActor
private func measureScroll(_ count: Int) {
    let rows = (0..<96).map { Conversation(id: $0, title: "Conversation \($0)",
                                          preview: "Message \($0 * 17) with a recent reply") }
    let probe = ScrollProbe()
    let host = NSHostingView(rootView: ScrollFeed(rows: rows, probe: probe))
    // Attach to a window so SwiftUI realizes the clip view. Never order it
    // on screen, request focus or synthesize input for another application.
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 310, height: 432),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    guard let scroll = findScroll(host) else { require(false, "no SwiftUI scroll view"); return }
    let initialLastRow = probe.lastRow
    let steps = (rows.count - 12) * 36 / 24
    var times = InteractionSamples(count: count)
    var checksum: UInt64 = 0
    for i in 0..<(warmup + count) {
        let phase = (i + 1) % (steps * 2)
        let y = min(phase, steps * 2 - phase) * 24
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = now()
        let (size, scrolled, reflected) = times.performStep {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            let scrolled = times.trace ? now() : nil
            scroll.reflectScrolledClipView(scroll.contentView)
            let reflected = times.trace ? now() : nil
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            return (size, scrolled, reflected)
        }
        times.record(i, start, thread, inserted: scrolled, updated: reflected)
        require(size == CGSize(width: 310, height: 432) && scroll.contentView.bounds.minY == CGFloat(y)
                && probe.offset == CGFloat(y) && probe.lastRow >= (y + 431) / 36,
                "scroll step \(i) expected \(y), observed \(probe.offset), last row \(probe.lastRow)")
        checksum &+= UInt64(probe.offset)
    }
    if warmup + count >= steps {
        require(probe.lastRow == rows.count - 1 && probe.lastRow > initialLastRow,
                "scroll never realized a new row at the end of the feed")
    }
    times.finish("scroll", checksum)
}

// Exercise AppKit's text input API and remeasure a growing SwiftUI draft.
// Each edit is a whole grapheme, while NSTextInputClient uses UTF-16 ranges.
@MainActor
private func measureTyping(_ count: Int) {
    let unit = "SwiftUI typing test 你好🙂 e\u{301} "
    let sequence = String(repeating: unit, count: 4) + "\n下一行文字"
    var states = [""]
    for ch in sequence { states.append(states.last! + String(ch)) }
    let chars = sequence.map { String($0) }
    let lengths = states.map { $0.utf16.count }
    let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 715, height: 200))
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.allowsUndo = false
    let host = NSHostingView(rootView: Draft(text: ""))
    var times = InteractionSamples(count: count)
    // Simulate the idle callback separately. The offscreen editor is
    // deliberately not made active or sent a synthetic edit.
    var preparation: UInt64?
    let prepare = CommandLine.arguments.contains("--prepare-input")
    if prepare || CommandLine.arguments.contains("--prepare-coordinates") {
        let start = now()
        guard let context = view.inputContext else { require(false, "no input context"); return }
        context.invalidateCharacterCoordinates()
        if prepare { _ = NSSpellChecker.shared }
        require(view.string.isEmpty && !view.hasMarkedText() &&
                view.selectedRange() == NSRange(location: 0, length: 0), "preparation changed input")
        preparation = now() - start
    }
    var checksum: UInt64 = 0
    var previous = 0
    var firstLineHeight: CGFloat = 0
    for i in 0..<(warmup + count) {
        let phase = (i + 1) % (chars.count * 2)
        let next = min(phase, chars.count * 2 - phase)
        let replacement = next > previous ? chars[previous] : ""
        let location = min(lengths[previous], lengths[next])
        let range = NSRange(location: location, length: lengths[previous] - location)
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = now()
        let (text, size, inserted, updated) = times.performStep {
            view.insertText(replacement, replacementRange: range)
            let inserted = i == 0 || times.trace ? now() : nil
            let text = view.string
            host.rootView = Draft(text: text)
            let updated = i == 0 || times.trace ? now() : nil
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            return (text, size, inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated)
        require(text.utf8.elementsEqual(states[next].utf8) &&
                view.selectedRange() == NSRange(location: lengths[next], length: 0) &&
                size.height > 0 && size.height.isFinite, "typing text, caret or layout at step \(i)")
        if i == 0 { firstLineHeight = size.height }
        if next == chars.count {
            require(size.height > firstLineHeight, "typing never laid out the next line")
        } else if next == 1 {
            require(size.height == firstLineHeight, "typing failed to return to a single line")
        }
        checksum &+= UInt64(size.height * 64) &+ UInt64(lengths[next])
        previous = next
    }
    times.finish("typing", checksum, preparation: preparation)
}

// Exercise NSTextInputClient composition, including replacement after a
// surrogate pair. Uses no system input source or synthesized keyboard events.
@MainActor
private func measureMarked(_ count: Int) {
    let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 100))
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.allowsUndo = false
    let prefix = "🙂"
    let at = prefix.utf16.count
    view.string = prefix
    view.setSelectedRange(NSRange(location: at, length: 0))
    let host = NSHostingView(rootView: Draft(text: prefix))
    let steps = [("n", true), ("ni", true), ("你", false), ("ho", true), ("好", false), ("", false)]
    var times = InteractionSamples(count: count)
    var checksum: UInt64 = 0
    var previous = 0
    for i in 0..<(warmup + count) {
        let (value, marked) = steps[i % steps.count]
        let length = value.utf16.count
        let range = NSRange(location: at, length: previous)
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = now()
        let (text, size, inserted, updated) = times.performStep {
            if marked {
                view.setMarkedText(value, selectedRange: NSRange(location: length, length: 0), replacementRange: range)
            } else {
                view.insertText(value, replacementRange: range)
            }
            let inserted = times.trace ? now() : nil
            let text = view.string
            host.rootView = Draft(text: text)
            let updated = times.trace ? now() : nil
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            return (text, size, inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated)
        require(text.utf8.elementsEqual((prefix + value).utf8) &&
                view.hasMarkedText() == marked &&
                (!marked || view.markedRange() == NSRange(location: at, length: length)) &&
                view.selectedRange() == NSRange(location: at + length, length: 0) &&
                size.height.isFinite && size.height > 0, "marked text, selection or layout at step \(i)")
        checksum &+= UInt64(size.height * 64) &+ UInt64(length)
        previous = length
    }
    times.finish("marked", checksum)
}

// An eager history can re-evaluate many rows when the conversation changes.
// Keep the draft and scroll view in one SwiftUI graph for this stress case.
private struct ConversationEditor: View {
    let rows: ArraySlice<Conversation>
    let draft: String
    let probe: ScrollProbe

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) { ConversationList(conversations: rows) }
                .onChange(of: rows.last?.id, initial: true) { _, id in probe.lastRow = id ?? -1 }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    probe.offset = y
                }
                .frame(width: 280, height: 432)
            Draft(text: draft)
        }
    }
}

@MainActor
private func measureMixed(_ count: Int) {
    let rows = (0..<256).map { Conversation(id: $0, title: "Conversation \($0)",
                                          preview: "Message \($0 * 17) with a recent reply") }
    let probe = ScrollProbe()
    let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 715, height: 100))
    view.allowsUndo = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    let history = 192
    let host = NSHostingView(rootView: ConversationEditor(rows: rows[..<history], draft: "", probe: probe))
    // Diagnostic control for this fixed, borderless test window only.
    // Keep measuring fittingSize and checking draft height on every edit.
    if CommandLine.arguments.contains("--intrinsic") { host.sizingOptions = [.intrinsicContentSize] }
    let checkWindow = CommandLine.arguments.contains("--check-window")
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 735, height: 512),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    guard let scroll = findScroll(host) else { require(false, "no conversation scroll view"); return }
    let edits = ["你", "好", "🙂", "\n", "A", "B"]
    var states = [""]
    for edit in edits { states.append(states.last! + edit) }
    var times = InteractionSamples(count: count)
    var checksum: UInt64 = 0
    var oneLine: CGFloat = 0
    for i in 0..<(warmup + count) {
        let step = i % (edits.count * 2)
        let before = min(step, edits.count * 2 - step)
        let next = min(step + 1, edits.count * 2 - step - 1)
        let replacement = next > before ? edits[before] : ""
        let at = states[min(before, next)].utf16.count
        let range = NSRange(location: at, length: states[before].utf16.count - at)
        let phase = (i + 1) % 400
        let y = CGFloat(min(phase, 400 - phase) * 24)
        // Slide the history window on every insertion of a newline.
        let span = rows.count - history
        let cycle = edits.count * 2
        let page = ((i + cycle - 3) / cycle) % (span * 2)
        let first = min(page, span * 2 - page)
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = now()
        let (text, size, inserted, updated) = times.performStep {
            view.insertText(replacement, replacementRange: range)
            let inserted = i == 0 || times.trace ? now() : nil
            let text = view.string
            host.rootView = ConversationEditor(rows: rows[first..<(first + history)], draft: text, probe: probe)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            let updated = i == 0 || times.trace ? now() : nil
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            return (text, size, inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated, history: replacement == "\n")
        if i == 0 { oneLine = size.height }
        if checkWindow {
            // This borderless host has fixed width and height at each
            // step. Its min/max constraints must follow the actual draft,
            // including the single-point change when it becomes empty.
            require(window.frame.size == size && window.contentMinSize == size &&
                    window.contentMaxSize == size, "window frame or limits at mixed step \(i)")
        }
        require(text.utf8.elementsEqual(states[next].utf8) &&
                view.selectedRange() == NSRange(location: states[next].utf16.count, length: 0) &&
                scroll.contentView.bounds.minY == y && probe.offset == y && probe.lastRow == first + history - 1 &&
                (next >= 4 ? size.height > oneLine : next == 0 || size.height == oneLine),
                "mixed step \(i), row \(probe.lastRow), scroll \(probe.offset)/\(y), height \(size.height)/\(oneLine)")
        checksum &+= UInt64(size.height * 64 + y) &+ UInt64(text.utf16.count + probe.lastRow)
    }
    times.finish("mixed", checksum)
}

@main
private struct InteractionPerf {
    @MainActor static func main() {
        let args = CommandLine.arguments
        let options = args.dropFirst(3)
        guard args.count >= 3, Set(options).count == options.count,
              options.allSatisfy({ $0 == "--trace-stalls" || $0 == "--drain-pools" || $0 == "--app-role" ||
                                    ($0 == "--prepare-input" && args[1] == "typing" && !options.contains("--prepare-coordinates")) ||
                                    ($0 == "--prepare-coordinates" && args[1] == "typing") ||
                                    ($0 == "--intrinsic" && args[1] == "mixed") ||
                                    ($0 == "--check-window" && ["mixed", "all"].contains(args[1]) &&
                                     !options.contains("--intrinsic")) }),
              let count = Int(args[2]), (1...100_000).contains(count) else {
            print("Usage: InteractionPerf all|motion|mixed|scroll|typing|marked|list|editor|wrap|newline SAMPLE_COUNT (1...100000) [--trace-stalls] [--drain-pools] [--app-role] [--prepare-input | --prepare-coordinates (typing)] [--intrinsic (mixed only) | --check-window (mixed/all)]")
            exit(64)
        }
        switch args[1] {
        case "all":
            measureList(count)
            measureEditor(count)
            measureReflow(count, newline: false)
            measureReflow(count, newline: true)
            fallthrough
        case "motion":
            measureScroll(count)
            measureTyping(count)
            if args[1] == "all" {
                measureMarked(count)
                measureMixed(count)
            }
        case "marked": measureMarked(count)
        case "mixed": measureMixed(count)
        case "scroll": measureScroll(count)
        case "typing": measureTyping(count)
        case "wrap": measureReflow(count, newline: false)
        case "newline": measureReflow(count, newline: true)
        case "list": measureList(count)
        case "editor": measureEditor(count)
        default:
            print("Unknown workload: \(args[1])")
            exit(64)
        }
    }
}
