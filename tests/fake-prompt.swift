// A stand-in for the 1Password prompt. Built as "1Password", because op-why finds the prompt by the name of its owner.
// Shows an empty window on the given screen, then prints where it is and where the panel is.
import AppKit

let screens = NSScreen.screens
let screen = screens[min(Int(CommandLine.arguments[1])!, screens.count - 1)]
let top = CGFloat(Int(CommandLine.arguments[2])!)   // distance from the top of the screen
NSApplication.shared.setActivationPolicy(.accessory)
let window = NSPanel(contentRect: NSRect(x: screen.frame.midX - 200, y: screen.frame.maxY - top - 325, width: 400, height: 325),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.level = .popUpMenu
window.orderFrontRegardless()
let started = Date()
let panelPid = Int32(CommandLine.arguments[3])!
var seenAt: Date?
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    func bounds(_ pid: Int32) -> CGRect? {
        list.first { $0["kCGWindowOwnerPID"] as? Int32 == pid }
            .flatMap { $0["kCGWindowBounds"] as? NSDictionary }.flatMap { CGRect(dictionaryRepresentation: $0) }
    }
    guard let prompt = bounds(getpid()), let panel = bounds(panelPid) else {
        if -started.timeIntervalSinceNow > 12 { print("no window"); exit(1) }
        return
    }
    if seenAt == nil { seenAt = Date() }
    guard -seenAt!.timeIntervalSinceNow > 1 else { return }   // the panel can move once when the prompt appears late
    let place = panel.intersects(prompt) ? "overlaps" : panel.maxY <= prompt.minY ? "above" : panel.minY >= prompt.maxY ? "below" : "beside"
    print(place, abs(panel.midX - prompt.midX) < 2 ? "centered" : "not centered", panel, prompt)
    exit(0)
}
NSApplication.shared.run()
