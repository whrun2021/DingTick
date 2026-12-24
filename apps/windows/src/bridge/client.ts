import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { AppStateDto, CacheSummaryDto, SkinId, WeekStartDay } from "../types/attendance";
import type { ApprovalDetail, ApprovalListQuery, ApprovalPage } from "../types/approvals";
import type {
  OvertimeContextDto,
  CachedOvertimeDto,
  OvertimeDraft,
  OvertimeForecast,
  OvertimeFormSchema,
  OvertimeSubmissionConfirmation,
  OvertimeSubmitOutcome,
  OvertimeHistory,
  AppliedOvertimeRecord,
} from "../types/overtime";
import { buildMockState, normalizeManualTime, type MockScenario } from "./mockBridge";

export const isTauriRuntime = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

export interface BridgeClient {
  getState: () => Promise<AppStateDto>;
  subscribe: (onState: (state: AppStateDto) => void) => Promise<() => void>;
  refreshAttendance: (recheckBreaks?: boolean) => Promise<AppStateDto>;
  discoverAccounts: (signIn: boolean) => Promise<AppStateDto>;
  bindAccount: (accountId: string, keepDiscovered?: boolean) => Promise<AppStateDto>;
  hideAccounts: () => Promise<AppStateDto>;
  setSkin: (skin: SkinId) => Promise<AppStateDto>;
  setWeekStartDay: (weekStartDay: WeekStartDay) => Promise<AppStateDto>;
  getCacheSummary: () => Promise<CacheSummaryDto | null>;
  clearStatisticsCache: () => Promise<{ removed: number; state: AppStateDto }>;
  clearOvertimeCache: () => Promise<{ removed: number; state: AppStateDto }>;
  setStartReminderLeadMinutes: (minutes: number) => Promise<AppStateDto>;
  confirmManualEnd: (hhmm: string) => Promise<{ accepted: boolean; state: AppStateDto }>;
  clearManualEnd: () => Promise<AppStateDto>;
  dismissOverlay: () => Promise<AppStateDto>;
  setAutostart: (enabled: boolean) => Promise<AppStateDto>;
  togglePanel: () => Promise<void>;
  togglePill: () => Promise<AppStateDto>;
  quitApp: () => Promise<void>;
}

class MockClient implements BridgeClient {
  private scenario: MockScenario = "beforeEnd";
  private skin: SkinId = "default";
  private tick = 0;
  private manualEnd: string | null = null;
  private autostart = false;
  private pillVisible = true;
  private startReminderLeadMinutes = 60;
  private weekStartDay: WeekStartDay = "monday";
  private cacheRevision = 0;
  private overtimeCacheRevision = 0;
  private mockStatsDays = 12;
  private mockOvertimeRecords = 3;
  private mockHasOvertimePreview = true;
  private mockAccountId = "corp:me";
  private discoveredAccounts: AppStateDto["discoveredAccounts"] = null;
  private listeners = new Set<(state: AppStateDto) => void>();
  private timerId: number | null = null;

  setScenario(next: MockScenario) {
    this.scenario = next;
    this.tick = 0;
    this.emit();
  }

  getScenario(): MockScenario {
    return this.scenario;
  }

  private current(): AppStateDto {
    const base = buildMockState(
      this.scenario,
      this.skin,
      this.tick,
      this.manualEnd,
      this.autostart,
      this.pillVisible,
      this.startReminderLeadMinutes,
      this.weekStartDay,
      this.cacheRevision,
      this.overtimeCacheRevision
    );
    if (base.account && this.mockAccountId === "corp2:me") {
      return {
        ...base,
        discoveredAccounts: this.discoveredAccounts,
        account: {
          id: "corp2:me",
          userId: "me",
          organization: "叮刻研发中心",
          name: "测试同学",
          label: "叮刻研发中心 · 测试同学",
        },
      };
    }
    return {
      ...base,
      discoveredAccounts: this.discoveredAccounts,
    };
  }

  private emit() {
    const state = this.current();
    for (const listener of this.listeners) listener(state);
  }

  async getState() {
    return this.current();
  }

