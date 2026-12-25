import AppKit
import CoreMIDI

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func signalAddress(_ bytes: [UInt8]) -> [UInt8] {
    guard bytes.count == 3 else { return bytes }
    let status = bytes[0], control = bytes[1]
    // Known continuous controls on the S2. Relative encoders keep their full bytes.
    let continuous = ([0xB5, 0xB6].contains(status) && (1...6).contains(control))
        || (status == 0xB7 && [1, 7].contains(control))
        || ([0xB1, 0xB3].contains(status) && control == 42)
    return continuous ? Array(bytes.prefix(2)) : bytes
}

struct SignalRow {
    let address: [UInt8]
    var count: Int
    var minimum: UInt8
    var maximum: UInt8
    var key: String { hex(address) }
    var display: String {
        guard address.count == 2, address[0] & 0xF0 == 0xB0 else { return key }
        return key + (minimum == maximum
            ? String(format: " %02X", minimum)
            : String(format: " %02X–%02X", minimum, maximum))
    }
}

struct SavedSignal: Codable, Equatable {
    let bytes: [UInt8]
    let label: String
}

private struct LegacyCapture: Decodable {
    let name: String
    let events: [LegacyEvent]?
    let signals: [SavedSignal]?
}

private struct LegacyEvent: Decodable {
    let bytes: [UInt8]
}

struct SignalMap {
    private(set) var signals: [SavedSignal] = []

    mutating func merge(_ additions: [SavedSignal]) -> [String] {
        var labels = Dictionary(uniqueKeysWithValues: signals.map { ($0.bytes, $0.label) })
        var conflicts: [String] = []
        for signal in additions {
            let label = signal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !signal.bytes.isEmpty, !label.isEmpty else { continue }
            let address = signalAddress(signal.bytes)
            if let existing = labels[address] {
                if existing != label {
                    let conflict = "\(hex(address)) is already labeled “\(existing)”. New label: “\(label)”"
                    if !conflicts.contains(conflict) { conflicts.append(conflict) }
                }
            } else {
                labels[address] = label
                signals.append(SavedSignal(bytes: address, label: label))
            }
        }
        signals.sort { $0.bytes.lexicographicallyPrecedes($1.bytes) }
        return conflicts
    }

    static func load(from file: URL, legacy: URL) throws -> (SignalMap, [String]) {
        let decoder = JSONDecoder()
        var map = SignalMap()
        if FileManager.default.fileExists(atPath: file.path) {
            let signals = try decoder.decode([SavedSignal].self, from: Data(contentsOf: file))
            let conflicts = map.merge(signals)
            return (map, conflicts)
        }
        guard FileManager.default.fileExists(atPath: legacy.path) else { return (map, []) }
        let captures = try decoder.decode([LegacyCapture].self, from: Data(contentsOf: legacy))
        let conflicts = map.merge(captures.flatMap { capture -> [SavedSignal] in
            if let signals = capture.signals { return signals }
            // An older capture has only a title. Use it if it identifies exactly one command.
            let addresses = Set((capture.events ?? []).map { signalAddress($0.bytes) })
            guard addresses.count == 1, let address = addresses.first else { return [] }
            return [SavedSignal(bytes: address, label: capture.name)]
        })
        try map.write(to: file)
        return (map, conflicts)
    }

    func write(to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(signals).write(to: file, options: .atomic)
    }
}

final class Recorder {
    private(set) var started: Date?
    private(set) var rows: [SignalRow] = []
    private(set) var count = 0
    private var positions: [[UInt8]: Int] = [:]
    private var clearedAt = Date.distantPast

    func resume() { started = Date() }
    func end() { started = nil }
    func clear() {
        clearedAt = Date()
        rows.removeAll()
        positions.removeAll()
        count = 0
    }

    func receive(_ bytes: [UInt8], at now: Date) {
        guard let started, now >= started, now >= clearedAt, let value = bytes.last,
              bytes != [0xF8], bytes != [0xFE] else { return }
        let address = signalAddress(bytes)
        count += 1
        if let index = positions[address] {
            rows[index].count += 1
            rows[index].minimum = min(rows[index].minimum, value)
            rows[index].maximum = max(rows[index].maximum, value)
        } else {
            positions[address] = rows.count
            rows.append(SignalRow(address: address, count: 1, minimum: value, maximum: value))
        }
    }
}
func deviceName(_ source: MIDIEndpointRef) -> String {
    var name: Unmanaged<CFString>?
    return MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name) == noErr
        ? (name?.takeRetainedValue() as String? ?? "") : ""
}
struct MIDIInputChoice: Equatable {
    let uid: Int32
    let name: String
}

