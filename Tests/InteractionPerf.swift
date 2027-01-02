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
private struct LayoutSample {
    let size: CGSize
    let laidOut: UInt64
    let fitted: UInt64
    #if INTERACTION_PHASE_COUNTERS
    let beforeLayout, beforeFit, afterFit: interaction_counts
    let subtreeCPU, fitCPU: UInt64
    #endif

    @MainActor
    init(_ host: NSView, trace: Bool) {
        #if INTERACTION_PHASE_COUNTERS
        beforeLayout = read_interaction_counts()
        let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #endif
        host.layoutSubtreeIfNeeded()
        laidOut = trace ? now() : 0
        #if INTERACTION_PHASE_COUNTERS
        let threadFit = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        beforeFit = read_interaction_counts()
        #endif
        size = host.fittingSize
        fitted = trace ? now() : 0
        #if INTERACTION_PHASE_COUNTERS
        subtreeCPU = threadFit - threadStart
        fitCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadFit
        afterFit = read_interaction_counts()
        #endif
    }
}

private struct InteractionSamples {
    let trace = CommandLine.arguments.contains("--trace-stalls")
    private let drainPools = CommandLine.arguments.contains("--drain-pools")
    private let startRole: Int32?
    private var elapsed = [UInt64]()
    private var cpu = [UInt64]()
    private var phases = [(start: UInt64, input: UInt64, update: UInt64, subtree: UInt64, fit: UInt64, cleanup: UInt64, shift: Int)]()
    #if INTERACTION_COUNTERS
    private var work = [interaction_counts]()
    private var prior = interaction_counts()
    #if INTERACTION_PHASE_COUNTERS
    private var layoutWork = [(subtree: interaction_counts, fit: interaction_counts, subtreeCPU: UInt64, fitCPU: UInt64)]()
    #endif

    private func difference(_ high: interaction_counts, _ low: interaction_counts) -> interaction_counts {
        require(low.instructions > 0 && low.cycles > 0 && high.instructions >= low.instructions &&
                high.cycles >= low.cycles && high.cpu_ticks >= low.cpu_ticks, "process counters unavailable")
        return interaction_counts(instructions: high.instructions - low.instructions,
                                  cycles: high.cycles - low.cycles, cpu_ticks: high.cpu_ticks - low.cpu_ticks)
    }
    #endif

    @inline(__always)
    mutating func startCPU() -> UInt64 {
        #if INTERACTION_COUNTERS
        prior = read_interaction_counts()
        #endif
        return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    }