  async subscribe(onState: (state: AppStateDto) => void) {
    this.listeners.add(onState);
    if (this.timerId === null) {
      this.timerId = window.setInterval(() => {
        this.tick += 1;
        this.emit();
      }, 1000);
    }
    return () => {
      this.listeners.delete(onState);
      if (this.listeners.size === 0 && this.timerId !== null) {
        window.clearInterval(this.timerId);
        this.timerId = null;
      }
    };
  }

  async refreshAttendance() {
    this.emit();
    return this.current();
  }

  async discoverAccounts() {
    this.discoveredAccounts = [
      {
        id: "corp:me",
        userId: "me",
        organization: "叮刻示例团队",
        name: "测试同学",
        label: "叮刻示例团队 · 测试同学",
      },
      {
        id: "corp2:me",
        userId: "me",
        organization: "叮刻研发中心",
        name: "测试同学",
        label: "叮刻研发中心 · 测试同学",
      },
    ];
    this.emit();
    return this.current();
  }

  async bindAccount(accountId: string, keepDiscovered = false) {
    this.mockAccountId = accountId;
    if (!keepDiscovered) this.discoveredAccounts = null;
    this.scenario = "beforeEnd";
    this.emit();
    return this.current();
  }

  async hideAccounts() {
    this.discoveredAccounts = null;
    this.emit();
    return this.current();
  }

  async setSkin(skin: SkinId) {
    this.skin = skin;
    this.emit();
    return this.current();
  }

  async setWeekStartDay(weekStartDay: WeekStartDay) {
    this.weekStartDay = weekStartDay;
    this.emit();
    return this.current();
  }

  async getCacheSummary(): Promise<CacheSummaryDto | null> {
    if (this.scenario === "disconnected") return null;
    return {
      statisticsDays: this.mockStatsDays,
      overtimeRecords: this.mockOvertimeRecords,
      hasOvertimePreview: this.mockHasOvertimePreview,
    };
  }

  async clearStatisticsCache() {
    const removed = this.mockStatsDays;
    this.mockStatsDays = 0;
    this.cacheRevision += 1;
    this.emit();
    return { removed, state: this.current() };
  }

  async clearOvertimeCache() {
    const removed = this.mockOvertimeRecords + (this.mockHasOvertimePreview ? 1 : 0);
    this.mockOvertimeRecords = 0;
    this.mockHasOvertimePreview = false;
    this.overtimeCacheRevision += 1;
    this.emit();
    return { removed, state: this.current() };
  }

  async setStartReminderLeadMinutes(minutes: number) {
    this.startReminderLeadMinutes = Math.min(720, Math.max(0, Math.round(minutes)));
    this.emit();
    return this.current();
  }

  async confirmManualEnd(hhmm: string) {
    const normalized = normalizeManualTime(hhmm);
    if (normalized) {
      this.manualEnd = normalized;
      if (this.scenario === "needsEndConfirmation") {
        this.scenario = "overtime";
      }
      this.emit();
    }
    return { accepted: !!normalized, state: this.current() };
  }

  async clearManualEnd() {
    this.manualEnd = null;
    this.emit();
    return this.current();
  }

  async dismissOverlay() {
    this.emit();
    return this.current();
  }

  async setAutostart(enabled: boolean) {
    this.autostart = enabled;
    this.emit();
    return this.current();
  }

  async togglePanel() {}

  async togglePill() {
    this.pillVisible = !this.pillVisible;
    this.emit();
    return this.current();
  }

  async quitApp() {}
}

export const mockClient = new MockClient();

