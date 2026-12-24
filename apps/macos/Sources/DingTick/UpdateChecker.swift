import AppKit
import CryptoKit

nonisolated enum UpdateChecker {
    private static let repository = "whrun2021/DingTick"
    static let releasesURL = URL(string: "https://github.com/\(repository)/releases")!

    struct Release: Sendable {
        let version: String
        let url: URL
        let installer: Installer?
        let publishedAt: String?
        let notes: String
    }

    struct Installer: Sendable {
        let url: URL
        let digest: String
        let size: Int
        let bundled: Bool
    }

    enum InstallProgress: Sendable, Equatable {
        case downloading(receivedBytes: Int64, expectedBytes: Int64?)
        case verifying
        case replacing
    }

    struct ReleaseNoteLine: Sendable, Identifiable, Equatable {
        enum Kind: Sendable, Equatable {
            case heading, bullet, text
        }

        let id: Int
        let kind: Kind
        let text: String
    }

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    static var currentEnvironmentLabel: String {
        "macOS \(architecture) · \(hasHelper(Bundle.main.bundleURL) ? "内置 DWS" : "不含 DWS")"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 {
            return "\(Int((Double(bytes) / 1024.0).rounded())) KB"
        }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    static func formatReleaseDate(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        guard let date = withFraction.date(from: iso) ?? standard.date(from: iso) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func parseReleaseNotes(_ markdown: String) -> [ReleaseNoteLine] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines: [ReleaseNoteLine] = []
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("```"),
                  trimmed.wholeMatch(of: /[-*_]{3,}/) == nil
            else { continue }
            if let match = trimmed.wholeMatch(of: /#{1,6}\s+(.*)/) {
                let text = cleanInlineMarkdown(String(match.1))
                if !text.isEmpty { lines.append(ReleaseNoteLine(id: lines.count, kind: .heading, text: text)) }
            } else if let match = trimmed.wholeMatch(of: /(?:[-*+]|\d+\.)\s+(.*)/) {
                let text = cleanInlineMarkdown(String(match.1))
                if !text.isEmpty { lines.append(ReleaseNoteLine(id: lines.count, kind: .bullet, text: text)) }
            } else {
                let text = cleanInlineMarkdown(trimmed)
                if !text.isEmpty { lines.append(ReleaseNoteLine(id: lines.count, kind: .text, text: text)) }
            }
        }
        return lines
    }

    private static func cleanInlineMarkdown(_ input: String) -> String {
        var text = input
        text = text.replacing(#/\[([^\]]+)\]\((?i:https?://|mailto:|#)[^)]*\)/#) { String($0.1) }
        text = text.replacing(#/\*\*([^*]+)\*\*/#) { String($0.1) }
        text = text.replacing(#/__([^_]+)__/#) { String($0.1) }
        text = text.replacing(#/`([^`]+)`/#) { String($0.1) }
        text = text.replacing(#/\s+/#, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func check(currentVersion: String, session: URLSession = .shared) async throws -> Release? {
        guard let current = versionComponents(currentVersion) else { throw URLError(.cannotDecodeContentData) }
        let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DingTick", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let responseBody = try JSONDecoder().decode(ReleaseResponse.self, from: data)
        let tag = responseBody.tagName
        guard let latest = versionComponents(tag) else { throw URLError(.cannotDecodeContentData) }
        guard current.lexicographicallyPrecedes(latest) else { return nil }

        let version = latest.map(String.init).joined(separator: ".")
        let url = URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")!
        let bundled = hasHelper(Bundle.main.bundleURL)
        let edition = bundled ? "with-dws" : "without-dws"
        let name = "DingTick-\(tag)-macos-\(architecture)-\(edition).dmg"
        let asset = responseBody.assets?.first { $0.name == name }
        let installer: Installer?
        if let asset, let digest = asset.digest,
           digest.wholeMatch(of: /sha256:[a-f0-9]{64}/) != nil,
           let size = asset.size, (1...268_435_456).contains(size) {
            installer = Installer(
                url: URL(string: "https://github.com/\(repository)/releases/download/\(tag)/\(name)")!,
                digest: digest, size: size, bundled: bundled
            )
        } else {
            installer = nil
        }
        return Release(
            version: version,
            url: url,
            installer: installer,
            publishedAt: responseBody.publishedAt,
            notes: responseBody.body ?? ""
        )
    }

    #if arch(arm64)
    private static let architecture = "arm64"
    private static let cpu = NSBundleExecutableArchitectureARM64
    #else
    private static let architecture = "x86_64"
    private static let cpu = NSBundleExecutableArchitectureX86_64
    #endif

    private static func hasHelper(_ app: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/Helpers/dws").path)
    }

    private struct ReleaseResponse: Decodable {
        let tagName: String
        let publishedAt: String?
        let body: String?
        let assets: [Asset]?

        struct Asset: Decodable {
            let name: String
            let size: Int?
            let digest: String?
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case publishedAt = "published_at"
            case body
            case assets
        }
    }

    enum InstallError: LocalizedError {
        case location, download, verification, replacement, relaunch

        var errorDescription: String? {
            switch self {
            case .location: "请将叮刻移到可写的「应用程序」目录，或手动下载安装。"
            case .download: "下载失败，请检查网络后重试。"
            case .verification: "安装包校验失败，已停止更新。"
            case .replacement: "无法替换应用，请手动下载安装。"
            case .relaunch: "新版启动失败，已恢复原版本。"
            }
        }
    }

    @MainActor
    static func install(
        _ installer: Installer,
        version: String,
        onProgress: @escaping @MainActor (InstallProgress) -> Void = { _ in },
        onBeforeTerminate: (@MainActor () -> Void)? = nil
    ) async throws {
        let app = Bundle.main.bundleURL
        var original = stat()
        guard app.pathExtension == "app",
              lstat(app.path, &original) == 0, (original.st_mode & S_IFMT) == S_IFDIR,
              !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
        else { throw InstallError.location }
        onProgress(.downloading(receivedBytes: 0, expectedBytes: Int64(installer.size)))
        let staged = try await prepare(installer, version: version, app: app, onProgress: onProgress)
        let directory = staged.deletingLastPathComponent()
        do {
            // The application may have moved or been replaced during the download.
            var current = stat()
            guard lstat(app.path, &current) == 0,
                  current.st_dev == original.st_dev, current.st_ino == original.st_ino
            else { throw InstallError.replacement }
            onProgress(.replacing)
            try swap(staged, app)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        do {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
        } catch {
            try swap(staged, app)
            try? FileManager.default.removeItem(at: directory)
            throw InstallError.relaunch
        }
        try? FileManager.default.removeItem(at: directory)
        onBeforeTerminate?()
        NSApp.terminate(nil)
    }

    private static func swap(_ staged: URL, _ app: URL) throws {
        guard renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            throw InstallError.replacement
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let maxBytes: Int64
        private let destination: URL
        private let onProgress: @MainActor (InstallProgress) -> Void
        private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
        private var movedURL: URL?
        private var storedError: Error?
        private var lastReportUptime: TimeInterval = 0

        init(
            maxBytes: Int64,
            destination: URL,
            continuation: CheckedContinuation<(URL, URLResponse), Error>,
            onProgress: @escaping @MainActor (InstallProgress) -> Void
        ) {
            self.maxBytes = maxBytes
            self.destination = destination
            self.continuation = continuation
            self.onProgress = onProgress
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            if totalBytesWritten > maxBytes {
                storedError = InstallError.download
                downloadTask.cancel()
                return
            }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : maxBytes
            let now = ProcessInfo.processInfo.systemUptime
            let done = totalBytesWritten >= expected
            if done || lastReportUptime == 0 || now - lastReportUptime >= 0.08 {
                lastReportUptime = now
                let progress = InstallProgress.downloading(
                    receivedBytes: totalBytesWritten,
                    expectedBytes: expected
                )
                let callback = onProgress
                Task { @MainActor in callback(progress) }
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                movedURL = destination
            } catch {
                storedError = error
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            guard let continuation else { return }
            self.continuation = nil
            if let storedError {
                try? FileManager.default.removeItem(at: destination)
                continuation.resume(throwing: storedError)
            } else if let error {
                try? FileManager.default.removeItem(at: destination)
                continuation.resume(throwing: error)
            } else if let movedURL, let response = task.response {
                continuation.resume(returning: (movedURL, response))
            } else {
                try? FileManager.default.removeItem(at: destination)
                continuation.resume(throwing: InstallError.download)
            }
        }
    }

    private static func downloadImage(
        from url: URL,
        expectedSize: Int,
        onProgress: @escaping @MainActor (InstallProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        let destination = FileManager.default.temporaryDirectory
            .appending(path: "dingtick-update-\(UUID().uuidString).dmg")
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.dingtick.update-download"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let request = URLRequest(url: url, timeoutInterval: 30)
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadDelegate(
                maxBytes: Int64(expectedSize),
                destination: destination,
                continuation: continuation,
                onProgress: onProgress
            )
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
            let task = session.downloadTask(with: request)
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    @concurrent
    private static func prepare(
        _ installer: Installer,
        version: String,
        app: URL,
        onProgress: @escaping @MainActor (InstallProgress) -> Void
    ) async throws -> URL {
        let files = FileManager.default
        guard let (image, response) = try? await downloadImage(
            from: installer.url,
            expectedSize: installer.size,
            onProgress: onProgress
        ) else { throw InstallError.download }
        defer { try? files.removeItem(at: image) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https",
              try image.resourceValues(forKeys: [.fileSizeKey]).fileSize == installer.size
        else { throw InstallError.download }
        await onProgress(.verifying)
        let hash = SHA256.hash(data: try Data(contentsOf: image, options: .mappedIfSafe))
        guard "sha256:" + hash.map({ String(format: "%02x", $0) }).joined() == installer.digest
        else { throw InstallError.verification }

        // Stage on the application volume so the final exchange is atomic.
        let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: app, create: true)
        let staged = directory.appending(path: "DingTick.app")
        let mount = files.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            try files.createDirectory(at: mount, withIntermediateDirectories: false)
            defer { _ = rmdir(mount.path) }
            try run("/usr/bin/hdiutil", ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
                                         "-mountpoint", mount.path, image.path])
            defer { try? run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path]) }
            let source = mount.appending(path: "DingTick.app")
            guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
            else { throw InstallError.verification }
            try run("/usr/bin/ditto", [source.path, staged.path])
            let requirement = #"anchor apple generic and identifier "com.dingtick.macos" and certificate leaf[subject.OU] = "28KD37WDEK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, staged.path])
            try run("/usr/sbin/spctl", ["--assess", "--type", "execute", staged.path])
            guard let bundle = Bundle(url: staged),
                  bundle.executableArchitectures?.contains(NSNumber(value: cpu)) == true,
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
                  hasHelper(staged) == installer.bundled else { throw InstallError.verification }
            return staged
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw InstallError.verification }
    }

    private static func versionComponents(_ version: String) -> [Int]? {
        guard version.wholeMatch(of: /v?[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return nil }
        let numbers = version.drop(while: { $0 == "v" }).split(separator: ".").compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }
}
