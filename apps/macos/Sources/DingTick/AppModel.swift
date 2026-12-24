import AppKit
import Observation
import ServiceManagement
import UserNotifications
import DingTickCore

@Observable
final class AppModel {
    let database: RecordsDatabase
    let overtimeService: OvertimeService
    let approvalService = ApprovalService()
    private(set) var databaseIssue: String?
    var approveOvertimeWindowClose: (() -> Bool)?
    var overtimeSubmitting = false
    var installingUpdate = false
    var updaterReadyToRelaunch = false
    private static let accountKey = "boundAccount"
    private static let daysKey = "attendanceDays"
    private static let pendingDaysKey = "pendingAttendanceDays"
    private static let skinKey = "selectedSkin"
    private static let startReminderLeadMinutesKey = "startReminderLeadMinutes"
    private static let weekStartDayKey = "weekStartDay"
    private static let overtimeTemplatesKey = "selectedOvertimeProcessCodes"
    private static let legacySuiteName = "com.workterminal.macos"
    private static let legacyMigrationKey = "migratedFromWorkTerminal"
    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()

    private(set) var account: Account?
    private(set) var snapshot: Snapshot?
    private(set) var accounts: [Account]?
    private(set) var showPopoverAccountPicker = false
    private(set) var now: Date
    private(set) var todayStart: Date
    private(set) var syncing = false
    private(set) var connecting = false
    private(set) var issue: DingTalkError?
    private(set) var connectionMessage: String?
    private(set) var punchIssue: DingTalkError?
    private(set) var breakIssue: DingTalkError?
    private(set) var notifications: UNAuthorizationStatus = .notDetermined
    private(set) var notificationMessage: String?
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    private(set) var loginMessage: String?
    private(set) var skin: AppSkin
    private(set) var startReminderLeadMinutes: Int
    private(set) var weekStartDay: WeekStartDay
    private(set) var cacheRevision = 0
    private(set) var overtimeCacheRevision = 0

    private var lastAttempt: Date?
    private var lastPunchAttempt: Date?
    private var lastSchedulePrefetch: Date?
    private var lastPermissionCheck = Date.distantPast
    private var retryNotificationAfter = Date.distantPast
    private(set) var syncHealth = SyncHealth()
    private var recheckQueued = false
    private var syncAgain = false
    private var generation = 0
    private var lastBreakAttempt: Date?
    private var breakRequest = 0
    private var startCheck = StartCheckState()
    private var systemInactive = false

    init() {
        let directory = URL.applicationSupportDirectory.appending(path: "com.dingtick.macos")
        let database = RecordsDatabase(url: directory.appending(path: "records.sqlite3"))
        self.database = database
        overtimeService = OvertimeService(ledgerURL: directory.appending(path: "overtime-submissions.json"),
                                          database: database)
        let initialNow = Date()
        now = initialNow
        todayStart = WorkClock.calendar.startOfDay(for: initialNow)
        Self.migrateLegacyDefaultsIfNeeded(into: defaults)
        skin = AppSkin.resolve(defaults.string(forKey: Self.skinKey))
        weekStartDay = WeekStartDay.resolve(defaults.string(forKey: Self.weekStartDayKey))
        if defaults.object(forKey: Self.startReminderLeadMinutesKey) != nil {
            startReminderLeadMinutes = Snapshot.clampedStartReminderLeadMinutes(
                defaults.integer(forKey: Self.startReminderLeadMinutesKey)
            )
        } else {
            startReminderLeadMinutes = Snapshot.defaultStartReminderLeadMinutes
        }
        if let data = defaults.data(forKey: Self.accountKey) {
            account = try? JSONDecoder().decode(Account.self, from: data)
        }
        do {
            try database.save(savedDays(Self.daysKey), importing: true)
        } catch { databaseIssue = "旧考勤记录导入失败，已保留本地缓存。" }
        if defaults.data(forKey: Self.pendingDaysKey) != nil { persist([]) }
        loadDay()
    }

