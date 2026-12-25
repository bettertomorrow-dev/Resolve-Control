import AppKit
import ApplicationServices

/// An explicitly armed bridge. Delivery and focus are injected for tests.
final class MappingBridge {
    private let target: () -> pid_t?
    private let report: (MappingControl, String, MappingShortcut) -> Void
    private let deliver: (MappingShortcut, Bool, pid_t) -> Void
    private var held: [String: (MappingShortcut, pid_t)] = [:]
    private var position: [[UInt8]: Int] = [:]
    private var activePID: pid_t?
    private(set) var enabled = false
    var hasHeldKeys: Bool { !held.isEmpty }

    init(target: @escaping () -> pid_t? = MappingBridge.resolvePID,
         deliver: @escaping (MappingShortcut, Bool, pid_t) -> Void = MappingBridge.post,
         report: @escaping (MappingControl, String, MappingShortcut) -> Void = { _, _, _ in }) {
        self.target = target
        self.deliver = deliver
        self.report = report
    }

    static func resolvePID() -> pid_t? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.blackmagic-design.DaVinciResolve" else { return nil }
        return app.processIdentifier
    }

    static func post(_ shortcut: MappingShortcut, _ down: Bool, _ pid: pid_t) {
        guard let code = shortcut.virtualKey,
              let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        let modifiers: [String: CGEventFlags] = [
            "cmd": .maskCommand, "alt": .maskAlternate, "ctrl": .maskControl, "shift": .maskShift,
        ]
        event.flags = shortcut.mods.reduce(into: CGEventFlags()) { flags, mod in
            if let flag = modifiers[mod] { flags.insert(flag) }
        }
        event.postToPid(pid)
    }

    func arm() { enabled = true }
    func stop() { enabled = false; clear() }

    func focusChanged() {
        if activePID != target() { clear() }
    }

    private func clear() {
        let releases = Dictionary(grouping: held.values, by: { $0.0.virtualKey })
        held.removeAll()
        position.removeAll()
        activePID = nil
        for group in releases.values {
            if let (shortcut, pid) = group.first { deliver(shortcut, false, pid) }
        }
    }

    func receive(_ bytes: [UInt8], mapping: DeviceMapping) {
        guard enabled else { return }
        focusChanged()
        guard let pid = target() else { return }
        activePID = pid
        let address = Array(bytes.prefix(bytes[0] >> 4 == 14 ? 1 : 2))
        let wrapped = mapping.controls.filter { $0.wrap != nil && $0.bytes == address }
        if let settings = wrapped.first?.wrap {
            let value = bytes[0] >> 4 == 14 ? Int(bytes[1]) + 128 * Int(bytes[2]) : Int(bytes[2])
            guard value < settings.modulus else { return }
            let previous = position.updateValue(value, forKey: address)
            guard let previous else { return }
            var delta = (value - previous + settings.modulus) % settings.modulus
            if delta > settings.modulus / 2 { delta -= settings.modulus }
            guard delta != 0, abs(delta) <= settings.maxDelta,
                  let control = wrapped.first(where: { $0.wrap?.direction == (delta > 0 ? 1 : -1) }),
                  let shortcut = control.shortcut
            else { return }
            report(control, "press", shortcut)
            for _ in 0..<abs(delta) { stroke(shortcut, pid: pid) }
            return
        }

        for control in mapping.controls where control.wrap == nil {
            if control.release.flatMap(DeviceMapping.canonical) == bytes,
               let (shortcut, originalPID) = held.removeValue(forKey: control.label) {
                if !held.values.contains(where: { $0.0.virtualKey == shortcut.virtualKey }) {
                    deliver(shortcut, false, originalPID)
                }
                report(control, "release", shortcut)
                return
            }
            guard DeviceMapping.canonical(control.bytes) == bytes,
                  let shortcut = control.shortcut else { continue }
            if control.release != nil {
                guard held[control.label] == nil else { return }
                let alreadyHeld = held.values.contains { $0.0.virtualKey == shortcut.virtualKey }
                held[control.label] = (shortcut, pid)
                if !alreadyHeld { deliver(shortcut, true, pid) }
                report(control, "hold", shortcut)
                return
            }
            if control.whileHeld.map({ held[$0] != nil }) ?? true {
                report(control, "press", shortcut)
                stroke(shortcut, pid: pid)
                return
            }
        }
    }

    private func stroke(_ shortcut: MappingShortcut, pid: pid_t) {
        // A stroke on an already-held key must not send a premature key-up.
        guard !held.values.contains(where: { $0.0.virtualKey == shortcut.virtualKey }) else { return }
        deliver(shortcut, true, pid)
        deliver(shortcut, false, pid)
    }
}
