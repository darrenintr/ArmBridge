import AppKit
import SwiftUI
import Darwin

struct ListView: View {
    var alternate: Bool
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<8) { index in
                HStack(spacing: 2) {
                    Color.red.frame(width: CGFloat(index+1), height: 4)
                    Color.blue.frame(width: alternate ? 10 : 8, height: 4)
                }
            }
        }
    }
}

@main struct UIBenchmark {
    @MainActor static func main() {
        let count = Int(CommandLine.arguments.last ?? "") ?? 500
        let start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        var times = [UInt64]()
        let host = NSHostingView(rootView: ListView(alternate: false))
        let initial = host.fittingSize
        guard initial == CGSize(width: 18, height: 32) else { exit(2) }
        let first = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start
        for i in 0..<(count+20) {
            let t = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            let alternate = (i % 2 == 0)
            host.rootView = ListView(alternate: alternate)
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            guard size == CGSize(width: alternate ? 20 : 18, height: 32) else { exit(3) }
            if i >= 20 { times.append(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - t) }
        }
        times.sort()
        print("PASS: updates=\(count) first_us=\(first/1000) p50_us=\(times[count/2]/1000) p95_us=\(times[count*95/100]/1000)")
    }
}