    private static func migrateLegacyDefaultsIfNeeded(into defaults: UserDefaults) {
        guard !defaults.bool(forKey: Self.legacyMigrationKey) else { return }
        if let legacy = UserDefaults(suiteName: Self.legacySuiteName) {
            for key in [Self.accountKey, Self.daysKey, Self.skinKey, Self.startReminderLeadMinutesKey]
            where defaults.object(forKey: key) == nil {
                if let value = legacy.object(forKey: key) {
                    defaults.set(value, forKey: key)
                }
            }
        }
        defaults.set(true, forKey: Self.legacyMigrationKey)
    }

    var timer: AttendanceTimer { AttendanceTimer(snapshot: snapshot, now: now) }
    var overlay: AttendanceOverlay? {
        snapshot?.overlay(
            at: now,
            startAlertActive: startCheck.isAlertActive || (startCheck.isCheckPending && canRemindOffline),
            leadMinutes: startReminderLeadMinutes
        )
    }

    var needsReconnect: Bool {
        issue == .authentication || punchIssue == .authentication || breakIssue == .authentication
    }

    var canRemindOffline: Bool {
        snapshot?.canRemindOffline(at: now, scheduleError: issue, punchError: punchIssue) == true
    }

    var canSetManualEnd: Bool {
        guard let snapshot, snapshot.day == WorkClock.day(now), let target = snapshot.target else { return false }
        return target.source != .dingtalk
    }

    var notificationsAllowed: Bool {
        notifications == .authorized || notifications == .provisional
    }

    var startsAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func start() {
        refreshSystemSettings()
        if account == nil && DingTalk.findExecutable() == nil { issue = .missingCLI }
        systemInactive = false
        if account != nil { startCheck.requestCheck() }
        refresh()
    }

    func tick() {
        let crossedDay = updateClock()
        if now.timeIntervalSince(lastPermissionCheck) >= 30 { refreshSystemSettings() }
        if crossedDay { refresh() }
        guard account != nil, !connecting else { return }
        if !needsReconnect, issue != .missingCLI, punchIssue != .missingCLI {
            // A retry already in flight must not delay an offline window entry.
            if !systemInactive, !syncing || canRemindOffline,
               startCheck.shouldRequestWindowEntryCheck(
                   snapshot: snapshot,
                   now: now,
                   leadMinutes: startReminderLeadMinutes
               )
            {
                startCheck.requestWindowEntryCheck(leadMinutes: startReminderLeadMinutes)
                if !syncing { refresh() }
                return
            }
            if syncing {
                sendDueNotifications()
                return
            }
            if startCheck.needsQuickRetry(at: now) {
                refresh()
                return
            }
            if let interval = retryInterval, now.timeIntervalSince(lastAttempt ?? .distantPast) >= interval {
                refresh()
                return
            }
            let punchInterval = max(15, syncHealth.retryDelay ?? 0)
            if overlay != nil, now.timeIntervalSince(lastPunchAttempt ?? .distantPast) >= punchInterval {
                refresh(punchesOnly: true)
                return
            }
        }
        sendDueNotifications()
    }

    func wake() {
        _ = updateClock()
        refreshSystemSettings()
        systemInactive = false
        if account != nil { startCheck.requestCheck() }
        refresh()
    }

    func clearStartAlert() {
        systemInactive = true
        startCheck.clearAlert()
    }

    private var retryInterval: TimeInterval? {
        if let delay = syncHealth.retryDelay { return delay }
        if issue != nil || (punchIssue != nil && snapshot?.schedule != .rest) { return 300 }
        return snapshot?.pollingInterval(at: now)
    }

