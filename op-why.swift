// Shows who is asking 1Password for access, while the 1Password CLI waits for Touch ID.
// Started by the wrapper in bin/op. Usage: op-why <pid of the CLI> <its arguments…>
// It only informs: it never reads a value, and it cannot approve or stop a request.
import AppKit
import Darwin

let argv = CommandLine.arguments
guard argv.count >= 2, let target = pid_t(argv[1]) else { exit(2) }
let opArgs = Array(argv.dropFirst(2))
let env = ProcessInfo.processInfo.environment
let home = NSHomeDirectory()
let started = Date()
let showAfter = 0.5      // an approved request is normally done before this
let showAnyway = 2.5     // show without a prompt in sight, in case 1Password changes its window
let hideAfter = 90.0

/// Norwegian when OP_WHY_LANG or ~/.config/op-why/language says so, or when it is the first system language.
let norwegian: Bool = {
    let file = try? String(contentsOfFile: home + "/.config/op-why/language", encoding: .utf8)
    let code = env["OP_WHY_LANG"] ?? file?.trimmingCharacters(in: .whitespacesAndNewlines) ?? Locale.preferredLanguages.first ?? "en"
    return ["nb", "nn", "no"].contains(String(code.prefix(2)))
}()
@Sendable func t(_ english: String, _ norsk: String) -> String { norwegian ? norsk : english }

// MARK: processes

@Sendable func run(_ path: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = out
    p.environment = env.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

struct Proc { let pid: pid_t; let path: String; let args: String }

/// Lines of "pid rest" from ps, by pid.
func table(_ args: [String]) -> [pid_t: String] {
    var result: [pid_t: String] = [:]
    for line in run("/bin/ps", args).split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        if parts.count == 2, let pid = pid_t(parts[0]) { result[pid] = parts[1].trimmingCharacters(in: .whitespaces) }
    }
    return result
}

func ancestors(of pid: pid_t) -> [Proc] {
    let all = table(["-ax", "-o", "pid=,ppid=,comm="])   // one call: ps is slow on a busy Mac
    func split(_ s: String) -> (pid_t, String)? {
        let p = s.split(separator: " ", maxSplits: 1)
        return p.count == 2 ? pid_t(p[0]).map { ($0, p[1].trimmingCharacters(in: .whitespaces)) } : nil
    }
    var chain: [(pid_t, String)] = [], current = pid
    while chain.count < 25, let (parent, _) = all[current].flatMap(split), parent > 1, let (_, path) = all[parent].flatMap(split) {
        chain.append((parent, path)); current = parent
    }
    guard !chain.isEmpty else { return [] }
    let args = table(["-ww", "-o", "pid=,args=", "-p", chain.map { "\($0.0)" }.joined(separator: ",")])
    return chain.map { Proc(pid: $0.0, path: $0.1, args: args[$0.0] ?? "") }
}

/// `run` keeps the CLI alive as long as the program it starts. That program starts after the approval.
func hasStartedProgram(_ pid: pid_t) -> Bool {
    table(["-ax", "-o", "ppid=,comm="], keepAll: pid).contains {
        let name = ($0 as NSString).lastPathComponent
        return name != "op" && name != "op-why"
    }
}

/// Every line whose first number is `keepAll`.
@Sendable func table(_ args: [String], keepAll: pid_t) -> [String] {
    run("/bin/ps", args).split(separator: "\n").compactMap {
        let parts = $0.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        return parts.count == 2 && pid_t(parts[0]) == keepAll ? parts[1].trimmingCharacters(in: .whitespaces) : nil
    }
}

// MARK: who, what and why

func json(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func sessionTitle() -> String? {
    guard let id = env["CLAUDE_CODE_HOST_SESSION_ID"], !id.isEmpty, !id.contains("/") else { return nil }
    let base = home + "/Library/Application Support/Claude/claude-code-sessions"
    let fm = FileManager.default
    for a in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
        for b in (try? fm.contentsOfDirectory(atPath: "\(base)/\(a)")) ?? [] {
            if let d = fm.contents(atPath: "\(base)/\(a)/\(b)/\(id).json"),
               let t = json(d)?["title"] as? String, !t.isEmpty { return t }
        }
    }
    return nil
}

func plain(_ s: String) -> String { String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }

/// The description Claude gave the Bash call that this process belongs to. The command must match a
/// parent process, so that two calls at the same time in one session are not mixed up.
func claudeDescription(_ parents: [Proc]) -> String? {
    guard let id = env["CLAUDE_CODE_SESSION_ID"], !id.isEmpty, !id.contains("/") else { return nil }
    let fm = FileManager.default
    var files: [String] = []
    for root in Set([env["CLAUDE_CONFIG_DIR"] ?? home + "/.claude", home + "/.claude"]) {
        for project in (try? fm.contentsOfDirectory(atPath: root + "/projects")) ?? [] {
            let dir = "\(root)/projects/\(project)"
            if fm.fileExists(atPath: "\(dir)/\(id).jsonl") { files.append("\(dir)/\(id).jsonl") }
            let sub = "\(dir)/\(id)/subagents"
            files += ((try? fm.contentsOfDirectory(atPath: sub)) ?? []).filter { $0.hasSuffix(".jsonl") }.map { "\(sub)/\($0)" }
        }
    }
    // ps prints a line break as \012 and a tab as \011.
    let running = parents.map { plain($0.args.replacingOccurrences(of: "\\012", with: "").replacingOccurrences(of: "\\011", with: "")) }
    for file in files {
        guard let h = FileHandle(forReadingAtPath: file) else { continue }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
        let tail = (try? h.readToEnd()) ?? Data()
        try? h.close()
        for line in tail.split(separator: 10).reversed() {
            guard let message = json(Data(line))?["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            for item in content where item["type"] as? String == "tool_use" {
                guard let input = item["input"] as? [String: Any], let command = input["command"] as? String,
                      let text = input["description"] as? String, !text.isEmpty else { continue }
                let wanted = plain(command)
                if !wanted.isEmpty, running.contains(where: { $0.contains(wanted) }) { return text }
            }
        }
    }
    return nil
}

/// The arguments, without values that can be secret: what follows `=`, `--session` and `--otp`.
/// Flags that only choose what to look up keep their value.
@Sendable func safeArguments() -> String {
    let harmless: Set = ["--fields", "--vault", "--account", "--format", "--tags", "--categories"]
    var words: [String] = [], previous = ""
    for a in opArgs {
        if a == "--" { words.append("-- …"); break }
        var shown = a
        if previous == "--session" || previous == "--otp" {
            shown = "•••"
        } else if let eq = a.firstIndex(of: "="), !harmless.contains(previous), !harmless.contains(String(a[..<eq])) {
            shown = a[..<eq] + "=•••"
        }
        words.append(shown.contains(" ") ? "\"\(shown)\"" : shown)
        previous = a
    }
    return "op " + words.joined(separator: " ")
}

/// The command without its flags, such as ["item", "get", "GitHub"].
let commandWords: [String] = {
    var words: [String] = [], skip = false
    let withValue: Set = ["--account", "--vault", "--format", "--fields", "--config", "--session", "--otp", "--encoding", "--env-file"]
    for a in opArgs {
        if a == "--" { break }
        if skip { skip = false; continue }
        if a.hasPrefix("-") { skip = withValue.contains(a); continue }
        words.append(a)
    }
    return words
}()

/// What the command does, in plain words. Used when the caller gave no reason of its own.
func summary() -> String {
    let first = commandWords.first ?? "", second = commandWords.dropFirst().first ?? ""
    let third = commandWords.dropFirst(2).first.map { $0.firstIndex(of: "=") == nil ? "«\($0)»" : nil } ?? nil
    let name = third ?? t("an item", "et element")
    switch (first, second) {
    case ("read", _):
        // A reference is scheme, vault, item, (section,) field.
        let p = second.split(separator: "/").map(String.init)
        guard p.count >= 4, let field = p.last else { return t("Wants to read one secret.", "Vil lese én hemmelighet.") }
        return t("Wants to read the field «\(field)» of «\(p[2])» in the vault «\(p[1])».",
                 "Vil lese feltet «\(field)» fra «\(p[2])» i hvelvet «\(p[1])».")
    case ("run", _): return t("Wants to start a program with secrets from 1Password.", "Vil starte et program med hemmeligheter fra 1Password.")
    case ("inject", _): return t("Wants to put secrets into a file.", "Vil fylle hemmeligheter inn i en fil.")
    case ("item", "get"): return t("Wants to get \(name).", "Vil hente \(name).")
    case ("item", "list"): return t("Wants to list items: names, not passwords.", "Vil se listen over elementer, bare navn og ikke passord.")
    case ("item", "create"): return t("Wants to save a new item.", "Vil lagre et nytt element.")
    case ("item", "edit"): return t("Wants to change \(name).", "Vil endre \(name).")
    case ("item", "delete"): return t("Wants to delete \(name).", "Vil slette \(name).")
    case ("vault", "list"): return t("Wants to see the names of your vaults.", "Vil se navnene på hvelvene.")
    case ("document", "get"): return t("Wants to get the document \(name).", "Vil hente dokumentet \(name).")
    case ("whoami", _), ("signin", _): return t("Wants to check the sign-in.", "Vil sjekke innloggingen.")
    default: return t("Wants to use 1Password for: \(first) \(second)", "Vil bruke 1Password til: \(first) \(second)")
    }
}

