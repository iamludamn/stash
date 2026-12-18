import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Observation

enum HotkeyAction: UInt32, CaseIterable, Identifiable {
    case smartCapture = 1
    case togglePanel
    case actions, preview, edit, delete, later, keep
    case toggleRecording

    var id: UInt32 { rawValue }
    var defaultsKey: String { "stash.hotkey.\(self)" }

    var title: String {
        switch self {
        case .toggleRecording: "Start / Stop Recording"
        case .smartCapture: "Smart Capture"
        case .togglePanel: "Show / Hide Eaty"
        case .actions: "Actions"
        case .preview: "Hold to preview"
        case .edit: "Edit"
        case .delete: "Delete"
        case .later: "Open \(PanelPage.stash.title)"
        case .keep: "Open \(PanelPage.shelf.title)"
        }
    }

    var isGlobal: Bool { self == .smartCapture || self == .togglePanel || self == .toggleRecording }

    var defaultKey: KeyCombination? {
        switch self {
        case .smartCapture, .togglePanel, .toggleRecording: nil
        case .actions: KeyCombination(kVK_ANSI_K, cmdKey, "⌘K")
        case .preview: KeyCombination(kVK_Space, 0, "Space")
        case .edit: KeyCombination(kVK_ANSI_E, cmdKey, "⌘E")
        case .delete: KeyCombination(kVK_Delete, cmdKey, "⌘⌫")
        case .later: KeyCombination(kVK_ANSI_1, cmdKey, "⌘1")
        case .keep: KeyCombination(kVK_ANSI_2, cmdKey, "⌘2")
        }
    }

    var defaultLabel: String {
        switch self {
        case .smartCapture: "Tap both Shifts"
        case .toggleRecording: "Hold both Shifts · 0.8s"
        case .togglePanel: "Right Shift × 2"
        default: defaultKey?.label ?? ""
        }
    }
}

struct KeyCombination: Codable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String

    init(_ keyCode: Int, _ modifiers: Int, _ label: String) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = UInt32(modifiers)
        self.label = label
    }

    private static let modifierMap: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .control, .option]).isEmpty else { return nil }

        let active = Self.modifierMap.filter { flags.contains($0.0) }
        keyCode = UInt32(event.keyCode)
        modifiers = active.reduce(0) { $0 | UInt32($1.1) }
        let specialKeys: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥",
            kVK_Escape: "Esc", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down"
        ]
        let character = event.charactersIgnoringModifiers?.unicodeScalars.first
        let functionNumber = character.map { Int($0.value) - NSF1FunctionKey + 1 } ?? 0
        let key: String
        if let special = specialKeys[Int(keyCode)] {
            key = special
        } else if (1...20).contains(functionNumber) {
            key = "F\(functionNumber)"
        } else if let character, !CharacterSet.controlCharacters.contains(character),
                  !CharacterSet.illegalCharacters.contains(character) {
            key = String(character).uppercased()
        } else {
            return nil
        }
        label = active.map(\.2).joined() + key
    }

    func matches(_ other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    func matches(_ event: NSEvent) -> Bool {
        keyCode == event.keyCode && matchesModifiers(event.modifierFlags)
    }

    func matchesModifiers(_ flags: NSEvent.ModifierFlags) -> Bool {
        Self.modifierMap.allSatisfy { flags.contains($0.0) == (modifiers & UInt32($0.1) != 0) }
    }

    func released(by event: NSEvent) -> Bool {
        if event.type == .keyUp { return keyCode == event.keyCode }
        return event.type == .flagsChanged && Self.modifierMap.contains {
            modifiers & UInt32($0.1) != 0 && !event.modifierFlags.contains($0.0)
        }
    }

    var isReserved: Bool {
        guard modifiers == cmdKey else { return false }
        return [kVK_ANSI_Comma, kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X,
                kVK_ANSI_Z, kVK_ANSI_W, kVK_ANSI_Q, kVK_ANSI_H, kVK_ANSI_M,
                kVK_Return, kVK_ANSI_KeypadEnter, kVK_UpArrow, kVK_DownArrow].contains(Int(keyCode))
    }
}

@MainActor
@Observable
final class GlobalHotkeyManager {
    private struct Registration {
        let key: KeyCombination
        let reference: EventHotKeyRef
    }