    func refresh(recheckBreaks: Bool = false, punchesOnly: Bool = false) {
        _ = updateClock()
        guard let account, !connecting else { return }
        if syncing {
            syncAgain = true
            recheckQueued = recheckQueued || recheckBreaks
            return
        }
        guard let day = snapshot?.day else { return }
        syncing = true
        startCheck.markSyncStarted()
        if !punchesOnly { lastAttempt = now }
        lastPunchAttempt = now
        let generation = generation
        Task {
            let cli = DingTalk()
            async let schedule: Result<Schedule, DingTalkError>? = punchesOnly
                ? nil : capture { try await cli.schedule(for: account, day: day) }
            async let punches: Void = refreshPunches(using: cli, account: account, day: day, generation: generation)
            let (result, _) = await (schedule, punches)
            guard self.generation == generation else { return }
            _ = updateClock()
            syncing = false
            let requestedAgain = syncAgain
            let forceBreaks = recheckQueued || recheckBreaks
            recheckQueued = false
            syncAgain = false
            guard var current = snapshot, current.day == day else {
                refresh(recheckBreaks: forceBreaks)
                return
            }

            if let result { issue = result.failure }
            if case let .success(value)? = result {
                let previousClass = current.shift?.classID
                current.schedule = value
                if value == .rest { current.manualEnd = nil }
                if current.shift?.classID != previousClass {
                    current.breakPeriods = nil
                    current.breaksCheckedAt = nil
                    resetBreakSync()
                }
                current.scheduleCheckedAt = now
                snapshot = current
                persist(current)
                if !requestedAgain {
                    prefetchSchedules(using: cli, account: account)
                    refreshBreaks(using: cli, account: account, snapshot: current, force: recheckBreaks)
                }
            }
            if !punchesOnly { lastAttempt = now }
            lastPunchAttempt = now
            syncHealth.record(schedule: current.schedule, scheduleError: issue,
                              punchError: punchIssue, punchesOnly: punchesOnly)
            if requestedAgain {
                refresh(recheckBreaks: forceBreaks)
            } else {
                startCheck.handleSyncResult(
                    snapshot: snapshot,
                    now: now,
                    leadMinutes: startReminderLeadMinutes,
                    scheduleError: issue,
                    punchError: punchIssue,
                    punchesOnly: punchesOnly
                )
                sendDueNotifications()
            }
        }
    }

    private func refreshPunches(using cli: DingTalk, account: Account, day: String, generation: Int) async {
        let result = await capture { try await cli.punches(for: account, day: day) }
        guard self.generation == generation else { return }
        _ = updateClock()
        guard var current = snapshot, current.day == day else { return }

        punchIssue = result.failure
        if case let .success(value) = result {
            // Keep known punches when a later query temporarily omits them.
            current.punches.merge(value) { _, latest in latest }
            current.punchesCheckedAt = now
            snapshot = current
            persist(current)
        }
    }

    private func prefetchSchedules(using cli: DingTalk, account: Account) {
        if let lastSchedulePrefetch, now.timeIntervalSince(lastSchedulePrefetch) < 3600 { return }
        let checkedAt = now
        let generation = generation
        lastSchedulePrefetch = checkedAt
        Task {
            guard let upcoming = try? await cli.upcomingSchedules(for: account, after: checkedAt),
                  !upcoming.isEmpty, self.generation == generation,
                  WorkClock.day(Date()) == WorkClock.day(checkedAt) else { return }
            persist(upcoming)
        }
    }

    private func refreshBreaks(using cli: DingTalk, account: Account, snapshot current: Snapshot, force: Bool) {
        guard let shift = current.shift, let classID = shift.classID else { return }
        if !force {
            if let checkedAt = current.breaksCheckedAt, now.timeIntervalSince(checkedAt) < 3600 { return }
            if let lastBreakAttempt, now.timeIntervalSince(lastBreakAttempt) < 300 { return }
        }
        lastBreakAttempt = now
        breakIssue = nil
        breakRequest += 1
        let request = breakRequest
        let day = current.day
        Task {
            let result = await capture { try await cli.breaks(for: account, classID: classID, day: day) }
            guard breakRequest == request, WorkClock.day(Date()) == day,
                  var latest = snapshot, latest.day == day, latest.accountID == account.id,
                  latest.shift?.classID == classID else { return }
            breakIssue = result.failure
            if case let .success(periods) = result, let shift = latest.shift {
                latest.breakPeriods = periods.filter { $0.start >= shift.start && $0.end <= shift.end }
                latest.breaksCheckedAt = Date()
                snapshot = latest
                persist(latest)
            }
        }
    }

    private func resetBreakSync() {
        breakRequest += 1
        lastBreakAttempt = nil
        breakIssue = nil
    }