/// How much the command can do. It comes from the command itself, never from the caller's own words.
enum Reach { case names, secrets, change, delete, other }
let reach: Reach = {
    let first = commandWords.first ?? "", second = commandWords.dropFirst().first ?? ""
    switch (first, second) {
    case (_, "delete"): return .delete
    case (_, "create"), (_, "edit"), (_, "move"), (_, "share"), (_, "grant"), (_, "revoke"): return .change
    case ("whoami", _), (_, "list"): return .names
    case ("read", _), ("run", _), ("inject", _), ("item", "get"), ("document", "get"): return .secrets
    default: return .other
    }
}()
let badge: (String, NSColor)? = {
    switch reach {
    case .names: return (t("Names only", "Bare navn"), .systemGreen)
    case .secrets: return (t("Can read secrets", "Kan lese hemmeligheter"), .systemOrange)
    case .change: return (t("Makes changes", "Gjør endringer"), .systemOrange)
    case .delete: return (t("Deletes", "Sletter"), .systemRed)
    case .other: return nil
    }
}()

/// The outermost app, such as Claude or Terminal.
@Sendable func appPath(_ parents: [Proc]) -> String? {
    for p in parents.reversed() {
        if let r = p.path.range(of: ".app/") { return p.path[..<r.lowerBound] + ".app" }
    }
    return nil
}

func appName(_ parents: [Proc]) -> String? {
    for p in parents.reversed() {
        if let r = p.path.range(of: ".app/") {
            return ((String(p.path[..<r.lowerBound])) as NSString).lastPathComponent
        }
    }
    return nil
}

/// The nearest parent that is a script file or a program other than a plain shell.
func caller(_ parents: [Proc]) -> String? {
    let shells: Set = ["zsh", "bash", "sh", "login", "env"]
    for p in parents {
        let name = (p.path as NSString).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if p.path.contains(".app/") { return nil }
        if !shells.contains(name) && !["node", "python3", "Python", "bun", "deno"].contains(name) { return name }
        let words = p.args.split(separator: " ").dropFirst().map(String.init)
        if let script = words.first(where: { !$0.hasPrefix("-") }), !words.contains("-c"), !words.contains("-lc") {
            return (script as NSString).lastPathComponent
        }
    }
    return nil
}

let parents = ancestors(of: target)
let app = appName(parents) ?? t("Unknown program", "Ukjent program")
let title = env["OP_WHY_TITLE"].flatMap { $0.isEmpty ? nil : $0 } ?? sessionTitle()
let stated = env["OP_REASON"].flatMap { $0.isEmpty ? nil : $0 }
let folder = (FileManager.default.currentDirectoryPath as NSString).abbreviatingWithTildeInPath

let whyKey = t("In short", "Kort fortalt"), commandKey = t("Command", "Kommando")
var rows: [(String, String)] = [(whyKey, stated ?? summary())]
if let d = claudeDescription(parents) { rows.append((t("Step", "Steg"), d)) }
rows.append((commandKey, safeArguments()))
if let c = caller(parents) { rows.append((t("Script", "Skript"), c)) }
if !folder.contains("scratch-workspaces") { rows.append((t("Folder", "Mappe"), folder)) }
let heading = title ?? (env["CLAUDECODE"] != nil ? t("Claude session without a title", "Claude-økt uten tittel") : app)

