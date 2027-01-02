// Exercise the same compute and render probe after AppKit asks for editor
// coordinates. This guest directly binds both NSTextView and NSHostingView.
import AppKit
import SwiftUI

@main
private struct MetalEditor {
    @MainActor static func main() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        let host = NSHostingView(rootView: Text(verbatim: "Editor"))
        host.layoutSubtreeIfNeeded()
        guard let context = view.inputContext, host.fittingSize.width > 0 else { exit(1) }
        context.invalidateCharacterCoordinates()
        guard view.string.isEmpty, !view.hasMarkedText(), CommandLine.argc == 2 else { exit(1) }
        exit(metalProbe(CommandLine.unsafeArgv[1], false, true))
    }
}
