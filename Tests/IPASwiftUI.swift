// An iPhoneOS SwiftUI entry with a separately linked Swift module.
import SwiftUI
import UIKit
import FixtureSupport

@main
struct PhoneApp: App {
    init() {
        alarm(20)
        // This out-of-line API has a different layout from a native SysV va_list.
        var bytes = [CChar](repeating: 0, count: 48)
        "sample".withCString { text in
            let args = getVaList([text, Int32(14), Double(3.5)])
            let count = vsnprintf(&bytes, 48, "%s %d %.1f", args)
            guard count == 13, String(cString: bytes) == "sample 14 3.5" else { exit(17) }
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Text(fixtureTitle())
                    .navigationTitle("Library")
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                            guard scenes.contains(where: { $0.windows.contains { !$0.isHidden && $0.bounds.width > 0 } }),
                                  fixtureTitle() == "Swift module loaded" else { exit(14) }
                            FileHandle.standardError.write(Data("PASS: SwiftUI window and adjacent Swift dylib\n".utf8))
                            exit(0)
                        }
                    }
            }
        }
    }
}
