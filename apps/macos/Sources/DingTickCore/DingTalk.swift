import Darwin
import Foundation

public enum DingTalkError: Error, Equatable, Sendable {
    case missingCLI
    case authentication
    case offline
    case denied
    case timeout
    case unexpectedResponse
    case commandFailed

    public var message: String {
        switch self {
        case .missingCLI: "找不到钉钉 CLI"
        case .authentication: "钉钉登录已失效"
        case .offline: "网络不可用"
        case .denied: "组织未授予此考勤接口的访问权限"
        case .timeout: "连接钉钉超时"
        case .unexpectedResponse: "钉钉返回的数据格式无法识别"
        case .commandFailed: "钉钉查询失败"
        }
    }
}

public protocol DingTalkCommandRunner: Sendable {
    func runCommand(_ arguments: [String], timeout: Int) async throws -> Data
}

public struct DingTalk: DingTalkCommandRunner, Sendable {
    public let executable: URL?

    public init(executable: URL? = Self.findExecutable()) {
        self.executable = executable
    }

    public static func findExecutable() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let search = [
            "/opt/homebrew/bin", "/usr/local/bin", home.appending(path: ".local/bin").path,
            home.appending(path: ".dws/bin").path, home.appending(path: "bin").path,
        ] + (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = [environment["DINGTICK_DWS"], environment["WORKTERMINAL_DWS"]].compactMap { $0 }
            + search.filter { $0.hasPrefix("/") }.map { $0 + "/dws" }
            + [bundledExecutable.path]
        return candidates
            .first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public func login() async throws {
        _ = try await run(["auth", "login"], timeout: 300)
    }

    public func accounts() async throws -> [Account] {
        try Response.accounts(await run(["profile", "list", "--format", "json"]))
    }

    public func schedule(for account: Account, day: String) async throws -> Schedule {
        let data = try await read(
            ["schedule", "get", "--users", account.userID, "--start", day, "--end", day], account: account
        )
        return try Response.schedule(data, userID: account.userID, day: day)
    }

    public func upcomingSchedules(for account: Account, after now: Date) async throws -> [Snapshot] {
        let days = (1...7).map { WorkClock.day(now.addingTimeInterval(Double($0) * 86_400)) }
        guard let first = days.first, let last = days.last else { return [] }
        let data = try await read(
            ["schedule", "get", "--users", account.userID, "--start", first, "--end", last], account: account
        )
        return try Response.upcomingSchedules(data, account: account, days: days, checkedAt: now)
    }

    public func punches(for account: Account, day: String) async throws -> [Punch: Date] {
        let data = try await read(
            ["+check-result", "--users", account.userID, "--start", day, "--end", day], account: account
        )
        return try Response.punches(data, userID: account.userID, day: day)
    }

    public func statisticsSnapshots(for account: Account, days: [String], today: String,
                                    cached: [String: Snapshot]) async throws -> [Snapshot] {
        guard let first = days.first, let last = days.last else { return [] }
        let requestedAt = Date()
        let data = try await read(
            ["+check-result", "--users", account.userID, "--start", first, "--end", last], account: account
        )
        return try days.map { day in
            var snapshot = cached[day] ?? Snapshot(accountID: account.id, day: day)
            let result = try Response.punchResult(data, userID: account.userID, day: day, today: today)
            snapshot.punches.merge(result.punches) { _, latest in latest }
            snapshot.punchesCheckedAt = requestedAt
            snapshot.statisticsFlags = result.flags
            snapshot.statisticsPlannedEnd = result.plannedEnd ?? snapshot.statisticsPlannedEnd
            return snapshot
        }
    }

    public func breaks(for account: Account, classID: String, day: String) async throws -> [DateInterval] {
        let data = try await read(["class", "get", "--class-id", classID], account: account)
        return try Response.breaks(data, classID: classID, day: day)
    }

    public func runCommand(_ arguments: [String], timeout: Int = 20) async throws -> Data {
        try await run(arguments, timeout: timeout)
    }

    public func runProfile(_ arguments: [String], account: Account, timeout: Int = 20) async throws -> Data {
        let profile = ["--profile", account.id]
        do {
            return try await run(profile + arguments + ["--format", "json"], timeout: timeout)
        } catch let error as DingTalkError where [.authentication, .commandFailed, .denied].contains(error) {
            if let status = try? await run(profile + ["auth", "status", "--format", "json"]),
               Response.confirmedLogout(status) {
                throw DingTalkError.authentication
            }
            throw error
        }
    }

    private func read(_ arguments: [String], account: Account) async throws -> Data {
        try await runProfile(["attendance"] + arguments, account: account)
    }

    private func run(_ arguments: [String], timeout: Int = 20) async throws -> Data {
        guard let executable else { throw DingTalkError.missingCLI }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try Self.execute(executable, arguments: arguments, timeout: timeout)
                })
            }
        }
    }

    private static func execute(_ executable: URL, arguments: [String], timeout: Int) throws -> Data {
        let executable = try executable.standardizedFileURL == bundledExecutable.standardizedFileURL
            ? prepareBundledExecutable() : executable
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "DingTick-" + UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let output = directory.appending(path: "stdout")
        let diagnostics = directory.appending(path: "stderr")
        guard files.createFile(atPath: output.path, contents: nil),
              files.createFile(atPath: diagnostics.path, contents: nil) else {
            throw DingTalkError.commandFailed
        }
        let stdout = try FileHandle(forWritingTo: output)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: diagnostics)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"
            + (environment["PATH"] ?? "")
        environment["TZ"] = WorkClock.zone.identifier
        process.environment = environment

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            throw DingTalkError.commandFailed
        }
        if finished.wait(timeout: .now() + .seconds(timeout)) == .timedOut {
            if process.isRunning {
                process.terminate()
                if finished.wait(timeout: .now() + .seconds(1)) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            throw DingTalkError.timeout
        }

        let data = try Data(contentsOf: output)
        return try commandOutput(arguments, success: process.terminationStatus == 0, stdout: data,
                                 stderr: Data(contentsOf: diagnostics))
    }

    static func commandOutput(
        _ arguments: [String], success: Bool, stdout: Data, stderr: @autoclosure () throws -> Data
    ) throws -> Data {
        // Creation has its own structured receipt parser, even after a nonzero exit.
        let command = arguments.dropFirst(arguments.first == "--profile" ? 2 : 0)
        if command.starts(with: ["oa", "approval", "create-instance"]) {
            if !success && stdout.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return try stderr() }
            return stdout
        }
        if !success || Response.hasBusinessError(stdout) {
            let errors = (String(decoding: stdout, as: UTF8.self) + " "
                + String(decoding: try stderr(), as: UTF8.self)).lowercased()
            throw classify(errors)
        }
        return stdout
    }

    private static var bundledExecutable: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/dws")
    }

    private static func prepareBundledExecutable() throws -> URL {
        // DWS extracts its runtime beside the executable on first use. Keep it outside the signed app.
        guard let resource = Bundle.main.url(forResource: "RuntimeID", withExtension: "txt", subdirectory: "DingTalk"),
              let content = try? String(contentsOf: resource, encoding: .utf8) else {
            throw DingTalkError.commandFailed
        }
        let runtimeID = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard runtimeID.count == 64, runtimeID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw DingTalkError.commandFailed }

        let files = FileManager.default
        let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "\(Bundle.main.bundleIdentifier ?? "com.dingtick.macos")/DingTalk/").appending(path: runtimeID)
        try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let installed = cache.appending(path: "dws")
        guard !files.isExecutableFile(atPath: installed.path) else { return installed }
        let staging = cache.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: bundledExecutable, to: staging)
        do {
            try files.moveItem(at: staging, to: installed)
        } catch {
            guard files.isExecutableFile(atPath: installed.path) else { throw error }
        }
        return installed
    }

    private static func classify(_ error: String) -> DingTalkError {
        if error.contains("not found") && (error.contains("organization") || error.contains("profile")) {
            return .authentication
        }
        if ["not logged in", "please run dws auth login", "login_required", "unauthenticated", "invalid_grant",
            "refresh token expired", "未登录", "请重新登录", "登录已过期"].contains(where: error.contains) {
            return .authentication
        }
        if ["no such host", "network is unreachable", "not connected to the internet", "connection refused",
            "connection reset", "dial tcp", "network_error", "network is down", "no route to host",
            "unreachable network", "temporary failure in name resolution", "network connection was lost",
            "网络不可用", "网络连接失败", "无网络连接"].contains(where: error.contains) {
            return .offline
        }
        if ["timeout", "timed out", "deadline exceeded", "超时"].contains(where: error.contains) { return .timeout }
        if ["permission denied", "forbidden", "accessdenied", "permission_denied", "无权限"].contains(where: error.contains) {
            return .denied
        }
        return .commandFailed
    }
}
