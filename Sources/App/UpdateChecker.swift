//
//  UpdateChecker.swift
//  mkey
//
//  Checks GitHub Releases (tempovote/mkey) for a newer version, downloads the
//  .zip or .dmg asset with progress tracking, verifies SHA-256 when provided,
//  validates the app bundle, and atomically replaces & relaunches XKey.app.
//

import AppKit
import Combine
import CryptoKit
import Foundation

struct ReleaseInfo: Equatable {
    let version: String       // e.g. "1.5.2"
    let notes: String         // release body
    let pageURL: URL          // html_url of the release
    let downloadURL: URL?     // .zip (preferred) or .dmg browser_download_url
    let assetName: String?    // e.g. "XKey-1.5.2.zip"
    let assetSize: Int64?     // size in bytes
    let checksumURL: URL?     // optional checksums.txt / .sha256 asset URL
}

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double)
        case installing(ReleaseInfo)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle

    private let defaults = UserDefaults.standard
    private let autoKey = "autoCheckUpdate"
    private let autoInstallKey = "autoInstallUpdate"
    private let lastCheckKey = "lastUpdateCheck"
    private let skippedVersionKey = "skippedUpdateVersion"

    private let repoSlug = "tempovote/mkey"
    private var releaseAPI: URL {
        URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
    }
    private var releasesFallbackURL: URL {
        URL(string: "https://github.com/\(repoSlug)/releases/latest")!
    }

    private let minInterval: TimeInterval = 24 * 60 * 60
    private let periodicPollInterval: TimeInterval = 6 * 60 * 60
    private var periodicTimer: Timer?

    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadSession: URLSession?
    private var activeUpdateInfo: ReleaseInfo?

    var autoCheckEnabled: Bool {
        get { defaults.object(forKey: autoKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: autoKey)
            objectWillChange.send()
            if newValue {
                startPeriodicChecks()
            } else {
                stopPeriodicChecks()
            }
        }
    }

    var autoInstallEnabled: Bool {
        get { defaults.object(forKey: autoInstallKey) as? Bool ?? false }
        set { defaults.set(newValue, forKey: autoInstallKey); objectWillChange.send() }
    }

    var lastCheckDate: Date? {
        defaults.object(forKey: lastCheckKey) as? Date
    }

    var skippedVersion: String? {
        get { defaults.string(forKey: skippedVersionKey) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: skippedVersionKey)
            } else {
                defaults.removeObject(forKey: skippedVersionKey)
            }
            objectWillChange.send()
        }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var isBusy: Bool {
        switch status {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    private init() {}

    // MARK: Public API

    /// Start periodic background update checks (launch + every 6h if > 24h elapsed).
    func startPeriodicChecks() {
        autoCheckIfDue()
        guard autoCheckEnabled else { return }
        periodicTimer?.invalidate()
        let timer = Timer(timeInterval: periodicPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.autoCheckIfDue()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        periodicTimer = timer
    }

    func stopPeriodicChecks() {
        periodicTimer?.invalidate()
        periodicTimer = nil
    }

    /// Auto-check if enabled and it's been > 24h since the last successful check.
    func autoCheckIfDue() {
        guard autoCheckEnabled, !isBusy else { return }
        if let last = lastCheckDate, Date().timeIntervalSince(last) < minInterval {
            return
        }
        Task { await check(manual: false) }
    }

    /// Query GitHub for the latest release. `manual` = triggered by the user.
    func check(manual: Bool) async {
        guard !isBusy else { return }
        if manual {
            // Manual check clears any previously skipped version so the user sees it.
            skippedVersion = nil
        }
        status = .checking
        do {
            let info = try await fetchLatest()
            defaults.set(Date(), forKey: lastCheckKey)
            objectWillChange.send()

            if isNewer(info.version, than: currentVersion) {
                status = .available(info)
                if !manual {
                    if autoInstallEnabled, info.downloadURL != nil {
                        downloadAndInstall(info)
                    } else if skippedVersion != info.version {
                        NotificationCenter.default.post(name: .mkUpdateAvailable, object: info)
                    }
                }
            } else {
                status = .upToDate
            }
        } catch let err as UpdateError {
            switch err {
            case .noReleasesPublished:
                defaults.set(Date(), forKey: lastCheckKey)
                objectWillChange.send()
                status = manual ? .failed(err.localizedDescription) : .idle
            default:
                status = manual ? .failed(err.localizedDescription) : .idle
            }
        } catch {
            status = manual ? .failed("Không kiểm tra được cập nhật. Hãy kiểm tra mạng và thử lại.") : .idle
        }
    }

    func skipVersion(_ version: String) {
        skippedVersion = version
    }

    func openReleasePage(_ info: ReleaseInfo) {
        NSWorkspace.shared.open(info.pageURL)
    }

    /// Download the release archive, verify it, extract XKey.app, replace the running bundle, and relaunch.
    func downloadAndInstall(_ info: ReleaseInfo) {
        guard let downloadURL = info.downloadURL else {
            openReleasePage(info)
            return
        }
        if case .downloading = status { return }
        if case .installing = status { return }

        let targetAppURL = Bundle.main.bundleURL
        if targetAppURL.path.hasPrefix("/Volumes/") {
            status = .failed("Hãy kéo XKey vào thư mục Ứng dụng (Applications) trước khi tự động cập nhật.")
            return
        }

        activeUpdateInfo = info
        status = .downloading(info, progress: 0)

        Task {
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("XKeyUpdate-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                let archiveFilename = info.assetName ?? downloadURL.lastPathComponent
                let archiveURL = stagingDir.appendingPathComponent(archiveFilename.isEmpty ? "XKey-update.zip" : archiveFilename)

                try await downloadFile(from: downloadURL, to: archiveURL) { progress in
                    Task { @MainActor in
                        if case .downloading(let currentInfo, _) = self.status, currentInfo == info {
                            self.status = .downloading(info, progress: progress)
                        }
                    }
                }

                status = .installing(info)

                if let checksumURL = info.checksumURL {
                    try await verifyChecksum(of: archiveURL, assetName: archiveFilename, checksumURL: checksumURL)
                }

                let expectedBundleID = Bundle.main.bundleIdentifier ?? "vn.xkey.app"
                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.extractAndValidateApp(
                        archiveURL: archiveURL,
                        stagingDir: stagingDir,
                        expectedBundleID: expectedBundleID
                    )
                }.value

                try UpdateInstaller.scheduleReplaceAndRelaunch(
                    stagedAppURL: stagedAppURL,
                    targetAppURL: targetAppURL,
                    stagingDir: stagingDir
                )

                // Cleanly stop event tap before terminating so the updated app starts fresh.
                _ = MKBridge.stopEventTap()
                NSApp.terminate(nil)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDir)
                status = .available(info)
            } catch let urlError as URLError where urlError.code == .cancelled {
                try? FileManager.default.removeItem(at: stagingDir)
                status = .available(info)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                status = .failed(error.localizedDescription)
            }
            activeDownloadTask = nil
            activeDownloadSession?.invalidateAndCancel()
            activeDownloadSession = nil
            activeUpdateInfo = nil
        }
    }

    func cancelUpdate() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        if let info = activeUpdateInfo {
            status = .available(info)
        }
        activeUpdateInfo = nil
    }

    // MARK: Networking

    private func fetchLatest() async throws -> ReleaseInfo {
        var request = URLRequest(url: releaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("XKey/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.networkFailed
        }
        if http.statusCode == 404 {
            throw UpdateError.noReleasesPublished
        }
        if http.statusCode == 403 {
            throw UpdateError.rateLimited
        }
        guard http.statusCode == 200 else {
            throw UpdateError.networkFailed
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            throw UpdateError.invalidResponse
        }

        let version = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let notes = (json["body"] as? String) ?? ""
        let pageString = (json["html_url"] as? String) ?? releasesFallbackURL.absoluteString
        let pageURL = URL(string: pageString) ?? releasesFallbackURL

        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let picked = pickBestAsset(from: assets)
        let checksumURL = pickChecksumAsset(from: assets, matchingAssetName: picked?.name)

        return ReleaseInfo(
            version: version,
            notes: notes,
            pageURL: pageURL,
            downloadURL: picked?.url,
            assetName: picked?.name,
            assetSize: picked?.size,
            checksumURL: checksumURL
        )
    }

    private func pickBestAsset(from assets: [[String: Any]]) -> (name: String, url: URL, size: Int64?)? {
        struct Candidate {
            let name: String
            let url: URL
            let size: Int64?
            let score: Int
        }
        var candidates: [Candidate] = []
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let urlStr = asset["browser_download_url"] as? String,
                  let url = URL(string: urlStr) else { continue }
            let lower = name.lowercased()
            let size = (asset["size"] as? NSNumber)?.int64Value

            var score = 0
            if lower.hasSuffix(".zip") {
                score = 100
            } else if lower.hasSuffix(".dmg") {
                score = 80
            } else {
                continue
            }
            if lower.contains("xkey") { score += 20 }
            if lower.contains("arm64") || lower.contains("universal") { score += 5 }
            candidates.append(Candidate(name: name, url: url, size: size, score: score))
        }
        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        return (best.name, best.url, best.size)
    }

    private func pickChecksumAsset(from assets: [[String: Any]], matchingAssetName: String?) -> URL? {
        let lowerTarget = matchingAssetName?.lowercased()
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let urlStr = asset["browser_download_url"] as? String,
                  let url = URL(string: urlStr) else { continue }
            let lower = name.lowercased()
            if let lowerTarget, lower == "\(lowerTarget).sha256" || lower == "\(lowerTarget).sha256sum" {
                return url
            }
        }
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let urlStr = asset["browser_download_url"] as? String,
                  let url = URL(string: urlStr) else { continue }
            let lower = name.lowercased()
            if lower == "checksums.txt" || lower == "sha256sums.txt" || lower == "sha256.txt" {
                return url
            }
        }
        return nil
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let delegate = DownloadSessionDelegate(
                destination: destination,
                onProgress: onProgress,
                onComplete: { result in
                    continuation.resume(with: result)
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue("XKey/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let task = session.downloadTask(with: request)
            self.activeDownloadSession = session
            self.activeDownloadTask = task
            task.resume()
        }
    }

    private func verifyChecksum(of fileURL: URL, assetName: String, checksumURL: URL) async throws {
        var request = URLRequest(url: checksumURL)
        request.setValue("XKey/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let content = String(data: data, encoding: .utf8) else {
            throw UpdateError.checksumDownloadFailed
        }

        guard let expectedHash = Self.parseExpectedSHA256(from: content, assetName: assetName) else {
            // Checksum file didn't list this asset; fail safely rather than silently skipping.
            throw UpdateError.checksumMismatch
        }

        let actualHash = try await Task.detached(priority: .userInitiated) {
            try UpdateInstaller.sha256Hex(of: fileURL)
        }.value

        guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
            throw UpdateError.checksumMismatch
        }
    }

    private static func parseExpectedSHA256(from content: String, assetName: String) -> String? {
        let lines = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        let targetLower = assetName.lowercased()
        for line in lines {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first, first.count == 64 else { continue }
            if parts.count == 1 && lines.count == 1 {
                return String(first)
            }
            if parts.count >= 2 {
                var listedName = String(parts[1])
                if listedName.hasPrefix("*") { listedName.removeFirst() }
                let baseName = (listedName as NSString).lastPathComponent.lowercased()
                if baseName == targetLower {
                    return String(first)
                }
            }
        }
        return nil
    }

    // MARK: Semver

    /// True when `remote` is strictly newer than `local`.
    private func isNewer(_ remote: String, than local: String) -> Bool {
        let r = numericComponents(remote)
        let l = numericComponents(local)
        guard !r.isEmpty, !l.isEmpty else { return false }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    private func numericComponents(_ version: String) -> [Int] {
        let stripped = version.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let core = stripped.split(whereSeparator: { !"0123456789.".contains($0) }).first.map(String.init) ?? stripped
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }
}