    func discoverAccounts(signIn: Bool, forPopover: Bool = false) {
        guard !connecting, !(signIn && syncing) else { return }
        if signIn { accounts = nil }
        showPopoverAccountPicker = forPopover
        connectionMessage = nil
        connecting = true
        Task {
            defer { connecting = false }
            do {
                let cli = DingTalk()
                if signIn { try await cli.login() }
                let available = try await cli.accounts()
                accounts = available
                if available.isEmpty {
                    showPopoverAccountPicker = false
                    connectionMessage = "请先在浏览器完成钉钉扫码和组织授权。"
                } else if signIn, let current = self.account, needsReconnect,
                          available.contains(where: { $0.id == current.id }) {
                    bind(current, clearDiscovered: forPopover)
                }
            } catch {
                showPopoverAccountPicker = false
                connectionMessage = (error as? DingTalkError)?.message ?? DingTalkError.commandFailed.message
            }
        }
    }

    func bind(_ account: Account, clearDiscovered: Bool = true) {
        showPopoverAccountPicker = false
        if self.account == account && !needsReconnect {
            if clearDiscovered { accounts = nil }
            return
        }
        generation += 1
        self.account = account
        defaults.set(try? JSONEncoder().encode(account), forKey: Self.accountKey)
        if clearDiscovered { accounts = nil }
        connectionMessage = nil
        issue = nil
        punchIssue = nil
        breakIssue = nil
        syncing = false
        syncAgain = false
        recheckQueued = false
        loadDay()
        startCheck.requestCheck()
        refresh(recheckBreaks: true)
        if notifications == .notDetermined { requestNotifications() }
    }

    func hideAccounts() {
        accounts = nil
        showPopoverAccountPicker = false
        connectionMessage = nil
    }

    func confirmEnd(_ input: String) -> Bool {
        _ = updateClock()
        guard canSetManualEnd, var current = snapshot, let shift = current.shift,
              let normalized = WorkClock.normalizeManualTime(input),
              let date = WorkClock.date(normalized, on: current.day),
              date > shift.start else { return false }
        current.manualEnd = date
        snapshot = current
        persist(current)
        sendDueNotifications()
        return true
    }

    func clearManualEnd() {
        guard var current = snapshot, current.day == WorkClock.day(Date()) else { return }
        current.manualEnd = nil
        snapshot = current
        persist(current)
    }

    func dismissOverlay() {
        _ = updateClock()
        switch overlay {
        case .start(canDismiss: true):
            startCheck.dismissAlert(leadMinutes: startReminderLeadMinutes)
        case .end:
            guard var current = snapshot, current.dismissOverlay(at: now) else { return }
            snapshot = current
            persist(current)
        default:
            break
        }
    }

    func refreshSystemSettings() {
        lastPermissionCheck = Date()
        loginStatus = SMAppService.mainApp.status
        Task { notifications = await center.notificationSettings().authorizationStatus }
    }

