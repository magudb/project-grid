// cc-menubar — Claude workspace indicator in the macOS menu bar.
//
// The macOS answer to the waybar pill. sketchybar is the obvious first guess and
// the wrong one: it is a *replacement* for the menu bar, so it competes with it
// for the same strip of pixels. Drawing over a fullscreen window there needs
// `topmost=on`, which also makes the bar swallow every click in that strip — the
// menu bar on a desktop space, an app's tab bar if you offset it down. There is
// no placement that avoids both.
//
// A menu bar extra sidesteps all of it. macOS reveals status items with the menu
// bar, including over fullscreen apps, and never lets one steal a click from the
// app underneath.
//
// Reads exactly the same per-pane files as the tmux HUD and the waybar module:
//   $CC_PANE_DIR/<pane>.claude   model, effort, context, task, cost, limits
//   $CC_PANE_DIR/<pane>.state    working / waiting / idle
//
// No app bundle: setActivationPolicy(.accessory) gives a status item and no Dock
// icon from a plain compiled binary.
//
// Build:  swiftc -O -o ~/.local/bin/cc-menubar cc-menubar.swift

import AppKit

// MARK: - Colours, matching config/waybar.style.css

enum Palette {
    static let idle    = NSColor(srgbRed: 0x6a/255.0, green: 0x7a/255.0, blue: 0x71/255.0, alpha: 1)
    static let working = NSColor(srgbRed: 0x8b/255.0, green: 0xc3/255.0, blue: 0x4a/255.0, alpha: 1)
    static let turn    = NSColor(srgbRed: 0x7b/255.0, green: 0xa9/255.0, blue: 0xd6/255.0, alpha: 1)
    static let permBG  = NSColor(srgbRed: 0xe5/255.0, green: 0xc0/255.0, blue: 0x7b/255.0, alpha: 1)
    static let permFG  = NSColor(srgbRed: 0x1a/255.0, green: 0x14/255.0, blue: 0x03/255.0, alpha: 1)
}

// MARK: - State

struct Pane {
    var key = ""
    var repo = "", model = "", effort = "", ctx = "", task = ""
    var lim5h = "", lim7d = ""
    var ts = 0
    var state = "", tool = ""

    var mark: String {
        switch state {
        case "waiting": return tool == "permission" ? "needs you" : "your turn"
        case "working": return "working"
        default:        return "idle"
        }
    }
    var needsPermission: Bool { state == "waiting" && tool == "permission" }
    var needsReply: Bool      { state == "waiting" && tool != "permission" }
    var isWorking: Bool       { state == "working" }
}

// Same rule as bin/cc-pane-state, and it has to stay the same: a launchd-started
// process gets neither the shell's environment nor XDG_RUNTIME_DIR, so anything
// derived from $TMPDIR would silently disagree with what the hooks write.
func paneDir() -> URL {
    let env = ProcessInfo.processInfo.environment
    if let x = env["XDG_RUNTIME_DIR"], !x.isEmpty {
        return URL(fileURLWithPath: x).appendingPathComponent("cc-panes")
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cache/cc-panes")
}

func readKV(_ url: URL) -> [String: String] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var out: [String: String] = [:]
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        guard let eq = line.firstIndex(of: "=") else { continue }
        out[String(line[line.startIndex..<eq])] = String(line[line.index(after: eq)...])
    }
    return out
}

func loadPanes() -> [Pane] {
    let dir = paneDir()
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
    let now = Int(Date().timeIntervalSince1970)
    var panes: [Pane] = []

    for name in names.sorted() where name.hasSuffix(".claude") {
        let key = String(name.dropLast(".claude".count))
        let c = readKV(dir.appendingPathComponent(name))
        var p = Pane()
        p.key = key
        p.repo   = c["repo"] ?? ""
        p.model  = c["model"] ?? ""
        p.effort = c["effort"] ?? ""
        p.ctx    = c["ctx"] ?? ""
        p.task   = c["task"] ?? ""
        p.lim5h  = c["lim5h"] ?? ""
        p.lim7d  = c["lim7d"] ?? ""
        p.ts     = Int(c["ts"] ?? "0") ?? 0

        // Same 90-second staleness gate as the tmux border: a pane whose Claude
        // stopped reporting is gone, not idle.
        guard !p.repo.isEmpty, now - p.ts < 90 else { continue }

        let s = readKV(dir.appendingPathComponent("\(key).state"))
        p.state = s["state"] ?? ""
        p.tool  = s["tool"] ?? ""
        panes.append(p)
    }
    return panes
}

// MARK: - Controller