if env["OP_WHY_TEXT"] != nil {   // for tests: print, no window
    print(heading); print(app); if let badge { print("[\(badge.0)]") }; rows.forEach { print("\($0.0): \($0.1)") }
    exit(0)
}

// MARK: panel

final class Card: NSPanel {
    override var canBecomeKey: Bool { false }
    override func mouseDown(with event: NSEvent) { NSApp.terminate(nil) }
}

/// Requests at the same time get a place each.
@Sendable func takeSlot() -> Int {
    for i in 0..<5 {
        let fd = open(NSTemporaryDirectory() + "op-why-\(i).lock", O_CREAT | O_RDWR, 0o600)
        if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 { return i }
        if fd >= 0 { close(fd) }
    }
    return 0
}

@MainActor enum UI {
    static func label(_ s: String, _ font: NSFont, _ color: NSColor, lines: Int, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = font; l.textColor = color; l.isSelectable = false
        l.maximumNumberOfLines = lines
        l.cell?.truncatesLastVisibleLine = true
        l.preferredMaxLayoutWidth = width
        return l
    }
}

/// A see-through colour that follows light and dark mode. `withAlphaComponent` alone fixes the mode it is made in.
@Sendable func faded(_ color: NSColor, _ alpha: CGFloat) -> NSColor {
    NSColor(name: nil) { look in
        var result = color
        look.performAsCurrentDrawingAppearance { result = color.withAlphaComponent(alpha) }
        return result
    }
}

/// A rounded box in a colour that follows light and dark mode.
final class Box: NSView {
    let fill: NSColor, radius: CGFloat
    init(_ content: NSView, fill: NSColor, radius: CGFloat, x: CGFloat, y: CGFloat) {
        self.fill = fill; self.radius = radius
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: y), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -y),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: x), content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -x),
        ])
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// The 1Password prompt on the screen, in AppKit coordinates. Name, size and place of a window need no permission.
/// Other 1Password windows are at the normal level, wider or lower than the prompt.
@MainActor func promptFrame() -> NSRect? {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in windows where w["kCGWindowOwnerName"] as? String == "1Password" && (w["kCGWindowLayer"] as? Int ?? 0) > 0 {
        guard let d = w["kCGWindowBounds"] as? NSDictionary, let b = CGRect(dictionaryRepresentation: d),
              (300...520).contains(b.width), b.height >= 200 else { continue }
        return NSRect(x: b.minX, y: NSScreen.screens[0].frame.maxY - b.maxY, width: b.width, height: b.height)
    }
    return nil
}

@MainActor extension UI {
    /// The first panel goes right above the prompt, or below it when there is no room. The others go along the right edge.
    static func place(_ size: NSSize, slot: Int) -> NSRect {
        let prompt = promptFrame()
        let point = prompt.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        var origin = NSPoint(x: area.midX - size.width / 2, y: area.maxY - size.height - 4)
        if slot > 0 {
            origin = NSPoint(x: area.maxX - size.width - 10, y: origin.y - CGFloat(slot) * (size.height + 8))
        } else if let prompt {
            let fits = prompt.maxY + 6 + size.height <= area.maxY
            origin.x = min(max(prompt.midX - size.width / 2, area.minX + 4), area.maxX - size.width - 4)
            origin.y = fits ? prompt.maxY + 6 : max(prompt.minY - 6 - size.height, area.minY + 4)
        }
        return NSRect(origin: origin, size: size)
    }
}

