//
//  HotkeyEditor.swift
//  mkey
//
//  Shared editor row for the hotkey bitfields (language switch & quick
//  convert): modifier toggle buttons + key recorder + live preview badge.
//

import SwiftUI
import AppKit

struct HotkeyEditor: View {
    @Binding var status: Int32
    @State private var isRecording = false
    @State private var activeModifiers: Int32 = 0

    private var hasHotkey: Bool {
        let value = UInt32(bitPattern: status)
        return (value & ~0x8000) != 0xFE0000FE
    }

    private var hotkeyParts: [String] {
        let value = UInt32(bitPattern: status)
        var parts: [String] = []
        if value & 0x100 != 0 { parts.append("⌃") }
        if value & 0x200 != 0 { parts.append("⌥") }
        if value & 0x400 != 0 { parts.append("⌘") }
        if value & 0x800 != 0 { parts.append("⇧") }
        let char = UInt8((value >> 24) & 0xFF)
        if char != 0xFE {
            if char == 49 || Character(UnicodeScalar(char)) == " " {
                parts.append("Space")
            } else {
                parts.append(String(UnicodeScalar(char)).uppercased())
            }
        }
        return parts
    }

    private var activeModifiersParts: [String] {
        var parts: [String] = []
        if activeModifiers & 0x100 != 0 { parts.append("⌃") }
        if activeModifiers & 0x200 != 0 { parts.append("⌥") }
        if activeModifiers & 0x400 != 0 { parts.append("⌘") }
        if activeModifiers & 0x800 != 0 { parts.append("⇧") }
        return parts
    }

    var body: some View {
        LabeledContent("Tổ hợp phím") {
            HStack(spacing: 8) {
                Button {
                    activeModifiers = 0
                    isRecording = true
                } label: {
                    HStack(spacing: 6) {
                        if isRecording {
                            let parts = activeModifiersParts
                            if parts.isEmpty {
                                Text("Nhấn tổ hợp phím...")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(parts, id: \.self) { part in
                                    KeycapView(text: part)
                                }
                                Text("...")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            let parts = hotkeyParts
                            if parts.isEmpty {
                                Text("Chưa đặt")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(parts, id: \.self) { part in
                                    KeycapView(text: part)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor).opacity(0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isRecording ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isRecording ? 1.5 : 0.8)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .background(
                    HotkeyRecorderRepresentable(
                        isRecording: $isRecording,
                        status: $status,
                        activeModifiers: $activeModifiers
                    )
                    .allowsHitTesting(false)
                )

                if !isRecording && hasHotkey {
                    Button {
                        let beep = status & 0x8000
                        status = beep | Int32(bitPattern: 0xFE0000FE)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .imageScale(.small)
                    }
                    .buttonStyle(.plain)
                    .help("Xóa phím tắt")
                    .transition(.opacity.combined(with: .scale))
                }
            }
            .animation(.easeOut(duration: 0.12), value: isRecording)
        }
    }
}

struct KeycapView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .controlColor))
                    .shadow(color: .black.opacity(0.12), radius: 1, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
            )
            .foregroundColor(.primary)
    }
}

private struct HotkeyRecorderRepresentable: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var status: Int32
    @Binding var activeModifiers: Int32

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.isRecording = isRecording
        context.coordinator.startOrStopMonitor()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator {
        var parent: HotkeyRecorderRepresentable
        var isRecording = false
        private var monitor: Any?
        private var resignActiveObserver: Any?
        private var maxModifiers: Int32 = 0
        private var keyPressed = false

        init(parent: HotkeyRecorderRepresentable) {
            self.parent = parent
        }

        private func getModifiers(from event: NSEvent) -> Int32 {
            let flags = event.modifierFlags
            var mods: Int32 = 0
            if flags.contains(.control) { mods |= 0x100 }
            if flags.contains(.option) { mods |= 0x200 }
            if flags.contains(.command) { mods |= 0x400 }
            if flags.contains(.shift) { mods |= 0x800 }
            return mods
        }

        private func stringFromKeyCode(_ keyCode: UInt16) -> String? {
            switch keyCode {
            case 0: return "a"
            case 1: return "s"
            case 2: return "d"
            case 3: return "f"
            case 4: return "h"
            case 5: return "g"
            case 6: return "z"
            case 7: return "x"
            case 8: return "c"
            case 9: return "v"
            case 11: return "b"
            case 12: return "q"
            case 13: return "w"
            case 14: return "e"
            case 15: return "r"
            case 16: return "y"
            case 17: return "t"
            case 18: return "1"
            case 19: return "2"
            case 20: return "3"
            case 21: return "4"
            case 22: return "6"
            case 23: return "5"
            case 24: return "="
            case 25: return "9"
            case 26: return "7"
            case 27: return "-"
            case 28: return "8"
            case 29: return "0"
            case 30: return "]"
            case 31: return "o"
            case 32: return "u"
            case 33: return "["
            case 34: return "i"
            case 35: return "p"
            case 37: return "l"
            case 38: return "j"
            case 39: return "'"
            case 40: return "k"
            case 41: return ";"
            case 42: return "\\"
            case 43: return ","
            case 44: return "/"
            case 45: return "n"
            case 46: return "m"
            case 47: return "."
            case 50: return "`"
            case 49: return " "
            default: return nil
            }
        }

        func startOrStopMonitor() {
            if isRecording, monitor == nil {
                self.maxModifiers = 0
                self.keyPressed = false
                Task { @MainActor in
                    MKBridge.setEngineSuspended(true)
                    ClipboardManager.shared.suspendHotKey()
                }

                // Cancel recording if the user switches to another app so
                // _mkEngineSuspended can never remain stuck on.
                resignActiveObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.parent.isRecording = false
                    }
                }

                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak self] event in
                    guard let self, self.isRecording else { return event }