// MARK: - Errors

enum UpdateError: LocalizedError {
    case noReleasesPublished
    case rateLimited
    case networkFailed
    case invalidResponse
    case checksumDownloadFailed
    case checksumMismatch
    case extractionFailed(String)
    case invalidAppBundle(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .noReleasesPublished:
            return "Chưa có bản phát hành nào trên GitHub."
        case .rateLimited:
            return "GitHub tạm giới hạn lượt kiểm tra. Hãy thử lại sau."
        case .networkFailed:
            return "Không kết nối được tới GitHub để kiểm tra cập nhật."
        case .invalidResponse:
            return "Dữ liệu bản phát hành từ GitHub không hợp lệ."
        case .checksumDownloadFailed:
            return "Không tải được mã kiểm tra SHA-256 của bản cập nhật."
        case .checksumMismatch:
            return "Tệp cập nhật không khớp mã kiểm tra SHA-256. Đã huỷ cài đặt để đảm bảo an toàn."
        case .extractionFailed(let detail):
            return "Không thể giải nén bản cập nhật (\(detail))."
        case .invalidAppBundle(let detail):
            return "Gói ứng dụng cập nhật không hợp lệ (\(detail))."
        case .installFailed(let detail):
            return "Không thể cài đặt bản cập nhật (\(detail))."
        }
    }
}