    private static let signature: OSType = 0x53747368 // Stsh
    private let defaults: UserDefaults
    private var registrations: [HotkeyAction: Registration] = [:]
    private var panelKeys: [HotkeyAction: KeyCombination] = [:]
    private var eventHandler: EventHandlerRef?
    private var pressedHotkeys: Set<HotkeyAction> = []
    private(set) var recordingAction: HotkeyAction?
    private(set) var settingsMessage: String?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalInterruptMonitor: Any?
    private var localInterruptMonitor: Any?

    // Device-dependent shift bitmasks from IOKit/AppKit
    private static let leftShiftMask: UInt = 0x0000_0002
    private static let rightShiftMask: UInt = 0x0000_0004

    private var leftShiftDown: Bool = false
    private var rightShiftDown: Bool = false
    private var shiftChord = ShiftChord()

    private var shiftHold: Task<Void, Never>?
    var isRecording: () -> Bool = { false }
    var onRecordingHint: ((Bool) -> Void)?
    var onToggleRecording: (() -> Void)?

    private var rightPressStartTime: TimeInterval = 0
    private var currentRightPressInterrupted: Bool = false
    private var lastCleanRightTapTime: TimeInterval = 0
    private var interruptedSinceLastTap: Bool = false

    private let maxSingleTapDuration: TimeInterval = 0.35
    private let doubleTapWindow: TimeInterval = 0.36