func availableMIDIInputs() -> [(MIDIInputChoice, MIDIEndpointRef)] {
    let sources = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource)
    let choices = sources.compactMap { endpoint -> (MIDIInputChoice, MIDIEndpointRef)? in
        var uid: Int32 = 0
        let name = deviceName(endpoint)
        guard !name.isEmpty, MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uid) == noErr,
              uid != 0 else { return nil }
        return (MIDIInputChoice(uid: uid, name: name), endpoint)
    }
    let byUID = Dictionary(grouping: choices, by: { $0.0.uid })
    return choices.filter { byUID[$0.0.uid]?.count == 1 }
}

struct MIDIChannelMessages {
    private var running: UInt8?
    private var data: [UInt8] = []
    private var remaining = 0

    mutating func read(_ bytes: [UInt8]) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        for byte in bytes {
            if byte >= 0xF8 { continue }
            if byte >= 0x80 {
                data.removeAll(keepingCapacity: true)
                running = byte < 0xF0 ? byte : nil
                remaining = 0
                continue
            }
            guard let running else { continue }
            if remaining == 0 { remaining = (0xC0..<0xE0).contains(running) ? 1 : 2 }
            data.append(byte)
            remaining -= 1
            if remaining == 0 {
                messages.append([running] + data)
                data.removeAll(keepingCapacity: true)
            }
        }
        return messages
    }
}
struct MapperInstallation {
    let root: URL

    init(bundleURL: URL) {
        let bundle = bundleURL.resolvingSymlinksInPath()
        let parent = bundle.deletingLastPathComponent()
        let grandparent = parent.deletingLastPathComponent()
        // The installer can keep the real bundle in mappings/.app to move it with its data.
        if parent.lastPathComponent == ".app", grandparent.lastPathComponent == "mappings" {
            root = grandparent.deletingLastPathComponent()
        } else {
            root = parent
        }
    }

    var mappings: URL { root.appendingPathComponent("mappings", isDirectory: true) }
    var updater: URL { root.appendingPathComponent("update.sh", isDirectory: false) }
}