final class Controller: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var timer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var panes: [Pane] = []

    override init() {
        super.init()
        menu.delegate = self
        item.menu = menu
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        refresh()
        // A 2s poll is the safety net; the directory watch makes state changes
        // land immediately, the same way the hooks nudge tmux.
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        startWatching()
    }

    private func startWatching() {
        let dir = paneDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self] in self?.refresh() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    // MARK: badge

    private func refresh() {
        panes = loadPanes()

        guard !panes.isEmpty else {
            item.isVisible = false      // occupies no menu bar space at all
            return
        }
        item.isVisible = true

        let perm = panes.filter { $0.needsPermission }
        let turn = panes.filter { $0.needsReply }
        let busy = panes.filter { $0.isWorking }

        var text: String
        var fg: NSColor
        var bg: NSColor? = nil
        var bold = false

        if !perm.isEmpty {
            text = perm.map(\.repo).joined(separator: ", ")
            fg = Palette.permFG; bg = Palette.permBG; bold = true
        } else if !turn.isEmpty {
            text = turn.map(\.repo).joined(separator: ", ")
            fg = Palette.turn; bold = true
        } else if !busy.isEmpty {
            text = "\(busy.count)"
            fg = Palette.working
        } else {
            text = "\(panes.count)"
            fg = Palette.idle
        }

        let size: CGFloat = 13
        var attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: fg,
            .font: bold ? NSFont.systemFont(ofSize: size, weight: .semibold)
                        : NSFont.systemFont(ofSize: size, weight: .regular),
        ]
        if let bg { attrs[.backgroundColor] = bg }
        item.button?.attributedTitle = NSAttributedString(string: " ✻ \(text) ", attributes: attrs)
    }

    // MARK: menu — the waybar tooltip, as a real menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        refresh()

        let header = panes.count == 1 ? "Claude workspace — 1 pane"
                                      : "Claude workspace — \(panes.count) panes"
        menu.addItem(disabled(header, size: 12, weight: .semibold))

        for p in panes {
            var detail = "\(p.repo)  —  \(p.mark)"
            if !p.model.isEmpty {
                detail += "  ·  \(p.model)" + (p.effort.isEmpty ? "" : " \(p.effort)")
            }
            if !p.ctx.isEmpty { detail += "  ·  \(p.ctx)% ctx" }

            // Clicking a pane jumps straight to it, which the waybar tooltip
            // could not do — it was only ever text.
            let mi = NSMenuItem(title: "", action: #selector(jumpTo(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = p.key
            mi.attributedTitle = mono(detail, size: 12, color: colour(for: p))
            menu.addItem(mi)

            if !p.task.isEmpty {
                menu.addItem(disabled("     \(p.task)", size: 11,
                                      color: NSColor.secondaryLabelColor))
            }
        }

        if let lim = panes.last(where: { !$0.lim7d.isEmpty && $0.lim7d != "null" }) {
            menu.addItem(.separator())
            menu.addItem(disabled("usage   5h \(lim.lim5h)%   ·   7d \(lim.lim7d)%",
                                  size: 11, color: NSColor.secondaryLabelColor))
        }

        menu.addItem(.separator())
        let jump = NSMenuItem(title: "Jump to the pane waiting on you",
                              action: #selector(jumpToWaiting), keyEquivalent: "")
        jump.target = self
        jump.isEnabled = panes.contains { $0.needsPermission || $0.needsReply }
        menu.addItem(jump)

        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func colour(for p: Pane) -> NSColor {
        if p.needsPermission { return Palette.permBG }
        if p.needsReply      { return Palette.turn }
        if p.isWorking       { return Palette.working }
        return NSColor.labelColor
    }

    private func disabled(_ s: String, size: CGFloat,
                          weight: NSFont.Weight = .regular,
                          color: NSColor = .labelColor) -> NSMenuItem {
        let mi = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        mi.isEnabled = false
        mi.attributedTitle = NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
        return mi
    }

    private func mono(_ s: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: color,
        ])
    }

    // MARK: actions

    private func helper(_ name: String) -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/\(name)").path
    }

    private func run(_ path: String, _ args: [String] = []) {
        guard FileManager.default.isExecutableFile(atPath: path) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }

    @objc private func jumpTo(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let direct = helper("cc-goto-pane")
        if FileManager.default.isExecutableFile(atPath: direct) {
            run(direct, [key])
        } else {
            run(helper("cc-goto-waiting"))   // older install, no per-pane jump
        }
    }

    @objc private func jumpToWaiting() { run(helper("cc-goto-waiting")) }

    @objc private func quit() { NSApplication.shared.terminate(nil) }
}

// MARK: - main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // status item, no Dock icon, no bundle needed
let controller = Controller()
app.run()