export const bridge: BridgeClient = isTauriRuntime
  ? {
      getState: () => invoke<AppStateDto>("get_state"),
      subscribe: async (onState) => {
        const unlisten = await listen<AppStateDto>("attendance://state", (event) => {
          onState(event.payload);
        });
        return unlisten;
      },
      refreshAttendance: (recheckBreaks = true) =>
        invoke<AppStateDto>("refresh_attendance", { recheckBreaks }),
      discoverAccounts: (signIn) => invoke<AppStateDto>("discover_accounts", { signIn }),
      bindAccount: (accountId, keepDiscovered = false) =>
        invoke<AppStateDto>("bind_account", { accountId, keepDiscovered }),
      hideAccounts: () => invoke<AppStateDto>("hide_accounts"),
      setSkin: (skin) => invoke<AppStateDto>("set_skin", { skin }),
      setWeekStartDay: (weekStartDay) =>
        invoke<AppStateDto>("set_week_start_day", { weekStartDay }),
      getCacheSummary: () => invoke<CacheSummaryDto | null>("get_cache_summary"),
      clearStatisticsCache: () =>
        invoke<{ removed: number; state: AppStateDto }>("clear_statistics_cache"),
      clearOvertimeCache: () =>
        invoke<{ removed: number; state: AppStateDto }>("clear_overtime_cache"),
      setStartReminderLeadMinutes: (minutes) =>
        invoke<AppStateDto>("set_start_reminder_lead_minutes", { minutes }),
      confirmManualEnd: (hhmm) =>
        invoke<{ accepted: boolean; state: AppStateDto }>("confirm_manual_end", { hhmm }),
      clearManualEnd: () => invoke<AppStateDto>("clear_manual_end"),
      dismissOverlay: () => invoke<AppStateDto>("dismiss_overlay"),
      setAutostart: (enabled) => invoke<AppStateDto>("set_autostart", { enabled }),
      togglePanel: () => invoke<void>("toggle_panel"),
      togglePill: () => invoke<AppStateDto>("toggle_pill"),
      quitApp: () => invoke<void>("quit_app"),
    }
  : mockClient;

// Native previews are display-only and never replace the current AppStateDto.
export function previewOverlay(end: boolean) {
  return invoke<void>("preview_overlay", { end });
}

let workbenchPopup: Window | null = null;

export interface UpdateRuntimeInfo {
  arch: string;
  bundledDws: boolean | null;
  edition: string | null;
  updaterConfigured: boolean;
}

export interface UpdateProgressEvent {
  phase: "checking" | "downloading" | "verifying" | "installing";
  downloadedBytes: number;
  totalBytes: number | null;
}

export async function updateEdition() {
  return isTauriRuntime ? invoke<string | null>("update_edition").catch(() => null) : null;
}

export async function updateRuntimeInfo(): Promise<UpdateRuntimeInfo> {
  if (!isTauriRuntime) {
    return { arch: "x64", bundledDws: null, edition: null, updaterConfigured: false };
  }
  try {
    return await invoke<UpdateRuntimeInfo>("update_runtime_info");
  } catch {
    const edition = await updateEdition();
    return {
      arch: "x64",
      bundledDws: edition === "with-dws" ? true : edition === "without-dws" ? false : null,
      edition,
      updaterConfigured: edition !== null,
    };
  }
}

export async function subscribeUpdateProgress(
  onProgress: (event: UpdateProgressEvent) => void
): Promise<() => void> {
  if (!isTauriRuntime) return () => {};
  try {
    return await listen<UpdateProgressEvent>("updater://progress", (event) => {
      onProgress(event.payload);
    });
  } catch {
    return () => {};
  }
}

export function installUpdate(version: string) {
  return invoke<void>("install_update", { version });
}

export async function openWorkbench(page?: "statistics" | "settings") {
  if (isTauriRuntime) return invoke<void>("open_statistics", { page: page ?? null });
  const targetUrl = page ? `statistics.html#${page}` : "statistics.html";
  if (workbenchPopup && !workbenchPopup.closed) {
    if (page) workbenchPopup.location.hash = `#${page}`;
    workbenchPopup.focus();
    return;
  }
  const popup = window.open(targetUrl, "dingtick-workbench", "width=1288,height=780,resizable=yes");
  if (!popup) throw new Error("窗口被拦截");
  workbenchPopup = popup;
  popup.focus();
}

