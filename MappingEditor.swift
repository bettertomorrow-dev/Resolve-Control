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
    var label: String
    let bytes: [UInt8]
    var release: [UInt8]?
    var whileHeld: String?
    var shortcut: MappingShortcut?
    var wrap: WrappedJog?
    var physicalControl: String?
    var physicalName: String { physicalControl ?? label }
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

final class MappingEditor: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 570),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let changeStatus = NSTextField(labelWithString: "")
    private var savedMapping: DeviceMapping?
    private var dirty = false {
        didSet {
            window.isDocumentEdited = dirty
            changeStatus.stringValue = dirty ? "Unsaved changes" : ""
            saveButton.isEnabled = dirty && file != nil
        }
    }
    private let status = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "Preview only • No keystrokes sent")
    let devices = NSPopUpButton()
    var deviceChanged: ((Int) -> Void)?
    let bridge = MappingBridge()
    private let bridgeButton = NSButton(title: "Enable Resolve Bridge…", target: nil, action: nil)
    private var focusObserver: Any?
    private let eventsTable = NSTableView()
    private let controlsTable = NSTableView()
    private var recentEvents: [[UInt8]] = []
    private var physicalNames: [String] = []
    private let tabs = NSTabView()
    private let mode = NSPopUpButton()
    private let modulus = NSTextField(string: "128")
    private let maxDelta = NSTextField(string: "8")
    private let wrapOptions = NSStackView()
    private let touch = NSPopUpButton()
    private let mappingsTable = NSTableView()
    private let availableGestures = NSPopUpButton()
    private let addMappingButton = NSButton(title: "Add Mapping", target: nil, action: nil)
    private var assignedIndices: [Int] = []
    private var proposedShortcut: MappingShortcut?
    private let mappingEditor = NSStackView()
    private let editingTitle = NSTextField(wrappingLabelWithString: "")
    private var selectedControl: Int?
    private let shortcutLabel = NSTextField(string: "")
    private let shortcutDisplay = NSTextField(labelWithString: "No shortcut captured")
    private var capturingShortcut = false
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
        shortcutLabel.placeholderString = "Optional mapping label"
        mode.addItems(withTitles: ["Exact events", "Note touch · hold K",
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
        func table(_ table: NSTableView, columns: [(String, CGFloat)], height: CGFloat) -> NSScrollView {
            for (title, width) in columns {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
                column.title = title
                column.width = width
                column.minWidth = title == "Actions" ? width : 70
                column.resizingMask = .autoresizingMask
                if title == "Actions" {
                    column.maxWidth = width
                    column.resizingMask = []
                }
                table.addTableColumn(column)
            }
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = true
            table.style = .plain
            table.rowHeight = 20
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.documentView = table
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
            return scroll
        }
        let eventList = table(eventsTable, columns: [("Live MIDI events", 275), ("Gesture", 160)], height: 120)
        let controlList = table(controlsTable, columns: [("Physical controls", 300), ("Gestures", 100)], height: 100)
        eventsTable.allowsMultipleSelection = true
        tab("Controls", [
            eventList,
            NSStackView(views: [mode, button("Create Control", #selector(createControl))]),
            NSStackView(views: [NSTextField(labelWithString: "Rotation condition"), touch]),
            wrapOptions,
            controlList,
            NSStackView(views: [button("Rename…", #selector(renameControl)),
                                button("Remove…", #selector(removeControl))]),
        ])
        if let page = tabs.tabViewItem(at: 0).view {
            for list in [eventList, controlList] {
                list.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -28).isActive = true
            }
        }
        let mappingScroll = table(mappingsTable, columns: [
            ("Control / Gesture", 240), ("Shortcut", 100), ("Mapping Label", 110), ("Actions", 128),
        ], height: 140)
        mappingsTable.rowHeight = 24
        mappingsTable.columnAutoresizingStyle = .noColumnAutoresizing
        for column in mappingsTable.tableColumns.dropLast() {
            column.minWidth = 58
            column.resizingMask = []
        }
        availableGestures.widthAnchor.constraint(equalToConstant: 230).isActive = true
        addMappingButton.target = self
        addMappingButton.action = #selector(addMapping)
        let addRow = NSStackView(views: [availableGestures, addMappingButton])
        mappingEditor.orientation = .vertical
        mappingEditor.alignment = .leading
        mappingEditor.spacing = 6
        editingTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        mappingEditor.addArrangedSubview(editingTitle)
        mappingEditor.addArrangedSubview(NSStackView(views: [
            button("Capture Shortcut", #selector(captureShortcut)), shortcutDisplay,
        ]))
        shortcutLabel.widthAnchor.constraint(equalToConstant: 190).isActive = true
        mappingEditor.addArrangedSubview(NSStackView(views: [
            NSTextField(labelWithString: "Mapping Label"), shortcutLabel,
        ]))
        mappingEditor.addArrangedSubview(NSStackView(views: [
            button("Apply", #selector(applyMapping)), button("Cancel", #selector(cancelMapping)),
        ]))
        mappingEditor.isHidden = true
        tab("Mappings", [mappingScroll, addRow, mappingEditor])
        if let page = tabs.tabViewItem(at: 1).view {
            mappingScroll.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -28).isActive = true
            mappingEditor.widthAnchor.constraint(equalTo: mappingScroll.widthAnchor).isActive = true
        }
        devices.target = self
        devices.action = #selector(selectDevice)
        bridgeButton.target = self
        bridgeButton.action = #selector(toggleBridge)
        let toolbar = NSStackView(views: [devices, bridgeButton])
        saveButton.target = self
        saveButton.action = #selector(saveDeviceMapping)
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.isEnabled = false
        let saveRow = NSStackView(views: [saveButton, changeStatus])
        let content = NSStackView(views: [toolbar, status, tabs, saveRow, preview])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        tabs.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        tabs.heightAnchor.constraint(equalToConstant: 395).isActive = true
        window.contentView = content
        window.contentMinSize = NSSize(width: 480, height: 570)
        sizeMappingColumns()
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
            let shortcut = MappingShortcut(key: key, mods: flags.filter {
                event.modifierFlags.contains($0.0)
            }.map { $0.1 }, keyCode: event.keyCode)
            self.proposedShortcut = shortcut
            self.shortcutDisplay.stringValue = shortcut.display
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
        guard !dirty else {
            status.stringValue = "Save your changes before enabling the bridge."
            return
        }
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

    func prepareDeviceChange() -> Bool {
        guard confirmLeaving() else { return false }
        connect(0, force: true)
        return true
    }

    func connect(_ source: MIDIEndpointRef, force: Bool = false) {
        guard force || source != endpoint || mapping == nil else { return }
        endpoint = source
        stopBridge()
        reset()
        capturingShortcut = false
        var uid: Int32 = 0
        let connected = source != 0 &&
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uid) == noErr && uid != 0
        if (dirty || hasPendingMappingEdit) && !connected {
            status.stringValue = "Device unavailable. You can still save your changes."
            return
        }
        let device = connected ? deviceName(source) : nil
        if !force, let device, mapping?.uid == uid, mapping?.device == device {
            status.stringValue = "Ready to learn MIDI"
            return
        }
        recentEvents.removeAll()
        eventsTable.reloadData()
        mapping = nil
        savedMapping = nil
        file = nil
        dirty = false
        defer { render() }
        guard let device else {
            status.stringValue = "Choose a connected MIDI device."
            return
        }
        load(device: device, uid: uid)
    }

    private func load(device: String, uid: Int32) {
        let url = directory.appendingPathComponent("device-\(uid).json")
        do {
            var next = DeviceMapping(device: device, uid: uid)
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                // Keep unsupported fields intact by failing closed.
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let knownFields: Set<String> = ["label", "bytes", "release", "whileHeld", "shortcut", "wrap", "physicalControl"]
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
            savedMapping = next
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
            window.setContentSize(NSSize(width: 480, height: 570))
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

    private func render() {
        touch.removeAllItems()
        touch.addItem(withTitle: "Always")
        for control in mapping?.controls ?? [] where control.release != nil {
            touch.menu?.addItem(withTitle: control.physicalName, action: nil, keyEquivalent: "")
            touch.itemArray.last?.representedObject = control.label
        }
        let selectedName = physicalNames.indices.contains(controlsTable.selectedRow)
            ? physicalNames[controlsTable.selectedRow] : nil
        physicalNames = []
        var seen = Set<String>()
        for control in mapping?.controls ?? [] where seen.insert(control.physicalName).inserted {
            physicalNames.append(control.physicalName)
        }
        controlsTable.reloadData()
        if let selectedName, let row = physicalNames.firstIndex(of: selectedName) {
            controlsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            controlsTable.deselectAll(nil)
        }
        renderMappingRows()
        cancelMapping()
    }

    func windowDidResize(_ notification: Notification) { sizeMappingColumns() }

    private func sizeMappingColumns() {
        let columns = mappingsTable.tableColumns
        guard columns.count == 4 else { return }
        let textWidth = window.contentLayoutRect.width - columns[3].width - 130
        let shortcutWidth = max(58, floor(textWidth * 0.22))
        let labelWidth = max(58, floor(textWidth * 0.27))
        columns[0].width = textWidth - shortcutWidth - labelWidth
        columns[1].width = shortcutWidth
        columns[2].width = labelWidth
    }

    private func renderMappingRows() {
        let controls = mapping?.controls ?? []
        assignedIndices = controls.indices.filter { controls[$0].shortcut != nil }
        mappingsTable.reloadData()
        availableGestures.removeAllItems()
        let available = controls.indices.filter { controls[$0].shortcut == nil }
        if available.isEmpty {
            availableGestures.addItem(withTitle: "No unassigned gestures")
        } else {
            for index in available {
                availableGestures.menu?.addItem(withTitle: gestureTitle(controls[index]), action: nil, keyEquivalent: "")
                availableGestures.itemArray.last?.tag = index
            }
            availableGestures.selectItem(at: 0)
        }
        availableGestures.isEnabled = !available.isEmpty
        addMappingButton.isEnabled = !available.isEmpty
    }

    private func mayOpenMapping() -> Bool {
        guard selectedControl == nil else {
            status.stringValue = "Apply or cancel the open mapping editor first."
            return false
        }
        return true
    }

    @objc private func addMapping() {
        guard mayOpenMapping(), let item = availableGestures.selectedItem,
              availableGestures.isEnabled else { return }
        openMapping(at: item.tag)
    }

    @objc private func editMapping(_ sender: NSButton) {
        guard mayOpenMapping() else { return }
        openMapping(at: sender.tag)
    }

    private func openMapping(at index: Int) {
        guard let control = mapping?.controls[index] else { return }
        selectedControl = index
        proposedShortcut = control.shortcut
        editingTitle.stringValue = "\(control.shortcut == nil ? "Add mapping" : "Edit mapping") · \(gestureTitle(control))"
        shortcutDisplay.stringValue = proposedShortcut?.display ?? "No shortcut captured"
        shortcutLabel.stringValue = proposedShortcut?.label ?? ""
        mappingEditor.isHidden = false
    }

    @objc private func cancelMapping() {
        capturingShortcut = false
        selectedControl = nil
        proposedShortcut = nil
        mappingEditor.isHidden = true
    }

    private var editedShortcut: MappingShortcut? {
        var shortcut = proposedShortcut
        shortcut?.label = shortcutLabel.stringValue.isEmpty ? nil : shortcutLabel.stringValue
        return shortcut
    }

    private var hasPendingMappingEdit: Bool {
        guard let index = selectedControl else { return false }
        return editedShortcut != mapping?.controls[index].shortcut || !shortcutLabel.stringValue.isEmpty && proposedShortcut == nil
    }

    @objc private func applyMapping() { _ = applyMappingEdit() }

    private func applyMappingEdit() -> Bool {
        guard var next = mapping, let index = selectedControl, let shortcut = editedShortcut else {
            status.stringValue = "Capture a shortcut before applying."
            return false
        }
        if shortcut != next.controls[index].shortcut {
            next.controls[index].shortcut = shortcut
            guard stage(next) else { return false }
            renderMappingRows()
        }
        cancelMapping()
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === mappingsTable { return assignedIndices.count }
        return tableView === eventsTable ? recentEvents.count : physicalNames.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let column = tableColumn?.identifier.rawValue
        let title: String
        if tableView === mappingsTable, let mapping {
            let index = assignedIndices[row]
            let control = mapping.controls[index]
            switch column {
            case "Actions":
                let edit = NSButton(title: "Edit", target: self, action: #selector(editMapping(_:)))
                let delete = NSButton(title: "Delete", target: self, action: #selector(deleteMapping(_:)))
                edit.tag = index
                delete.tag = index
                edit.controlSize = .small
                delete.controlSize = .small
                delete.isEnabled = control.release == nil
                delete.toolTip = control.release == nil ? "Delete the mapping" : "This touch control requires a hold shortcut."
                let actions = NSStackView(views: [edit, delete])
                actions.spacing = 4
                return actions
            case "Shortcut":
                let key = control.shortcut?.display ?? ""
                title = control.release == nil ? key : "Hold \(key)"
            case "Mapping Label":
                title = control.shortcut?.label ?? ""
            default:
                let gate = control.whileHeld.flatMap { label in
                    mapping.controls.first { $0.label == label }?.physicalName
                }
                title = gestureTitle(control) + (gate.map { " while holding \($0)" } ?? "")
            }
        } else if tableView === eventsTable {
            let event = recentEvents[row]
            title = column == "Gesture" ? eventKind(event) : hex(event)
        } else {
            let name = physicalNames[row]
            let count = mapping?.controls.filter { $0.physicalName == name }.count ?? 0
            title = column == "Gestures" ? String(count) : name
        }
        let field = NSTextField(labelWithString: title)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = title
        return field
    }

    private func eventKind(_ event: [UInt8]) -> String {
        switch DeviceMapping.canonical(event)?.first.map({ $0 >> 4 }) {
        case 8: return "Note release"
        case 9: return "Note press"
        case 11: return "Control change"
        case 14: return "Pitch bend"
        default: return "Unsupported channel event"
        }
    }

    private func gestureTitle(_ control: MappingControl) -> String {
        guard control.physicalControl != nil else { return control.label }
        let gesture: String
        if control.release != nil {
            gesture = "Touch"
        } else if let wrap = control.wrap {
            gesture = wrap.direction > 0 ? "Increasing" : "Decreasing"
        } else {
            gesture = "\(eventKind(control.bytes)) \(hex(control.bytes))"
        }
        return "\(control.physicalName) · \(gesture)"
    }

    private func recordEvent(_ event: [UInt8]) {
        guard !recentEvents.contains(event) else { return }
        var selection = eventsTable.selectedRowIndexes
        if recentEvents.count == 128 {
            guard let oldest = recentEvents.indices.first(where: { !selection.contains($0) }) else { return }
            recentEvents.remove(at: oldest)
            selection = IndexSet(selection.map { $0 > oldest ? $0 - 1 : $0 })
        }
        recentEvents.append(event)
        eventsTable.reloadData()
        eventsTable.selectRowIndexes(selection, byExtendingSelection: false)
    }

    @objc private func updateMode() {
        let wrapped = mode.indexOfSelectedItem >= 2
        wrapOptions.isHidden = !wrapped
        touch.isEnabled = mode.indexOfSelectedItem == 0
    }

    @objc private func captureShortcut() {
        guard selectedControl != nil else { return }
        capturingShortcut = true
        shortcutDisplay.stringValue = "Press a keyboard shortcut…"
    }

    private func askForName(_ title: String, initial: String, action: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            status.stringValue = "Enter a control name."
            return nil
        }
        return name
    }

    @objc private func createControl() {
        guard mayOpenMapping() else { return }
        guard mapping != nil, !eventsTable.selectedRowIndexes.isEmpty else {
            status.stringValue = "Select one or more MIDI events first."
            return
        }
        let packets = eventsTable.selectedRowIndexes.map { recentEvents[$0] }
        var number = physicalNames.count + 1
        while physicalNames.contains("Control \(number)") { number += 1 }
        guard let name = askForName("Create physical control", initial: "Control \(number)", action: "Create") else { return }
        stageControl(name: name, packets: packets)
    }

    private func stageControl(name: String, packets: [[UInt8]]) {
        guard var next = mapping else { return }
        guard !physicalNames.contains(name) else {
            status.stringValue = "A control already has that name."
            return
        }
        let canonical = packets.compactMap(DeviceMapping.canonical)
        guard canonical.count == packets.count, Set(canonical).count == packets.count else {
            status.stringValue = "Select supported events with distinct MIDI gestures."
            return
        }
        var gestures: [MappingControl] = []
        switch mode.indexOfSelectedItem {
        case 1:
            guard canonical.count == 2, let down = canonical.first(where: { $0[0] >> 4 == 9 }),
                  let up = canonical.first(where: { $0 == [down[0] - 16, down[1], 0] }) else {
                status.stringValue = "Select matching note press and release for touch."
                return
            }
            gestures = [MappingControl(label: name, bytes: down, release: up,
                                       shortcut: MappingShortcut(key: "k", mods: []))]
        case 2, 3:
            guard let event = canonical.first, canonical.count == 1,
                  let range = Int(modulus.stringValue), let limit = Int(maxDelta.stringValue) else {
                status.stringValue = "Select one jog event and enter integer wrap settings."
                return
            }
            gestures = [MappingControl(label: name, bytes: Array(event.prefix(event[0] >> 4 == 14 ? 1 : 2)),
                                       wrap: WrappedJog(direction: mode.indexOfSelectedItem == 2 ? 1 : -1,
                                                        modulus: range, maxDelta: limit))]
        default:
            let touchLabel = touch.indexOfSelectedItem > 0
                ? (touch.selectedItem?.representedObject as? String) : nil
            gestures = packets.map { MappingControl(label: name, bytes: $0, whileHeld: touchLabel) }
        }
        var labels = Set(next.controls.map(\.label))
        for index in gestures.indices {
            let base = gestures.count == 1 ? name : "\(name) · \(hex(gestures[index].bytes))"
            var label = base
            var suffix = 2
            while !labels.insert(label).inserted {
                label = "\(base) (\(suffix))"
                suffix += 1
            }
            gestures[index].label = label
            gestures[index].physicalControl = name
        }
        next.controls.append(contentsOf: gestures)
        if stage(next) {
            render()
            if let row = physicalNames.firstIndex(of: name) {
                controlsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
        }
    }

    private var selectedPhysicalName: String? {
        let row = controlsTable.selectedRow
        return physicalNames.indices.contains(row) ? physicalNames[row] : nil
    }

    @objc private func renameControl() {
        guard mayOpenMapping() else { return }
        guard let oldName = selectedPhysicalName,
              let name = askForName("Rename physical control", initial: oldName, action: "Rename") else { return }
        stageRename(oldName, to: name)
    }

    private func stageRename(_ oldName: String, to name: String) {
        guard var next = mapping, oldName != name else { return }
        guard !physicalNames.contains(name) else {
            status.stringValue = "A control already has that name."
            return
        }
        for index in next.controls.indices where next.controls[index].physicalName == oldName {
            next.controls[index].physicalControl = name
        }
        if stage(next) { render() }
    }

    @objc private func removeControl() {
        guard mayOpenMapping() else { return }
        guard let name = selectedPhysicalName, let mapping else { return }
        let gestures = mapping.controls.filter { $0.physicalName == name }
        if gestures.contains(where: { $0.shortcut != nil }) {
            let alert = NSAlert()
            alert.messageText = "Remove \(name) and its shortcuts?"
            alert.informativeText = "Save to apply this removal to the device."
            alert.addButton(withTitle: "Remove Control").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        stageRemoval(named: name)
    }

    private func stageRemoval(named name: String) {
        guard var next = mapping else { return }
        let removed = Set(next.controls.filter { $0.physicalName == name }.map(\.label))
        next.controls.removeAll { $0.physicalName == name }
        if next.controls.contains(where: { $0.whileHeld.map(removed.contains) ?? false }) {
            status.stringValue = "Another control uses this touch condition. Remove that control first."
            return
        }
        if stage(next) { render() }
    }

    @objc private func deleteMapping(_ sender: NSButton) {
        guard mayOpenMapping() else { return }
        deleteMapping(at: sender.tag)
    }

    private func deleteMapping(at index: Int) {
        guard var next = mapping, next.controls[index].release == nil else { return }
        next.controls[index].shortcut = nil
        if stage(next) { renderMappingRows() }
    }

    private func stage(_ next: DeviceMapping) -> Bool {
        guard file != nil else { return false }
        do {
            try next.validate()
            stopBridge()
            mapping = next
            reset()
            dirty = true
            return true
        } catch {
            status.stringValue = error.localizedDescription
            return false
        }
    }

    @objc private func saveDeviceMapping() {
        guard !hasPendingMappingEdit else {
            status.stringValue = "Apply or cancel the open mapping editor before saving."
            return
        }
        _ = saveChanges()
    }

    private func saveChanges() -> Bool {
        guard dirty, let file, let mapping else { return !dirty }
        do {
            try mapping.write(to: file)
            savedMapping = mapping
            dirty = false
            status.stringValue = "Saved"
            return true
        } catch {
            status.stringValue = error.localizedDescription
            return false
        }
    }

    func confirmLeaving() -> Bool {
        if hasPendingMappingEdit {
            let alert = NSAlert()
            alert.messageText = "Apply the open mapping edit?"
            alert.addButton(withTitle: "Apply")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Edit").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard applyMappingEdit() else { return false }
            case .alertThirdButtonReturn:
                cancelMapping()
            default:
                return false
            }
        }
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to \(mapping?.device ?? "this device")?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveChanges()
        case .alertThirdButtonReturn:
            mapping = savedMapping
            dirty = false
            render()
            status.stringValue = "Changes discarded"
            return true
        default:
            return false
        }
    }

    func verifyStagedSaving(_ initial: DeviceMapping) throws {
        let url = directory.appendingPathComponent("staged-mapping.json")
        try initial.write(to: url)
        file = url
        savedMapping = initial
        mapping = initial
        let baseline = try Data(contentsOf: url)
        deleteMapping(at: 1)
        precondition(!dirty && mapping?.controls[1].shortcut == initial.controls[1].shortcut)
        deleteMapping(at: 0)
        precondition(dirty && mapping?.controls[0].shortcut == nil)
        precondition(mapping?.controls[0].label == initial.controls[0].label)
        let beforeSave = try Data(contentsOf: url)
        precondition(beforeSave == baseline)
        endpoint = 1
        connect(0)
        precondition(dirty && mapping?.controls.count == initial.controls.count)
        file = directory
        let failedSave = saveChanges()
        precondition(!failedSave && dirty)
        file = url
        let didSave = saveChanges()
        precondition(didSave && !dirty)
        let saved = try JSONDecoder().decode(DeviceMapping.self, from: Data(contentsOf: url))
        precondition(saved.controls[0].shortcut == nil)
        precondition(saved.controls[1].shortcut == initial.controls[1].shortcut)
    }

    func verifyMappingEditor(_ initial: DeviceMapping) throws {
        var fixture = initial
        fixture.controls.append(MappingControl(label: "Unassigned pad", bytes: [144, 45, 127]))
        let url = directory.appendingPathComponent("device-\(fixture.uid).json")
        try fixture.write(to: url)
        load(device: fixture.device, uid: fixture.uid)
        render()
        let count = assignedIndices.count
        addMapping()
        precondition(selectedControl == fixture.controls.count - 1)
        proposedShortcut = MappingShortcut(key: "p", mods: [])
        shortcutLabel.stringValue = "Play alternate"
        let added = applyMappingEdit()
        precondition(added && assignedIndices.count == count + 1 && dirty)
        let index = fixture.controls.count - 1
        openMapping(at: index)
        proposedShortcut = MappingShortcut(key: "q", mods: [])
        cancelMapping()
        precondition(mapping?.controls[index].shortcut?.key == "p")
        openMapping(at: index)
        proposedShortcut = MappingShortcut(key: "q", mods: [])
        let edited = applyMappingEdit()
        precondition(edited && mapping?.controls[index].shortcut?.key == "q")
        let saved = saveChanges()
        precondition(saved)
        load(device: fixture.device, uid: fixture.uid)
        render()
        precondition(mapping?.controls[index].shortcut?.key == "q")
        precondition(mapping?.controls[index].shortcut?.label == "Play alternate")
        deleteMapping(at: index)
        precondition(assignedIndices.count == count && mapping?.controls[index].shortcut == nil)
        let deleted = saveChanges()
        precondition(deleted)
        load(device: fixture.device, uid: fixture.uid)
        render()
        precondition(assignedIndices.count == count && mapping?.controls[index].label == "Unassigned pad")
    }

    func captureTestTabs(to directory: URL) throws {
        guard let content = window.contentView else { return }
        window.center()
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        status.stringValue = "Synthetic MIDI"
        devices.addItem(withTitle: "Synthetic MIDI")
        for event: [UInt8] in [[144, 1, 127], [128, 1, 0], [176, 3, 1], [176, 3, 127]] {
            recordEvent(event)
        }
        for (index, title) in ["Controls", "Mappings"].enumerated() {
            tabs.selectTabViewItem(at: index)
            if index == 1, let mappingIndex = assignedIndices.first { openMapping(at: mappingIndex) }
            content.layoutSubtreeIfNeeded()
            window.display()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l\(window.windowNumber)",
                                 directory.appendingPathComponent("\(title).png").path]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0 else {
                throw MappingError(message: "Could not capture \(title).")
            }
        }
    }

    func verifyPhysicalControls(_ initial: DeviceMapping) throws {
        let url = directory.appendingPathComponent("device-\(initial.uid).json")
        try initial.write(to: url)
        file = url
        savedMapping = initial
        mapping = initial
        render()
        let press: [UInt8] = [144, 30, 127]
        let release: [UInt8] = [128, 30, 0]
        let clockwise: [UInt8] = [176, 31, 1]
        let counterclockwise: [UInt8] = [176, 31, 127]
        for event in [press, release, clockwise, counterclockwise, press] { receive(event) }
        precondition(recentEvents == [press, release, clockwise, counterclockwise])
        eventsTable.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        receive([176, 31, 2])
        precondition(eventsTable.selectedRowIndexes == IndexSet([0, 1]))
        stageControl(name: "New button", packets: eventsTable.selectedRowIndexes.map { recentEvents[$0] })
        stageControl(name: "New jog", packets: [clockwise, counterclockwise])
        precondition(mapping?.controls.filter { $0.physicalName == "New button" }.map(\.bytes) == [press, release])
        let touchName = initial.controls[1].physicalName
        stageRename(touchName, to: "Renamed touch")
        stageRemoval(named: "Renamed touch")
        precondition(mapping?.controls[1].physicalName == "Renamed touch")
        precondition(mapping?.controls[1].shortcut == initial.controls[1].shortcut)
        precondition(mapping?.controls[2].whileHeld == initial.controls[2].whileHeld)
        stageRemoval(named: "New button")
        precondition(mapping?.controls.filter { $0.physicalName == "New jog" }.map(\.bytes) == [clockwise, counterclockwise])
        let beforeSave = try JSONDecoder().decode(DeviceMapping.self, from: Data(contentsOf: url))
        precondition(beforeSave.controls.count == initial.controls.count)
        let saved = saveChanges()
        precondition(saved)
        load(device: initial.device, uid: initial.uid)
        precondition(mapping?.controls.count == initial.controls.count + 2)
        precondition(mapping?.controls[1].physicalName == "Renamed touch")
    }

    func receive(_ packet: [UInt8]) {
        if tabs.selectedTabViewItem == tabs.tabViewItem(at: 0) {
            recordEvent(packet)
        }
        guard let mapping, let bytes = DeviceMapping.canonical(packet) else { return }
        bridge.receive(bytes, mapping: mapping)
        guard window.isKeyWindow else { return }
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

    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmLeaving() }

    func windowWillClose(_ notification: Notification) { stopBridge() }

    func windowDidResignKey(_ notification: Notification) {
        capturingShortcut = false
        reset()
    }
}