// MARK: - Download Delegate

private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private let onComplete: (Result<Void, Error>) -> Void
    private let lock = NSLock()
    private var finished = false

    init(
        destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping (Result<Void, Error>) -> Void
    ) {
        self.destination = destination
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    private func finishOnce(_ result: Result<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        onComplete(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        onProgress(ratio)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finishOnce(.failure(UpdateError.networkFailed))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            onProgress(1.0)
            finishOnce(.success(()))
        } catch {
            finishOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishOnce(.failure(error))
        } else {
            finishOnce(.failure(UpdateError.networkFailed))
        }
    }
}

// MARK: - Extraction, Validation & Atomic Swap

private enum UpdateInstaller {
    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func extractAndValidateApp(
        archiveURL: URL,
        stagingDir: URL,
        expectedBundleID: String
    ) throws -> URL {
        let fm = FileManager.default
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let ext = archiveURL.pathExtension.lowercased()
        if ext == "zip" {
            try runTool("/usr/bin/ditto", arguments: ["-xk", archiveURL.path, extractDir.path])
        } else if ext == "dmg" {
            let mountPoint = stagingDir.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            try runTool(
                "/usr/bin/hdiutil",
                arguments: ["attach", archiveURL.path, "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountPoint.path]
            )
            defer {
                _ = try? runTool("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force"])
            }
            guard let mountedApp = findAppBundle(in: mountPoint) else {
                throw UpdateError.invalidAppBundle("không tìm thấy tệp .app trong DMG")
            }
            let copiedApp = extractDir.appendingPathComponent(mountedApp.lastPathComponent)
            try runTool("/usr/bin/ditto", arguments: [mountedApp.path, copiedApp.path])
        } else {
            throw UpdateError.extractionFailed("định dạng .\(ext) không được hỗ trợ")
        }

        guard let stagedApp = findAppBundle(in: extractDir) else {
            throw UpdateError.invalidAppBundle("không tìm thấy tệp .app sau khi giải nén")
        }

        // Validate Info.plist, bundle identifier, and executable
        let infoPlistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        guard let infoDict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any],
              let bundleID = infoDict["CFBundleIdentifier"] as? String,
              let executableName = infoDict["CFBundleExecutable"] as? String else {
            throw UpdateError.invalidAppBundle("thiếu Info.plist hợp lệ")
        }

