import AppKit
import CoreMIDI
import CoreServices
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

enum MIDIControlType: String, Codable {
    case note = "Note On/Off"
    case controlChange = "Control Change"
    case absolute = "Control Change Absolute"
    case relative = "Control Change Relative"
    case pitchBend = "Pitch Bend"
}

private func hardwareAddress(_ bytes: [UInt8]) -> [UInt8]? {
    guard let status = bytes.first, bytes.count >= 2 else { return nil }
    switch status >> 4 {
    case 8, 9: return [0x90 | (status & 0x0F), bytes[1]]
    case 11: return [status, bytes[1]]
    case 14: return [status]
    default: return nil
    }
}

private struct CCDetection {
    let address: [UInt8]
    var count = 0
    var samples: [UInt8] = []

    mutating func receive(_ packet: [UInt8]) {
        guard packet.count == 3, hardwareAddress(packet) == address else { return }
        count += 1
        if samples.count == 128 { samples.removeFirst() }
        samples.append(packet[2])
    }

    var result: MIDIControlType? {
        let values = Set(samples)
        guard samples.count >= 8 else { return nil }
        if values.count >= 8, let low = values.min(), let high = values.max(), low <= 16, high >= 111 {
            let rising = zip(samples, samples.dropFirst()).filter { $0 < $1 }.count
            let falling = zip(samples, samples.dropFirst()).filter { $0 > $1 }.count
            if rising >= 3 && falling >= 3 { return .absolute }
        }
        return relativeValues == nil ? nil : .relative
    }

    var relativeValues: [UInt8]? {
        let bands: [(ClosedRange<UInt8>, ClosedRange<UInt8>)] = [
            (1...7, 121...127), (57...63, 65...71), (1...7, 65...71),
        ]
        for (lower, upper) in bands {
            let low = samples.filter(lower.contains)
            let high = samples.filter(upper.contains)
            guard low.count >= 3, high.count >= 3, low.count + high.count == samples.count,
                  Set(samples).count <= 4 else { continue }
            let changes = zip(samples, samples.dropFirst()).filter { lower.contains($0) != lower.contains($1) }.count
            if changes >= 1, let first = low.first, let second = high.first { return [first, second] }
        }
        return nil
    }
}

struct MappingControl: Codable {
    var label: String
    let bytes: [UInt8]
    var release: [UInt8]?
    var whileHeld: String?
    var shortcut: MappingShortcut?
    var wrap: WrappedJog?
    var physicalControl: String?
    var hardwareID: String?
    var gestureID: String?
    var controlType: MIDIControlType?
    var anyNoteVelocity: Bool?
    var id: String { gestureID ?? label }
    var controlID: String { hardwareID ?? "legacy:" + physicalName }
    var physicalName: String { physicalControl ?? label }

    func matches(_ packet: [UInt8]) -> Bool {
        guard let input = DeviceMapping.canonical(bytes) else { return false }
        if anyNoteVelocity == true {
            return packet[0] == input[0] && packet[1] == input[1]
        }
        return input == packet
    }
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
        let labels = Set(controls.map(\.id))
        try require(labels.count == controls.count, "Gesture IDs must be unique.")
        let touches = Set(controls.filter { $0.release != nil }.map(\.id))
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
                    [-1, 1].contains(wrap.direction) && control.release == nil && control.whileHeld == nil &&
                    control.anyNoteVelocity != true,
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
            let wildNote = control.anyNoteVelocity == true
            try require(!wildNote || input[0] >> 4 == 9, "Variable velocity requires a note press.")
            var events = wildNote ? (1...127).map { [input[0], input[1], UInt8($0)] } : [input]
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
        try encoder.encode(DeviceMappingDocument(self)).write(to: url, options: .atomic)
    }
}

// Disk format. The existing matcher receives validated primitive gestures and bindings.
private struct DeviceMappingDocument: Codable {
    struct PhysicalControl: Codable {
        let id: String
        let label: String
        let type: MIDIControlType?
    }

    struct Gesture: Codable {
        struct MIDI: Codable {
            let bytes: [UInt8]
            let release: [UInt8]?
            let wrap: WrappedJog?
            let anyNoteVelocity: Bool?
        }

        let id: String
        let controlID: String
        let label: String
        let midi: MIDI
        let legacyWhileHeld: String?
    }

    let version: Int
    let deviceType: String?
    let device: String
    let uid: Int32
    let physicalControls: [PhysicalControl]
    let gestures: [Gesture]
    let bindings: [String: MappingShortcut]

    init(_ mapping: DeviceMapping) {
        version = 2
        deviceType = "midi"
        device = mapping.device
        uid = mapping.uid
        var seen = Set<String>()
        physicalControls = mapping.controls.compactMap { control in
            guard seen.insert(control.controlID).inserted else { return nil }
            return PhysicalControl(id: control.controlID, label: control.physicalName, type: control.controlType)
        }
        gestures = mapping.controls.map {
            Gesture(id: $0.id, controlID: $0.controlID, label: $0.label,
                    midi: Gesture.MIDI(bytes: $0.bytes, release: $0.release, wrap: $0.wrap,
                                       anyNoteVelocity: $0.anyNoteVelocity),
                    legacyWhileHeld: $0.whileHeld)
        }
        bindings = Dictionary(uniqueKeysWithValues: mapping.controls.compactMap { control in
            control.shortcut.map { (control.id, $0) }
        })
    }

    func runtimeMapping() throws -> DeviceMapping {
        var hardware: [String: PhysicalControl] = [:]
        var usedNames = Set<String>()
        for control in physicalControls {
            guard !control.id.isEmpty, !control.label.isEmpty,
                  hardware.updateValue(control, forKey: control.id) == nil,
                  usedNames.insert(control.label).inserted else {
                throw MappingError(message: "Invalid or duplicate physical control.")
            }
        }
        let gestureIDs = Set(gestures.map(\.id))
        guard gestureIDs.count == gestures.count, !gestureIDs.contains(""),
              Set(bindings.keys).isSubset(of: gestureIDs),
              Set(gestures.map(\.controlID)) == Set(hardware.keys) else {
            throw MappingError(message: "Invalid gesture or binding reference.")
        }
        let controls = gestures.map {
            MappingControl(label: $0.label, bytes: $0.midi.bytes, release: $0.midi.release,
                           whileHeld: $0.legacyWhileHeld, shortcut: bindings[$0.id], wrap: $0.midi.wrap,
                           physicalControl: hardware[$0.controlID]?.label, hardwareID: $0.controlID,
                           gestureID: $0.id, controlType: hardware[$0.controlID]?.type,
                           anyNoteVelocity: $0.midi.anyNoteVelocity)
        }
        return DeviceMapping(device: device, uid: uid, controls: controls)
    }
}

extension DeviceMapping {
    static func read(_ data: Data, version: Int) throws -> DeviceMapping {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["version"] as? Int == version else {
            throw MappingError(message: "Unsupported mapping version.")
        }
        let mapping: DeviceMapping
        if version == 1 {
            guard Set(object.keys) == ["version", "device", "uid", "controls"],
                  let controls = object["controls"] as? [[String: Any]] else {
                throw MappingError(message: "Invalid device mapping file.")
            }
            try checkFields(controls, allowed: ["label", "bytes", "release", "whileHeld", "shortcut", "wrap", "physicalControl"])
            var imported = try JSONDecoder().decode(Self.self, from: data)
            for index in imported.controls.indices {
                imported.controls[index].hardwareID = imported.controls[index].controlID
            }
            mapping = imported
        } else {
            guard version == 2,
                  Set(object.keys).subtracting(["deviceType"]) == ["version", "device", "uid", "physicalControls", "gestures", "bindings"],
                  let controls = object["physicalControls"] as? [[String: Any]],
                  let gestures = object["gestures"] as? [[String: Any]],
                  let bindings = object["bindings"] as? [String: [String: Any]] else {
                throw MappingError(message: "Invalid device mapping file.")
            }
            if let deviceType = object["deviceType"], deviceType as? String != "midi" {
                throw MappingError(message: "Unsupported mapping device type.")
            }
            try checkFields(controls, allowed: ["id", "label", "type"])
            try checkFields(gestures, allowed: ["id", "controlID", "label", "midi", "legacyWhileHeld"])
            try checkFields(gestures.compactMap { $0["midi"] as? [String: Any] }, allowed: ["bytes", "release", "wrap", "anyNoteVelocity"])
            try checkFields(Array(bindings.values), allowed: ["key", "mods", "label", "keyCode"])
            mapping = try JSONDecoder().decode(DeviceMappingDocument.self, from: data).runtimeMapping()
        }
        try mapping.validate()
        return mapping
    }

