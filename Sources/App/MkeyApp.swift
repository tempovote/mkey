//
//  MkeyApp.swift
//  mkey
//
//  Menu-bar Vietnamese input method for macOS 26, built on the OpenKey
//  engine with a SwiftUI interface.
//

import AppKit
import SwiftUI

@main
struct MkeyApp: App {
    @NSApplicationDelegateAdaptor(MkeyAppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(state)
        } label: {
            MenuBarLabel()
                .environmentObject(state)
        }

        Window("XKey — Bộ gõ Tiếng Việt", id: "settings") {
            SettingsRootView()
                .environmentObject(state)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 820, height: 560)

        Window("Chào mừng đến với XKey", id: "welcome") {
            WelcomePage()
                .environmentObject(state)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 480, height: 450)
    }
}

/// Lives permanently in the menu bar, so it is the one SwiftUI view that can
/// reliably receive the "open settings" request from the AppKit delegate.
struct MenuBarLabel: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: StatusIcon.image(vietnamese: state.isVietnamese, gray: state.grayIcon))
            .opacity(state.secureInputActive ? 0.45 : 1.0)
            .onReceive(NotificationCenter.default.publisher(for: .mkOpenSettingsWindow)) { _ in
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: .mkOpenWelcomeWindow)) { _ in
                openWindow(id: "welcome")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

struct MenuContent: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var clipboard = ClipboardManager.shared
    @ObservedObject private var updater = UpdateChecker.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !state.accessibilityGranted {
            Button("Cấp quyền Trợ năng…") {
                openWelcomeWindow()
            }
            Divider()
            Button("Thoát XKey") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        } else {
            if state.secureInputActive {
                Label("Đang bị chặn bởi Secure Input", systemImage: "lock.fill")
                Text("Ô mật khẩu hoặc ứng dụng bảo mật đang khóa bàn phím")
                Divider()
            }

            if case .available(let info) = updater.status {
                Button("Cập nhật XKey \(info.version)…") {
                    open(.system)
                }
                Divider()
            }

            Toggle("Tiếng Việt", isOn: $state.isVietnamese)
                .dynamicShortcut(state.switchKeyStatus)

            Divider()

            Picker("Kiểu gõ", selection: $state.inputType) {
                ForEach(AppState.inputTypeNames.indices, id: \.self) { i in
                    Text(AppState.inputTypeNames[i]).tag(i)
                }
            }

            Picker("Bảng mã", selection: $state.codeTable) {
                ForEach(AppState.codeTableNames.indices, id: \.self) { i in
                    Text(AppState.codeTableNames[i]).tag(i)
                }
            }

            Divider()

            Button("Chuyển mã nhanh") {
                MKBridge.engineRequestsQuickConvert()
            }
            .dynamicShortcut(state.convertHotKey)

            Button("Công cụ chuyển mã…") { open(.convert) }
            Button("Gõ tắt…") { open(.macro) }

            if clipboard.enabled {
                Button("Lịch sử Clipboard") {
                    ClipboardManager.shared.togglePicker()
                }
                .dynamicShortcut(clipboard.hotKey)
            }

            Divider()

            Button("Bảng điều khiển…") { open(.typing) }
            Button("Kiểm tra cập nhật…") {
                open(.system)
                Task { await UpdateChecker.shared.check(manual: true) }
            }
            Button("Giới thiệu XKey") { open(.about) }

            Divider()

            Button("Thoát XKey") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private func openWelcomeWindow() {
        openWindow(id: "welcome")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func open(_ page: SettingsPage) {
        state.selectedPage = page
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class MkeyAppDelegate: NSObject, NSApplicationDelegate {
    private var permissionTimer: Timer?
    private var watchdogTimer: Timer?
    private var recoveryWorkItems: [DispatchWorkItem] = []
    private var isSleeping = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppState.registerDefaultSettings()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let state = AppState.shared
        NSApp.setActivationPolicy(state.showIconOnDock ? .regular : .accessory)

        registerWorkspaceNotifications()
        observeQuickConvert()
        observeUpdateAvailable()

        // clipboard history runs independently from the engine
        ClipboardManager.shared.startIfEnabled()

        // check GitHub for a newer release (at launch and periodically every 24h, if enabled)
        UpdateChecker.shared.startPeriodicChecks()

        // banner "Mở Cài đặt hệ thống" button asks us to (re-)register for AX
        NotificationCenter.default.addObserver(forName: .mkRequestAccessibility,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.askForAccessibility()
            }
        }

        if AXIsProcessTrusted() {
            startEngine()
        } else {
            state.accessibilityGranted = false
            askForAccessibility()
        }

        if state.showUIOnStartup || !state.accessibilityGranted {
            // delay until the MenuBarExtra label is installed and can route the request
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.openSettingsWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openSettingsWindow() }
        return true
    }

    // MARK: Engine

    private func startEngine() {
        AppState.shared.accessibilityGranted = true
        if !MKBridge.startEventTap() {
            // tap creation failed although AX is granted (e.g. permission revoked mid-flight)
            AppState.shared.accessibilityGranted = false
            askForAccessibility()
            return
        }
        startWatchdog()
    }

    private func startWatchdog() {
        watchdogTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkEngineHealth()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    private func checkEngineHealth() {
        let secure = MKBridge.isSecureEventInputEnabled()
        if AppState.shared.secureInputActive != secure {
            AppState.shared.secureInputActive = secure
        }

        guard !isSleeping else { return }

        if AXIsProcessTrusted() {
            if !AppState.shared.accessibilityGranted {
                AppState.shared.accessibilityGranted = true
            }
            _ = MKBridge.ensureEventTapHealthy()
        } else if AppState.shared.accessibilityGranted {
            _ = MKBridge.stopEventTap()
            AppState.shared.accessibilityGranted = false
            askForAccessibility()
        }
    }

    private func cancelPendingRecovery() {
        recoveryWorkItems.forEach { $0.cancel() }
        recoveryWorkItems.removeAll()
    }

    private func scheduleTapRecovery() {
        cancelPendingRecovery()
        guard AXIsProcessTrusted() else { return }
        if MKBridge.ensureEventTapHealthy() {
            MKBridge.activeAppChanged()
            return
        }
        // WindowServer may still be waking or unlocking; retry briefly.
        for delay in [0.5, 1.5, 3.0] {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, !self.isSleeping, AXIsProcessTrusted() else { return }
                    if MKBridge.ensureEventTapHealthy() {
                        MKBridge.activeAppChanged()
                        self.cancelPendingRecovery()
                    }
                }
            }
            recoveryWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func askForAccessibility() {
        // show the system prompt, then poll until granted
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)

        permissionTimer?.invalidate()
        // .common mode so the poll keeps firing while a modal sheet / menu tracking is up.
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] timer in
            if AXIsProcessTrusted() {
                timer.invalidate()
                Task { @MainActor in self?.startEngine() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    // MARK: Notifications

    private func registerWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(receiveWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(receiveWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(receiveWake), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(receiveSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(activeAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(receiveWake),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    private func observeQuickConvert() {
        NotificationCenter.default.addObserver(forName: .MKQuickConvertDidRun,
                                               object: nil, queue: .main) { note in
            let success = (note.object as? NSNumber)?.boolValue ?? false
            Task { @MainActor in
                guard MKBridge.convertAlertWhenCompleted || !success else { return }
                let alert = NSAlert()
                alert.messageText = success ? "Chuyển mã thành công!" : "Không có dữ liệu trong clipboard!"
                alert.informativeText = success ? "Kết quả đã được lưu trong clipboard." : "Hãy sao chép một đoạn văn bản để chuyển đổi."
                alert.addButton(withTitle: "OK")
                alert.window.level = .statusBar
                alert.runModal()
            }
        }
    }

    private func observeUpdateAvailable() {
        NotificationCenter.default.addObserver(forName: .mkUpdateAvailable,
                                               object: nil, queue: .main) { [weak self] note in
            guard let info = note.object as? ReleaseInfo else { return }
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "Đã có XKey \(info.version)"
                let notes = info.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                alert.informativeText = notes.isEmpty
                    ? "Một phiên bản mới đã sẵn sàng để tải về và cài đặt."
                    : String(notes.prefix(400))

                if info.downloadURL != nil {
                    alert.addButton(withTitle: "Cập nhật ngay")
                    alert.addButton(withTitle: "Để sau")
                    alert.addButton(withTitle: "Bỏ qua bản này")
                } else {
                    alert.addButton(withTitle: "Xem bản mới")
                    alert.addButton(withTitle: "Để sau")
                    alert.addButton(withTitle: "Bỏ qua bản này")
                }

                alert.window.level = .statusBar
                let response = alert.runModal()
                switch response {
                case .alertFirstButtonReturn:
                    if info.downloadURL != nil {
                        AppState.shared.selectedPage = .system
                        self?.openSettingsWindow()
                        UpdateChecker.shared.downloadAndInstall(info)
                    } else {
                        UpdateChecker.shared.openReleasePage(info)
                    }
                case .alertThirdButtonReturn:
                    UpdateChecker.shared.skipVersion(info.version)
                default:
                    break
                }
            }
        }
    }

    @objc private func receiveWake(_ note: Notification) {
        isSleeping = false
        scheduleTapRecovery()
    }

    @objc private func receiveSleep(_ note: Notification) {
        isSleeping = true
        cancelPendingRecovery()
        _ = MKBridge.stopEventTap()
    }

    @objc private func spaceChanged(_ note: Notification) {
        MKBridge.requestNewSession()
    }

    @objc private func activeAppChanged(_ note: Notification) {
        let secure = MKBridge.isSecureEventInputEnabled()
        if AppState.shared.secureInputActive != secure {
            AppState.shared.secureInputActive = secure
        }
        if MKBridge.isEventTapRunning() {
            MKBridge.activeAppChanged()
        }
    }

    // MARK: Window

    private func openSettingsWindow() {
        let state = AppState.shared
        if state.accessibilityGranted {
            if let welcomeWindow = NSApp.windows.first(where: { $0.identifier?.rawValue == "welcome" }) {
                welcomeWindow.close()
            }
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "settings" }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                NotificationCenter.default.post(name: .mkOpenSettingsWindow, object: nil)
            }
        } else {
            if let settingsWindow = NSApp.windows.first(where: { $0.identifier?.rawValue == "settings" }) {
                settingsWindow.close()
            }
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "welcome" }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                NotificationCenter.default.post(name: .mkOpenWelcomeWindow, object: nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension Notification.Name {
    static let mkOpenSettingsWindow = Notification.Name("MKOpenSettingsWindow")
    static let mkOpenWelcomeWindow = Notification.Name("MKOpenWelcomeWindow")
    static let mkRequestAccessibility = Notification.Name("MKRequestAccessibility")
}

extension View {
    @ViewBuilder
    func dynamicShortcut(_ status: Int32) -> some View {
        if let shortcut = ShortcutParser.parse(status) {
            self.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        } else {
            self
        }
    }
}

private struct ShortcutParser {
    static func parse(_ status: Int32) -> (key: KeyEquivalent, modifiers: EventModifiers)? {
        let value = UInt32(bitPattern: status)
        let char = UInt8((value >> 24) & 0xFF)
        guard char != 0xFE && char != 0 else { return nil }
        
        let key: KeyEquivalent
        if char == 49 || char == 32 {
            key = .space
        } else {
            let letter = String(UnicodeScalar(char)).lowercased()
            if let c = letter.first {
                key = KeyEquivalent(c)
            } else {
                key = KeyEquivalent(" ")
            }
        }
        
        var modifiers: EventModifiers = []
        if value & 0x100 != 0 { _ = modifiers.insert(.control) }
        if value & 0x200 != 0 { _ = modifiers.insert(.option) }
        if value & 0x400 != 0 { _ = modifiers.insert(.command) }
        if value & 0x800 != 0 { _ = modifiers.insert(.shift) }
        
        return (key, modifiers)
    }
}