    /// Left Shift + Right Shift simultaneously -> Smart Capture (selection, input draft, or screenshot)
    var onSmartCapture: (() -> Void)?
    /// Double-tap Right Shift -> Summon / hide Eaty without stealing focus
    var onTogglePanel: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for action in HotkeyAction.allCases where !action.isGlobal {
            guard let data = defaults.data(forKey: action.defaultsKey),
                  let key = try? JSONDecoder().decode(KeyCombination.self, from: data),
                  key.modifiers & UInt32(cmdKey | controlKey | optionKey) != 0,
                  conflict(for: key, action: action) == nil else { continue }
            panelKeys[action] = key
        }
    }

    func shortcut(for action: HotkeyAction) -> KeyCombination? {
        if action.isGlobal { return registrations[action]?.key }
        return panelKeys[action] ?? action.defaultKey
    }

    func matches(_ event: NSEvent, _ action: HotkeyAction) -> Bool {
        shortcut(for: action)?.matches(event) == true
    }

    func shortcutLabel(for action: HotkeyAction) -> String {
        shortcut(for: action)?.label ?? action.defaultLabel
    }

    func hasSavedShortcut(for action: HotkeyAction) -> Bool {
        registrations[action] != nil || panelKeys[action] != nil || defaults.data(forKey: action.defaultsKey) != nil
    }

    func beginRecording(_ action: HotkeyAction) {
        markInterrupted()
        settingsMessage = nil
        recordingAction = action
    }

    func cancelRecording() {
        if recordingAction != nil { settingsMessage = nil }
        recordingAction = nil
        markInterrupted()
    }

    func recordKey(_ event: NSEvent) {
        guard let action = recordingAction, !event.isARepeat else { return }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if Int(event.keyCode) == kVK_Escape && modifiers.isEmpty {
            cancelRecording()
        } else if let key = KeyCombination(event: event) {
            saveShortcut(key, for: action)
        } else {
            settingsMessage = "Press a key combination with ⌘, ⌃, or ⌥."
        }
    }

    func restoreDefault(for action: HotkeyAction) {
        unregister(action)
        panelKeys[action] = nil
        defaults.removeObject(forKey: action.defaultsKey)
        if action.isGlobal, eventHandler != nil { updateShiftMonitors() }
        settingsMessage = nil
        cancelRecording()
    }

    private func conflict(for key: KeyCombination, action: HotkeyAction) -> String? {
        if key.isReserved { return "\(key.label) is reserved for a standard shortcut." }
        // Reserve defaults too, so resetting an action can never shadow another one.
        for other in HotkeyAction.allCases where other != action {
            if shortcut(for: other)?.matches(key) == true || other.defaultKey?.matches(key) == true {
                return "\(key.label) is reserved for \(other.title)."
            }
        }
        return nil
    }

    private func saveShortcut(_ key: KeyCombination, for action: HotkeyAction) {
        if let conflict = conflict(for: key, action: action) {
            settingsMessage = conflict
            return
        }
        if action.defaultKey?.matches(key) == true {
            restoreDefault(for: action)
            return
        }
        if action.isGlobal {
            let status = register(key, for: action)
            guard status == noErr else {
                settingsMessage = status == eventHotKeyExistsErr
                    ? "This shortcut is already in use."
                    : "macOS couldn’t register this shortcut. Try another combination."
                return
            }
        } else {
            panelKeys[action] = key
        }
        defaults.set(try? JSONEncoder().encode(key), forKey: action.defaultsKey)
        if action.isGlobal { updateShiftMonitors() }
        settingsMessage = nil
        cancelRecording()
    }

    private func register(_ key: KeyCombination, for action: HotkeyAction) -> OSStatus {
        if shortcut(for: action)?.matches(key) == true { return noErr }
        guard !registrations.values.contains(where: { $0.key.matches(key) }) else {
            return OSStatus(eventHotKeyExistsErr)
        }
        guard eventHandler != nil else { return OSStatus(eventNotHandledErr) }

        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(
            key.keyCode, key.modifiers, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else {
            return status == noErr ? OSStatus(eventNotHandledErr) : status
        }
        unregister(action)
        registrations[action] = Registration(key: key, reference: reference)
        return noErr
    }

    private func unregister(_ action: HotkeyAction) {
        pressedHotkeys.remove(action)
        if let registration = registrations.removeValue(forKey: action) {
            UnregisterEventHotKey(registration.reference)
        }
    }

    private func startRegisteredHotkeys() {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id
                )
                guard status == noErr else { return status }
                let signature = id.signature
                let actionID = id.id
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                return MainActor.assumeIsolated {
                    let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(context).takeUnretainedValue()
                    guard signature == GlobalHotkeyManager.signature, let action = HotkeyAction(rawValue: actionID),
                          manager.shortcut(for: action) != nil else { return OSStatus(eventNotHandledErr) }
                    manager.handleRegisteredKey(action, pressed: pressed)
                    return noErr
                }
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
        guard status == noErr else {
            settingsMessage = "macOS couldn’t start custom shortcuts. Shift gestures are still available."
            return
        }
        for action in HotkeyAction.allCases where action.isGlobal {
            guard let data = defaults.data(forKey: action.defaultsKey) else { continue }
            guard let key = try? JSONDecoder().decode(KeyCombination.self, from: data),
                  conflict(for: key, action: action) == nil,
                  register(key, for: action) == noErr else {
                settingsMessage = "\(action.title) is using its default because its saved shortcut is unavailable."
                continue
            }
        }
    }

    private func handleRegisteredKey(_ action: HotkeyAction, pressed: Bool) {
        if pressed {
            pressedHotkeys.insert(action)
        } else if pressedHotkeys.remove(action) != nil {
            markInterrupted()
            if let recordingAction, let key = shortcut(for: action) {
                saveShortcut(key, for: recordingAction)
            } else {
                fire(action)
            }
        }
    }

    private func fire(_ action: HotkeyAction) {
        guard recordingAction == nil else { return }
        switch action {
        case .toggleRecording: onToggleRecording?()
        case .smartCapture: onSmartCapture?()
        case .togglePanel: onTogglePanel?()
        default: break
        }
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func start() {
        stop()
        startRegisteredHotkeys()
        updateShiftMonitors()
    }

    private func updateShiftMonitors() {
        if HotkeyAction.allCases.allSatisfy({ !$0.isGlobal || registrations[$0] != nil }) {
            stopShiftMonitors()
            return
        }
        guard localFlagsMonitor == nil else { return }
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            // AppKit invokes both event monitors on the main thread. Keep delivery ordered.
            MainActor.assumeIsolated { self?.handleFlagsChanged(event) }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        let interruptMask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

        globalInterruptMonitor = NSEvent.addGlobalMonitorForEvents(matching: interruptMask) { [weak self] _ in
            MainActor.assumeIsolated { self?.markInterrupted() }
        }

        localInterruptMonitor = NSEvent.addLocalMonitorForEvents(matching: interruptMask) { [weak self] event in
            self?.markInterrupted()
            return event
        }
    }

    func stop() {
        for action in HotkeyAction.allCases { unregister(action) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        settingsMessage = nil
        cancelRecording()
        stopShiftMonitors()
    }

    private func stopShiftMonitors() {
        shiftChord = ShiftChord()
        leftShiftDown = false
        rightShiftDown = false
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = globalInterruptMonitor { NSEvent.removeMonitor(m) }
        if let m = localInterruptMonitor { NSEvent.removeMonitor(m) }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalInterruptMonitor = nil
        localInterruptMonitor = nil
    }

    private func cancelHold() {
        guard let shiftHold else { return }
        shiftHold.cancel()
        self.shiftHold = nil
        onRecordingHint?(false)
    }

    func markInterrupted() {
        shiftChord.interrupt()
        cancelHold()
        interruptRightTap()
    }

    private func interruptRightTap() {
        interruptedSinceLastTap = true
        currentRightPressInterrupted = true
        lastCleanRightTapTime = 0
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        handleFlagsChanged(keyCode: event.keyCode, rawFlags: event.modifierFlags.rawValue,
                           mods: event.modifierFlags, now: event.timestamp)
    }

    private func beginHold() {
        guard shortcut(for: .toggleRecording) == nil else { return }
        let start = ContinuousClock.now
        shiftHold = Task { [weak self] in
            do {
                try await Task.sleep(until: start + .seconds(ShiftChord.tapLimit), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.onRecordingHint?(true)
                try await Task.sleep(until: start + .seconds(ShiftChord.holdDuration), clock: .continuous)
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.shiftHold = nil
            self.onRecordingHint?(false)
            let recording = self.isRecording()
            if self.shiftChord.completeHold(recording: recording) { self.fire(.toggleRecording) }
        }
    }

    func handleFlagsChanged(
        keyCode: UInt16,
        rawFlags: UInt,
        mods: NSEvent.ModifierFlags,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let prevLeftDown = leftShiftDown
        let prevRightDown = rightShiftDown

        let maskLeft = (rawFlags & Self.leftShiftMask) != 0
        let maskRight = (rawFlags & Self.rightShiftMask) != 0
        let anyShiftDown = mods.contains(.shift)

        if maskLeft || maskRight {
            leftShiftDown = maskLeft
            rightShiftDown = maskRight
        } else if !anyShiftDown {
            leftShiftDown = false
            rightShiftDown = false
        } else {
            if keyCode == 56 { leftShiftDown = !prevLeftDown }
            if keyCode == 60 { rightShiftDown = !prevRightDown }
        }

        let effect = shiftChord.update(left: leftShiftDown, right: rightShiftDown, at: now,
                                       recording: isRecording())
        guard recordingAction == nil, mods.intersection([.command, .option, .control]).isEmpty else {
            markInterrupted()
            return
        }
        if !leftShiftDown || !rightShiftDown { cancelHold() }
        switch effect {
        case .beginHold:
            interruptRightTap()
            beginHold()
            return
        case .capture:
            if shortcut(for: .smartCapture) == nil { fire(.smartCapture) }
            return
        case .toggleRecording:
            if shortcut(for: .toggleRecording) == nil { fire(.toggleRecording) }
            return
        case .consume:
            return
        case .passThrough:
            break
        }

        if leftShiftDown && !prevLeftDown {
            interruptRightTap()
            return
        }

        // 2. Double-tap Right Shift: recognize each clean Right Shift press -> release
        // Evaluating on release guarantees a Right-first Left+Right chord can NEVER trigger toggle first.
        if keyCode == 60 {
            if rightShiftDown && !prevRightDown && !leftShiftDown {
                rightPressStartTime = now
                currentRightPressInterrupted = false
            } else if !rightShiftDown && prevRightDown {
                let holdDuration = now - rightPressStartTime
                let isCleanTap = !currentRightPressInterrupted && holdDuration >= 0 && holdDuration <= maxSingleTapDuration
                if isCleanTap {
                    if !interruptedSinceLastTap && (now - lastCleanRightTapTime) <= doubleTapWindow {
                        lastCleanRightTapTime = 0
                        if shortcut(for: .togglePanel) == nil { fire(.togglePanel) }
                    } else {
                        lastCleanRightTapTime = now
                        interruptedSinceLastTap = false
                    }
                } else {
                    lastCleanRightTapTime = 0
                }
            }
        }
    }
}