    func requestNotifications() {
        if notifications == .denied {
            openSettings("com.apple.Notifications-Settings.extension")
            return
        }
        Task {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                notificationMessage = nil
            } catch {
                notificationMessage = "无法请求通知权限，请在系统设置中检查。"
            }
            refreshSystemSettings()
        }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginMessage = nil
        } catch {
            loginMessage = "无法更新登录项，请从应用程序文件夹打开叮刻后重试。"
        }
        loginStatus = SMAppService.mainApp.status
    }

    func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    func setSkin(_ newSkin: AppSkin) {
        guard skin != newSkin else { return }
        skin = newSkin
        defaults.set(newSkin.rawValue, forKey: Self.skinKey)
    }

    func setWeekStartDay(_ newDay: WeekStartDay) {
        guard weekStartDay != newDay else { return }
        weekStartDay = newDay
        defaults.set(newDay.rawValue, forKey: Self.weekStartDayKey)
    }

    func cacheSummary() -> RecordsDatabase.CacheSummary? {
        guard let account else { return nil }
        let today = WorkClock.day(now)
        let dbSummary = try? database.cacheSummary(accountID: account.id, beforeDay: today)
        let fallbackDays = Set(
            (savedDays(Self.daysKey) + savedDays(Self.pendingDaysKey))
                .filter { $0.accountID == account.id && $0.day < today }
                .map(\.day)
        )
        if let dbSummary {
            return RecordsDatabase.CacheSummary(
                statisticsDays: max(dbSummary.statisticsDays, fallbackDays.count),
                overtimeRecords: dbSummary.overtimeRecords,
                hasOvertimePreview: dbSummary.hasOvertimePreview
            )
        }
        return RecordsDatabase.CacheSummary(
            statisticsDays: fallbackDays.count,
            overtimeRecords: 0,
            hasOvertimePreview: false
        )
    }

    @discardableResult
    func clearStatisticsCache() throws -> Int {
        guard let account, !overtimeSubmitting, !installingUpdate else { return 0 }
        let today = WorkClock.day(now)
        let removed = try database.clearStatisticsCache(accountID: account.id, beforeDay: today)
        for key in [Self.daysKey, Self.pendingDaysKey] {
            let stored = savedDays(key)
            let kept = stored.filter { !($0.accountID == account.id && $0.day < today) }
            if kept.count != stored.count {
                if kept.isEmpty {
                    defaults.removeObject(forKey: key)
                } else if let data = try? JSONEncoder().encode(kept) {
                    defaults.set(data, forKey: key)
                }
            }
        }
        cacheRevision += 1
        return removed
    }

    @discardableResult
    func clearOvertimeCache() throws -> Int {
        guard let account, !overtimeSubmitting, !installingUpdate else { return 0 }
        let removed = try database.clearOvertimeCache(accountID: account.id)
        overtimeCacheRevision += 1
        return removed
    }

    func selectedOvertimeProcessCode(for accountID: String) -> String? {
        let map = defaults.dictionary(forKey: Self.overtimeTemplatesKey) as? [String: String]
        return map?[accountID]
    }

    func setSelectedOvertimeProcessCode(_ processCode: String?, for accountID: String) {
        var map = (defaults.dictionary(forKey: Self.overtimeTemplatesKey) as? [String: String]) ?? [:]
        if let processCode, !processCode.isEmpty {
            map[accountID] = processCode
        } else {
            map.removeValue(forKey: accountID)
        }
        defaults.set(map, forKey: Self.overtimeTemplatesKey)
    }

    func setStartReminderLeadMinutes(_ minutes: Int) {
        let clamped = Snapshot.clampedStartReminderLeadMinutes(minutes)
        guard startReminderLeadMinutes != clamped else { return }
        startReminderLeadMinutes = clamped
        defaults.set(clamped, forKey: Self.startReminderLeadMinutesKey)
        _ = updateClock()
        startCheck.handleLeadMinutesChanged(snapshot: snapshot, now: now, leadMinutes: clamped)
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    @discardableResult
    private func updateClock() -> Bool {
        now = Date()
        let startOfDay = WorkClock.calendar.startOfDay(for: now)
        if startOfDay != todayStart {
            todayStart = startOfDay
        }
        guard let snapshot, snapshot.day != WorkClock.day(now) else { return false }
        loadDay()
        return true
    }

    private func loadDay() {
        syncHealth = SyncHealth()
        issue = nil
        punchIssue = nil
        resetBreakSync()
        startCheck.reset()
        lastAttempt = nil
        lastPunchAttempt = nil
        lastSchedulePrefetch = nil
        retryNotificationAfter = .distantPast
        guard let account else { snapshot = nil; return }
        let today = WorkClock.day(now)
        snapshot = records(accountID: account.id, from: today, through: today).first
            ?? Snapshot(accountID: account.id, day: today)
    }

    func statisticsCache(for weeks: [[String]]) -> [String: Snapshot] {
        guard let account, let first = weeks.first?.first, let last = weeks.last?.last else { return [:] }
        var days: [String: Snapshot] = [:]
        for item in records(accountID: account.id, from: first, through: last) { days[item.day] = item }
        if let snapshot, snapshot.accountID == account.id, (first...last).contains(snapshot.day) {
            days[snapshot.day] = snapshot
        }
        return days
    }

    private func savedDays(_ key: String) -> [Snapshot] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Snapshot].self, from: data)) ?? []
    }

    private func records(accountID: String, from first: String, through last: String) -> [Snapshot] {
        var days: [Snapshot]
        do { days = try database.snapshots(accountID: accountID, from: first, through: last) }
        catch {
            databaseIssue = "本地考勤数据库读取失败，暂时使用备用缓存。"
            days = savedDays(Self.daysKey).filter { $0.accountID == accountID && $0.day >= first && $0.day <= last }
        }
        for pending in savedDays(Self.pendingDaysKey)
        where pending.accountID == accountID && (first...last).contains(pending.day) {
            days.removeAll { $0.day == pending.day }
            days.append(pending)
        }
        return days
    }

    func storeStatistics(_ week: [Snapshot]) -> [StatisticsDay] {
        guard let account, week.allSatisfy({ $0.accountID == account.id }) else { return [] }
        let today = WorkClock.day(now)
        var updates = week
        // A live poll, manual edit or dismissal may have completed during the week request.
        if var live = snapshot, let i = updates.firstIndex(where: { $0.day == live.day }) {
            let fetched = updates[i]
            let newer = (fetched.punchesCheckedAt ?? .distantPast) > (live.punchesCheckedAt ?? .distantPast)
            live.punches.merge(fetched.punches) { current, latest in newer ? latest : current }
            if newer { live.punchesCheckedAt = fetched.punchesCheckedAt }
            live.statisticsFlags = fetched.statisticsFlags
            live.statisticsPlannedEnd = fetched.statisticsPlannedEnd
            snapshot = live
            updates[i] = live
        }
        persist(updates)
        return updates.map { .fromHistory($0, today: today, cached: false) }
    }

    private func persist(_ current: Snapshot) {
        persist([current])
    }

    private func persist(_ updates: [Snapshot]) {
        // Failed writes must replace an existing row on recovery. Legacy imports only fill gaps.
        let pending = savedDays(Self.pendingDaysKey)
        var days = pending.filter { saved in
            !updates.contains { $0.accountID == saved.accountID && $0.day == saved.day }
        }
        days.append(contentsOf: updates)
        do {
            try database.save(days)
            if !pending.isEmpty { defaults.removeObject(forKey: Self.pendingDaysKey) }
            databaseIssue = nil
            return
        } catch { databaseIssue = "无法写入本地考勤数据库，暂存后将重试。" }
        if let data = try? JSONEncoder().encode(days) {
            defaults.set(data, forKey: Self.pendingDaysKey)
        }
    }

    private func sendDueNotifications() {
        guard notificationsAllowed, !needsReconnect, !syncing || canRemindOffline, !connecting,
              now >= retryNotificationAfter, var current = snapshot else { return }
        let due = current.dueReminders(at: now).filter(\.reference)
        guard !due.isEmpty else { return }
        current.sent.formUnion(due.map(\.punch))
        snapshot = current
        persist(current)

        for reminder in due {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let id = "attendance.\(current.accountID).\(current.day).\(reminder.punch.rawValue)"
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            let accountID = current.accountID
            let day = current.day
            Task {
                do {
                    try await center.add(request)
                    notificationMessage = nil
                } catch {
                    notificationMessage = "打卡通知发送失败，应用会在提醒时段内重试。"
                    retryNotificationAfter = Date().addingTimeInterval(30)
                    guard var previous = records(accountID: accountID, from: day, through: day).first
                    else { return }
                    previous.sent.remove(reminder.punch)
                    persist(previous)
                    if snapshot?.accountID == accountID, snapshot?.day == day { snapshot = previous }
                }
            }
        }
    }
}

private func capture<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async -> Result<Value, DingTalkError> {
    do { return .success(try await operation()) }
    catch { return .failure((error as? DingTalkError) ?? .commandFailed) }
}

private extension Result where Failure == DingTalkError {
    var failure: DingTalkError? {
        if case let .failure(error) = self { return error }
        return nil
    }
}