export async function subscribeWorkbenchNavigate(
  onNavigate: (page: "statistics" | "settings") => void
): Promise<() => void> {
  if (!isTauriRuntime) {
    const onHashChange = () => {
      const hash = window.location.hash.replace(/^#/, "");
      if (hash === "settings" || hash === "statistics") onNavigate(hash);
    };
    window.addEventListener("hashchange", onHashChange);
    return () => window.removeEventListener("hashchange", onHashChange);
  }
  return listen<string>("workbench://navigate", (event) => {
    if (event.payload === "settings" || event.payload === "statistics") {
      onNavigate(event.payload);
    }
  });
}

const previewAccepted: OvertimeHistory["records"] = [];
export async function openExternalUrl(url: string): Promise<void> {
  if (isTauriRuntime) {
    return invoke<void>("open_external_url", { url });
  }
  if (!url.toLowerCase().startsWith("https://") && !url.toLowerCase().startsWith("dingtalk://")) {
    throw new Error("仅允许打开 https:// 或 dingtalk:// 链接");
  }
  const popup = window.open("about:blank", "_blank");
  if (!popup) throw new Error("窗口被拦截");
  popup.opener = null;
  popup.location.replace(url);
}

export async function loadCachedOvertimeContext(
  accountId: string, month: string, processCode?: string
): Promise<CachedOvertimeDto | null> {
  if (!isTauriRuntime) return null;
  return invoke("overtime_cached_context", { accountId, month, processCode });
}

export async function loadOvertimeContext(
  accountId: string,
  month: string,
  processCode?: string
): Promise<OvertimeContextDto> {
  if (isTauriRuntime) {
    return invoke<OvertimeContextDto>("overtime_load_context", { accountId, month, processCode });
  }
  // Browser preview synthetic mock (never uses real accounts)
  const current = month === "2026-12";
  const day1 = month + (current ? "-01" : "-10");
  const day2 = month + (current ? "-07" : "-12");
  return {
    cachedDays: [],
    cachedRecords: [],
    cachedTemplateName: null,
    ledgerAvailable: true,
    restDays: [],
    workDays: [day1, day2, month + "-08"],
    attendanceDays: [{
      day: month + "-08",
      startMs: Date.parse(month + "-08T09:00:00+08:00"),
      endMs: Date.parse(month + "-08T18:25:42+08:00"),
      overtimeStartMs: Date.parse(month + "-08T18:00:00+08:00"),
      status: "已完成",
    }],
    rule: {
      source: "enterprise",
      workDay: {
        enableAfterOffDuty: true,
        startTime: 30,
        skipTimeByFrames: [
          { startTime: "12:00", endTime: "13:00" },
          { startTime: "20:00", endTime: "20:30" },
        ],
        roundType: "floor",
        stepValue: 0.5,
        overtimeRedressBy: "vacation",
      },
      restDay: {
        enableAfterOffDuty: true,
        startTime: 30,
        skipTimeByFrames: [],
        roundType: "floor",
        stepValue: 0.5,
        overtimeRedressBy: "vacation",
      },
      holiday: {
        enableAfterOffDuty: true,
        startTime: 30,
        skipTimeByFrames: [],
        roundType: "floor",
        stepValue: 0.5,
        overtimeRedressBy: "money",
      },
    },
    deptId: "900101",
    templates: [
      {
        processCode: "PROC-DEMO-OT-CLASSIC",
        name: "加班申请单",
        source: "oaSearch",
        submitUrl: null,
      },
    ],
    selectedProcessCode: "PROC-DEMO-OT-CLASSIC",
    schema: {
      processCode: "PROC-DEMO-OT-CLASSIC",
      name: "加班申请单",
      isFullSupport: true,
      degradedReasons: [],
      dateRange: {
        tableLabel: "明细",
        startLabel: "开始时间",
        endLabel: "结束时间",
        format: "yyyy-MM-dd HH:mm",
      },
      selectFields: [
        { id: "s1", label: "是否法定假日", required: true, options: ["否", "是"] },
        { id: "s2", label: "加班核算方式", required: true, options: ["申请调休", "申请加班费"] },
      ],
      reasonField: {
        id: "r1",
        label: "加班原因",
        placeholder: "请填写加班事由",
        required: true,
        isMultiline: true,
      },
      extraTextFields: [
        { id: "t1", label: "多人加班", placeholder: "选填", required: false, isMultiline: false },
      ],
    },
    candidates: [
      {
        day: day2,
        startMs: Date.parse(day2 + "T18:20:00+08:00"),
        endMs: Date.parse(day2 + "T21:10:00+08:00"),
        startText: `${day2} 18:20`,
        endText: `${day2} 21:10`,
        isOvernight: false,
        isLiveOngoing: false,
        breakdown: {
          rawMinutes: 170,
          skippedMinutes: 30,
          effectiveMinutes: 140,
          roundedHours: 2.0,
          meetsThreshold: true,
          deductedFrames: [{ startTime: "20:00", endTime: "20:30" }],
        },
        appliedRecord: null,
      },
      {
        day: month + (current ? "-03" : "-15"),
        startMs: Date.parse(month + (current ? "-03" : "-15") + "T18:10:00+08:00"),
        endMs: Date.parse(month + (current ? "-03" : "-15") + "T20:10:00+08:00"),
        startText: `${month + (current ? "-03" : "-15")} 18:10`,
        endText: `${month + (current ? "-03" : "-15")} 20:10`,
        isOvernight: false,
        isLiveOngoing: false,
        breakdown: {
          rawMinutes: 120,
          skippedMinutes: 10,
          effectiveMinutes: 110,
          roundedHours: 1.5,
          meetsThreshold: true,
          deductedFrames: [{ startTime: "20:00", endTime: "20:30" }],
        },
        appliedRecord: null,
      },
      {
        day: day1,
        startMs: Date.parse(day1 + "T18:05:00+08:00"),
        endMs: Date.parse(day1 + "T19:45:00+08:00"),
        startText: `${day1} 18:05`,
        endText: `${day1} 19:45`,
        isOvernight: false,
        isLiveOngoing: false,
        breakdown: {
          rawMinutes: 100,
          skippedMinutes: 0,
          effectiveMinutes: 100,
          roundedHours: 1.5,
          meetsThreshold: true,
          deductedFrames: [],
        },
        appliedRecord: {
          day: day1,
          startMs: Date.parse(day1 + "T18:05:00+08:00"),
          endMs: Date.parse(day1 + "T19:45:00+08:00"),
          instanceId: "INST-DEMO-001",
          status: "RUNNING",
          title: "示例加班单",
        },
      },
    ],
    history: {
      state: "verifiedWithRecords",
      historyTruncated: false,
      records: [
        ...previewAccepted,
        {
          day: day1,
          instanceId: "INST-DEMO-001",
          status: "RUNNING",
          title: null,
          startMs: Date.parse(day1 + "T18:05:00+08:00"),
          endMs: Date.parse(day1 + "T19:45:00+08:00"),
        },
      ],
    },
    generation: 1,
    attendanceErrors: [],
    loadError: null,
  };
}

export async function localOvertimeRecords(accountId: string, month: string): Promise<AppliedOvertimeRecord[]> {
  if (isTauriRuntime) return invoke("local_overtime_records", { accountId, month });
  return (await loadOvertimeContext(accountId, month)).history.records;
}

export async function overtimeHistory(
  accountId: string,
  processCode: string,
  generation: number,
  month: string,
  verify: boolean
): Promise<OvertimeHistory> {
  if (isTauriRuntime)
    return invoke("overtime_history", { accountId, processCode, generation, month, verify });
  return (await loadOvertimeContext(accountId, month)).history;
}

export async function overtimeDraftChanged(generation: number, draftVersion: number): Promise<void> {
  if (isTauriRuntime) await invoke("overtime_draft_changed", { generation, draftVersion });
}

export async function overtimeForecast(
  accountId: string,
  processCode: string,
  deptId: string,
  draft: OvertimeDraft,
  schema: OvertimeFormSchema,
  generation: number,
  draftVersion: number
): Promise<OvertimeForecast> {
  if (isTauriRuntime) {
    return invoke<OvertimeForecast>("overtime_forecast", {
      accountId,
      processCode,
      deptId,
      draft,
      schema,
      generation,
      draftVersion,
    });
  }
  return {
    success: true,
    hasRequiredSelfSelect: false,
    nodes: [
      {
        activityId: "mock_1",
        name: "直接主管",
        kind: "approval",
        targetSelect: false,
        required: true,
        actors: ["李主管"],
      },
      {
        activityId: "mock_2",
        name: "人事专员",
        kind: "cc",
        targetSelect: false,
        required: false,
        actors: ["陈人事"],
      },
    ],
  };
}

export async function overtimeSubmitConfirmed(
  accountId: string,
  processCode: string,
  deptId: string,
  confirmation: OvertimeSubmissionConfirmation,
  warningsAcknowledged: boolean
): Promise<OvertimeSubmitOutcome> {
  if (isTauriRuntime) {
    return invoke<OvertimeSubmitOutcome>("overtime_submit_confirmed", {
      accountId,
      processCode,
      deptId,
      confirmation,
      warningsAcknowledged,
      draftVersion: confirmation.draftVersion,
    });
  }
  const instanceId = crypto.randomUUID();
  previewAccepted.push({
    instanceId,
    title: null,
    status: "SUBMITTED",
    day: confirmation.day,
    startMs: Date.parse(confirmation.startText.replace(" ", "T") + ":00+08:00"),
    endMs: Date.parse(confirmation.endText.replace(" ", "T") + ":00+08:00"),
  });
  return { status: "submitted", instanceId };
}

export async function listApprovals(accountId: string, query: ApprovalListQuery): Promise<ApprovalPage> {
  if (isTauriRuntime) {
    return invoke<ApprovalPage>("approvals_list", {
      accountId,
      category: query.category,
      page: query.page,
      limit: query.limit,
      query: query.query ?? null,
      status: query.status ?? null,
      unreadOnly: query.unreadOnly,
    });
  }
  const catalog: Record<ApprovalListQuery["category"], ApprovalPage["items"]> = {
    submitted: [
      {
        key: "INST-202612-001",
        instanceId: "INST-202612-001",
        taskId: null,
        activityId: null,
        title: "测试同学提交的加班申请",
        status: "COMPLETED",
        result: "agree",
        originatorId: "user_demo",
        originatorName: "测试同学",
        createTimeMs: Date.parse("2026-12-07T21:18:00+08:00"),
        endTimeMs: Date.parse("2026-12-08T10:12:00+08:00"),
        previewLines: ["加班时长: 2.0 小时", "核算方式: 申请调休 · 完成版本联调"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
      {
        key: "INST-202612-002",
        instanceId: "INST-202612-002",
        taskId: null,
        activityId: null,
        title: "测试同学提交的加班申请",
        status: "RUNNING",
        result: null,
        originatorId: "user_demo",
        originatorName: "测试同学",
        createTimeMs: Date.parse("2026-12-03T20:22:00+08:00"),
        endTimeMs: null,
        previewLines: ["加班时长: 1.5 小时", "核算方式: 申请调休 · 线上问题排查"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
      {
        key: "INST-202612-003",
        instanceId: "INST-202612-003",
        taskId: null,
        activityId: null,
        title: "测试同学提交的年假申请",
        status: "COMPLETED",
        result: "agree",
        originatorId: "user_demo",
        originatorName: "测试同学",
        createTimeMs: Date.parse("2026-11-28T15:40:00+08:00"),
        endTimeMs: Date.parse("2026-11-28T17:05:00+08:00"),
        previewLines: ["请假类型: 年假", "时长: 1 天"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
    ],
    pending: [
      {
        key: "INST-202612-101:task-1",
        instanceId: "INST-202612-101",
        taskId: "task-1",
        activityId: "act-1",
        title: "王同事提交的外出申请",
        status: "RUNNING",
        result: null,
        originatorId: "user_wang",
        originatorName: "王同事",
        createTimeMs: Date.parse("2026-12-08T11:20:00+08:00"),
        endTimeMs: null,
        previewLines: ["外出地点: 客户现场", "时长: 3 小时"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
    ],
    executed: [
      {
        key: "INST-202612-201",
        instanceId: "INST-202612-201",
        taskId: null,
        activityId: null,
        title: "林同事提交的补卡申请",
        status: "COMPLETED",
        result: "agree",
        originatorId: "user_lin",
        originatorName: "林同事",
        createTimeMs: Date.parse("2026-12-04T09:40:00+08:00"),
        endTimeMs: Date.parse("2026-12-04T10:15:00+08:00"),
        previewLines: ["补卡班次: 12月3日 下班卡"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
    ],
    cc: [
      {
        key: "INST-202612-301",
        instanceId: "INST-202612-301",
        taskId: null,
        activityId: null,
        title: "版本发布上线审批",
        status: "COMPLETED",
        result: "agree",
        originatorId: "user_li",
        originatorName: "李主管",
        createTimeMs: Date.parse("2026-12-06T16:00:00+08:00"),
        endTimeMs: Date.parse("2026-12-06T16:45:00+08:00"),
        previewLines: ["变更环境: 生产环境", "发布窗口: 18:30–19:30"],
        url: "https://aflow.dingtalk.com/dingtalk/web/query/pchomepage.htm",
      },
    ],
  };
  let items = catalog[query.category] ?? [];
  if (query.status) items = items.filter((item) => item.status === query.status);
  if (query.query?.trim()) {
    const q = query.query.trim().toLowerCase();
    items = items.filter(
      (item) =>
        item.title.toLowerCase().includes(q) ||
        item.originatorName.toLowerCase().includes(q) ||
        item.previewLines.some((line) => line.toLowerCase().includes(q))
    );
  }
  return { items, hasMore: false, page: query.page };
}

export async function getApprovalDetail(accountId: string, instanceId: string): Promise<ApprovalDetail> {
  if (isTauriRuntime) {
    return invoke<ApprovalDetail>("approval_detail", { accountId, instanceId });
  }
  return {
    instanceId,
    businessId: "20261207000188",
    processCode: "PROC-DEMO-OT-CLASSIC",
    title: instanceId === "INST-202612-003" ? "测试同学提交的年假申请" : "测试同学提交的加班申请",
    status: instanceId === "INST-202612-002" ? "RUNNING" : "COMPLETED",
    result: instanceId === "INST-202612-002" ? null : "agree",
    originatorUserId: "user_demo",
    originatorDeptName: "客户端研发组",
    createTimeMs: Date.parse("2026-12-07T21:18:00+08:00"),
    finishTimeMs: instanceId === "INST-202612-002" ? null : Date.parse("2026-12-08T10:12:00+08:00"),
    formFields: [
      { id: "1", label: "开始时间", value: "2026-12-07 18:20", componentType: "DDDateRangeField", groupTitle: "加班明细" },
      { id: "2", label: "结束时间", value: "2026-12-07 21:10", componentType: "DDDateRangeField", groupTitle: "加班明细" },
      { id: "3", label: "折算时长", value: "2.0 小时（已扣晚餐 30 分钟）", componentType: "TextField", groupTitle: "加班明细" },
      { id: "4", label: "是否法定假日", value: "否", componentType: "DDSelectField", groupTitle: null },
      { id: "5", label: "加班核算方式", value: "申请调休", componentType: "DDSelectField", groupTitle: null },
      { id: "6", label: "加班原因", value: "完成跨平台版本发布与回归联调", componentType: "TextareaField", groupTitle: null },
    ],
    operationRecords: [
      {
        id: "op-1",
        showName: "提交申请",
        operationType: "START_PROCESS_INSTANCE",
        operationResult: "NONE",
        remark: null,
        dateMs: Date.parse("2026-12-07T21:18:00+08:00"),
        userId: "测试同学",
        ccCount: 0,
      },
      {
        id: "op-2",
        showName: "李主管 · 已同意",
        operationType: "EXECUTE_TASK_NORMAL",
        operationResult: "AGREE",
        remark: "辛苦，已确认",
        dateMs: Date.parse("2026-12-08T10:08:00+08:00"),
        userId: "李主管",
        ccCount: 0,
      },
      {
        id: "op-3",
        showName: "抄送人事",
        operationType: "PROCESS_CC",
        operationResult: "NONE",
        remark: null,
        dateMs: Date.parse("2026-12-08T10:12:00+08:00"),
        userId: "系统",
        ccCount: 1,
      },
    ],
    tasks: instanceId === "INST-202612-002"
      ? [{ taskId: "task-99", userId: "李主管", status: "RUNNING", result: "NONE" }]
      : [],
  };
}