final class FlippedDocument: NSView {
    override var isFlipped: Bool { true }
}
final class Mapper: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let recorder = Recorder()
    lazy var editor = MappingEditor(directory: {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--mappings-directory"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return MapperInstallation(bundleURL: Bundle.main.bundleURL).mappings
    }())
    var client: MIDIClientRef = 0
    var port: MIDIPortRef = 0
    var source: MIDIEndpointRef = 0
    var connectionSerial = 0
    var chosenInput: MIDIInputChoice?
    var choices: [(MIDIInputChoice, MIDIEndpointRef)] = []
    var channelMessages = MIDIChannelMessages()
    var midiError: OSStatus = 0
    var spaceHeld = false
    var monitor: Any?
    var refresh: Timer?
    var map = SignalMap()
    var fileError = false
    var recorderLoaded = false
    var conflicts: [String] = []
    var renderedCount = -1
    let win = NSWindow(contentRect: NSRect(x:0,y:0,width:650,height:510), styleMask:[.titled,.closable,.miniaturizable,.resizable], backing:.buffered,defer:false)
    let status = NSTextField(labelWithString: "")
    let note = NSTextField(wrappingLabelWithString: "Ready to record")
    let signalList = NSStackView()
    let savedList = NSStackView()
    let recordList = NSStackView()
    let signalScroll = NSScrollView()
    let signalDocument = FlippedDocument(frame:NSRect(x:0,y:0,width:650,height:160))
    var labelFields: [String:NSTextField] = [:]
    var rowDisplays: [String:(NSTextField,NSTextField)] = [:]
    let emptySignals: NSTextField = {
        let field = NSTextField(labelWithString:"Record MIDI to see signals, counts, and labels here.")
        field.textColor = .secondaryLabelColor
        return field
    }()
    let record = NSButton(title:"Start Recording", target:nil, action:nil)
    let save = NSButton(title:"Save Signals", target:nil, action:nil)
    let clear = NSButton(title:"Clear Current Recording", target:nil, action:nil)
    let history = NSTextField(wrappingLabelWithString: "")
    let file: URL
    let legacyFile: URL

    init(directory: URL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) {
        file = directory.appendingPathComponent("signals.local.json")
        legacyFile = directory.appendingPathComponent("captures.local.json")
        super.init()
    }

    func loadSaved() {
        do {
            (map, conflicts) = try SignalMap.load(from: file, legacy: legacyFile)
        } catch {
            fileError = true
            note.stringValue = "Could not load the signal map. \(error.localizedDescription)"
        }
        renderSaved()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--mapping-demo") {
            do { try editor.showDemo() }
            catch { NSApp.presentError(error) }
            return
        }
        let title = NSTextField(labelWithString: "MIDI Signal Recorder")
        title.font = .systemFont(ofSize: 23, weight: .semibold)
        let instructions = NSTextField(wrappingLabelWithString: "Hold Space or click Start Recording. Use one control on the Traktor, then release Space or click Stop Recording. Label the signals you want to keep and click Save Signals.")
        status.font = .systemFont(ofSize: 13, weight: .medium)
        let scroll = signalScroll
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let document = signalDocument
        scroll.documentView = document
        let draftHeading = NSTextField(labelWithString:"Current Recording")
        draftHeading.font = .systemFont(ofSize:13,weight:.semibold)
        let savedHeading = NSTextField(labelWithString:"Saved Signals")
        savedHeading.font = .systemFont(ofSize:13,weight:.semibold)
        document.addSubview(recordList)
        recordList.translatesAutoresizingMaskIntoConstraints = false
        for list in [recordList,signalList,savedList] {
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = 7
        }
        recordList.spacing = 11
        for view in [draftHeading,signalList,NSBox(),savedHeading,savedList] {
            if let divider = view as? NSBox { divider.boxType = .separator }
            recordList.addArrangedSubview(view)
        }
        NSLayoutConstraint.activate([
            recordList.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:12),
            recordList.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-12),
            recordList.topAnchor.constraint(equalTo:document.topAnchor,constant:9),
            signalList.widthAnchor.constraint(equalTo:recordList.widthAnchor),
            savedList.widthAnchor.constraint(equalTo:recordList.widthAnchor)
        ])
        record.target = self; record.action = #selector(toggle)
        save.target = self; save.action = #selector(saveSignals)
        clear.target = self; clear.action = #selector(clearCurrentRecording)
        clear.isEnabled = false
        let reveal = NSButton(title:"Show JSON",target:self,action:#selector(showFile))
        let edit = NSButton(title:"Controls & Mappings",target:self,action:#selector(showMappings))
        let buttons = NSStackView(views:[record,save,clear,reveal,edit])
        buttons.spacing = 12
        history.textColor = .secondaryLabelColor
        let box = NSStackView(views:[title,status,instructions,buttons,note,scroll,history])
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 10
        let view = NSView(frame:NSRect(x:0,y:0,width:760,height:570))
        view.addSubview(box)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:20),
            box.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20),
            box.topAnchor.constraint(equalTo:view.topAnchor,constant:18),
            box.bottomAnchor.constraint(equalTo:view.bottomAnchor,constant:-18),
            scroll.widthAnchor.constraint(equalTo:box.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:150),
            instructions.widthAnchor.constraint(equalTo:box.widthAnchor),
            history.widthAnchor.constraint(equalTo:box.widthAnchor),
            note.widthAnchor.constraint(equalTo:box.widthAnchor)
        ])
        win.contentView = view; win.title = "MIDI Signal Recorder"; win.delegate = self
        win.isReleasedWhenClosed = false
        win.contentMinSize = NSSize(width:560,height:410)
        win.collectionBehavior.insert(.fullScreenPrimary)
        win.setContentSize(NSSize(width:760,height:570))
        view.layoutSubtreeIfNeeded()
        resizeDocument()
        win.center()
        NSApp.activate(ignoringOtherApps:true)
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak self] event in
            guard let self, event.window === self.win, event.keyCode == 49 else { return event }
            if event.type == .keyUp, self.spaceHeld {
                self.spaceHeld = false; self.finish(); return nil
            }
            if event.type == .keyDown, !(self.win.firstResponder is NSTextView), !event.modifierFlags.contains(.command) {
                if !event.isARepeat, self.recorder.started == nil {
                    self.spaceHeld = self.begin()
                }
                return nil
            }
            return event
        }
        midiError = MIDIClientCreateWithBlock("Resolve Control" as CFString, &client) { _ in }
        if midiError == noErr {
            midiError = MIDIInputPortCreateWithBlock(client, "MIDI input" as CFString, &port) { [weak self] list, connection in
                let serial = connection.map { Int(bitPattern: $0) } ?? 0
                let receivedAt = Date()
                let offset = MemoryLayout<MIDIPacketList>.offset(of: \MIDIPacketList.packet) ?? 4
                var packet = UnsafeRawPointer(list).advanced(by: offset).assumingMemoryBound(to: MIDIPacket.self)
                var batch = [[UInt8]]()
                for _ in 0..<list.pointee.numPackets {
                    let p = packet.pointee
                    batch.append(withUnsafeBytes(of: p.data) { Array($0.prefix(Int(p.length))) })
                    packet = UnsafePointer(MIDIPacketNext(packet))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.source != 0, self.connectionSerial == serial else { return }
                    self.receive(batch, at: receivedAt)
                }
            }
        }
        editor.deviceChanged = { [weak self] index in
            guard let self else { return }
            let requested = index > 0 && index <= self.choices.count ? self.choices[index - 1].0 : nil
            if requested != self.chosenInput && self.editor.prepareDeviceChange() {
                self.chosenInput = requested
            }
            self.tick()
        }
        tick()
        editor.show(source: source)
        refresh = Timer.scheduledTimer(withTimeInterval:0.16,repeats:true) { [weak self] _ in self?.tick() }
    }
    func tick() {
        choices = midiError == noErr ? availableMIDIInputs() : []
        let index = choices.firstIndex { $0.0 == chosenInput }
        let available = index.map { choices[$0].1 } ?? 0
        editor.updateDevices([chosenInput != nil && index == nil ? "Selected device unavailable" : "Choose MIDI Device"]
            + choices.map { $0.0.name }, selection: index.map { $0 + 1 } ?? 0)
        if available != source {
            if recorder.started != nil { finish() }
            if source != 0 { MIDIPortDisconnectSource(port, source) }
            channelMessages = MIDIChannelMessages()
            connectionSerial += 1
            source = available
            if source != 0,
               MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: connectionSerial)) != noErr {
                source = 0
            }
            editor.connect(source)
        }
        editor.refreshBridgeAuthorization(periodic: true)
        editor.bridge.focusChanged()
        status.stringValue = midiError != noErr ? "CoreMIDI error \(midiError)" :
            source == 0 ? "Choose a MIDI input in Resolve Control." : "Connected: \(deviceName(source))"
        updateDraft()
        record.isEnabled = source != 0 || recorder.started != nil
        save.isEnabled = recorder.started == nil && recorder.count > 0 && !fileError
    }

    func receive(_ batch: [[UInt8]], at time: Date) {
        for bytes in batch {
            recorder.receive(bytes, at: time)
            if source != 0 {
                for message in channelMessages.read(bytes) { editor.receive(message) }
            }
        }
        updateDraft()
    }

    func updateDraft() {
        guard renderedCount != recorder.count else { return }
        renderedCount = recorder.count
        clear.isEnabled = recorder.count > 0
        renderSignals()
        if recorder.started != nil {
            note.stringValue = "Recording: \(recorder.count) events • \(recorder.rows.count) signals"
        }
    }

    func resizeDocument() {
        let width = max(signalScroll.contentSize.width,1)
        signalDocument.setFrameSize(NSSize(width:width,height:max(signalDocument.frame.height,1)))
        signalDocument.layoutSubtreeIfNeeded()
        let height = max(signalScroll.contentSize.height, recordList.fittingSize.height + 18)
        signalDocument.setFrameSize(NSSize(width:width,height:height))
    }
    func windowDidResize(_ notification: Notification) { resizeDocument() }
    func renderSaved() {
        for item in savedList.arrangedSubviews { savedList.removeArrangedSubview(item); item.removeFromSuperview() }
        for signal in map.signals {
            let line = NSTextField(labelWithString: "\(hex(signal.bytes)) → \(signal.label)")
            line.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            line.isSelectable = true
            line.toolTip = line.stringValue
            savedList.addArrangedSubview(line)
        }
        let count = "Signals saved: \(map.signals.count)"
        history.stringValue = ([count] + conflicts).joined(separator: "\n")
        resizeDocument()
    }
    func renderSignals() {
        let rows = recorder.rows
        if rows.isEmpty {
            if emptySignals.superview == nil {
                for item in signalList.arrangedSubviews { signalList.removeArrangedSubview(item); item.removeFromSuperview() }
                rowDisplays.removeAll()
                labelFields.removeAll()
                signalList.addArrangedSubview(emptySignals)
                resizeDocument()
            }
            return
        }
        if emptySignals.superview != nil {
            signalList.removeArrangedSubview(emptySignals)
            emptySignals.removeFromSuperview()
        }
        var added = false
        for row in rows {
            if let (bytes,count) = rowDisplays[row.key] {
                if bytes.stringValue != row.display { bytes.stringValue = row.display; bytes.toolTip = row.display }
                if count.stringValue != "×"+String(row.count) { count.stringValue = "×"+String(row.count) }
                continue
            }
            added = true
            let bytes = NSTextField(labelWithString:row.display)
            bytes.font = .monospacedSystemFont(ofSize:13,weight:.medium)
            bytes.lineBreakMode = .byTruncatingTail
            bytes.toolTip = row.display
            bytes.widthAnchor.constraint(equalToConstant:135).isActive = true
            let count = NSTextField(labelWithString:"×"+String(row.count))
            count.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
            count.widthAnchor.constraint(equalToConstant:62).isActive = true
            let field = NSTextField(string:"")
            field.placeholderString = "Signal label"
            let line = NSStackView(views:[bytes,count,field])
            line.spacing = 9
            signalList.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo:signalList.widthAnchor).isActive = true
            rowDisplays[row.key] = (bytes,count)
            labelFields[row.key] = field
        }
        if added { resizeDocument() }
    }
    func begin() -> Bool {
        guard source != 0 else { return false }
        recorder.resume()
        record.title = "Stop Recording"
        renderedCount = -1
        tick()
        return true
    }
    func finish() {
        guard recorder.started != nil else { return }
        recorder.end()
        updateDraft()
        record.title = recorder.count == 0 ? "Start Recording" : "Resume Recording"
        note.stringValue = recorder.count == 0
            ? "No MIDI signals captured. Try again."
            : "Events captured: \(recorder.count). Label the signals you want to keep."
        save.isEnabled = recorder.count > 0 && !fileError
    }
    @objc func toggle() {
        if recorder.started == nil { _ = begin() } else { spaceHeld = false; finish() }
    }
    @objc func clearCurrentRecording() {
        guard recorder.count > 0 else { return }
        win.makeFirstResponder(nil)
        recorder.clear()
        if recorder.started == nil {
            record.title = "Start Recording"
            note.stringValue = "Ready to record"
        }
        save.isEnabled = false
        updateDraft()
    }
    @objc func saveSignals() {
        guard !fileError, recorder.started == nil, recorder.count > 0 else { return }
        win.makeFirstResponder(nil)
        let signals = recorder.rows.compactMap { row -> SavedSignal? in
            let label = labelFields[row.key]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return label.isEmpty ? nil : SavedSignal(bytes: row.address, label: label)
        }
        guard !signals.isEmpty else {
            note.stringValue = "Label at least one signal."
            return
        }
        var next = map
        let newConflicts = next.merge(signals)
        if !newConflicts.isEmpty {
            note.stringValue = newConflicts.joined(separator: "\n")
            return
        }
        do {
            try next.write(to: file)
            map = next
            recorder.clear()
            record.title = "Start Recording"
            renderSaved()
            note.stringValue = "Signal map saved."
            tick()
        } catch {
            note.stringValue = "Could not save the signal map. \(error.localizedDescription)"
        }
    }
    @objc func showRecorder() {
        if !recorderLoaded {
            loadSaved()
            recorderLoaded = true
        }
        win.makeKeyAndOrderFront(nil)
    }

    @objc func showMappings() { editor.show(source: source) }

    @objc func showFile() {
        if FileManager.default.fileExists(atPath:file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            note.stringValue = "Save a signal to create the JSON file."
        }
    }
    func windowDidResignKey(_ notification: Notification) {
        spaceHeld = false
        finish()
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        finish()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editor.confirmLeaving() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { editor.stopBridge() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
@main
struct MapperMain {
static func main() throws {
if CommandLine.arguments.contains("--self-test") {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let mapper = Mapper(directory: directory)
    let press: [UInt8] = [0x91, 3, 127]
    let release: [UInt8] = [0x91, 3, 0]
    let legacyData: Data
    if let index = CommandLine.arguments.firstIndex(of: "--self-test"),
       CommandLine.arguments.indices.contains(index + 1) {
        legacyData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    } else {
        legacyData = Data("""
        [{"name":"Pad","signals":[{"bytes":[145,3,127],"label":"Pad down"},
        {"bytes":[145,3,0],"label":"Pad up"},{"bytes":[145,4,0],"label":""}]}]
        """.utf8)
    }
    try legacyData.write(to: mapper.legacyFile)
    mapper.loadSaved()
    let migrated = mapper.map.signals
    precondition(!mapper.fileError && !migrated.isEmpty)
    precondition(mapper.savedList.arrangedSubviews.count == migrated.count)
    precondition((mapper.savedList.arrangedSubviews.first as? NSTextField)?.stringValue
        == "\(hex(migrated[0].bytes)) → \(migrated[0].label)")
    precondition(mapper.history.stringValue.hasPrefix("Signals saved: \(migrated.count)"))
    let disk = try Data(contentsOf: mapper.file)
    mapper.loadSaved()
    precondition(mapper.map.signals == migrated)
    let reloaded = try Data(contentsOf: mapper.file)
    precondition(reloaded == disk)
    print("Startup map, migrated \(migrated.count) signals:")
    for signal in migrated { print("\(hex(signal.bytes)) → \(signal.label)") }
    for conflict in mapper.conflicts { print(conflict) }

    mapper.receive([press], at: Date())
    precondition(mapper.recorder.count == 0 && !mapper.clear.isEnabled)
    mapper.recorder.resume()
    mapper.receive([[0xF8], press], at: Date())
    let field = mapper.labelFields[hex(press)]!
    field.stringValue = migrated.first { $0.bytes == press }?.label ?? "Pad down"
    mapper.receive([press], at: Date())
    precondition(mapper.rowDisplays[hex(press)]?.1.stringValue == "×2")
    precondition(mapper.labelFields[hex(release)] == nil)
    mapper.receive([release, [0xB5, 5, 0], [0xB5, 5, 127], [0xFE]], at: Date())
    precondition(mapper.labelFields[hex(release)] != nil)
    precondition(mapper.rowDisplays["B5 05"]?.0.stringValue == "B5 05 00–7F")
    mapper.labelFields["B5 05"]?.stringValue = "Filter"
    mapper.finish()
    mapper.recorder.resume()
    mapper.receive([press], at: Date())
    precondition(mapper.labelFields[hex(press)] === field && !field.stringValue.isEmpty)
    precondition(mapper.rowDisplays[hex(press)]?.1.stringValue == "×3")
    mapper.finish()
    let label = field.stringValue
    field.stringValue = "Conflicting label"
    mapper.saveSignals()
    if migrated.contains(where: { $0.bytes == press }) {
        precondition(mapper.note.stringValue.contains(label))
        let unchanged = try Data(contentsOf: mapper.file)
        precondition(unchanged == disk && mapper.labelFields[hex(press)] === field)
        field.stringValue = label
        mapper.saveSignals()
    }
    let saved = try Data(contentsOf: mapper.file)
    let objects = try JSONSerialization.jsonObject(with: saved) as! [[String: Any]]
    let signals = try JSONDecoder().decode([SavedSignal].self, from: saved)
    precondition(objects.allSatisfy { Set($0.keys) == ["bytes", "label"] })
    precondition(Set(signals.map(\.bytes)).count == signals.count)
    precondition(signals.contains(SavedSignal(bytes: [0xB5, 5], label: "Filter")))
    precondition(signals.filter { $0.bytes == release } == migrated.filter { $0.bytes == release })
    precondition(mapper.savedList.arrangedSubviews.count == signals.count)
    precondition(mapper.recorder.count == 0)
    let backup = try Data(contentsOf: mapper.legacyFile)
    precondition(backup == legacyData)

    mapper.recorder.resume()
    let started = mapper.recorder.started
    let receivedAt = Date()
    mapper.receive([press, press], at: receivedAt)
    let draftField = mapper.labelFields[hex(press)]!
    draftField.stringValue = "Discard this label"
    precondition(mapper.clear.isEnabled)
    mapper.clearCurrentRecording()
    precondition(mapper.recorder.started == started && !mapper.clear.isEnabled)
    precondition(mapper.recorder.rows.isEmpty && mapper.recorder.count == 0)
    precondition(mapper.labelFields.isEmpty && mapper.rowDisplays.isEmpty)
    precondition(mapper.signalList.arrangedSubviews == [mapper.emptySignals])
    mapper.receive([press], at: receivedAt)
    precondition(mapper.recorder.count == 0)
    mapper.receive([press], at: Date())
    precondition(mapper.recorder.count == 1 && mapper.clear.isEnabled)
    precondition(mapper.rowDisplays[hex(press)]?.1.stringValue == "×1")
    precondition(mapper.labelFields[hex(press)]?.stringValue == "")
    mapper.finish()
    mapper.clearCurrentRecording()
    precondition(mapper.recorder.started == nil && !mapper.clear.isEnabled && !mapper.save.isEnabled)
    precondition(mapper.record.title == "Start Recording")
    precondition(mapper.map.signals == signals && mapper.savedList.arrangedSubviews.count == signals.count)
    let afterClear = try Data(contentsOf: mapper.file)
    precondition(afterClear == saved)

    let conflictDir = directory.appendingPathComponent("conflict")
    try FileManager.default.createDirectory(at: conflictDir, withIntermediateDirectories: false)
    let conflictMapper = Mapper(directory: conflictDir)
    try Data("""
    [{"name":"Capture","signals":[{"bytes":[145,3,127],"label":"First"},
      {"bytes":[145,3,127],"label":"Second"},{"bytes":[145,3,0],"label":" "}]}]
    """.utf8).write(to: conflictMapper.legacyFile)
    conflictMapper.loadSaved()
    precondition(conflictMapper.map.signals == [SavedSignal(bytes: press, label: "First")])
    precondition(conflictMapper.history.stringValue.contains("“First”. New label: “Second”"))
    print("Migration, conflict reporting, save/merge, live editable rows and clearing OK.")

    let shortcut = MappingShortcut(key: "space", mods: [])
    let control = MappingControl(label: "Pad", bytes: press, shortcut: shortcut)
    var config = DeviceMapping(device: "Synthetic MIDI", uid: 123, controls: [control])
    let output = directory.appendingPathComponent("mappings/device-123.json")
    try config.write(to: output)
    let original = try Data(contentsOf: output)
    let loaded = try DeviceMapping.read(original, version: 2)
    try loaded.validate()
    precondition(loaded.controls[0].bytes == press)
    config.controls.append(MappingControl(label: "Duplicate", bytes: press,
        shortcut: MappingShortcut(key: "a", mods: [])))
    do {
        try config.write(to: output)
        preconditionFailure("Conflicting write succeeded")
    } catch is MappingError {}
    let afterConflict = try Data(contentsOf: output)
    precondition(afterConflict == original)
    let installRoot = directory.appendingPathComponent("Custom Resolve Control", isDirectory: true)
    let applications = directory.appendingPathComponent("User Applications", isDirectory: true)
    try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    let bundleName = "Resolve Control.app"
    let directBundle = installRoot.appendingPathComponent(bundleName, isDirectory: true)
    let hiddenBundle = installRoot.appendingPathComponent("mappings/.app/\(bundleName)", isDirectory: true)
    let installLauncher = installRoot.appendingPathComponent("Hidden Mapper.app")
    let applicationLauncher = applications.appendingPathComponent(bundleName)
    try FileManager.default.createDirectory(at: directBundle, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: hiddenBundle, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: installLauncher, withDestinationURL: hiddenBundle)
    try FileManager.default.createSymbolicLink(at: applicationLauncher, withDestinationURL: directBundle)
    let chainedLauncher = applications.appendingPathComponent("Hidden Mapper.app")
    try FileManager.default.createSymbolicLink(at: chainedLauncher, withDestinationURL: installLauncher)
    for bundle in [directBundle, hiddenBundle, applicationLauncher, chainedLauncher] {
        let installation = MapperInstallation(bundleURL: bundle)
        let expected = installRoot.resolvingSymlinksInPath()
        precondition(installation.root.path == expected.path)
        precondition(installation.mappings.path == expected.appendingPathComponent("mappings").path)
        precondition(installation.updater.path == expected.appendingPathComponent("update.sh").path)
    }
    print("Mapping JSON round-trip, invalid-write preservation and installed paths OK.")

    let touch = MappingControl(label: "Touch", bytes: [144, 9, 127], release: [128, 9, 0],
                               shortcut: MappingShortcut(key: "k", mods: []))
    let rotation = MappingControl(label: "Jog", bytes: [176, 10, 1], whileHeld: touch.label,
                                  shortcut: MappingShortcut(key: "l", mods: []))
    let wrapped = MappingControl(label: "Wrap", bytes: [176, 12], shortcut: MappingShortcut(key: "right", mods: []),
                                wrap: WrappedJog(direction: 1, modulus: 128, maxDelta: 4))
    let legacyMapping = DeviceMapping(device: "Synthetic MIDI", uid: 123, controls: [control, touch, rotation, wrapped])
    try MappingEditor(directory: directory).verifyLegacyImport(legacyMapping)
    print("JSON v2: v1 imports into a separate file with stable IDs and original bytes preserved.")
    let bridgeFile = directory.appendingPathComponent("bridge-test.json")
    try legacyMapping.write(to: bridgeFile)
    let bridgeMap = try DeviceMapping.read(Data(contentsOf: bridgeFile), version: 2)
    MappingEditor.verifyIdleBridge(directory: directory)
    print("Bridge: request, enable, stop and revoked trust; idle and saved-assignment delivery OK.")
    try MappingEditor(directory: directory).verifyStagedSaving(bridgeMap)
    try MappingEditor(directory: directory).verifyPhysicalControls(bridgeMap)
    try MappingEditor(directory: directory).verifyDeviceIsolation()
    MappingEditor(directory: directory).verifyColumnResizing()
    print("Both tables keep user-adjusted widths on window resize; action columns stay fixed.")
    print("Device isolation: switch, discover, assign, save and reopen independent overlapping input and shortcut OK.")
    try MappingEditor(directory: directory).verifyDeviceType(bridgeMap)
    print("JSON v2: MIDI type round-trip, private untyped fixture and unsupported type rejection OK.")
    try MappingEditor(directory: directory).verifyReservedCondition()
    print("JSON contract: reserved composite condition rejected without changing the file.")
    let testedEditor = MappingEditor(directory: directory)
    try testedEditor.verifyMappingEditor(bridgeMap)
    if let capturePath = ProcessInfo.processInfo.environment["RESOLVE_CONTROL_TEST_SCREENSHOTS"] {
        try testedEditor.captureTestTabs(to: URL(fileURLWithPath: capturePath))
    }
    print("Mappings: shortcut capture, retry, apply, cancel, label preservation, save and reopen OK.")
    print("MIDI Controls: discovery, note release variants, three-row recency, scoped Detect and reload OK.")
    print("Device Save: window title, staged removal, touch hold, disconnect and failed-write recovery OK.")
    var target: pid_t? = nil
    var emitted: [String] = []
    let bridge = MappingBridge(target: { target }, deliver: { shortcut, down, pid in
        emitted.append("\(shortcut.key) \(down ? "down" : "up") \(pid)")
    })
    bridge.receive(press, mapping: bridgeMap)
    bridge.arm()
    bridge.receive(press, mapping: bridgeMap)
    precondition(emitted.isEmpty)
    target = 22
    bridge.receive(press, mapping: bridgeMap)
    bridge.receive(rotation.bytes, mapping: bridgeMap)
    bridge.receive(touch.bytes, mapping: bridgeMap)
    bridge.receive(touch.bytes, mapping: bridgeMap)
    bridge.receive(rotation.bytes, mapping: bridgeMap)
    target = nil
    bridge.focusChanged()
    target = 23
    bridge.receive(rotation.bytes, mapping: bridgeMap)
    bridge.receive(touch.bytes, mapping: bridgeMap)
    bridge.receive([128, 9, 0], mapping: bridgeMap)
    bridge.receive([176, 12, 127], mapping: bridgeMap)
    bridge.receive([176, 12, 1], mapping: bridgeMap)
    bridge.receive(touch.bytes, mapping: bridgeMap)
    bridge.stop()
    bridge.receive(press, mapping: bridgeMap)
    precondition(emitted == [
        "space down 22", "space up 22", "k down 22", "l down 22", "l up 22", "k up 22",
        "k down 23", "k up 23", "right down 23", "right up 23", "right down 23", "right up 23",
        "k down 23", "k up 23",
    ])
    var parser = MIDIChannelMessages()
    precondition(parser.read([144, 9]) == [])
    precondition(parser.read([0xF8, 127, 9, 0, 176, 10, 1]) == [[144, 9, 127], [144, 9, 0], [176, 10, 1]])
    precondition(parser.read([0xF0, 4, 10, 0xF7, 9, 0, 128, 3, 0]) == [[128, 3, 0]])
    print("Native bridge: opt-in, focus, touch, wrapped jog, stop and packet parsing OK.")
} else {
    let app = NSApplication.shared
    let delegate = Mapper()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    let menu = NSMenu()
    let item = NSMenuItem()
    menu.addItem(item)
    let appMenu = NSMenu()
    let recorderItem = NSMenuItem(title: "Signal Recorder", action: #selector(Mapper.showRecorder), keyEquivalent: "")
    recorderItem.target = delegate
    appMenu.addItem(recorderItem)
    appMenu.addItem(withTitle:"Quit Resolve Control",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    item.submenu = appMenu
    let editItem = NSMenuItem()
    let editMenu = NSMenu(title:"Edit")
    editMenu.addItem(withTitle:"Cut",action:NSSelectorFromString("cut:"),keyEquivalent:"x")
    editMenu.addItem(withTitle:"Copy",action:NSSelectorFromString("copy:"),keyEquivalent:"c")
    editMenu.addItem(withTitle:"Paste",action:NSSelectorFromString("paste:"),keyEquivalent:"v")
    editMenu.addItem(withTitle:"Select All",action:NSSelectorFromString("selectAll:"),keyEquivalent:"a")
    editItem.submenu = editMenu
    menu.addItem(editItem)
    let viewItem = NSMenuItem()
    let viewMenu = NSMenu(title:"View")
    let fullScreen = viewMenu.addItem(withTitle:"Enter Full Screen",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f")
    fullScreen.keyEquivalentModifierMask = [.control,.command]
    viewItem.submenu = viewMenu
    menu.addItem(viewItem)
    app.mainMenu = menu
    app.run()
}

}
}