        guard bundleID == expectedBundleID else {
            throw UpdateError.invalidAppBundle("Bundle ID không khớp (\(bundleID))")
        }

        let execURL = stagedApp.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard fm.isExecutableFile(atPath: execURL.path) else {
            throw UpdateError.invalidAppBundle("không tìm thấy tệp thực thi")
        }

        // Clear quarantine so ad-hoc signed updates can relaunch cleanly.
        _ = try? runTool("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedApp.path])

        return stagedApp
    }

    static func scheduleReplaceAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingDir: URL
    ) throws {
        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        let currentPID = ProcessInfo.processInfo.processIdentifier

        let scriptURL = stagingDir.appendingPathComponent("install_update.sh")
        let script = """
        #!/bin/sh
        set -eu
        OLD_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        BACKUP_APP="${TARGET_APP}.update-backup-$$"

        # Wait for the running app instance to exit cleanly (up to 15s)
        i=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            i=$((i + 1))
            if [ "$i" -ge 75 ]; then
                kill -9 "$OLD_PID" 2>/dev/null || true
                break
            fi
            sleep 0.2
        done

        # Atomic swap with rollback on failure
        if [ -e "$TARGET_APP" ]; then
            mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if ! mv "$STAGED_APP" "$TARGET_APP"; then
            if [ -e "$BACKUP_APP" ]; then
                mv "$BACKUP_APP" "$TARGET_APP" || true
            fi
            exit 1
        fi

        rm -rf "$BACKUP_APP"
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
        rm -rf "$STAGING_DIR"
        /usr/bin/open -n "$TARGET_APP"
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let writable = fm.isWritableFile(atPath: parentDir.path) &&
            (!fm.fileExists(atPath: targetAppURL.path) || fm.isWritableFile(atPath: targetAppURL.path))

        if writable {
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [
                "-c",
                "nohup \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" >/dev/null 2>&1 </dev/null &",
                "--",
                scriptURL.path,
                "\(currentPID)",
                stagedAppURL.path,
                targetAppURL.path,
                stagingDir.path
            ]
            try launcher.run()
            launcher.waitUntilExit()
            guard launcher.terminationStatus == 0 else {
                throw UpdateError.installFailed("không thể khởi chạy trình cập nhật")
            }
        } else {
            // Target directory requires administrator privileges (e.g. non-writable /Applications).
            let shellCmd = [
                shellQuote(scriptURL.path),
                shellQuote("\(currentPID)"),
                shellQuote(stagedAppURL.path),
                shellQuote(targetAppURL.path),
                shellQuote(stagingDir.path)
            ].joined(separator: " ") + " >/dev/null 2>&1 </dev/null &"

            let appleScriptSource = "do shell script \"\(escapeForAppleScript(shellCmd))\" with administrator privileges"
            var errorInfo: NSDictionary?
            let scriptObj = NSAppleScript(source: appleScriptSource)
            scriptObj?.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let msg = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "cần quyền quản trị"
                throw UpdateError.installFailed(msg)
            }
        }
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let topItems = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        // Prefer XKey.app at top level
        if let exact = topItems.first(where: { $0.lastPathComponent.lowercased() == "xkey.app" }) {
            return exact
        }
        if let anyTop = topItems.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return anyTop
        }
        // Check one level deeper (in case zip wrapped inside a folder)
        for item in topItems {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                if let exact = nested.first(where: { $0.lastPathComponent.lowercased() == "xkey.app" }) {
                    return exact
                }
                if let anyNested = nested.first(where: { $0.pathExtension.lowercased() == "app" }) {
                    return anyNested
                }
            }
        }
        return nil
    }

    private static func runTool(_ path: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError.extractionFailed(errText?.isEmpty == false ? errText! : "mã lỗi \(process.terminationStatus)")
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

extension Notification.Name {
    static let mkUpdateAvailable = Notification.Name("MKUpdateAvailable")
}
