import AppKit
import CoreMIDI

struct MappingShortcut: Codable, Equatable {
    let key: String
    let mods: [String]
    var label: String?
    var display: String { (mods + [key]).joined(separator: "+") }
}

struct MappingControl: Codable {
    let label: String
    let bytes: [UInt8]
    var release: [UInt8]?
    var whileHeld: String?
    var shortcut: MappingShortcut?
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
        for control in controls {
            guard let input = Self.canonical(control.bytes), !control.label.isEmpty else {
                throw MappingError(message: "Invalid control.")
            }
            if let shortcut = control.shortcut {
                try require(!shortcut.key.isEmpty && Set(shortcut.mods).count == shortcut.mods.count &&
                    shortcut.mods.allSatisfy { ["cmd", "alt", "ctrl", "shift"].contains($0) },
                    "Invalid shortcut.")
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
                        existing.shortcut?.display == control.shortcut?.display &&
                        existing.whileHeld == control.whileHeld, "Conflicting MIDI input.")
                }
                inputs[event] = control
            }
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
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 330),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let status = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "Preview only • No keystrokes sent")
    private let name = NSTextField(string: "")
    private let learned = NSTextField(labelWithString: "No gesture captured")
    private let mode = NSPopUpButton()
    private let touch = NSPopUpButton()
    private let controls = NSPopUpButton()
    private let shortcutLabel = NSTextField(string: "")
    private let shortcutDisplay = NSTextField(labelWithString: "No shortcut captured")
    private var draft: [UInt8]?
    private var learning = false
    private var capturingShortcut = false
    private var shortcut: MappingShortcut?
    private var mapping: DeviceMapping?
    private var file: URL?
    private var held = Set<String>()
    private var directory: URL
    private var monitor: Any?
    private var endpoint: MIDIEndpointRef = 0

    init(directory: URL) {
        self.directory = directory
        super.init()
        window.title = "Controls & Mappings"
        window.delegate = self
        window.isReleasedWhenClosed = false
        name.placeholderString = "Control name"
        shortcutLabel.placeholderString = "Optional mapping label"
        mode.addItems(withTitles: ["Exact event", "Note release", "Note touch · hold K"])
        let tabs = NSTabView()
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
            NSTextField(labelWithString: "Learn a press, release, or one direction of a relative jog."),
            NSStackView(views: [button("Learn", #selector(learn)), learned]),
            NSStackView(views: [name, mode]),
            NSStackView(views: [NSTextField(labelWithString: "Rotation condition"), touch]),
            button("Save Control", #selector(saveControl)),
        ])
        tab("Mappings", [
            controls,
            NSStackView(views: [button("Capture Shortcut", #selector(captureShortcut)), shortcutDisplay]),
            shortcutLabel,
            NSStackView(views: [button("Save Mapping", #selector(saveMapping)),
                                button("Delete Mapping", #selector(deleteMapping))]),
        ])
        for field in [name, shortcutLabel] {
            field.widthAnchor.constraint(equalToConstant: 230).isActive = true
        }
        controls.target = self
        controls.action = #selector(selectControl)
        let content = NSStackView(views: [status, tabs, preview])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        tabs.widthAnchor.constraint(equalToConstant: 618).isActive = true
        tabs.heightAnchor.constraint(equalToConstant: 240).isActive = true
        window.contentView = content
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
            }.map { $0.1 })
            self.shortcutDisplay.stringValue = self.shortcut?.display ?? ""
            return nil
        }
    }

    func show(source: MIDIEndpointRef) {
        connect(source)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func connect(_ source: MIDIEndpointRef) {
        guard source != endpoint || mapping == nil else { return }
        endpoint = source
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
            status.stringValue = "Connect one Traktor in MIDI mode."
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
                let knownFields: Set<String> = ["label", "bytes", "release", "whileHeld", "shortcut"]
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
        let rotate = MappingControl(label: "Jog clockwise", bytes: [176, 3, 1], whileHeld: touch.label,
                                    shortcut: MappingShortcut(key: "l", mods: []))
        let next = DeviceMapping(device: "Synthetic MIDI", uid: 1, controls: [play, touch, rotate])
        try next.validate()
        mapping = next
        render()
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

    private func render(select index: Int = 0) {
        controls.removeAllItems()
        touch.removeAllItems()
        touch.addItem(withTitle: "Always")
        for control in mapping?.controls ?? [] {
            controls.addItem(withTitle: control.label)
            if control.release != nil { touch.addItem(withTitle: control.label) }
        }
        if index < controls.numberOfItems { controls.selectItem(at: index) }
        selectControl()
    }

    @objc private func selectControl() {
        let index = controls.indexOfSelectedItem
        shortcut = index >= 0 ? mapping?.controls[index].shortcut : nil
        shortcutDisplay.stringValue = shortcut?.display ?? "No shortcut captured"
        shortcutLabel.stringValue = shortcut?.label ?? ""
    }

    @objc private func learn() {
        guard mapping != nil else { return }
        learning = true
        learned.stringValue = "Operate the control now…"
    }

    @objc private func captureShortcut() {
        guard controls.indexOfSelectedItem >= 0 else { return }
        capturingShortcut = true
        shortcutDisplay.stringValue = "Press a keyboard shortcut…"
    }

    @objc private func saveControl() {
        guard var next = mapping, let draft else { return }
        var control = MappingControl(label: name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                     bytes: draft)
        if mode.indexOfSelectedItem == 2, draft[0] >> 4 == 9 {
            control.release = [draft[0] - 16, draft[1], 0]
            control.shortcut = MappingShortcut(key: "k", mods: [])
        } else if mode.indexOfSelectedItem == 2 {
            status.stringValue = "Learn a note press for touch-down."
            return
        } else if touch.indexOfSelectedItem > 0 {
            control.whileHeld = touch.titleOfSelectedItem
        }
        next.controls.append(control)
        if persist(next) {
            name.stringValue = ""
            self.draft = nil
            learned.stringValue = "No gesture captured"
            render(select: next.controls.count - 1)
        }
    }

    @objc private func saveMapping() {
        let index = controls.indexOfSelectedItem
        guard var next = mapping, index >= 0, var shortcut else { return }
        shortcut.label = shortcutLabel.stringValue.isEmpty ? nil : shortcutLabel.stringValue
        next.controls[index].shortcut = shortcut
        _ = persist(next)
    }

    @objc private func deleteMapping() {
        let index = controls.indexOfSelectedItem
        guard var next = mapping, index >= 0 else { return }
        guard next.controls[index].release == nil else {
            status.stringValue = "The touch control requires its hold shortcut."
            return
        }
        next.controls[index].shortcut = nil
        if persist(next) { selectControl() }
    }

    private func persist(_ next: DeviceMapping) -> Bool {
        guard let file else { return false }
        do {
            try next.write(to: file)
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
        guard window.isKeyWindow, let mapping, let bytes = DeviceMapping.canonical(packet) else { return }
        if learning && (mode.indexOfSelectedItem != 1 || bytes[0] >> 4 == 8) {
            learning = false
            draft = bytes
            learned.stringValue = hex(bytes)
        }
        for control in mapping.controls {
            guard let shortcut = control.shortcut else { continue }
            if control.release == bytes {
                if held.remove(control.label) != nil { showPreview(control, "release", shortcut) }
                return
            }
            guard DeviceMapping.canonical(control.bytes) == bytes else { continue }
            if control.release != nil {
                if held.insert(control.label).inserted { showPreview(control, "hold", shortcut) }
            } else if control.whileHeld.map(held.contains) ?? true {
                showPreview(control, "press", shortcut)
            }
        }
    }

    private func showPreview(_ control: MappingControl, _ phase: String, _ shortcut: MappingShortcut) {
        preview.stringValue = "\(control.label) → \(phase) \(shortcut.display)  •  Preview only"
    }

    func reset() {
        if !held.isEmpty { preview.stringValue = "Released held shortcuts • Preview only" }
        held.removeAll()
    }

    func windowDidResignKey(_ notification: Notification) {
        learning = false
        capturingShortcut = false
        reset()
    }
}
