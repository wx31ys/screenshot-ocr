import AppKit
import Vision
import Carbon

final class ShortcutField: NSControl {
    override var stringValue: String { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setStroke(); bounds.insetBy(dx: 0.5, dy: 0.5).frame()
        (stringValue as NSString).draw(in: bounds.insetBy(dx: 8, dy: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor])
    }
    var onShortcut: ((UInt32, UInt32, String) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); stringValue = "请按新快捷键" }
    override func keyDown(with event: NSEvent) {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0; var label = ""
        if f.contains(.control) { mods |= UInt32(controlKey); label += "⌃ " }
        if f.contains(.option) { mods |= UInt32(optionKey); label += "⌥ " }
        if f.contains(.shift) { mods |= UInt32(shiftKey); label += "⇧ " }
        if f.contains(.command) { mods |= UInt32(cmdKey); label += "⌘ " }
        guard mods != 0, let key = event.charactersIgnoringModifiers, !key.isEmpty, key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { stringValue = "请按修饰键 + 字母或数字"; return }
        onShortcut?(UInt32(event.keyCode), mods, label + key.uppercased())
    }
}

final class CaptureOCR: NSObject, NSApplicationDelegate {
    var status: NSStatusItem!
    var busy = false
    var hotKey: EventHotKeyRef?
    var handler: EventHandlerRef?
    var settingsWindow: NSWindow!
    var shortcutField: ShortcutField!
    var shortcutItem: NSMenuItem!
    var activeKey: UInt32?
    var activeMods: UInt32?
    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let icon = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "截图识字") ?? NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "截图识字")
        icon?.isTemplate = true
        status.button?.image = icon
        status.button?.imagePosition = .imageLeading
        status.button?.toolTip = "截图识字"
        status.button?.title = ""
        buildWindow()
        let menu = NSMenu()
        let capture = NSMenuItem(title: "框选并复制文字", action: #selector(startCapture), keyEquivalent: "")
        capture.target = self; menu.addItem(capture)
        shortcutItem = NSMenuItem(title: "快捷键：⌃ ⌥ O", action: nil, keyEquivalent: "")
        menu.addItem(shortcutItem)
        let settings = NSMenuItem(title: "打开设置…", action: #selector(showSettings), keyEquivalent: "")
        settings.target = self; menu.addItem(settings); menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出截图识字", action: #selector(quit), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit); status.menu = menu
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ptr in
            guard let ptr = ptr else { return noErr }
            Unmanaged<CaptureOCR>.fromOpaque(ptr).takeUnretainedValue().startCapture()
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let saved = UserDefaults.standard
        let key = saved.object(forKey: "hotkeyCode") == nil ? UInt32(kVK_ANSI_O) : UInt32(saved.integer(forKey: "hotkeyCode"))
        let mods = saved.object(forKey: "hotkeyMods") == nil ? UInt32(controlKey | optionKey) : UInt32(saved.integer(forKey: "hotkeyMods"))
        let label = saved.string(forKey: "hotkeyLabel") ?? "⌃ ⌥ O"
        if !registerShortcut(key, mods, label) { shortcutField.stringValue = "快捷键不可用，请重新设置" }
        showSettings()
    }
    func buildWindow() {
        settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 250), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        settingsWindow.title = "截图识字"; settingsWindow.center(); settingsWindow.isReleasedWhenClosed = false
        let view = settingsWindow.contentView!
        let title = NSTextField(labelWithString: "截图识字")
        title.font = NSFont.boldSystemFont(ofSize: 24); title.frame = NSRect(x: 28, y: 188, width: 300, height: 32); view.addSubview(title)
        let info = NSTextField(labelWithString: "框选屏幕文字，识别后自动复制。")
        info.textColor = .secondaryLabelColor; info.frame = NSRect(x: 28, y: 158, width: 360, height: 22); view.addSubview(info)
        let label = NSTextField(labelWithString: "快捷键")
        label.frame = NSRect(x: 28, y: 111, width: 65, height: 22); view.addSubview(label)
        shortcutField = ShortcutField(frame: NSRect(x: 98, y: 107, width: 285, height: 28))
        shortcutField.setAccessibilityElement(true); shortcutField.setAccessibilityLabel("快捷键输入框")
        shortcutField.onShortcut = { [weak self] key, mods, label in
            guard let self = self else { return }
            if self.registerShortcut(key, mods, label) {
                UserDefaults.standard.set(Int(key), forKey: "hotkeyCode"); UserDefaults.standard.set(Int(mods), forKey: "hotkeyMods"); UserDefaults.standard.set(label, forKey: "hotkeyLabel")
                self.settingsWindow.makeFirstResponder(nil)
            } else { self.shortcutField.stringValue = "快捷键被占用，请重新输入" }
        }
        view.addSubview(shortcutField)
        let hint = NSTextField(labelWithString: "点击上方输入框，再按下想使用的组合键。")
        hint.textColor = .secondaryLabelColor; hint.font = .systemFont(ofSize: 12); hint.frame = NSRect(x: 98, y: 83, width: 290, height: 20); view.addSubview(hint)
        let button = NSButton(title: "开始截图识字", target: self, action: #selector(startCapture))
        button.bezelStyle = .rounded; button.frame = NSRect(x: 258, y: 25, width: 130, height: 32); view.addSubview(button)
    }
    func registerShortcut(_ key: UInt32, _ mods: UInt32, _ label: String) -> Bool {
        if activeKey == key && activeMods == mods { shortcutField.stringValue = label; return true }
        var replacement: EventHotKeyRef?
        let result = RegisterEventHotKey(key, mods, EventHotKeyID(signature: 0x4f435254, id: 2), GetApplicationEventTarget(), 0, &replacement)
        guard result == noErr else { return false }
        if let existing = hotKey { UnregisterEventHotKey(existing) }
        hotKey = replacement; activeKey = key; activeMods = mods; shortcutField.stringValue = label; shortcutItem.title = "快捷键：" + label
        return true
    }
    @objc func showSettings() {
        NSApp.activate(ignoringOtherApps: true); settingsWindow.makeKeyAndOrderFront(nil)
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func startCapture() {
        guard !busy else { return }
        busy = true
        settingsWindow.orderOut(nil)
        status.button?.toolTip = "框选文字…"
        let initial = NSPasteboard.general.changeCount
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-c", "-x"]
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { self?.captureFinished(code: p.terminationStatus, initial: initial) }
        }
        do { try process.run() } catch { finish("截图启动失败") }
    }
    func captureFinished(code: Int32, initial: Int) {
        let board = NSPasteboard.general
        guard code == 0, board.changeCount != initial, let image = NSImage(pasteboard: board), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { finish("已取消或截图失败"); return }
        let captured = board.changeCount
        status.button?.toolTip = "识别中…"
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            do {
                try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
                let result = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                DispatchQueue.main.async {
                    guard NSPasteboard.general.changeCount == captured else { self.finish("剪贴板已改变"); return }
                    guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { self.finish("未识别到文字"); return }
                    board.clearContents()
                    if board.setString(result, forType: .string) { self.finish("文字已复制 ✓") }
                    else { self.finish("复制失败") }
                }
            } catch { DispatchQueue.main.async { self.finish("识别失败") } }
        }
    }
    func finish(_ message: String) {
        busy = false; status.button?.toolTip = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if !self.busy { self.status.button?.toolTip = "截图识字" } }
    }
}
let app = NSApplication.shared
let delegate = CaptureOCR()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
