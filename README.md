# XKey — Bộ gõ Tiếng Việt hiện đại cho macOS

**XKey** là bộ gõ tiếng Việt dành cho macOS, xây dựng trên nền engine C++ của dự án mã nguồn mở [OpenKey](https://github.com/tuyenvm/OpenKey) (© Tuyen Mai, GPL v3) với giao diện SwiftUI hoàn toàn mới, tối ưu độ trễ thấp và tương thích tốt với các phiên bản macOS hiện đại (yêu cầu tối thiểu **macOS 14**, đã kiểm thử tới **macOS 26/27**).

## Tính năng nổi bật

- **Bộ gõ đầy đủ & hiệu năng cao**:
  - Hỗ trợ **Telex, VNI, Simple Telex 1 & 2**; **5 bảng mã** (Unicode dựng sẵn, TCVN3, VNI Windows, Unicode tổ hợp, Vietnamese Locale CP 1258); bổ sung hỗ trợ phụ âm `dz`.
  - Kiểm tra chính tả, khôi phục phím sai chính tả, bỏ dấu kiểu mới/tự do, gõ nhanh Telex, chuyển mã nhanh qua clipboard và **Smart Switch** tự nhớ chế độ gõ & bảng mã theo từng ứng dụng.
  - Tối ưu tốc độ phản hồi phím (cache PID→Bundle ID, cache chuyển đổi bố cục bàn phím, tra cứu nhị phân cho bảng mã).
- **Tương thích sâu với Spotlight & các ứng dụng hiện đại**:
  - Hỗ trợ thay thế văn bản nguyên tử qua **Accessibility API** cho Spotlight (kể cả Spotlight mới trên macOS 26/27 — Campo), Raycast, Alfred và danh sách ứng dụng tuỳ chọn do người dùng thêm vào.
- **Ổn định `CGEventTap` & tự phục hồi**:
  - Tự bật lại hoặc tạo mới event tap khi macOS ngắt do timeout, chuyển đổi phiên, sleep/wake hoặc khoá/mở khoá màn hình; đặt giới hạn timeout ngắn (50 ms) cho AX IPC để không bị treo phím.
  - Đồng bộ nguồn bàn phím macOS theo thời gian thực qua Distributed Notification Center.
  - Tự phát hiện **Secure Input** của macOS (ô mật khẩu, Terminal Secure Keyboard Entry, trình quản lý mật khẩu…): tự động làm mờ nhẹ biểu tượng trên thanh menu và hiển thị cảnh báo rõ ràng khi bàn phím đang bị hệ thống tạm chặn.
- **Lịch sử Clipboard tích hợp** *(phím tắt mặc định `⌃V`)*:
  - Lưu văn bản thuần, rich text (HTML/RTF, hỗ trợ tẩy định dạng về plain text), hình ảnh (có xem trước ảnh lớn khi rê chuột) và tập tin từ Finder.
  - Hỗ trợ tìm kiếm không dấu, ghim mục quan trọng, dán thành tệp `.txt`/`.rtf`/`.png` khi dán vào Finder/Desktop, tuỳ chọn ghim cửa sổ trên cùng / tự động ẩn, và tự bỏ qua dữ liệu nhạy cảm từ trình quản lý mật khẩu.
- **Gõ tắt (Macro) & đồng bộ iCloud Drive**:
  - Quản lý bảng gõ tắt, nhập/xuất tệp và đồng bộ tuỳ chọn (opt-in) qua iCloud Drive.
- **Tự động kiểm tra & cập nhật trong ứng dụng**:
  - Kiểm tra định kỳ qua [GitHub Releases](https://github.com/tempovote/xkey/releases), tự tải gói `.zip`/`.dmg` kèm thanh tiến trình, xác minh **SHA-256**, tự thay thế `XKey.app` an toàn (có rollback) và tự khởi động lại.
- **Giao diện SwiftUI hiện đại & gọn nhẹ**:
  - Bảng điều khiển dạng System Settings, `MenuBarExtra` với icon `V`/`E` hỗ trợ chế độ đơn sắc & Dark Mode, cửa sổ chào mừng hướng dẫn cấp quyền Trợ năng và `SMAppService` cho *Khởi động cùng macOS*.

## Cài đặt

### Tải bản phát hành sẵn (khuyến nghị)
1. Tải `XKey-<version>.dmg` hoặc `XKey-<version>.zip` tại trang [Releases](https://github.com/tempovote/xkey/releases/latest).
2. Kéo **`XKey.app`** vào thư mục **Applications**.
3. Mở **XKey** — ứng dụng sẽ hướng dẫn cấp quyền **Trợ năng (Accessibility)** tại:
   *System Settings → Privacy & Security → Accessibility → bật **XKey***.
4. XKey tự phát hiện khi được cấp quyền và hoạt động ngay (không cần khởi động lại).
5. Phím chuyển Việt/Anh mặc định: **`⌥Z`** · Mở lịch sử Clipboard: **`⌃V`** (đều tuỳ chỉnh được trong **Bảng điều khiển**).

> **Lưu ý về chữ ký ad-hoc**: các bản build hiện được ký ad-hoc (`CODE_SIGN_IDENTITY: "-"`). Sau mỗi lần tự build lại hoặc cập nhật sang phiên bản mới, macOS có thể xem đó là bản thực thi mới — nếu chưa gõ được, bạn chỉ cần xoá **XKey** khỏi danh sách *Accessibility* (nút `-`) rồi bật lại. Nếu có Apple Developer ID, bạn có thể đặt `DEVELOPMENT_TEAM` trong `project.yml` để giữ quyền ổn định qua các bản cập nhật.

## Cấu trúc dự án

```text
xkey/
├── project.yml                      # Đặc tả XcodeGen sinh XKey.xcodeproj
├── .github/workflows/release.yml    # GitHub Actions tự build & phát hành khi push tag v*
├── scripts/
│   ├── make_icon.swift              # Sinh bộ AppIcon bằng CoreGraphics
│   └── package_release.sh           # Build Release + đóng gói .zip, .dmg, checksums.txt
└── Sources/
    ├── Engine/                      # Engine C++ kế thừa từ OpenKey (GPL v3)
    ├── Platform/                    # Cầu nối ObjC++: CGEventTap, AX replacement, bridge ↔ Swift
    │   ├── MKGlobals.h              # Khai báo biến cấu hình engine cho Swift
    │   ├── MKBridge.h/.mm           # Lifecycle EventTap, watchdog, Secure Input, macro, chuyển mã
    │   └── MKEngineHook.mm          # CGEventTap callback, xử lý phím & đồng bộ Input Source
    ├── App/                         # Ứng dụng SwiftUI
    │   ├── MkeyApp.swift            # Entry point, MenuBarExtra, watchdog & thông báo cập nhật
    │   ├── AppState.swift           # Trạng thái cài đặt dùng chung
    │   ├── StatusIcon.swift         # Vẽ biểu tượng V/E trên thanh menu
    │   ├── UpdateChecker.swift      # Kiểm tra phiên bản, tải về, xác minh SHA-256 & tự cài đặt
    │   ├── Clipboard/               # Lịch sử Clipboard, picker panel, phím tắt toàn cục
    │   └── Views/                   # Các trang cài đặt & cửa sổ chào mừng
    └── Support/                     # Info.plist, entitlements, bridging header, Assets.xcassets
```

## Build từ mã nguồn

Yêu cầu: **macOS 14+**, **Xcode 16+**, và [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
cd xkey
swift scripts/make_icon.swift Sources/Support/Assets.xcassets/AppIcon.appiconset  # (tuỳ chọn) sinh lại icon
xcodegen generate
xcodebuild -project XKey.xcodeproj -scheme XKey -configuration Release -derivedDataPath build build
open build/Build/Products/Release/   # chứa XKey.app
```

## Đóng gói & phát hành phiên bản mới

- **Đóng gói cục bộ** (tạo `dist/XKey-<version>.zip`, `dist/XKey-<version>.dmg` và `dist/checksums.txt`):
  ```bash
  ./scripts/package_release.sh
  ```
- **Phát hành tự động qua GitHub Actions**: đẩy tag theo định dạng `v*` lên GitHub, workflow `Build & Publish Release` sẽ tự đồng bộ phiên bản, build, tạo `.zip`/`.dmg`/`checksums.txt` và đăng lên GitHub Releases:
  ```bash
  git tag v1.5.3
  git push origin v1.5.3
  ```

## Giấy phép

Engine và phần tích hợp hệ thống kế thừa từ [OpenKey](https://github.com/tuyenvm/OpenKey), phát hành theo giấy phép **GPL v3**. Toàn bộ mã nguồn XKey (giao diện SwiftUI, bridge, clipboard, bộ cập nhật) cũng tuân theo **GPL v3**.
