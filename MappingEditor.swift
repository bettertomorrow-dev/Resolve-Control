import AppKit
import CoreMIDI
import ApplicationServices

struct MappingShortcut: Codable, Equatable {
    let key: String
    let mods: [String]
    var label: String?
    var keyCode: UInt16?
    var virtualKey: CGKeyCode? {
        if let keyCode { return keyCode < 128 ? keyCode : nil }
        return Self.legacyKeys[key.lowercased()]
    }

    private static let legacyKeys: [String: UInt16] = {
        let rows: [(String, [UInt16])] = [
            ("asdfghjkl", [0, 1, 2, 3, 5, 4, 38, 40, 37]),
            ("qwertyuiop", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35]),
            ("zxcvbnm", [6, 7, 8, 9, 11, 45, 46]),
            ("1234567890", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]),
        ]
        var keys: [String: UInt16] = ["space": 49, "tab": 48, "return": 36, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126, "delete": 51,
            ",": 43, ".": 47, "/": 44, "\\": 42, "[": 33, "]": 30, "-": 27, "=": 24,
            ";": 41, "'": 39, "`": 50]
        for (row, codes) in rows {
            for (key, code) in zip(row, codes) { keys[String(key)] = code }
        }
        return keys
    }()

    var display: String { (mods + [key]).joined(separator: "+") }
}

struct WrappedJog: Codable, Equatable {
    let direction: Int
    let modulus: Int
    let maxDelta: Int
}

struct MappingControl: Codable {
    let label: String
    let bytes: [UInt8]
    var release: [UInt8]?
    var whileHeld: String?
    var shortcut: MappingShortcut?
    var wrap: WrappedJog?
}

struct DeviceMapping: Codable {
    var version = 1
    let device: String
    let uid: Int32
    var controls: [MappingControl] = []

    static func canonical(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count == 3, bytes[1] < 128, bytes[2] < 128 else { return nil }
        switch bytes[0] >> 4 {
        case 8: return [bytes[0], bytes[1], 0]
        case 9 where bytes[2] == 0: return [bytes[0] - 16, bytes[1], 0]
        case 9, 11, 14: return bytes
        default: return nil
        }
    }

    func validate() throws {
        func require(_ valid: Bool, _ message: String) throws {
            if !valid { throw MappingError(message: message) }
        }
        try require(version == 1 && uid != 0 && !device.isEmpty, "Invalid device mapping identity.")
        let labels = Set(controls.map(\.label))
        try require(labels.count == controls.count, "Control names must be unique.")
        let touches = Set(controls.filter { $0.release != nil }.map(\.label))
        var inputs: [[UInt8]: MappingControl] = [:]
        var wrapped: [[UInt8]: [Int: WrappedJog]] = [:]
        for control in controls {
            try require(!control.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "Invalid control name.")
            if let shortcut = control.shortcut {
                try require(!shortcut.key.isEmpty && shortcut.virtualKey != nil && Set(shortcut.mods).count == shortcut.mods.count &&
                    shortcut.mods.allSatisfy { ["cmd", "alt", "ctrl", "shift"].contains($0) },
                    "Invalid shortcut.")
            }
            if let wrap = control.wrap {
                let kind = control.bytes.first.map { $0 >> 4 }
                let validAddress = (kind == 11 && control.bytes.count == 2 && control.bytes[1] < 128)
                    || (kind == 14 && control.bytes.count == 1)
                let limit = kind == 14 ? 16384 : 128
                try require(validAddress && (3...limit).contains(wrap.modulus) &&
                    wrap.maxDelta >= 1 && wrap.maxDelta <= (wrap.modulus - 1) / 2 &&
                    [-1, 1].contains(wrap.direction) && control.release == nil && control.whileHeld == nil,
                    "Invalid wrapped jog.")
                let existing = wrapped[control.bytes, default: [:]]
                try require(existing[wrap.direction] == nil && existing.values.allSatisfy {
                    $0.modulus == wrap.modulus && $0.maxDelta == wrap.maxDelta
                }, "Conflicting wrapped jog.")
                wrapped[control.bytes, default: [:]][wrap.direction] = wrap
                continue
            }
            guard let input = Self.canonical(control.bytes) else {
                throw MappingError(message: "Invalid control.")
            }
            if let gate = control.whileHeld {
                try require(touches.contains(gate) && control.release == nil, "Invalid touch condition.")
            }
            var events = [input]
            if let release = control.release {
                guard input[0] >> 4 == 9, let up = Self.canonical(release),
                      up == [input[0] - 16, input[1], 0],
                      control.shortcut != nil else { throw MappingError(message: "Invalid note touch.") }
                events.append(up)
            }
            guard control.shortcut != nil else { continue }
            for event in events {
                if let existing = inputs[event] {
                    try require(existing.release == nil && control.release == nil &&
                        existing.shortcut?.virtualKey == control.shortcut?.virtualKey &&
                        Set(existing.shortcut?.mods ?? []) == Set(control.shortcut?.mods ?? []) &&
                        existing.whileHeld == control.whileHeld, "Conflicting MIDI input.")
                }
                inputs[event] = control
            }
        }
        for bytes in inputs.keys {
            let address = Array(bytes.prefix(bytes[0] >> 4 == 14 ? 1 : 2))
            try require(wrapped[address] == nil, "Wrapped jog overlaps exact input.")
        }
    }

