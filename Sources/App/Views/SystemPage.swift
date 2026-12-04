//
//  SystemPage.swift
//  mkey
//
//  System integration: login item, dock/menu-bar icon, smart switching.
//

import SwiftUI

struct SystemPage: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var updater = UpdateChecker.shared
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Khởi động") {
                Toggle("Khởi động cùng macOS", isOn: $state.runOnStartup)
                Toggle("Hiện bảng điều khiển khi khởi động", isOn: $state.showUIOnStartup)
            }

            Section("Cập nhật") {
                Toggle("Tự động kiểm tra cập nhật định kỳ",
                       isOn: Binding(get: { updater.autoCheckEnabled },
                                     set: { updater.autoCheckEnabled = $0 }))

                Toggle("Tự động tải và cài đặt khi có bản mới",
                       isOn: Binding(get: { updater.autoInstallEnabled },
                                     set: { updater.autoInstallEnabled = $0 }))
                    .disabled(!updater.autoCheckEnabled)

                HStack(spacing: 8) {
                    Image(systemName: updateIcon)
                        .foregroundStyle(updateIconColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(updateStatusText)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if let lastCheckText {
                            Text(lastCheckText)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    switch updater.status {
                    case .checking, .installing:
                        ProgressView().controlSize(.small)
                    case .downloading:
                        Button("Huỷ") {
                            updater.cancelUpdate()
                        }
                    default:
                        Button("Kiểm tra ngay") {
                            Task { await updater.check(manual: true) }
                        }
                    }
                }

                if case .available(let info) = updater.status {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("Phiên bản \(info.version) đã sẵn sàng.")
                                .fontWeight(.medium)
                            Spacer()
                            Button("Xem trên GitHub") {
                                updater.openReleasePage(info)
                            }
                            if info.downloadURL != nil {
                                Button("Cập nhật ngay") {
                                    updater.downloadAndInstall(info)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        let notes = info.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !notes.isEmpty {
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if case .downloading(let info, let progress) = updater.status {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress)
                        HStack {
                            Text("Đang tải XKey \(info.version)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if case .installing(let info) = updater.status {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Đang xác minh, cài đặt XKey \(info.version) và khởi động lại…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Biểu tượng") {
                Toggle("Biểu tượng đơn sắc trên thanh menu", isOn: $state.grayIcon)
                Toggle("Hiện biểu tượng ở Dock", isOn: $state.showIconOnDock)
            }

            Section("Chuyển chế độ thông minh") {
                Toggle("Tự nhớ chế độ gõ theo từng ứng dụng", isOn: $state.useSmartSwitchKey)
                Toggle("Tự nhớ bảng mã theo từng ứng dụng", isOn: $state.rememberCode)
            }

            Section("Tương thích nâng cao") {
                Toggle("Gửi phím từng bước (chậm nhưng tương thích cao)", isOn: $state.sendKeyStepByStep)
                Toggle("Tương thích bố cục bàn phím khác QWERTY", isOn: $state.performLayoutCompat)
            }

            Section {
                HStack {
                    Text("Khôi phục toàn bộ cài đặt về mặc định.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cài đặt mặc định", role: .destructive) {
                        confirmReset = true
                    }
                }
            }
        }
        .settingsFormStyle()
        .confirmationDialog("Bạn có chắc chắn muốn thiết lập lại cấu hình mặc định?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Khôi phục mặc định", role: .destructive) {
                state.resetToDefaults()
            }
            Button("Huỷ", role: .cancel) {}
        }
    }

    private var updateStatusText: String {
        switch updater.status {
        case .idle:
            return "Phiên bản hiện tại \(updater.currentVersion)."
        case .checking:
            return "Đang kiểm tra cập nhật…"
        case .upToDate:
            return "Bạn đang dùng bản mới nhất (\(updater.currentVersion))."
        case .available(let info):
            return "Đã có bản mới: \(info.version)."
        case .downloading(let info, let progress):
            return "Đang tải bản \(info.version) (\(Int((progress * 100).rounded()))%)…"
        case .installing(let info):
            return "Đang cài đặt bản \(info.version)…"
        case .failed(let msg):
            return msg
        }
    }

    private var lastCheckText: String? {
        guard let date = updater.lastCheckDate else { return nil }
        switch updater.status {
        case .idle, .upToDate, .available:
            let fmt = RelativeDateTimeFormatter()
            fmt.locale = Locale(identifier: "vi_VN")
            fmt.unitsStyle = .full
            return "Kiểm tra lần cuối: \(fmt.localizedString(for: date, relativeTo: Date()))"
        default:
            return nil
        }
    }

    private var updateIcon: String {
        switch updater.status {
        case .available:   return "arrow.down.circle.fill"
        case .downloading: return "arrow.down.circle"
        case .installing:  return "gearshape.arrow.triangle.2.circlepath"
        case .failed:      return "exclamationmark.triangle"
        case .upToDate:    return "checkmark.circle.fill"
        default:           return "arrow.triangle.2.circlepath"
        }
    }

    private var updateIconColor: Color {
        switch updater.status {
        case .available, .downloading, .installing: return .accentColor
        case .failed:    return .orange
        case .upToDate:  return .green
        default:         return .secondary
        }
    }
}
