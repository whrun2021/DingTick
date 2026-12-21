import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { AppStateDto, SkinId } from "../types/attendance";
import type {
  OvertimeContextDto,
  OvertimeDraft,
  OvertimeForecast,
  OvertimeFormSchema,
  OvertimeSubmissionConfirmation,
  OvertimeSubmitOutcome,
  OvertimeHistory,
} from "../types/overtime";
import { buildMockState, normalizeManualTime, type MockScenario } from "./mockBridge";

export const isTauriRuntime = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

export interface BridgeClient {
  getState: () => Promise<AppStateDto>;
  subscribe: (onState: (state: AppStateDto) => void) => Promise<() => void>;
  refreshAttendance: (recheckBreaks?: boolean) => Promise<AppStateDto>;
  discoverAccounts: (signIn: boolean) => Promise<AppStateDto>;
  bindAccount: (accountId: string) => Promise<AppStateDto>;
  hideAccounts: () => Promise<AppStateDto>;
  setSkin: (skin: SkinId) => Promise<AppStateDto>;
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
    return buildMockState(
      this.scenario,
      this.skin,
      this.tick,
      this.manualEnd,
      this.autostart,
      this.pillVisible,
      this.startReminderLeadMinutes
    );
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
    const state = this.current();
    return {
      ...state,
      discoveredAccounts: [
        {
          id: "corp:me",
          userId: "me",
          organization: "叮刻示例团队",
          name: "测试同学",
          label: "叮刻示例团队 · 测试同学",
        },
      ],
    };
  }

  async bindAccount() {
    this.scenario = "beforeEnd";
    this.emit();
    return this.current();
  }

  async hideAccounts() {
    return this.current();
  }

  async setSkin(skin: SkinId) {
    this.skin = skin;
    this.emit();
    return this.current();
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
      bindAccount: (accountId) => invoke<AppStateDto>("bind_account", { accountId }),
      hideAccounts: () => invoke<AppStateDto>("hide_accounts"),
      setSkin: (skin) => invoke<AppStateDto>("set_skin", { skin }),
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

export async function openWorkbench() {
  if (isTauriRuntime) return invoke<void>("open_statistics");
  if (workbenchPopup && !workbenchPopup.closed) {
    workbenchPopup.focus();
    return;
  }
  const popup = window.open("statistics.html", "dingtick-workbench", "width=1288,height=780,resizable=yes");
  if (!popup) throw new Error("窗口被拦截");
  workbenchPopup = popup;
  popup.focus();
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
        startMs: 0,
        endMs: 0,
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
        day: day1,
        startMs: 0,
        endMs: 0,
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