    private static func checkFields(_ entries: [[String: Any]], allowed: Set<String>) throws {
        for entry in entries {
            guard !entry.keys.contains("condition") else {
                throw MappingError(message: "Composite gesture conditions are unsupported in this release.")
            }
            guard Set(entry.keys).isSubset(of: allowed) else {
                throw MappingError(message: "This file uses unsupported mapping fields.")
            }
        }
    }
}

struct MappingError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class MappingEditor: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 570),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let saveButton = NSButton(title: "Save Config", target: nil, action: nil)
    private var savedMapping: DeviceMapping?
    private var migrationAvailable = false {
        didSet { updateSaveState() }
    }
    private var dirty = false {
        didSet { updateSaveState() }
    }

    private var hasUnsavedChanges: Bool { dirty || migrationAvailable }

    private func updateSaveState() {
        window.isDocumentEdited = hasUnsavedChanges
        saveButton.isEnabled = hasUnsavedChanges && file != nil
        updateWindowTitle()
    }
    private let status = NSTextField(labelWithString: "")
    let devices = NSPopUpButton()
    var deviceChanged: ((Int) -> Void)?
    private enum BridgeButtonState: String {
        case request = "Request Accessibility Access"
        case enable = "Enable Resolve Bridge"
        case stop = "Stop Resolve Bridge"
    }

    let bridge: MappingBridge
    private let accessibilityTrusted: () -> Bool
    private let requestAccessibility: () -> Void
    private var bridgeButtonState = BridgeButtonState.request
    private let bridgeButton = NSButton(title: BridgeButtonState.request.rawValue, target: nil, action: nil)
    private var nextAccessibilityCheck = Date.distantPast
    private var focusObserver: Any?
    private let controlsTable = NSTableView()
    private var physicalNames: [String] = []
    private var counts: [String: Int] = [:]
    private var recentByDevice: [Int32: [String]] = [:]
    private let tabs = NSTabView()
    private var detector: CCDetection?
    private var detectionAlert: NSAlert?
    private var detectionDevice: Int32?
    private var detectionControlID: String?
    private let detectionStatus = NSTextField(wrappingLabelWithString: "")
    private let mappingsTable = NSTableView()
    private var proposedShortcut: MappingShortcut?
    private var shortcutAlert: NSAlert?
    private var swallowedKeyCode: UInt16?
    private var selectedControl: Int?
    private let shortcutDisplay = NSTextField(wrappingLabelWithString: "No shortcut captured")
    private var capturingShortcut = false
    private var mapping: DeviceMapping?
    private var file: URL?
    private var directory: URL
    private var monitor: Any?
    private var endpoint: MIDIEndpointRef = 0

    init(directory: URL, bridge: MappingBridge = MappingBridge(),
         accessibilityTrusted: @escaping () -> Bool = AXIsProcessTrusted,
         requestAccessibility: @escaping () -> Void = {
             _ = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
             _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
         }) {
        self.directory = directory
        self.bridge = bridge
        self.accessibilityTrusted = accessibilityTrusted
        self.requestAccessibility = requestAccessibility
        super.init()
        updateWindowTitle()
        window.delegate = self
        window.isReleasedWhenClosed = false
        func tab(_ title: String, _ rows: [NSView], fillsHeight: Bool = false) {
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
            if fillsHeight {
                stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14).isActive = true
            }
            item.view = view
            tabs.addTabViewItem(item)
        }
        func table(_ table: NSTableView, columns: [(String, CGFloat, CGFloat)]) -> NSScrollView {
            for (title, width, minimum) in columns {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
                column.title = title
                column.minWidth = minimum
                column.width = width
                if title == "…" || title == "Actions" {
                    column.title = ""
                    column.maxWidth = width
                    column.resizingMask = []
                } else {
                    column.resizingMask = .userResizingMask
                }
                table.addTableColumn(column)
            }
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = true
            table.style = .plain
            table.rowHeight = 20
            table.allowsColumnReordering = false
            table.allowsColumnResizing = true
            table.columnAutoresizingStyle = .noColumnAutoresizing
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = table
            return scroll
        }
        let controlList = table(controlsTable, columns: [
            ("MIDI Message", 104, 85), ("Qty", 44, 37), ("Control Type", 200, 125),
            ("Name", 202, 78), ("…", 36, 36),
        ])
        controlsTable.rowHeight = 26
        tab("MIDI Controls", [controlList], fillsHeight: true)
        if let page = tabs.tabViewItem(at: 0).view {
            controlList.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -28).isActive = true
        }
        let mappingScroll = table(mappingsTable, columns: [
            ("Hardware Gesture", 250, 120), ("Shortcut", 116, 72),
            ("Mapping Label", 160, 88), ("Actions", 48, 48),
        ])
        mappingScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        mappingsTable.rowHeight = 24
        tab("Resolve Mappings", [mappingScroll], fillsHeight: true)
        if let page = tabs.tabViewItem(at: 1).view {
            mappingScroll.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -28).isActive = true
        }
        devices.target = self
        devices.action = #selector(selectDevice)
        bridgeButton.target = self
        bridgeButton.action = #selector(toggleBridge)
        let toolbarSpacer = NSView()
        toolbarSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = NSStackView(views: [devices, bridgeButton, toolbarSpacer, saveButton])
        toolbar.alignment = .centerY
        saveButton.target = self
        saveButton.action = #selector(saveDeviceMapping)
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.isEnabled = false
        let content = NSStackView(views: [toolbar, status, tabs])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        toolbar.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        tabs.widthAnchor.constraint(equalTo: toolbar.widthAnchor).isActive = true
        tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 395).isActive = true
        tabs.setContentHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = content
        window.contentMinSize = NSSize(width: 555, height: 570)
        focusObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshBridgeAuthorization()
            self?.bridge.focusChanged()
        }
        refreshBridgeAuthorization()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleShortcutEvent(event)
        }
    }

    private func handleShortcutEvent(_ event: NSEvent) -> NSEvent? {
        if swallowedKeyCode == event.keyCode {
            if event.type == .keyUp {
                swallowedKeyCode = nil
                return nil
            }
            if event.isARepeat { return nil }
        }
        guard event.type == .keyDown, capturingShortcut, let sheet = shortcutAlert?.window,
              event.window === sheet || (event.window == nil && sheet.isKeyWindow) else { return event }
        swallowedKeyCode = event.keyCode
        acceptShortcut(characters: event.charactersIgnoringModifiers, code: event.keyCode,
                       modifiers: event.modifierFlags)
        return nil
    }

    private func acceptShortcut(characters: String?, code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard capturingShortcut, var next = mapping, let index = selectedControl else { return }
        let special: [UInt16: String] = [36: "return", 48: "tab", 49: "space", 51: "delete",
                                       53: "escape", 123: "left", 124: "right", 125: "down", 126: "up"]
        guard let key = special[code] ?? characters?.lowercased(),
              special[code] != nil || key.utf8.count == 1,
              key.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) else {
            shortcutDisplay.stringValue = "Unsupported key. Press a shortcut."
            return
        }
        let flags: [(NSEvent.ModifierFlags, String)] = [
            (.command, "cmd"), (.option, "alt"), (.control, "ctrl"), (.shift, "shift"),
        ]
        let shortcut = MappingShortcut(key: key, mods: flags.filter { modifiers.contains($0.0) }.map { $0.1 },
                                       label: next.controls[index].shortcut?.label, keyCode: code)
        next.controls[index].shortcut = shortcut
        capturingShortcut = false
        do {
            try next.validate()
            proposedShortcut = shortcut
            shortcutDisplay.stringValue = shortcut.display
            shortcutAlert?.buttons.first?.isEnabled = true
        } catch {
            shortcutDisplay.stringValue = "\(shortcut.display)\n\(error.localizedDescription) Choose Capture Again."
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

    private func updateWindowTitle() {
        var title = "Resolve Control"
        if !bridge.enabled { title += " · Preview Only" }
        if hasUnsavedChanges { title += " · Unsaved Changes" }
        window.title = title
    }

    func refreshBridgeAuthorization(periodic: Bool = false) {
        let now = Date()
        if periodic && now < nextAccessibilityCheck { return }
        nextAccessibilityCheck = now.addingTimeInterval(1)
        let trusted = accessibilityTrusted()
        let wasRequesting = bridgeButtonState == .request
        if !trusted && bridge.enabled {
            bridge.stop()
            updateWindowTitle()
            status.stringValue = "Accessibility access was lost. Resolve Bridge stopped."
        } else if trusted && wasRequesting &&
                    (status.stringValue.hasPrefix("Grant Accessibility") ||
                     status.stringValue.hasPrefix("Accessibility access")) {
            status.stringValue = "Accessibility access granted. Enable Resolve Bridge to send shortcuts."
        }
        updateBridgeButton(trusted: trusted)
    }

    private func updateBridgeButton(trusted: Bool) {
        bridgeButtonState = bridge.enabled ? .stop : (trusted ? .enable : .request)
        bridgeButton.title = bridgeButtonState.rawValue
    }

    @objc private func toggleBridge() {
        switch bridgeButtonState {
        case .stop:
            stopBridge()
            return
        case .request:
            if accessibilityTrusted() {
                refreshBridgeAuthorization()
            } else {
                requestAccessibility()
                status.stringValue = "Grant Accessibility access to this Resolve Control app, then return here."
            }
            return
        case .enable:
            guard accessibilityTrusted() else {
                refreshBridgeAuthorization()
                return
            }
        }
        guard !dirty else {
            status.stringValue = "Save your changes before enabling the bridge."
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "Enable shortcuts in DaVinci Resolve?"
        confirm.informativeText = "Open a copy of your timeline and close any other MIDI bridge first. Shortcuts are sent while Resolve is the active app."
        confirm.addButton(withTitle: "Enable Bridge")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        _ = armBridge(accessibilityGranted: accessibilityTrusted())
    }

    private func armBridge(accessibilityGranted: Bool) -> Bool {
        guard !dirty else {
            status.stringValue = "Save your changes before enabling the bridge."
            return false
        }
        guard accessibilityGranted else {
            updateBridgeButton(trusted: false)
            status.stringValue = "Accessibility access is required before enabling the bridge."
            return false
        }
        bridge.arm()
        updateWindowTitle()
        updateBridgeButton(trusted: true)
        if mapping?.controls.contains(where: { $0.shortcut != nil }) == true {
            status.stringValue = "Bridge enabled · Activate Resolve to use shortcuts."
        } else {
            status.stringValue = "Bridge enabled · No assigned shortcuts."
        }
        return true
    }

    func stopBridge() {
        let wasEnabled = bridge.enabled
        bridge.stop()
        updateWindowTitle()
        updateBridgeButton(trusted: accessibilityTrusted())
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
        if let alert = detectionAlert, alert.window.sheetParent === window {
            window.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
        }
        stopBridge()
        var uid: Int32 = 0
        let connected = source != 0 &&
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uid) == noErr && uid != 0
        if (dirty || selectedControl != nil) && !connected {
            status.stringValue = "Device unavailable. You can still save your changes."
            return
        }
        let device = connected ? deviceName(source) : nil
        if !force, let device, mapping?.uid == uid, mapping?.device == device {
            status.stringValue = "Ready to learn MIDI"
            return
        }
        selectMapping(for: device.map { MIDIInputChoice(uid: uid, name: $0) })
    }

    private func selectMapping(for device: MIDIInputChoice?) {
        counts.removeAll()
        mapping = nil
        savedMapping = nil
        file = nil
        migrationAvailable = false
        dirty = false
        defer { render() }
        guard let device else {
            status.stringValue = "Choose a connected MIDI device."
            return
        }
        load(device: device.name, uid: device.uid)
    }

    private func load(device: String, uid: Int32) {
        let url = directory.appendingPathComponent("device-\(uid).v2.json")
        let legacy = directory.appendingPathComponent("device-\(uid).json")
        do {
            var next = DeviceMapping(device: device, uid: uid)
            let currentExists = FileManager.default.fileExists(atPath: url.path)
            let importLegacy = !currentExists && FileManager.default.fileExists(atPath: legacy.path)
            if currentExists || importLegacy {
                let data = try Data(contentsOf: importLegacy ? legacy : url)
                next = try DeviceMapping.read(data, version: importLegacy ? 1 : 2)
                guard next.uid == uid, next.device == device else {
                    throw MappingError(message: "Device identity does not match the saved mapping.")
                }
            }
            mapping = next
            savedMapping = next
            file = url
            migrationAvailable = importLegacy
            status.stringValue = importLegacy ? "Version 1 loaded. Save a version 2 copy." : "Ready to learn MIDI"
        } catch { status.stringValue = error.localizedDescription }
    }

    func showDemo() throws {
        let play = MappingControl(label: "Play", bytes: [144, 1, 127],
                                  shortcut: MappingShortcut(key: "space", mods: []))
        let touch = MappingControl(label: "Jog touch", bytes: [144, 2, 127], release: [128, 2, 0],
                                   shortcut: MappingShortcut(key: "k", mods: []))
        let rotate = MappingControl(label: "Jog clockwise on the right wheel", bytes: [176, 3, 1],
                                    shortcut: MappingShortcut(key: "l", mods: []))
        let next = DeviceMapping(device: "Synthetic MIDI", uid: 1, controls: [play, touch, rotate])
        try next.validate()
        mapping = next
        render()
        tabs.selectTabViewItem(at: 1)
        if CommandLine.arguments.contains("--narrow") {
            window.setContentSize(NSSize(width: 555, height: 570))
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
        refreshControls()
        cancelMapping()
    }

    private func refreshControls() {
        if let mapping {
            let ids = Set(mapping.controls.map(\.controlID))
            recentByDevice[mapping.uid]?.removeAll { !ids.contains($0) }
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
        mappingsTable.reloadData()
    }

    private func mayOpenMapping() -> Bool {
        guard selectedControl == nil else {
            status.stringValue = "Apply or cancel the shortcut editor first."
            return false
        }
        return true
    }

    @objc private func editMapping(_ sender: NSMenuItem) {
        guard mayOpenMapping() else { return }
        openMapping(at: sender.tag)
    }

    private func openMapping(at index: Int) {
        guard let control = mapping?.controls[index] else { return }
        selectedControl = index
        if window.isVisible {
            let alert = NSAlert()
            alert.messageText = control.shortcut == nil ? "Assign Shortcut" : "Edit Shortcut"
            alert.informativeText = gestureTitle(control)
            shortcutDisplay.frame = NSRect(x: 0, y: 0, width: 270, height: 45)
            alert.accessoryView = shortcutDisplay
            alert.addButton(withTitle: "Apply")
            alert.addButton(withTitle: "Cancel")
            let retry = alert.addButton(withTitle: "Capture Again")
            retry.target = self
            retry.action = #selector(captureShortcut)
            shortcutAlert = alert
            captureShortcut()
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                if response == .alertFirstButtonReturn { _ = self.applyMappingEdit() }
                self.cancelMapping()
            }
        } else {
            captureShortcut()
        }
    }

    private func cancelMapping() {
        capturingShortcut = false
        selectedControl = nil
        proposedShortcut = nil
        shortcutAlert = nil
    }

    @objc private func editMappingLabel(_ sender: NSTextField) {
        let index = sender.tag
        guard var next = mapping, next.controls.indices.contains(index),
              var shortcut = next.controls[index].shortcut else { return }
        let label = sender.stringValue.isEmpty ? nil : sender.stringValue
        guard shortcut.label != label else { return }
        shortcut.label = label
        next.controls[index].shortcut = shortcut
        if stage(next) {
            if selectedControl == index { proposedShortcut?.label = label }
        } else {
            sender.stringValue = mapping?.controls[index].shortcut?.label ?? ""
        }
    }

    private func mappingMenu(at index: Int) -> NSMenu? {
        guard let control = mapping?.controls[index] else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let edit = NSMenuItem(title: control.shortcut == nil ? "Assign Shortcut…" : "Edit Shortcut…",
                              action: #selector(editMapping(_:)), keyEquivalent: "")
        edit.tag = index
        edit.target = self
        menu.addItem(edit)
        if control.shortcut != nil {
            let clear = NSMenuItem(title: "Clear Shortcut", action: #selector(clearShortcut(_:)), keyEquivalent: "")
            clear.tag = index
            clear.target = self
            clear.isEnabled = control.release == nil
            clear.toolTip = control.release == nil ? nil : "This touch control requires a hold shortcut."
            menu.addItem(clear)
        }
        return menu
    }

    @objc private func showMappingMenu(_ sender: NSButton) {
        guard let menu = mappingMenu(at: sender.tag) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    private func applyMappingEdit() -> Bool {
        guard var next = mapping, let index = selectedControl, let shortcut = proposedShortcut else {
            status.stringValue = "Capture a shortcut before applying."
            return false
        }
        if shortcut != next.controls[index].shortcut {
            next.controls[index].shortcut = shortcut
            guard stage(next) else { return false }
            mappingsTable.reloadData()
        }
        cancelMapping()
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === mappingsTable { return mapping?.controls.count ?? 0 }
        return physicalNames.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let column = tableColumn?.identifier.rawValue
        let title: String
        if tableView === mappingsTable, let mapping {
            let control = mapping.controls[row]
            switch column {
            case "Actions":
                let more = NSButton(title: "…", target: self, action: #selector(showMappingMenu(_:)))
                more.tag = row
                more.controlSize = .small
                more.setAccessibilityLabel("Mapping actions for \(gestureTitle(control))")
                return more
            case "Shortcut":
                let key = control.shortcut?.display ?? "Unassigned"
                title = control.release == nil ? key : "Hold \(key)"
            case "Mapping Label":
                guard let shortcut = control.shortcut else { return nil }
                let field = NSTextField(string: shortcut.label ?? "")
                field.isBordered = false
                field.drawsBackground = false
                field.placeholderString = "Optional label"
                field.tag = row
                field.target = self
                field.action = #selector(editMappingLabel(_:))
                (field.cell as? NSActionCell)?.sendsActionOnEndEditing = true
                return field
            default:
                let gate = control.whileHeld.flatMap { label in
                    mapping.controls.first { $0.id == label }?.physicalName
                }
                title = gestureTitle(control) + (gate.map { " while holding \($0)" } ?? "")
            }
        } else if let control = physicalControl(at: row) {
            switch column {
            case "Qty": title = String(counts[control.controlID, default: 0])
            case "Control Type":
                let type = displayedType(control)
                if type == .controlChange {
                    let detect = NSButton(title: "Detect", target: self, action: #selector(startDetection(_:)))
                    detect.controlSize = .small
                    detect.tag = row
                    let stack = NSStackView(views: [NSTextField(labelWithString: type.rawValue), detect])
                    stack.spacing = 4
                    return stack
                }
                title = type.rawValue
            case "Name":
                let name = control.physicalName
                let placeholder = isUntitledName(name)
                let field = NSTextField(string: placeholder ? "" : name)
                field.isBordered = false
                field.drawsBackground = false
                field.placeholderString = placeholder ? name : nil
                field.tag = row
                field.target = self
                field.action = #selector(renameFromField(_:))
                (field.cell as? NSActionCell)?.sendsActionOnEndEditing = true
                return field
            case "…":
                let more = NSButton(title: "…", target: self, action: #selector(controlMenu(_:)))
                more.controlSize = .small
                more.tag = row
                more.setAccessibilityLabel("Actions for \(control.physicalName)")
                return more
            default:
                title = messageLabel(control)
            }
        } else { return nil }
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
        } else if control.anyNoteVelocity == true || control.bytes[0] >> 4 == 8 {
            gesture = eventKind(control.bytes)
        } else {
            gesture = "\(eventKind(control.bytes)) \(hex(control.bytes))"
        }
        return "\(control.physicalName) · \(gesture)"
    }

    private func physicalControl(at row: Int) -> MappingControl? {
        guard physicalNames.indices.contains(row) else { return nil }
        return mapping?.controls.first { $0.physicalName == physicalNames[row] }
    }

    private func displayedType(_ control: MappingControl) -> MIDIControlType {
        if let type = control.controlType { return type }
        switch control.bytes[0] >> 4 {
        case 8, 9: return .note
        case 11: return control.wrap == nil ? .controlChange : .absolute
        default: return .pitchBend
        }
    }

    private func messageLabel(_ control: MappingControl) -> String {
        guard let address = hardwareAddress(control.bytes) else { return hex(control.bytes) }
        if displayedType(control) == .note {
            return "\(hex(address)) XX"
        }
        return hex(address) + (address.count == 1 ? " XX XX" : " XX")
    }

    private func newGesture(_ name: String, bytes: [UInt8], control: MappingControl) -> MappingControl {
        MappingControl(label: name, bytes: bytes, physicalControl: control.physicalName,
                       hardwareID: control.controlID, gestureID: UUID().uuidString, controlType: control.controlType,
                       anyNoteVelocity: bytes[0] >> 4 == 9 ? true : nil)
    }

    private func discover(_ bytes: [UInt8]) {
        guard let address = hardwareAddress(bytes), file != nil, var next = mapping else { return }
        let previousGestureCount = next.controls.count
        let matches = next.controls.filter { hardwareAddress($0.bytes) == address }
        let control: MappingControl
        if let existing = matches.first {
            control = existing
            if bytes[0] >> 4 == 9, !matches.contains(where: { $0.bytes.first.map { $0 >> 4 } == 9 }) {
                next.controls.append(newGesture("Press", bytes: bytes, control: existing))
                if stage(next, stopLive: false) {
                    mappingsTable.insertRows(at: IndexSet(integer: previousGestureCount), withAnimation: [])
                }
            }
        } else {
            var name = "Untitled"
            var suffix = 2
            while physicalNames.contains(name) {
                name = "Untitled \(suffix)"
                suffix += 1
            }
            let type: MIDIControlType = address[0] >= 0xE0 ? .pitchBend : (address[0] >= 0xB0 ? .controlChange : .note)
            control = MappingControl(label: name, bytes: bytes, physicalControl: name,
                                     hardwareID: UUID().uuidString, controlType: type)
            let label = type == .note ? (bytes[0] >> 4 == 9 ? "Press" : "Release") : eventKind(bytes)
            next.controls.append(newGesture(label, bytes: bytes, control: control))
            if bytes[0] >> 4 == 9 {
                next.controls.append(newGesture("Release", bytes: [bytes[0] - 16, bytes[1], 0], control: control))
            }
            guard stage(next, stopLive: false) else { return }
            physicalNames.append(name)
            controlsTable.insertRows(at: IndexSet(integer: physicalNames.count - 1), withAnimation: [])
            mappingsTable.insertRows(at: IndexSet(integersIn: previousGestureCount..<next.controls.count), withAnimation: [])
        }
        noteActivity(control.controlID)
    }

    private func noteActivity(_ id: String) {
        guard let uid = mapping?.uid else { return }
        counts[id, default: 0] += 1
        let previous = recentByDevice[uid, default: []]
        let newest = [id] + previous.filter { $0 != id }
        recentByDevice[uid] = Array(newest.prefix(3))
        for changed in Set(previous + [id]) { refreshActivity(changed) }
    }

    private func refreshActivity(_ id: String) {
        guard let name = mapping?.controls.first(where: { $0.controlID == id })?.physicalName,
              let row = physicalNames.firstIndex(of: name) else { return }
        if let field = controlsTable.view(atColumn: 1, row: row, makeIfNecessary: false) as? NSTextField {
            field.stringValue = String(counts[id, default: 0])
        }
        controlsTable.rowView(atRow: row, makeIfNecessary: false)?.backgroundColor = rowColor(id)
    }

    private func rowColor(_ id: String) -> NSColor {
        guard let uid = mapping?.uid, let rank = recentByDevice[uid]?.firstIndex(of: id) else {
            return .clear
        }
        let opacity: [CGFloat] = [0.30, 0.19, 0.10]
        return NSColor(name: nil) { _ in NSColor.controlAccentColor.withAlphaComponent(opacity[rank]) }
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        if tableView === controlsTable, let control = physicalControl(at: row) {
            rowView.backgroundColor = rowColor(control.controlID)
        }
    }

    @objc private func startDetection(_ sender: NSButton) {
        guard mayOpenMapping(), let control = physicalControl(at: sender.tag), displayedType(control) == .controlChange,
              let address = hardwareAddress(control.bytes), let mapping else { return }
        stopBridge()
        detector = CCDetection(address: address)
        detectionDevice = mapping.uid
        detectionControlID = control.controlID
        let alert = NSAlert()
        alert.messageText = "Detect Control Type"
        alert.informativeText = "MIDI: \(messageLabel(control)) · \(control.physicalName)\n\nMove or turn the control in both directions. Sweep a fader or bounded knob through its full range. Turn an endless encoder several steps each way."
        detectionStatus.frame = NSRect(x: 0, y: 0, width: 310, height: 65)
        alert.accessoryView = detectionStatus
        alert.addButton(withTitle: "Apply").isEnabled = false
        alert.addButton(withTitle: "Cancel")
        let retry = alert.addButton(withTitle: "Retry")
        retry.target = self
        retry.action = #selector(retryDetection)
        detectionAlert = alert
        updateDetectionStatus()
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.finishDetection(apply: response == .alertFirstButtonReturn)
        }
    }

    @objc private func retryDetection() {
        if let detector { self.detector = CCDetection(address: detector.address) }
        updateDetectionStatus()
    }

    private func updateDetectionStatus() {
        guard let detector else { return }
        let values = Set(detector.samples).sorted().prefix(12).map(String.init).joined(separator: ", ")
        let signal = detector.count == 0 ? "Waiting for signal" : "Signal received"
        let result = detector.result?.rawValue ?? "Inconclusive"
        detectionStatus.stringValue = "\(signal) · \(detector.count) messages\nValues: \(values.isEmpty ? "—" : values)\nProposed type: \(result)"
        detectionAlert?.buttons.first?.isEnabled = detector.result != nil
    }

    private func finishDetection(apply: Bool) {
        defer {
            detector = nil
            detectionDevice = nil
            detectionControlID = nil
            detectionAlert = nil
        }
        guard apply, let detector, let result = detector.result, let id = detectionControlID,
              var next = mapping, next.uid == detectionDevice,
              let sample = next.controls.first(where: { $0.controlID == id }) else { return }
        for index in next.controls.indices where next.controls[index].controlID == id {
            next.controls[index].controlType = result
        }
        if result == .relative, let values = detector.relativeValues {
            for value in values {
                let bytes = detector.address + [value]
                if !next.controls.contains(where: { $0.controlID == id && $0.bytes == bytes }) {
                    var gesture = newGesture("Turn", bytes: bytes, control: sample)
                    gesture.controlType = result
                    next.controls.append(gesture)
                }
            }
        }
        if stage(next) { refreshControls() }
    }

    @objc private func captureShortcut() {
        guard selectedControl != nil else { return }
        capturingShortcut = true
        proposedShortcut = nil
        shortcutDisplay.stringValue = "No shortcut captured\nPress a shortcut."
        shortcutAlert?.buttons.first?.isEnabled = false
    }

    private func isUntitledName(_ name: String) -> Bool {
        name == "Untitled" || name.range(of: "^Untitled [0-9]+$", options: .regularExpression) != nil
    }

    @objc private func renameFromField(_ sender: NSTextField) {
        guard let control = physicalControl(at: sender.tag) else { return }
        let name = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let placeholder = isUntitledName(control.physicalName)
        if name.isEmpty && placeholder { sender.stringValue = ""; return }
        guard !name.isEmpty, !physicalNames.contains(name) || name == control.physicalName else {
            sender.stringValue = placeholder ? "" : control.physicalName
            status.stringValue = "Enter a unique control name."
            return
        }
        stageRename(control.physicalName, to: name)
    }

    @objc private func controlMenu(_ sender: NSButton) {
        guard let control = physicalControl(at: sender.tag) else { return }
        let menu = NSMenu()
        let remove = NSMenuItem(title: "Remove Control…", action: #selector(removeControl(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = control.controlID
        menu.addItem(remove)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    private func stageRename(_ oldName: String, to name: String) {
        guard var next = mapping, oldName != name else { return }
        guard !physicalNames.contains(name) else {
            status.stringValue = "A control already has that name."
            return
        }
        for index in next.controls.indices where next.controls[index].physicalName == oldName {
            next.controls[index].hardwareID = next.controls[index].controlID
            next.controls[index].physicalControl = name
        }
        if stage(next) { refreshControls() }
    }

    @objc private func removeControl(_ sender: NSMenuItem) {
        guard mayOpenMapping(), let id = sender.representedObject as? String, let mapping,
              let name = mapping.controls.first(where: { $0.controlID == id })?.physicalName else { return }
        let shortcuts = mapping.controls.filter { $0.controlID == id }.compactMap { $0.shortcut }
        let alert = NSAlert()
        alert.messageText = "Remove \(name)?"
        let detail = shortcuts.prefix(4).map { $0.label ?? $0.display }.joined(separator: ", ")
        alert.informativeText = shortcuts.isEmpty
            ? "This removes the MIDI control. You cannot undo the removal after saving."
            : "This removes the MIDI control and all \(shortcuts.count) associated Resolve shortcut assignments (\(detail)\(shortcuts.count > 4 ? ", …" : "")). You cannot undo this after saving."
        alert.addButton(withTitle: "Remove Control").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        stageRemoval(named: name)
    }

    private func stageRemoval(named name: String) {
        guard var next = mapping else { return }
        let gestures = next.controls.filter { $0.physicalName == name }
        let removed = Set(gestures.map(\.id))
        next.controls.removeAll { $0.physicalName == name }
        if next.controls.contains(where: { $0.whileHeld.map(removed.contains) ?? false }) {
            status.stringValue = "Another control uses this touch condition. Remove that control first."
            return
        }
        if stage(next) {
            for id in Set(gestures.map(\.controlID)) { counts.removeValue(forKey: id) }
            refreshControls()
        }
    }

    @objc private func clearShortcut(_ sender: NSMenuItem) {
        guard mayOpenMapping() else { return }
        clearShortcut(at: sender.tag)
    }

    private func clearShortcut(at index: Int) {
        guard var next = mapping, next.controls[index].release == nil else { return }
        next.controls[index].shortcut = nil
        if stage(next) { mappingsTable.reloadData() }
    }

    private func stage(_ next: DeviceMapping, stopLive: Bool = true) -> Bool {
        guard file != nil else { return false }
        do {
            try next.validate()
            if stopLive { stopBridge() }
            mapping = next
            dirty = true
            return true
        } catch {
            status.stringValue = error.localizedDescription
            return false
        }
    }

    @objc private func saveDeviceMapping() {
        window.makeFirstResponder(nil)
        guard selectedControl == nil else {
            status.stringValue = "Apply or cancel the shortcut editor before saving."
            return
        }
        _ = saveChanges()
    }

    private func saveChanges() -> Bool {
        guard hasUnsavedChanges, let file, let mapping else { return !hasUnsavedChanges }
        do {
            try mapping.write(to: file)
            savedMapping = mapping
            migrationAvailable = false
            dirty = false
            status.stringValue = "Saved"
            return true
        } catch {
            status.stringValue = error.localizedDescription
            return false
        }
    }

    func confirmLeaving() -> Bool {
        window.makeFirstResponder(nil)
        guard selectedControl == nil else { return false }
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

    static func verifyIdleBridge(directory: URL) {
        var foreground: pid_t?
        var delivered: [Bool] = []
        let bridge = MappingBridge(target: { foreground }, deliver: { _, down, _ in delivered.append(down) })
        var trusted = false
        var requests = 0
        let editor = MappingEditor(directory: directory, bridge: bridge,
                                   accessibilityTrusted: { trusted }, requestAccessibility: { requests += 1 })
        let press: [UInt8] = [144, 45, 127]
        precondition(editor.bridgeButton.title == "Request Accessibility Access")
        editor.toggleBridge()
        precondition(requests == 1 && !bridge.enabled)
        trusted = true
        editor.refreshBridgeAuthorization()
        precondition(editor.bridgeButton.title == "Enable Resolve Bridge" && !bridge.enabled)
        precondition(editor.status.stringValue.hasPrefix("Accessibility access granted."))
        precondition(editor.armBridge(accessibilityGranted: true) && bridge.enabled)
        precondition(editor.bridgeButton.title == "Stop Resolve Bridge")
        foreground = 9
        editor.receive(press)
        precondition(delivered.isEmpty)
        editor.connect(0, force: true)
        precondition(!bridge.enabled)

        editor.selectMapping(for: MIDIInputChoice(uid: 77, name: "Synthetic idle bridge"))
        precondition(editor.armBridge(accessibilityGranted: true))
        editor.receive(press)
        precondition(delivered.isEmpty)
        precondition(editor.saveChanges())
        precondition(bridge.enabled)
        editor.receive(press)
        precondition(delivered.isEmpty)

        editor.openMapping(at: 0)
        editor.proposedShortcut = MappingShortcut(key: "space", mods: [])
        precondition(editor.applyMappingEdit() && !bridge.enabled)
        precondition(!editor.armBridge(accessibilityGranted: true))
        editor.receive(press)
        precondition(delivered.isEmpty)
        precondition(editor.saveChanges())
        precondition(editor.armBridge(accessibilityGranted: true))
        foreground = nil
        editor.receive(press)
        precondition(delivered.isEmpty)
        foreground = 9
        editor.receive(press)
        precondition(delivered == [true, false])
        trusted = false
        editor.refreshBridgeAuthorization()
        precondition(!bridge.enabled && editor.bridgeButton.title == "Request Accessibility Access")
        editor.receive(press)
        precondition(delivered == [true, false] && requests == 1)
        trusted = true
        editor.refreshBridgeAuthorization()
        precondition(editor.bridgeButton.title == "Enable Resolve Bridge" && !bridge.enabled)
    }

    func verifyStagedSaving(_ initial: DeviceMapping) throws {
        let url = directory.appendingPathComponent("staged-mapping.json")
        try initial.write(to: url)
        file = url
        savedMapping = initial
        mapping = initial
        let baseline = try Data(contentsOf: url)
        precondition(window.title == "Resolve Control · Preview Only" && !window.isDocumentEdited)
        precondition(!saveButton.isEnabled)
        precondition(saveButton.keyEquivalent == "s" && saveButton.keyEquivalentModifierMask == .command)
        bridge.arm()
        updateWindowTitle()
        precondition(window.title == "Resolve Control")
        stopBridge()
        clearShortcut(at: 1)
        precondition(!dirty && mapping?.controls[1].shortcut == initial.controls[1].shortcut)
        clearShortcut(at: 0)
        precondition(dirty && mapping?.controls[0].shortcut == nil)
        precondition(window.title == "Resolve Control · Preview Only · Unsaved Changes" && window.isDocumentEdited)
        precondition(saveButton.isEnabled)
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
        precondition(window.title == "Resolve Control · Preview Only" && !window.isDocumentEdited)
        let saved = try DeviceMapping.read(Data(contentsOf: url), version: 2)
        precondition(saved.controls[0].shortcut == nil)
        precondition(saved.controls[1].shortcut == initial.controls[1].shortcut)
    }

    func verifyLegacyImport(_ initial: DeviceMapping) throws {
        let v1 = directory.appendingPathComponent("device-\(initial.uid).json")
        let v2 = directory.appendingPathComponent("device-\(initial.uid).v2.json")
        let backup = try JSONEncoder().encode(initial)
        try backup.write(to: v1)
        load(device: initial.device, uid: initial.uid)
        precondition(migrationAvailable && file == v2 && saveButton.isEnabled && window.isDocumentEdited)
        precondition(window.title == "Resolve Control · Preview Only · Unsaved Changes")
        precondition(!FileManager.default.fileExists(atPath: v2.path))
        saveDeviceMapping()
        precondition(!migrationAvailable && !saveButton.isEnabled && !window.isDocumentEdited)
        precondition(window.title == "Resolve Control · Preview Only")
        let generated = try Data(contentsOf: v2)
        saveDeviceMapping()
        let afterNoOp = try Data(contentsOf: v2)
        precondition(generated == afterNoOp)
        let converted = try DeviceMapping.read(Data(contentsOf: v2), version: 2)
        precondition(converted.controls.map(\.id) == initial.controls.map(\.id))
        precondition(converted.controls.map(\.shortcut) == initial.controls.map(\.shortcut))
        precondition(converted.controls[1].release == initial.controls[1].release)
        precondition(converted.controls[2].whileHeld == initial.controls[2].whileHeld)
        precondition(converted.controls[3].wrap == initial.controls[3].wrap)
        let original = try Data(contentsOf: v1)
        precondition(original == backup)
        try FileManager.default.removeItem(at: v2)
        try FileManager.default.removeItem(at: v1)
    }

    func verifyDeviceType(_ initial: DeviceMapping) throws {
        let url = directory.appendingPathComponent("typed-device.json")
        try initial.write(to: url)
        let data = try Data(contentsOf: url)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(object["deviceType"] as? String == "midi")
        object.removeValue(forKey: "deviceType")
        let privateV2 = try JSONSerialization.data(withJSONObject: object)
        let imported = try DeviceMapping.read(privateV2, version: 2)
        precondition(imported.controls.map(\.shortcut) == initial.controls.map(\.shortcut))
        try imported.write(to: url)
        let encoded = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        precondition(encoded["deviceType"] as? String == "midi")
        object["deviceType"] = "gamepad"
        let unsupported = try JSONSerialization.data(withJSONObject: object)
        do {
            _ = try DeviceMapping.read(unsupported, version: 2)
            preconditionFailure("Accepted an unsupported device type.")
        } catch let error as MappingError {
            precondition(error.message == "Unsupported mapping device type.")
        }
    }

    func verifyReservedCondition() throws {
        let url = directory.appendingPathComponent("device-42.json")
        let data = Data("""
        {"version":1,"device":"Future MIDI","uid":42,"controls":[
            {"label":"Conditional pad","bytes":[144,1,127],"shortcut":{"key":"space","mods":[]},
             "condition":{"held":"Modifier pad"}}
        ]}
        """.utf8)
        try data.write(to: url)
        load(device: "Future MIDI", uid: 42)
        precondition(mapping == nil && file == nil)
        precondition(status.stringValue.contains("Composite gesture conditions"))
        let afterLoad = try Data(contentsOf: url)
        precondition(afterLoad == data)
    }

    func verifyMappingEditor(_ initial: DeviceMapping) throws {
        var fixture = initial
        fixture.controls.append(MappingControl(label: "Spare pad", bytes: [144, 45, 127]))
        let url = directory.appendingPathComponent("device-\(fixture.uid).v2.json")
        try fixture.write(to: url)
        load(device: fixture.device, uid: fixture.uid)
        render()
        let count = numberOfRows(in: mappingsTable)
        let index = count - 1
        let menu = mappingMenu(at: index)!
        precondition(menu.items.map(\.title) == ["Assign Shortcut…"])
        editMapping(menu.items[0])
        precondition(selectedControl == index && proposedShortcut == nil)
        acceptShortcut(characters: "p", code: 35, modifiers: [])
        precondition(!capturingShortcut && proposedShortcut?.key == "p")
        captureShortcut()
        precondition(capturingShortcut && proposedShortcut == nil)
        acceptShortcut(characters: "p", code: 35, modifiers: [])
        let added = applyMappingEdit()
        precondition(added && numberOfRows(in: mappingsTable) == count && dirty)
        let assignedMenu = mappingMenu(at: index)!
        precondition(assignedMenu.items.map(\.title) == ["Edit Shortcut…", "Clear Shortcut"])
        precondition(assignedMenu.items[1].isEnabled)
        precondition(mappingMenu(at: 1)?.items.last?.isEnabled == false)
        let label = NSTextField(string: "Play alternate")
        label.tag = index
        editMappingLabel(label)
        precondition(mapping?.controls[index].shortcut?.label == "Play alternate")
        editMapping(assignedMenu.items[0])
        acceptShortcut(characters: "q", code: 12, modifiers: [.command])
        cancelMapping()
        precondition(mapping?.controls[index].shortcut?.key == "p")
        openMapping(at: index)
        acceptShortcut(characters: "q", code: 12, modifiers: [])
        precondition(proposedShortcut?.label == "Play alternate")
        let edited = applyMappingEdit()
        precondition(edited && mapping?.controls[index].shortcut?.key == "q")
        let saved = saveChanges()
        precondition(saved)
        load(device: fixture.device, uid: fixture.uid)
        render()
        precondition(mapping?.controls[index].shortcut?.key == "q")
        precondition(mapping?.controls[index].shortcut?.label == "Play alternate")
        clearShortcut(assignedMenu.items[1])
        precondition(numberOfRows(in: mappingsTable) == count && mapping?.controls[index].shortcut == nil)
        precondition(mappingMenu(at: index)?.items.map(\.title) == ["Assign Shortcut…"])
        let deleted = saveChanges()
        precondition(deleted)
        load(device: fixture.device, uid: fixture.uid)
        render()
        precondition(numberOfRows(in: mappingsTable) == count && mapping?.controls[index].label == "Spare pad")
    }

    func verifyDeviceIsolation() throws {
        let first = MIDIInputChoice(uid: 51, name: "Synthetic First")
        let second = MIDIInputChoice(uid: 52, name: "Synthetic Second")
        let choices = [first, second]
        updateDevices(["Choose MIDI Device"] + choices.map(\.name), selection: 0)
        deviceChanged = { [weak self] index in
            guard let self, self.prepareDeviceChange() else { return }
            self.selectMapping(for: choices[index - 1])
        }
        let sharedMessage: [UInt8] = [145, 30, 127]
        let sharedShortcut = MappingShortcut(key: "space", mods: [])
        func select(_ index: Int) {
            devices.selectItem(at: index)
            selectDevice()
        }
        func assignAndSave() {
            openMapping(at: 0)
            proposedShortcut = sharedShortcut
            let applied = applyMappingEdit()
            precondition(applied)
            saveDeviceMapping()
            precondition(!dirty)
        }
        select(1)
        receive(sharedMessage)
        stageRename("Untitled", to: "First pad")
        precondition(numberOfRows(in: controlsTable) == 1 && numberOfRows(in: mappingsTable) == 2)
        assignAndSave()
        let firstURL = directory.appendingPathComponent("device-51.v2.json")
        let original = try Data(contentsOf: firstURL)
        select(2)
        precondition(mapping?.uid == second.uid)
        precondition(numberOfRows(in: controlsTable) == 0 && numberOfRows(in: mappingsTable) == 0)
        receive(sharedMessage)
        stageRename("Untitled", to: "Second pad")
        receive([176, 6, 1])
        precondition(numberOfRows(in: controlsTable) == 2 && numberOfRows(in: mappingsTable) == 3)
        assignAndSave()
        let unchanged = try Data(contentsOf: firstURL)
        precondition(original == unchanged)
        select(1)
        precondition(physicalNames == ["First pad"] && mapping?.controls.count == 2)
        precondition(mapping?.controls[0].shortcut == sharedShortcut)
        let firstControl = mapping?.controls[0].controlID
        select(2)
        precondition(physicalNames.count == 2 && physicalNames.first == "Second pad")
        precondition(mapping?.controls[0].shortcut == sharedShortcut && mapping?.controls[0].controlID != firstControl)
        selectMapping(for: MIDIInputChoice(uid: first.uid, name: "Mismatched endpoint"))
        precondition(mapping == nil && file == nil)
        precondition(status.stringValue.contains("identity"))
        precondition(!bridge.enabled)
    }

    func verifyColumnResizing() {
        let tables = [controlsTable, mappingsTable]
        for table in tables {
            precondition(table.allowsColumnResizing)
            for column in table.tableColumns.dropLast() {
                precondition(column.resizingMask.contains(.userResizingMask) && column.minWidth > 0)
            }
            guard let actions = table.tableColumns.last else { preconditionFailure("Missing actions") }
            precondition(actions.title.isEmpty)
            precondition(actions.identifier.rawValue == (table === controlsTable ? "…" : "Actions"))
            precondition(actions.resizingMask.isEmpty && actions.minWidth == actions.maxWidth)
            table.tableColumns[0].width += 31
        }
        let widths = tables.map { $0.tableColumns.map(\.width) }
        window.setContentSize(NSSize(width: 625, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(tables.map { $0.tableColumns.map(\.width) } == widths)
    }

    func captureTestTabs(to directory: URL) throws {
        window.center()
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        status.stringValue = "Synthetic MIDI"
        devices.addItem(withTitle: "Synthetic MIDI")
        for event: [UInt8] in [[145, 3, 127], [144, 1, 127], [128, 1, 0], [176, 3, 1], [176, 3, 127]] {
            receive(event)
        }
        func capture(_ viewWindow: NSWindow, as title: String) throws {
            viewWindow.contentView?.layoutSubtreeIfNeeded()
            viewWindow.display()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l\(viewWindow.windowNumber)",
                                 directory.appendingPathComponent("\(title).png").path]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0 else {
                throw MappingError(message: "Could not capture \(title).")
            }
        }
        let originalSize = window.contentView?.bounds.size ?? .zero
        tabs.selectTabViewItem(at: 0)
        try capture(window, as: "Controls")
        precondition(controlsTable.rect(ofColumn: 4).maxX <= controlsTable.enclosingScrollView!.contentSize.width)
        tabs.selectTabViewItem(at: 1)
        try capture(window, as: "Mappings")
        precondition(mappingsTable.rect(ofColumn: 3).maxX <= mappingsTable.enclosingScrollView!.contentSize.width)
        let closedHeight = mappingsTable.enclosingScrollView?.frame.height ?? 0
        if let mapping, !mapping.controls.isEmpty {
            openMapping(at: 0)
            if let alert = shortcutAlert {
                precondition(capturingShortcut && alert.buttons.first?.isEnabled == false)
                try capture(alert.window, as: "Capture Shortcut")
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                             timestamp: 0, windowNumber: alert.window.windowNumber,
                                             context: nil, characters: "s", charactersIgnoringModifiers: "s",
                                             isARepeat: false, keyCode: 1)!
                precondition(handleShortcutEvent(event) == nil)
                precondition(!capturingShortcut && alert.buttons.first?.isEnabled == true)
                alert.buttons.last?.performClick(nil)
                precondition(capturingShortcut && alert.buttons.first?.isEnabled == false)
                acceptShortcut(characters: "s", code: 1, modifiers: [.command, .shift])
                try capture(alert.window, as: "Captured Shortcut")
                window.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                precondition(selectedControl == nil)
                precondition(self.mapping?.controls[0].shortcut == mapping.controls[0].shortcut)
                let file = self.file!
                let beforeApply = try Data(contentsOf: file)
                openMapping(at: 0)
                acceptShortcut(characters: "s", code: 1, modifiers: [.command, .shift])
                shortcutAlert?.buttons.first?.performClick(nil)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                precondition(selectedControl == nil && dirty)
                precondition(self.mapping?.controls[0].shortcut?.mods == ["cmd", "shift"])
                let afterApply = try Data(contentsOf: file)
                precondition(beforeApply == afterApply)
            }
        }
        window.setContentSize(NSSize(width: originalSize.width, height: originalSize.height + 160))
        try capture(window, as: "Mappings Tall")
        let tallHeight = mappingsTable.enclosingScrollView?.frame.height ?? 0
        precondition(abs(tallHeight - closedHeight - 160) < 1)
        if let content = window.contentView {
            let saveFrame = saveButton.convert(saveButton.bounds, to: content)
            let deviceFrame = devices.convert(devices.bounds, to: content)
            precondition(content.bounds.contains(saveFrame))
            precondition(abs(content.bounds.maxX - saveFrame.maxX - 16) < 6)
            precondition(abs(saveFrame.midY - deviceFrame.midY) < 4)
        }
        window.setContentSize(originalSize)
        tabs.selectTabViewItem(at: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let originalTableHeight = controlsTable.enclosingScrollView?.frame.height ?? 0
        window.setContentSize(NSSize(width: originalSize.width, height: originalSize.height + 160))
        try capture(window, as: "Controls Tall")
        let tallTableHeight = controlsTable.enclosingScrollView?.frame.height ?? 0
        precondition(abs(tallTableHeight - originalTableHeight - 160) < 1)
        window.setContentSize(originalSize)
        if let row = physicalNames.indices.first(where: { row in
            physicalControl(at: row).map(displayedType) == .controlChange
        }), let control = physicalControl(at: row), let address = hardwareAddress(control.bytes) {
            let detect = NSButton()
            detect.tag = row
            startDetection(detect)
            if let alert = detectionAlert {
                precondition(alert.buttons.first?.isEnabled == false)
                alert.buttons.last?.performClick(nil)
                precondition(detector?.count == 0)
                for value: UInt8 in [1, 1, 1, 1, 127, 127, 127, 127] { receive(address + [value]) }
                precondition(alert.buttons.first?.isEnabled == true)
                try capture(alert.window, as: "Detect")
                window.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
            }
        }
    }

    func verifyPhysicalControls(_ initial: DeviceMapping) throws {
        let url = directory.appendingPathComponent("device-\(initial.uid).v2.json")
        try initial.write(to: url)
        load(device: initial.device, uid: initial.uid)
        render()
        let initialCount = physicalNames.count
        let press: [UInt8] = [145, 30, 91]
        let release: [UInt8] = [129, 30, 44]
        let zeroRelease: [UInt8] = [145, 30, 0]
        for event in [press, release, zeroRelease, press] { receive(event) }
        precondition(physicalNames.count == initialCount + 1)
        let button = mapping!.controls.last!
        let nameColumn = controlsTable.tableColumns[3]
        let nameField = tableView(controlsTable, viewFor: nameColumn, row: initialCount) as! NSTextField
        precondition(nameField.isEditable && nameField.stringValue.isEmpty && nameField.placeholderString == "Untitled")
        renameFromField(nameField)
        precondition(mapping?.controls.last?.controlID == button.controlID)
        nameField.stringValue = "Renamed pad"
        renameFromField(nameField)
        precondition(mapping?.controls.last?.physicalName == "Renamed pad")
        precondition(mapping?.controls.last?.controlID == button.controlID)
        precondition(counts[button.controlID] == 4)
        let noteGestures = mapping?.controls.filter { $0.controlID == button.controlID } ?? []
        precondition(noteGestures.count == 2)
        precondition(noteGestures[0].matches([145, 30, 12]) && !noteGestures[0].matches([129, 30, 0]))
        receive([176, 31, 1])
        let cc = mapping!.controls.last!
        precondition(physicalNames.count == initialCount + 2 && displayedType(cc) == .controlChange)
        let a = button.controlID
        let b = cc.controlID
        let c = initial.controls[0].controlID
        let d = initial.controls[3].controlID
        let order = physicalNames
        precondition(recentByDevice[initial.uid] == [b, a])
        receive([176, 31, 1])
        precondition(recentByDevice[initial.uid] == [b, a])
        receive(initial.controls[0].bytes)
        precondition(recentByDevice[initial.uid] == [c, b, a])
        receive(initial.controls[3].bytes + [64])
        precondition(recentByDevice[initial.uid] == [d, c, b])
        receive(release)
        precondition(recentByDevice[initial.uid] == [a, d, c])
        receive(zeroRelease)
        precondition(recentByDevice[initial.uid] == [a, d, c] && counts[a] == 6)
        precondition(physicalNames == order)
        let otherUID: Int32 = initial.uid + 1
        recentByDevice[otherUID] = [b]
        precondition(recentByDevice[initial.uid] == [a, d, c] && recentByDevice[otherUID] == [b])
        detector = CCDetection(address: [176, 31])
        detectionDevice = initial.uid
        detectionControlID = cc.controlID
        for _ in 0..<4 {
            receive([176, 32, 127])
            receive([176, 31, 1])
        }
        precondition(detector?.count == 4 && detector?.result == nil)
        retryDetection()
        precondition(detector?.count == 0 && detector?.result == nil)
        finishDetection(apply: true)
        precondition(mapping?.controls.last?.controlType == .controlChange)
        func sampleRelative() {
            detector = CCDetection(address: [176, 31])
            detectionDevice = initial.uid
            detectionControlID = cc.controlID
            for value: UInt8 in [1, 1, 1, 1, 127, 127, 127, 127] { receive([176, 31, value]) }
        }
        sampleRelative()
        precondition(detector?.result == .relative)
        finishDetection(apply: false)
        precondition(mapping?.controls.last?.controlType == .controlChange)
        sampleRelative()
        finishDetection(apply: true)
        precondition(mapping?.controls.filter { $0.controlID == cc.controlID }.map(\.controlType) == [.relative, .relative])
        var absolute = CCDetection(address: [176, 31])
        for value: UInt8 in [0, 10, 25, 45, 70, 90, 112, 127, 110, 75, 38, 0] {
            absolute.receive([176, 31, value])
        }
        precondition(absolute.result == .absolute)
        let touch = initial.controls[1]
        stageRename(touch.physicalName, to: "Renamed touch")
        stageRemoval(named: "Renamed touch")
        precondition(mapping?.controls[1].controlID == touch.controlID)
        precondition(mapping?.controls[1].shortcut == touch.shortcut)
        precondition(mapping?.controls[2].whileHeld == initial.controls[2].whileHeld)
        clearShortcut(at: 0)
        precondition(mapping?.controls[0].id == initial.controls[0].id && mapping?.controls[0].shortcut == nil)
        stageRemoval(named: initial.controls[3].physicalName)
        precondition(!mapping!.controls.contains { $0.id == initial.controls[3].id })
        stageRename(cc.physicalName, to: "Removed jog")
        stageRemoval(named: "Removed jog")
        precondition(counts[cc.controlID] == nil && recentByDevice[initial.uid]?.contains(cc.controlID) != true)
        for value: UInt8 in [63, 65, 60, 57] { receive([176, 31, value]) }
        let replacement = mapping!.controls.last!
        precondition(replacement.controlID != cc.controlID && replacement.physicalName != "Removed jog")
        precondition(replacement.shortcut == nil && counts[replacement.controlID] == 4)
        precondition(recentByDevice[initial.uid]?.first == replacement.controlID)
        let saved = saveChanges()
        precondition(saved && !bridge.enabled)
        load(device: initial.device, uid: initial.uid)
        precondition(mapping?.controls.last?.controlType == .controlChange)
        precondition(mapping?.controls.last?.id == replacement.id && mapping?.controls.last?.shortcut == nil)
        precondition(mapping?.controls[1].controlID == touch.controlID && mapping?.controls[1].id == touch.id)
    }

    func receive(_ packet: [UInt8]) {
        guard let bytes = DeviceMapping.canonical(packet) else { return }
        if let detector {
            if detectionDevice == mapping?.uid, hardwareAddress(packet) == detector.address {
                self.detector?.receive(packet)
                if let id = detectionControlID { noteActivity(id) }
                updateDetectionStatus()
            }
            return
        }
        if (window.isVisible || endpoint == 0) && NSApp.modalWindow == nil { discover(bytes) }
        guard let mapping else { return }
        bridge.receive(bytes, mapping: mapping)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmLeaving() }

    func windowWillClose(_ notification: Notification) { stopBridge() }

}