    private var first: UInt64 = 0
    private var firstEnd: UInt64 = 0
    private var firstCPU: UInt64 = 0
    private var sampleStart: UInt64 = 0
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
        #if INTERACTION_COUNTERS
        work.reserveCapacity(count)
        #if INTERACTION_PHASE_COUNTERS
        layoutWork.reserveCapacity(count)
        #endif
        #endif
        if trace { phases.reserveCapacity(count) }
    }

    // The offscreen loop never returns to AppKit between steps. For long
    // runs, include the cost of draining temporary objects in the sample.
    func performStep<Result>(_ body: () -> Result) -> Result {
        if drainPools { return autoreleasepool(invoking: body) }
        return body()
    }

    mutating func record(_ step: Int, _ start: UInt64, _ threadStart: UInt64,
                         inserted: UInt64?, updated: UInt64?, layout: LayoutSample, shift: Int = 0) {
        let duration = now() - start
        let cost = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
        #if INTERACTION_COUNTERS
        if step >= warmup {
            let high = read_interaction_counts()
            work.append(difference(high, prior))
            #if INTERACTION_PHASE_COUNTERS
            layoutWork.append((difference(layout.beforeFit, layout.beforeLayout),
                               difference(layout.afterFit, layout.beforeFit), layout.subtreeCPU, layout.fitCPU))
            #endif
        }
        #endif
        if step == 0 {
            first = duration
            firstEnd = start + duration
            firstCPU = cost
            if let inserted, let updated { firstEdit = (inserted - start, updated - inserted) }
        }
        if step == warmup - 1 && CommandLine.arguments.contains("--sync-samples") {
            // Outside both the first edit and the steady-state sample.
            // The shell connects the two children with a pair of FIFOs.
            var byte: UInt8 = 1
            var peer = pollfd(fd: 3, events: Int16(POLLIN), revents: 0)
            require(Darwin.write(4, &byte, 1) == 1 && poll(&peer, 1, 10_000) == 1 &&
                    Darwin.read(3, &byte, 1) == 1 && byte == 1, "peer did not finish warmup")
        }
        if step == warmup { sampleStart = start }
        if step >= warmup {
            if trace, let inserted, let updated {
                // Keep the start clock instead of the redundant sum of the last
                // three intervals. No extra clock reads or separate stall buffer.
                phases.append((start, inserted - start, updated - inserted,
                               layout.laidOut - updated, layout.fitted - layout.laidOut,
                               duration - (layout.fitted - start), shift))
            }
            elapsed.append(duration)
            cpu.append(cost)
        }
    }

    func finish(_ name: String, _ checksum: UInt64, preparation: UInt64? = nil,
                typingSequence: [String]? = nil, firstWrap: Int? = nil) {
        // As before, inclusive layout includes fitting and leaving the
        // closure (including the optional autorelease pool).
        func layout(_ i: Int) -> UInt64 { elapsed[i] - phases[i].input - phases[i].update }
        var tail = [Int]()
        let sorted = cpu.sorted()
        func us(_ ns: UInt64) -> String { String(format: "%.3f", Double(ns) / 1000) }
        func percentile(_ p: Int) -> String { us(sorted[(p * sorted.count + 99) / 100 - 1]) }
        var detail = " first_us=\(us(first)) cpu_p50_us=\(percentile(50)) cpu_p95_us=\(percentile(95)) cpu_p99_us=\(percentile(99))"
        detail += " first_cpu_us=\(us(firstCPU))"
        // Defer environment lookup until the run is over. Reuse the end
        // of step zero so the launch metric adds no clock reads to it.
        if let raw = getenv("INTERACTION_EXEC_NS") {
            guard let exec = UInt64(String(cString: raw)), exec <= firstEnd else {
                print("FAIL: invalid exec timestamp")
                exit(EXIT_FAILURE)
            }
            detail += " launch_to_first_us=\(us(firstEnd - exec))"
        }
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
            detail += " sample_start_ns=\(sampleStart)"
            func cutoff(_ values: [UInt64]) -> UInt64 {
                values.sorted()[(values.count * 99 + 99) / 100 - 1]
            }
            func p99(_ values: [UInt64]) -> String { us(cutoff(values)) }
            // Marginal percentiles can belong to unrelated edits. Report
            // the actual phases of the first edit at the wall P99 cutoff,
            // plus how often the phase tails overlap the wall tail. No
            // extra clocks, logging or sorting in the measured loop.
            func phaseOverlap(_ prefix: String, _ group: [Int], _ threshold: UInt64, _ slow: [Int]) -> String {
                guard let i = group.first(where: { elapsed[$0] == threshold }) else { return "" }
                let fit = cutoff(group.map { phases[$0].fit })
                let subtree = cutoff(group.map { phases[$0].subtree })
                let p = phases[i]
                return " \(prefix)_subtree_p99_us=\(us(subtree)) \(prefix)_fit_p99_us=\(us(fit))" +
                    " \(prefix)_at_p99_step=\(i + warmup) \(prefix)_at_p99_cpu_us=\(us(cpu[i]))" +
                    " \(prefix)_at_p99_subtree_us=\(us(p.subtree)) \(prefix)_at_p99_fit_us=\(us(p.fit))" +
                    " \(prefix)_wall_fit_overlap=\(slow.count { phases[$0].fit >= fit })" +
                    " \(prefix)_wall_subtree_overlap=\(slow.count { phases[$0].subtree >= subtree })"
            }
            detail += " input_p99_us=\(p99(phases.map { $0.input })) update_p99_us=\(p99(phases.map { $0.update }))"
            detail += " layout_p99_us=\(p99(phases.indices.map(layout)))"
            detail += " subtree_p99_us=\(p99(phases.map { $0.subtree })) fit_p99_us=\(p99(phases.map { $0.fit }))"
            detail += " cleanup_p99_us=\(p99(phases.map { $0.cleanup }))"
            if let step = firstWrap, phases.indices.contains(step - warmup) {
                detail += " first_wrap_step=\(step) first_wrap_us=\(us(elapsed[step - warmup]))"
                detail += " first_wrap_subtree_us=\(us(phases[step - warmup].subtree))"
            }
            // Report insertions on the new line separately. Classify after
            // timing, excluding the newline itself and the deletion half.
            if let chars = typingSequence, let newline = chars.firstIndex(of: "\n") {
                func onNewLine(_ i: Int) -> Bool {
                    let index = (i + warmup) % (2 * chars.count)
                    return index > newline && index < chars.count
                }
                let breaks = phases.indices.filter { ($0 + warmup) % (2 * chars.count) == newline }
                if !breaks.isEmpty {
                    detail += " newline_steps=\(breaks.count) newline_p99_us=\(p99(breaks.map { elapsed[$0] }))"
                    detail += " newline_subtree_p99_us=\(p99(breaks.map { phases[$0].subtree }))"
                }
                let threshold = cutoff(elapsed)
                tail = phases.indices.filter { elapsed[$0] >= threshold }
                detail += " tail_steps=\(tail.count)"
                let after = phases.indices.filter(onNewLine)
                detail += " after_newline_steps=\(after.count)"
                if !after.isEmpty {
                    detail += " after_newline_tail_steps=\(tail.count(where: onNewLine))"
                    let limit = cutoff(after.map { elapsed[$0] })
                    let slow = after.filter { elapsed[$0] >= limit }
                    detail += " after_newline_p99_us=\(us(limit)) after_newline_wall_tail_steps=\(slow.count)"
                    detail += " after_newline_cpu_p99_us=\(p99(after.map { cpu[$0] }))"
                    detail += " after_newline_input_p99_us=\(p99(after.map { phases[$0].input }))"
                    detail += phaseOverlap("after_newline", after, limit, slow)
                    detail += " after_newline_cleanup_p99_us=\(p99(after.map { phases[$0].cleanup }))"
                    let other = phases.indices.filter { !onNewLine($0) }
                    if !other.isEmpty { detail += " other_p99_us=\(p99(other.map { elapsed[$0] }))" }
                }
            }
            let changes = phases.indices.filter { phases[$0].shift != 0 }
            if !changes.isEmpty {
                let threshold = cutoff(changes.map { elapsed[$0] })
                tail = changes.filter { elapsed[$0] >= threshold }
                detail += " history_steps=\(changes.count) history_p99_us=\(us(threshold)) history_tail_steps=\(tail.count)"
                detail += phaseOverlap("history", changes, threshold, tail)
                // Prepending and appending a row exercise different ForEach
                // updates. Keep both directions in the original distribution.
                for (side, prepend) in [("prepend", true), ("append", false)] {
                    let steps = changes.filter { (phases[$0].shift < 0) == prepend }
                    if steps.isEmpty { continue }
                    detail += " \(side)_steps=\(steps.count) \(side)_p99_us=\(p99(steps.map { elapsed[$0] }))"
                    detail += " \(side)_subtree_p99_us=\(p99(steps.map { phases[$0].subtree }))"
                }
                detail += " history_cpu_p99_us=\(p99(changes.map { cpu[$0] }))"
                detail += " history_layout_p99_us=\(p99(changes.map(layout)))"
                detail += " history_cleanup_p99_us=\(p99(changes.map { phases[$0].cleanup }))"
                let slow = changes.filter { elapsed[$0] >= stallThreshold }
                detail += " history_stalls=\(slow.count) history_cpu_stalls=\(slow.count { cpu[$0] >= stallThreshold })"
                let other = phases.indices.filter { phases[$0].shift == 0 }
                if !other.isEmpty { detail += " other_p99_us=\(p99(other.map { elapsed[$0] }))" }
            }
        }
        if let worst = elapsed.indices.max(by: { elapsed[$0] < elapsed[$1] }) {
            detail += " slow_step=\(worst + warmup) slow_cpu_us=\(us(cpu[worst]))"
            if trace && phases.count == elapsed.count {
                let p = phases[worst]
                detail += " slow_input_us=\(us(p.input)) slow_update_us=\(us(p.update))"
                detail += " slow_subtree_us=\(us(p.subtree)) slow_fit_us=\(us(p.fit)) slow_cleanup_us=\(us(p.cleanup))"
                if name == "mixed" { detail += " slow_history=\(p.shift != 0 ? 1 : 0)" }
            }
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
        guard trace else { return }
        require(phases.count == elapsed.count, "incomplete phase trace")
        func emit(_ label: String, _ i: Int) {
            let p = phases[i]
            var line = "\(label): \(name) step=\(warmup + i) start_ns=\(p.start) wall_us=\(us(elapsed[i])) cpu_us=\(us(cpu[i]))"
            line += " input_us=\(us(p.input)) update_us=\(us(p.update)) layout_us=\(us(layout(i)))"
            line += " subtree_us=\(us(p.subtree)) fit_us=\(us(p.fit)) cleanup_us=\(us(p.cleanup))"
            if name == "mixed" { line += " history=\(p.shift != 0 ? 1 : 0)" }
            print(line)
        }
        for i in elapsed.indices where elapsed[i] >= stallThreshold { emit("STALL", i) }
        // Compare the actual intervals in concurrent processes, even if
        // neither crossed 16.67 ms. A history tail excludes ordinary edits.
        for i in tail { emit("TAIL", i) }
        #if INTERACTION_COUNTERS
        print("COUNTERS \(name) step start_ns wall_ns thread_ns subtree_ns fit_ns process_instructions process_cycles process_cpu_ticks history_shift")
        for i in elapsed.indices {
            let p = phases[i], w = work[i]
            print("WORK \(i + warmup) \(p.start) \(elapsed[i]) \(cpu[i]) \(p.subtree) \(p.fit) \(w.instructions) \(w.cycles) \(w.cpu_ticks) \(p.shift)")
        }
        #if INTERACTION_PHASE_COUNTERS
        print("LAYOUT_COUNTERS \(name) step subtree_instructions subtree_cycles subtree_cpu_ticks fit_instructions fit_cycles fit_cpu_ticks")
        for i in elapsed.indices {
            let (subtree, fit, _, _) = layoutWork[i]
            print("LAYOUT_WORK \(i + warmup) \(subtree.instructions) \(subtree.cycles) \(subtree.cpu_ticks) \(fit.instructions) \(fit.cycles) \(fit.cpu_ticks)")
        }
        print("THREAD_COUNTERS \(name) step subtree_start_ns subtree_thread_ns fit_start_ns fit_thread_ns")
        for i in elapsed.indices {
            let p = phases[i], w = layoutWork[i]
            let start = p.start + p.input + p.update
            print("THREAD_WORK \(i + warmup) \(start) \(w.subtreeCPU) \(start + p.subtree) \(w.fitCPU)")
        }
        #endif
        #endif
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
        let thread = times.startCPU()
        let start = now()
        let (layout, scrolled, reflected) = times.performStep {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            let scrolled = times.trace ? now() : nil
            scroll.reflectScrolledClipView(scroll.contentView)
            let reflected = times.trace ? now() : nil
            return (LayoutSample(host, trace: times.trace), scrolled, reflected)
        }
        times.record(i, start, thread, inserted: scrolled, updated: reflected, layout: layout)
        let size = layout.size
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
    let font = CommandLine.arguments.contains("--prepare-font")
    let lines = font || CommandLine.arguments.contains("--prepare-lines")
    let pending = lines || CommandLine.arguments.contains("--prepare-layout")
    let prepare = pending || CommandLine.arguments.contains("--prepare-input")
    if prepare || CommandLine.arguments.contains("--prepare-coordinates") {
        let start = now()
        guard let context = view.inputContext else { require(false, "no input context"); return }
        context.invalidateCharacterCoordinates()
        if prepare { _ = NSSpellChecker.shared }
        // The offscreen text view and SwiftUI host are deliberately separate.
        // AppKit may have finished layout before the idle observer ran.
        if pending && host.needsLayout { host.layoutSubtreeIfNeeded() }
        if lines && !host.needsLayout {
            let attrs: [NSAttributedString.Key: Any]? = font ? [.font: NSFont.systemFont(ofSize: 0)] : nil
            let sample: NSString = font ? "ab" : "a b"
            _ = sample.boundingRect(with: CGSize(width: 12, height: 64),
                                    options: .usesLineFragmentOrigin, attributes: attrs)
        }
        require(view.string.isEmpty && !view.hasMarkedText() &&
                view.selectedRange() == NSRange(location: 0, length: 0), "preparation changed input")
        preparation = now() - start
    }
    var checksum: UInt64 = 0
    var previous = 0
    var firstLineHeight: CGFloat = 0
    var firstWrap: Int?
    for i in 0..<(warmup + count) {
        let phase = (i + 1) % (chars.count * 2)
        let next = min(phase, chars.count * 2 - phase)
        let replacement = next > previous ? chars[previous] : ""
        let location = min(lengths[previous], lengths[next])
        let range = NSRange(location: location, length: lengths[previous] - location)
        let thread = times.startCPU()
        let start = now()
        let (text, layout, inserted, updated) = times.performStep {
            view.insertText(replacement, replacementRange: range)
            let inserted = i == 0 || times.trace ? now() : nil
            let text = view.string
            host.rootView = Draft(text: text)
            let updated = i == 0 || times.trace ? now() : nil
            return (text, LayoutSample(host, trace: times.trace), inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated, layout: layout)
        let size = layout.size
        require(text.utf8.elementsEqual(states[next].utf8) &&
                view.selectedRange() == NSRange(location: lengths[next], length: 0) &&
                size.height > 0 && size.height.isFinite, "typing text, caret or layout at step \(i)")
        if i == 0 { firstLineHeight = size.height }
        // Check the first growing prefix before its explicit line break.
        // Use the recorded sample, keeping classification outside the timer.
        if times.trace && firstWrap == nil && i < chars.count && size.height > firstLineHeight &&
            !chars.prefix(next).contains("\n") { firstWrap = i }
        if next == chars.count {
            require(size.height > firstLineHeight, "typing never laid out the next line")
        } else if next == 1 {
            require(size.height == firstLineHeight, "typing failed to return to a single line")
        }
        checksum &+= UInt64(size.height * 64) &+ UInt64(lengths[next])
        previous = next
    }
    times.finish("typing", checksum, preparation: preparation, typingSequence: chars, firstWrap: firstWrap)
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
        let thread = times.startCPU()
        let start = now()
        let (text, layout, inserted, updated) = times.performStep {
            if marked {
                view.setMarkedText(value, selectedRange: NSRange(location: length, length: 0), replacementRange: range)
            } else {
                view.insertText(value, replacementRange: range)
            }
            let inserted = times.trace ? now() : nil
            let text = view.string
            host.rootView = Draft(text: text)
            let updated = times.trace ? now() : nil
            return (text, LayoutSample(host, trace: times.trace), inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated, layout: layout)
        let size = layout.size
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
    let newline = edits.firstIndex(of: "\n")!
    var previousFirst = 0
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
        let page = ((i + cycle - newline) / cycle) % (span * 2)
        let first = min(page, span * 2 - page)
        let shift = first - previousFirst
        previousFirst = first
        let thread = times.startCPU()
        let start = now()
        let (text, layout, inserted, updated) = times.performStep {
            view.insertText(replacement, replacementRange: range)
            let inserted = i == 0 || times.trace ? now() : nil
            let text = view.string
            host.rootView = ConversationEditor(rows: rows[first..<(first + history)], draft: text, probe: probe)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            let updated = i == 0 || times.trace ? now() : nil
            return (text, LayoutSample(host, trace: times.trace), inserted, updated)
        }
        times.record(i, start, thread, inserted: inserted, updated: updated, layout: layout, shift: shift)
        let size = layout.size
        require((shift != 0) == (replacement == "\n"), "history range at step \(i)")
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
        let preparation = ["--prepare-input", "--prepare-layout", "--prepare-lines", "--prepare-font", "--prepare-coordinates"]
        guard args.count >= 3, Set(options).count == options.count, options.filter(preparation.contains).count <= 1,
              options.allSatisfy({ $0 == "--trace-stalls" || $0 == "--drain-pools" || $0 == "--app-role" ||
                                    ($0 == "--sync-samples" && ["mixed", "typing"].contains(args[1])) ||
                                    (preparation.contains($0) && args[1] == "typing") ||
                                    ($0 == "--intrinsic" && args[1] == "mixed") ||
                                    ($0 == "--check-window" && ["mixed", "all"].contains(args[1]) &&
                                     !options.contains("--intrinsic")) }),
              let count = Int(args[2]), (1...100_000).contains(count) else {
            print("Usage: InteractionPerf all|motion|mixed|scroll|typing|marked|list|editor|wrap|newline SAMPLE_COUNT (1...100000) [--trace-stalls] [--drain-pools] [--app-role] [--prepare-input | --prepare-layout | --prepare-lines | --prepare-font | --prepare-coordinates (typing)] [--intrinsic (mixed only) | --check-window (mixed/all)] [--sync-samples (engine comparison only)]")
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