                    if event.type == .leftMouseDown {
                        Task { @MainActor in
                            self.parent.isRecording = false
                        }
                        return event
                    } else if event.type == .flagsChanged {
                        let mods = self.getModifiers(from: event)
                        if mods > self.maxModifiers {
                            self.maxModifiers = mods
                        }

                        Task { @MainActor in
                            self.parent.activeModifiers = mods
                        }

                        // Auto-save modifier-only hotkey when all modifiers are released
                        if mods == 0 && self.maxModifiers != 0 && !self.keyPressed {
                            let capturedMods = self.maxModifiers
                            Task { @MainActor in
                                let beep = self.parent.status & 0x8000
                                self.parent.status = beep | capturedMods | Int32(bitPattern: 0xFE0000FE)
                                self.parent.isRecording = false
                            }
                        }
                        return event
                    } else if event.type == .keyDown {
                        self.keyPressed = true
                        let code = event.keyCode

                        // Escape cancels
                        if code == 53 {
                            Task { @MainActor in
                                self.parent.isRecording = false
                            }
                            return nil
                        }

                        // Delete/Backspace clears
                        if code == 51 || code == 117 {
                            Task { @MainActor in
                                let beep = self.parent.status & 0x8000
                                self.parent.status = beep | Int32(bitPattern: 0xFE0000FE)
                                self.parent.isRecording = false
                            }
                            return nil
                        }

                        // Return/Enter confirms modifier-only shortcut
                        if code == 36 || code == 76 {
                            let currentModifiers = self.getModifiers(from: event)
                            if currentModifiers != 0 {
                                Task { @MainActor in
                                    let beep = self.parent.status & 0x8000
                                    self.parent.status = beep | currentModifiers | Int32(bitPattern: 0xFE0000FE)
                                    self.parent.isRecording = false
                                }
                                return nil
                            }
                        }

                        // Character keys
                        var displayChar: UInt8 = 0xFE
                        if code == 49 {
                            displayChar = 32
                        } else if let letter = self.stringFromKeyCode(code), let first = letter.utf8.first, code < 0xFE {
                            displayChar = first
                        } else {
                            return event
                        }

                        let finalModifiers = self.getModifiers(from: event)
                        let finalKeyCode = UInt8(truncatingIfNeeded: code)

                        Task { @MainActor in
                            let beep = self.parent.status & 0x8000
                            self.parent.status = beep | finalModifiers | Int32(finalKeyCode) | (Int32(displayChar) << 24)
                            self.parent.isRecording = false
                        }
                        return nil
                    }
                    return event
                }
            } else if !isRecording, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
                if let resignActiveObserver {
                    NotificationCenter.default.removeObserver(resignActiveObserver)
                    self.resignActiveObserver = nil
                }
                Task { @MainActor in
                    MKBridge.setEngineSuspended(false)
                    ClipboardManager.shared.resumeHotKey()
                }
            }
        }

        deinit {
            if let resignActiveObserver {
                NotificationCenter.default.removeObserver(resignActiveObserver)
            }
            if let monitor {
                NSEvent.removeMonitor(monitor)
                Task { @MainActor in
                    MKBridge.setEngineSuspended(false)
                    ClipboardManager.shared.resumeHotKey()
                }
            }
        }
    }
}