    func write(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

struct MappingError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class MappingEditor: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 380),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let status = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "Preview only • No keystrokes sent")
    let devices = NSPopUpButton()
    var deviceChanged: ((Int) -> Void)?
    let bridge = MappingBridge()
    private let bridgeButton = NSButton(title: "Enable Resolve Bridge…", target: nil, action: nil)
    private var focusObserver: Any?
    private let name = NSTextField(string: "")
    private let learned = NSTextField(labelWithString: "No gesture captured")
    private let tabs = NSTabView()
    private let mode = NSPopUpButton()
    private let modulus = NSTextField(string: "128")
    private let maxDelta = NSTextField(string: "8")
    private let wrapOptions = NSStackView()
    private let touch = NSPopUpButton()
    private let mappingRows = NSStackView()
    private let mappingEditor = NSStackView()
    private let editingTitle = NSTextField(wrappingLabelWithString: "")
    private var selectedControl: Int?
    private var mappingRowViews: [(row: NSStackView, label: NSTextField, actions: NSStackView)] = []
    private let shortcutLabel = NSTextField(string: "")
    private let shortcutDisplay = NSTextField(labelWithString: "No shortcut captured")
    private var draft: [UInt8]?
    private var learning = false
    private var capturingShortcut = false
    private var shortcut: MappingShortcut?
    private var mapping: DeviceMapping?
    private var file: URL?
    private lazy var previewBridge = MappingBridge(target: { [weak self] in self?.window.isKeyWindow == true ? 0 : nil },
        deliver: { _, _, _ in }, report: { [weak self] control, phase, shortcut in
            self?.showPreview(control, phase, shortcut)
        })
    private var directory: URL
    private var monitor: Any?
    private var endpoint: MIDIEndpointRef = 0

    init(directory: URL) {
        self.directory = directory
        super.init()
        window.title = "MIDI Mapper · Controls & Mappings"
        window.delegate = self
        window.isReleasedWhenClosed = false
        name.placeholderString = "Control name"
        shortcutLabel.placeholderString = "Optional mapping label"
        mode.addItems(withTitles: ["Exact event", "Note release", "Note touch · hold K",
                                   "Wrapped jog · increasing", "Wrapped jog · decreasing"])
        mode.target = self
        mode.action = #selector(updateMode)
        for (label, field) in [("Modulus", modulus), ("Max step", maxDelta)] {
            wrapOptions.addArrangedSubview(NSTextField(labelWithString: label))
            field.widthAnchor.constraint(equalToConstant: 55).isActive = true
            wrapOptions.addArrangedSubview(field)
        }
        wrapOptions.isHidden = true
        func tab(_ title: String, _ rows: [NSView]) {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            let stack = NSStackView(views: rows)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            let view = NSView()
            view.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -14),
            ])
            item.view = view
            tabs.addTabViewItem(item)
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            NSButton(title: title, target: self, action: action)
        }
        tab("Controls", [
            NSTextField(labelWithString: "Choose a gesture, click Learn, then operate the MIDI control."),
            NSStackView(views: [button("Learn", #selector(learn)), learned]),
            NSStackView(views: [name, mode]),
            NSStackView(views: [NSTextField(labelWithString: "Rotation condition"), touch]),
            wrapOptions,
            button("Save Control", #selector(saveControl)),
        ])
        let mappingScroll = NSScrollView()
        mappingScroll.hasVerticalScroller = true
        mappingScroll.drawsBackground = false
        mappingScroll.autohidesScrollers = true
        let mappingDocument = NSView()
        mappingScroll.documentView = mappingDocument
        mappingDocument.translatesAutoresizingMaskIntoConstraints = false
        mappingRows.translatesAutoresizingMaskIntoConstraints = false
        mappingRows.orientation = .vertical
        mappingRows.alignment = .leading
        mappingRows.spacing = 4
        mappingDocument.addSubview(mappingRows)
        NSLayoutConstraint.activate([
            mappingDocument.widthAnchor.constraint(equalTo: mappingScroll.contentView.widthAnchor),
            mappingRows.topAnchor.constraint(equalTo: mappingDocument.topAnchor),
            mappingRows.leadingAnchor.constraint(equalTo: mappingDocument.leadingAnchor),
            mappingRows.trailingAnchor.constraint(equalTo: mappingDocument.trailingAnchor, constant: -12),
            mappingRows.bottomAnchor.constraint(equalTo: mappingDocument.bottomAnchor),
            mappingScroll.heightAnchor.constraint(equalToConstant: 104),
        ])
        mappingEditor.orientation = .vertical
        mappingEditor.alignment = .leading
        mappingEditor.spacing = 4
        mappingEditor.addArrangedSubview(editingTitle)
        mappingEditor.addArrangedSubview(NSStackView(views: [
            button("Capture Shortcut", #selector(captureShortcut)), shortcutDisplay,
        ]))
        mappingEditor.addArrangedSubview(NSStackView(views: [
            shortcutLabel, button("Save Mapping", #selector(saveMapping)),
        ]))
        mappingEditor.isHidden = true
        tab("Mappings", [mappingScroll, mappingEditor])
        if let page = tabs.tabViewItem(at: 1).view {
            mappingScroll.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -28).isActive = true
            mappingEditor.widthAnchor.constraint(equalTo: mappingScroll.widthAnchor).isActive = true
        }
        for field in [name, shortcutLabel] {
            field.widthAnchor.constraint(equalToConstant: 190).isActive = true
        }
        devices.target = self
        devices.action = #selector(selectDevice)
        bridgeButton.target = self
        bridgeButton.action = #selector(toggleBridge)
        let toolbar = NSStackView(views: [devices, bridgeButton])
        let content = NSStackView(views: [toolbar, status, tabs, preview])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        tabs.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        tabs.heightAnchor.constraint(equalToConstant: 240).isActive = true
        window.contentView = content
        window.contentMinSize = NSSize(width: 480, height: 380)
        focusObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.bridge.focusChanged() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.capturingShortcut else { return event }
            self.capturingShortcut = false
            let special: [UInt16: String] = [36: "return", 48: "tab", 49: "space", 51: "delete",
                                           53: "escape", 123: "left", 124: "right", 125: "down", 126: "up"]
            guard let key = special[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased(),
                  key.count == 1 && key.utf8.count == 1 || special[event.keyCode] != nil,
                  key.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) else {
                self.status.stringValue = "Shortcut key is unsupported."
                return nil
            }
            let flags: [(NSEvent.ModifierFlags, String)] = [
                (.command, "cmd"), (.option, "alt"), (.control, "ctrl"), (.shift, "shift"),
            ]
            self.shortcut = MappingShortcut(key: key, mods: flags.filter {
                event.modifierFlags.contains($0.0)
            }.map { $0.1 }, keyCode: event.keyCode)
            self.shortcutDisplay.stringValue = self.shortcut?.display ?? ""
            return nil
        }
    }

    func updateDevices(_ titles: [String], selection: Int) {
        let items = titles.enumerated().map { index, title in index == 0 ? title : "\(index). \(title)" }
        if devices.itemTitles != items {
            devices.removeAllItems()
            devices.addItems(withTitles: items)
        }
        devices.selectItem(at: selection)
    }

    @objc private func selectDevice() { deviceChanged?(devices.indexOfSelectedItem) }

    @objc private func toggleBridge() {
        if bridge.enabled { stopBridge(); return }
        guard mapping?.controls.contains(where: { $0.shortcut != nil }) == true, endpoint != 0 else {
            status.stringValue = "Select a device and save a mapping first."
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "Enable shortcuts in DaVinci Resolve?"
        confirm.informativeText = "Open a copy of your timeline and close any other MIDI bridge first. Shortcuts are sent while Resolve is the active app."
        confirm.addButton(withTitle: "Enable Bridge")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        guard AXIsProcessTrusted() else {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            status.stringValue = "Grant MIDI Mapper Accessibility access, then enable the bridge again."
            return
        }
        bridge.arm()
        bridgeButton.title = "Stop Resolve Bridge"
        status.stringValue = "Bridge enabled · Activate Resolve to use shortcuts."
    }

    func stopBridge() {
        let wasEnabled = bridge.enabled
        bridge.stop()
        bridgeButton.title = "Enable Resolve Bridge…"
        if wasEnabled { status.stringValue = "Bridge stopped." }
    }

    func show(source: MIDIEndpointRef) {
        connect(source)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func connect(_ source: MIDIEndpointRef) {
        guard source != endpoint || mapping == nil else { return }
        endpoint = source
        stopBridge()
        reset()
        mapping = nil
        file = nil
        draft = nil
        learned.stringValue = "No gesture captured"
        learning = false
        capturingShortcut = false
        defer { render() }
        var uid: Int32 = 0
        guard source != 0, MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uid) == noErr,
              uid != 0 else {
            status.stringValue = "Choose a connected MIDI device."
            return
        }
        load(device: deviceName(source), uid: uid)
    }

    private func load(device: String, uid: Int32) {
        let url = directory.appendingPathComponent("device-\(uid).json")
        do {
            var next = DeviceMapping(device: device, uid: uid)
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                // Keep unsupported fields intact by failing closed.
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let knownFields: Set<String> = ["label", "bytes", "release", "whileHeld", "shortcut", "wrap"]
                guard let object, Set(object.keys) == ["version", "device", "uid", "controls"],
                      let controls = object["controls"] as? [[String: Any]],
                      controls.allSatisfy({ Set($0.keys).isSubset(of: knownFields) }) else {
                    throw MappingError(message: "This file uses controls the prototype cannot edit.")
                }
                next = try JSONDecoder().decode(DeviceMapping.self, from: data)
                guard next.uid == uid, next.device == device else {
                    throw MappingError(message: "Device identity does not match the saved mapping.")
                }
            }
            try next.validate()
            mapping = next
            file = url
            status.stringValue = "Ready to learn MIDI"
        } catch { status.stringValue = error.localizedDescription }
    }

    func showDemo() throws {
        let play = MappingControl(label: "Play", bytes: [144, 1, 127],
                                  shortcut: MappingShortcut(key: "space", mods: []))
        let touch = MappingControl(label: "Jog touch", bytes: [144, 2, 127], release: [128, 2, 0],
                                   shortcut: MappingShortcut(key: "k", mods: []))
        let rotate = MappingControl(label: "Jog clockwise on the right wheel", bytes: [176, 3, 1], whileHeld: touch.label,
                                    shortcut: MappingShortcut(key: "l", mods: []))
        let next = DeviceMapping(device: "Synthetic MIDI", uid: 1, controls: [play, touch, rotate])
        try next.validate()
        mapping = next
        render()
        tabs.selectTabViewItem(at: 1)
        if CommandLine.arguments.contains("--narrow") {
            window.setContentSize(NSSize(width: 480, height: 380))
        }
        status.stringValue = "Synthetic MIDI demo"
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let events: [[UInt8]] = [play.bytes, touch.bytes, rotate.bytes, [128, 2, 0]]
        for (index, event) in events.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index + 1) * 2) { [weak self] in
                self?.receive(event)
            }
        }
    }

    private func render(select index: Int? = nil) {
        touch.removeAllItems()
        touch.addItem(withTitle: "Always")
        for control in mapping?.controls ?? [] where control.release != nil {
            touch.addItem(withTitle: control.label)
        }
        renderMappingRows()
        selectControl(index)
    }

    private func renderMappingRows() {
        for view in mappingRows.arrangedSubviews { view.removeFromSuperview() }
        mappingRowViews.removeAll()
        for (index, control) in (mapping?.controls ?? []).enumerated() {
            let shortcut = control.shortcut?.display ?? "Unassigned"
            let action = control.release == nil ? shortcut : "Hold \(shortcut)"
            let condition = control.whileHeld.map { " while holding \($0)" } ?? ""
            let label = NSTextField(wrappingLabelWithString: "\(control.label)  →  \(action)\(condition)")
            let edit = NSButton(title: "Edit", target: self, action: #selector(editMapping(_:)))
            let remove = NSButton(title: "Remove", target: self, action: #selector(deleteMapping(_:)))
            edit.tag = index
            remove.tag = index
            edit.controlSize = .small
            remove.controlSize = .small
            remove.isEnabled = control.shortcut != nil && control.release == nil
            let actions = NSStackView(views: [edit, remove])
            let row = NSStackView(views: [label, actions])
            row.spacing = 6
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            mappingRows.addArrangedSubview(row)
            mappingRowViews.append((row, label, actions))
        }
        if mappingRowViews.isEmpty {
            mappingRows.addArrangedSubview(NSTextField(labelWithString: "Learn a control to add a mapping."))
        }
        layoutMappingRows()
    }

    private func layoutMappingRows() {
        let availableWidth = window.contentLayoutRect.width - 92
        for (row, label, actions) in mappingRowViews {
            let font = label.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let textWidth = (label.stringValue as NSString).size(withAttributes: [.font: font]).width
            let fits = ceil(textWidth) + actions.fittingSize.width + row.spacing + 4 <= availableWidth
            row.orientation = fits ? .horizontal : .vertical
            row.alignment = fits ? .centerY : .leading
            label.preferredMaxLayoutWidth = fits ? 0 : availableWidth
        }
    }

    func windowDidResize(_ notification: Notification) {
        layoutMappingRows()
    }

    @objc private func editMapping(_ sender: NSButton) {
        selectControl(sender.tag)
    }

    private func selectControl(_ index: Int?) {
        capturingShortcut = false
        selectedControl = index
        let control = index.flatMap { mapping?.controls[$0] }
        mappingEditor.isHidden = control == nil
        editingTitle.stringValue = control?.label ?? ""
        shortcut = control?.shortcut
        shortcutDisplay.stringValue = shortcut?.display ?? "No shortcut captured"
        shortcutLabel.stringValue = shortcut?.label ?? ""
    }

    @objc private func updateMode() {
        let wrapped = mode.indexOfSelectedItem >= 3
        wrapOptions.isHidden = !wrapped
        touch.isEnabled = !wrapped && mode.indexOfSelectedItem != 2
        draft = nil
        learning = false
        learned.stringValue = "No gesture captured"
    }

    @objc private func learn() {
        guard mapping != nil else { return }
        draft = nil
        learning = true
        learned.stringValue = "Operate the control now…"
    }

    @objc private func captureShortcut() {
        guard selectedControl != nil else { return }
        capturingShortcut = true
        shortcutDisplay.stringValue = "Press a keyboard shortcut…"
    }

    @objc private func saveControl() {
        guard var next = mapping, let draft else { return }
        let enteredName = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = enteredName.isEmpty ? "Control \(next.controls.count + 1)" : enteredName
        var control = MappingControl(label: label, bytes: draft)
        if mode.indexOfSelectedItem == 2, draft[0] >> 4 == 9 {
            control.release = [draft[0] - 16, draft[1], 0]
            control.shortcut = MappingShortcut(key: "k", mods: [])
        } else if mode.indexOfSelectedItem == 2 {
            status.stringValue = "Learn a note press for touch-down."
            return
        } else if mode.indexOfSelectedItem >= 3 {
            guard let modulus = Int(modulus.stringValue), let limit = Int(maxDelta.stringValue) else {
                status.stringValue = "Enter integer wrap settings."
                return
            }
            control = MappingControl(label: label, bytes: Array(draft.prefix(draft[0] >> 4 == 14 ? 1 : 2)),
                wrap: WrappedJog(direction: mode.indexOfSelectedItem == 3 ? 1 : -1,
                                 modulus: modulus, maxDelta: limit))
        } else if touch.indexOfSelectedItem > 0 {
            control.whileHeld = touch.titleOfSelectedItem
        }
        next.controls.append(control)
        if persist(next) {
            name.stringValue = ""
            self.draft = nil
            learned.stringValue = "No gesture captured"
            render(select: next.controls.count - 1)
            if control.release == nil { tabs.selectTabViewItem(at: 1) }
        }
    }

    @objc private func saveMapping() {
        guard var next = mapping, let index = selectedControl, var shortcut else { return }
        shortcut.label = shortcutLabel.stringValue.isEmpty ? nil : shortcutLabel.stringValue
        next.controls[index].shortcut = shortcut
        if persist(next) {
            renderMappingRows()
            selectControl(nil)
        }
    }

    @objc private func deleteMapping(_ sender: NSButton) {
        let index = sender.tag
        guard var next = mapping else { return }
        guard next.controls[index].release == nil else {
            status.stringValue = "The touch control requires its hold shortcut."
            return
        }
        next.controls[index].shortcut = nil
        if persist(next) {
            renderMappingRows()
            if selectedControl == index { selectControl(nil) }
        }
    }

    private func persist(_ next: DeviceMapping) -> Bool {
        guard let file else { return false }
        do {
            try next.write(to: file)
            stopBridge()
            mapping = next
            reset()
            status.stringValue = "Saved"
            return true
        } catch {
            status.stringValue = error.localizedDescription
            return false
        }
    }

    func receive(_ packet: [UInt8]) {
        guard let mapping, let bytes = DeviceMapping.canonical(packet) else { return }
        bridge.receive(bytes, mapping: mapping)
        guard window.isKeyWindow else { return }
        if learning && (mode.indexOfSelectedItem != 1 || bytes[0] >> 4 == 8) {
            learning = false
            draft = bytes
            learned.stringValue = hex(bytes)
        }
        previewBridge.arm()
        previewBridge.receive(bytes, mapping: mapping)
    }

    private func showPreview(_ control: MappingControl, _ phase: String, _ shortcut: MappingShortcut) {
        preview.stringValue = "\(control.label) → \(phase) \(shortcut.display)  •  Preview only"
    }

    func reset() {
        if previewBridge.hasHeldKeys { preview.stringValue = "Released held shortcuts • Preview only" }
        previewBridge.stop()
    }

    func windowWillClose(_ notification: Notification) { stopBridge() }

    func windowDidResignKey(_ notification: Notification) {
        learning = false
        capturingShortcut = false
        reset()
    }
}