@MainActor func showPanel() {
    if let look = env["OP_WHY_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }   // for tests
    let clock = DateFormatter(); clock.dateFormat = "HH:mm:ss"
    let width: CGFloat = 520, inset: CGFloat = 18, icon: CGFloat = 40, gap: CGFloat = 12
    let inner = width - 2 * inset, column = inner - icon - gap
    let quiet = faded(.labelColor, 0.68)

    // Who
    let picture = NSImageView(image: appPath(parents).map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage(named: NSImage.cautionName)!)
    picture.widthAnchor.constraint(equalToConstant: icon).isActive = true
    picture.heightAnchor.constraint(equalToConstant: icon).isActive = true
    let source = UI.label(app + t(" is asking 1Password · ", " spør 1Password · ") + clock.string(from: Date()),
                       .systemFont(ofSize: 12), quiet, lines: 1, width: column)
    let top = NSStackView(views: [source])
    top.spacing = 8
    if let badge {
        let mark = Box(UI.label(badge.0, .systemFont(ofSize: 11, weight: .semibold), .labelColor, lines: 1, width: 200),
                       fill: faded(badge.1, 0.3), radius: 5, x: 7, y: 2)
        mark.widthAnchor.constraint(equalToConstant: ceil(mark.subviews[0].intrinsicContentSize.width) + 14).isActive = true
        source.setContentHuggingPriority(.init(1), for: .horizontal)
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(mark)
    }
    top.widthAnchor.constraint(equalToConstant: column).isActive = true
    let who = NSStackView(views: [top, UI.label(heading, .systemFont(ofSize: 17, weight: .semibold), .labelColor, lines: 2, width: column)])
    who.orientation = .vertical; who.alignment = .leading; who.spacing = 2
    let header = NSStackView(views: [picture, who])
    header.alignment = .centerY; header.spacing = gap

    // Why, and exactly what
    let why = UI.label(rows[0].1, .systemFont(ofSize: 14), .labelColor, lines: 3, width: inner)
    // A word joiner after each hyphen keeps a flag on one line.
    let text = safeArguments().replacingOccurrences(of: "-", with: "-\u{2060}")
    let command = Box(UI.label(text, .monospacedSystemFont(ofSize: 12, weight: .regular), .labelColor, lines: 4, width: inner - 20),
                      fill: faded(.labelColor, 0.08), radius: 7, x: 10, y: 7)
    command.widthAnchor.constraint(equalToConstant: inner).isActive = true
    let stack = NSStackView(views: [header, why, command])
    stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 11
    stack.edgeInsets = NSEdgeInsets(top: 15, left: inset, bottom: 15, right: inset)

    let details = rows.dropFirst().filter { $0.0 != commandKey }
    if !details.isEmpty {
        let list = NSStackView(views: details.map { key, value in
            let k = UI.label(key, .systemFont(ofSize: 12), quiet, lines: 1, width: 46)
            k.widthAnchor.constraint(equalToConstant: 46).isActive = true
            let row = NSStackView(views: [k, UI.label(value, .systemFont(ofSize: 12), .labelColor, lines: 2, width: inner - 54)])
            row.alignment = .firstBaseline; row.spacing = 8
            return row
        })
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 3
        stack.addArrangedSubview(list)
    }

    let back = NSVisualEffectView()
    back.material = .popover; back.state = .active; back.blendingMode = .behindWindow
    back.wantsLayer = true; back.layer?.cornerRadius = 16; back.layer?.masksToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    back.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
        back.widthAnchor.constraint(equalToConstant: width),
    ])
    let panel = Card(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.contentView = back
    panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
    panel.level = .screenSaver
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    let size = back.fittingSize
    let slot = takeSlot()
    panel.setFrame(UI.place(size, slot: slot), display: true)
    // Follow the prompt when it appears late or moves.
    Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
        MainActor.assumeIsolated {   // timers run on the main thread
            let frame = UI.place(size, slot: slot)
            if promptFrame() != nil, frame != panel.frame { panel.setFrame(frame, display: true) }
        }
    }
    panel.orderFrontRegardless()
    shown = panel
    if let file = env["OP_WHY_PICTURE"], let rep = back.bitmapImageRepForCachingDisplay(in: back.bounds) {   // for tests
        back.cacheDisplay(in: back.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }
}

var shown: NSPanel?
let nsapp = NSApplication.shared
nsapp.setActivationPolicy(.accessory)
let exitSource = DispatchSource.makeProcessSource(identifier: target, eventMask: .exit, queue: .main)
exitSource.setEventHandler { exit(0) }
exitSource.resume()
if kill(target, 0) != 0 { exit(0) }
let isRun = commandWords.first == "run"
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
    let waited = -started.timeIntervalSinceNow
    guard waited >= showAfter, MainActor.assumeIsolated({ promptFrame() != nil }) || waited >= showAnyway else { return }
    timer.invalidate()
    if isRun && hasStartedProgram(target) { exit(0) }
    MainActor.assumeIsolated { showPanel() }
    if isRun { Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { _ in if hasStartedProgram(target) { exit(0) } } }
}
DispatchQueue.main.asyncAfter(deadline: .now() + hideAfter) { exit(0) }
nsapp.run()
