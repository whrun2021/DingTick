import type { AppStateDto, SkinId, TimerPhase, WeekStartDay } from "../types/attendance";

export type MockScenario =
  | "offline"
  | "denied"
  | "expired"
  | "noShift"
  | "beforeStart"
  | "flexibleStart"
  | "pastFlexibleStart"
  | "beforeEnd"
  | "beforeEndReference"
  | "needsEndConfirmation"
  | "overtime"
  | "completed"
  | "rest"
  | "disconnected";

export function normalizeManualTime(input: string): string | null {
  let mapped = input
    .trim()
    .replace(/[\uFF10-\uFF19]/g, (ch) => String.fromCharCode(ch.charCodeAt(0) - 0xFF10 + 0x30))
    .replace(/[：.。]/g, ":")
    .replace(/\s+/g, " ")
    .replace(/ :/g, ":")
    .replace(/: /g, ":")
    .trim();

  if (!mapped.includes(":")) {
    const spaceParts = mapped.split(" ");
    if (spaceParts.length === 2 && /^\d+$/.test(spaceParts[0]) && /^\d+$/.test(spaceParts[1])) {
      mapped = `${spaceParts[0]}:${spaceParts[1]}`;
    }
  }

  let hour: number;
  let minute: number;
  if (mapped.includes(":")) {
    const parts = mapped.split(":");
    if (parts.length !== 2 || !/^\d{1,2}$/.test(parts[0]) || !/^\d{2}$/.test(parts[1])) {
      return null;
    }
    hour = Number(parts[0]);
    minute = Number(parts[1]);
  } else {
    if (!/^\d{3,4}$/.test(mapped)) return null;
    const splitAt = mapped.length - 2;
    hour = Number(mapped.slice(0, splitAt));
    minute = Number(mapped.slice(splitAt));
  }

  if (hour < 0 || hour >= 24 || minute < 0 || minute >= 60) return null;
  return `${String(hour).padStart(2, "0")}:${String(minute).padStart(2, "0")}`;
}

function pad(n: number): string {
  return String(Math.max(0, Math.floor(n))).padStart(2, "0");
}

export function formatDuration(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  return `${pad(h)}:${pad(m)}:${pad(r)}`;
}

const DAY_BASE_MS = Date.parse("2026-12-08T00:00:00+08:00");
const hmToMs = (h: number, m: number, s = 0) => DAY_BASE_MS + (h * 3600 + m * 60 + s) * 1000;

export function buildMockState(
  scenario: MockScenario,
  skin: SkinId,
  tickOffsetSeconds: number,
  manualEnd: string | null,
  autostartEnabled: boolean,
  pillVisible: boolean,
  startReminderLeadMinutes = 60,
  weekStartDay: WeekStartDay = "monday",
  cacheRevision = 0,
  overtimeCacheRevision = 0
): AppStateDto {
  if (scenario === "offline" || scenario === "denied" || scenario === "expired" || scenario === "noShift") {
    const state = buildMockState(
      "beforeEnd",
      skin,
      tickOffsetSeconds,
      manualEnd,
      autostartEnabled,
      pillVisible,
      startReminderLeadMinutes,
      weekStartDay,
      cacheRevision,
      overtimeCacheRevision
    );
    if (scenario === "noShift") {
      return { ...state, scheduleKind: "pending", scheduleVerified: false, dial: null,
        timer: { ...state.timer, phase: "pending", timeText: null, title: "待同步", showsEndBasis: false },
        targetSource: null, shiftWindowLabel: "待同步", breakSummary: "待同步", basisText: null,
        suggestedEndTime: null,
        startPunch: { ...state.startPunch, detailText: "等待排班" },
        endPunch: { ...state.endPunch, detailText: "等待排班" },
        issueMessage: "今日排班为空或卡点不完整，请在钉钉核对班次后刷新。" };
    }
    if (scenario === "denied") {
      return { ...state, scheduleVerified: false, issue: "denied",
        issueMessage: "排班 · 权限不足，请联系组织管理员开通考勤接口权限。" };
    }
    const offline = scenario === "offline";
    const error = offline ? "offline" : "authentication";
    return { ...state, scheduleVerified: false, punchesVerified: false, autoRetry: offline, offlineReminders: offline,
      issue: error, punchIssue: error, needsReconnect: !offline,
      issueMessage: offline ? "排班和打卡 · 网络不可用，请检查连接。恢复后可立即刷新。" : "登录已失效",
      endPunch: { statusText: "待确认", detailText: state.endPunch.detailText, isPendingVerify: true, isRecorded: false } };
  }
  const shiftStart = hmToMs(9, 0);
  const shiftEnd = hmToMs(18, 0);
  const breaks = [
    {
      startEpochMs: hmToMs(12, 0),
      endEpochMs: hmToMs(13, 30),
      label: "午休 12:00–13:30",
    },
  ];

  const account =
    scenario === "disconnected"
      ? null
      : {
          id: "corp:me",
          userId: "me",
          organization: "叮刻示例团队",
          name: "测试同学",
          label: "叮刻示例团队 · 测试同学",
        };

  let phase: TimerPhase = scenario === "beforeEndReference" ? "beforeEnd" : scenario;
  let title = "距下班";
  let timeText: string | null = null;
  let seconds: number | null = null;
  let source: "dingtalk" | "manual" | "reference" | null = "dingtalk";
  let nowMs = hmToMs(16, 35, 0) + tickOffsetSeconds * 1000;
  let plannedEndMs = hmToMs(18, 12);
  let basisText: string | null = "下班卡点 18:12 · 来自钉钉";
  let canSetManualEnd = false;
  let startPunch = { statusText: "09:12", detailText: "弹性 +12 分" as string | null, isRecorded: true, isPendingVerify: false };
  let endPunch = { statusText: "未打卡", detailText: "卡点 18:12" as string | null, isRecorded: false, isPendingVerify: false };
  let completedPunchTime: string | null = null;
  let overtimeSeconds: number | null = null;
  let overlay: AppStateDto["overlay"] = null;
  let suggestedEndTime: string | null = null;

  switch (scenario) {
    case "disconnected":
      phase = "disconnected";
      title = "未连接钉钉";
      source = null;
      basisText = null;
      startPunch = { statusText: "待同步", detailText: null, isRecorded: false, isPendingVerify: false };
      endPunch = { statusText: "待同步", detailText: null, isRecorded: false, isPendingVerify: false };
      break;
    case "rest":
      phase = "rest";
      title = "休息";
      source = null;
      basisText = null;
      startPunch = { statusText: "未打卡", detailText: "今日休息", isRecorded: false, isPendingVerify: false };
      endPunch = { statusText: "未打卡", detailText: "今日休息", isRecorded: false, isPendingVerify: false };
      break;
    case "beforeStart":
      phase = "beforeStart";
      title = "距上班";
      nowMs = hmToMs(8, 45, 0) + tickOffsetSeconds * 1000;
      seconds = Math.max(0, Math.ceil((shiftStart - nowMs) / 1000));
      timeText = formatDuration(seconds);
      source = null;
      basisText = manualEnd ? `上班 09:00 · 手动下班 ${manualEnd}` : "上班 09:00 · 弹性至 09:30";
      startPunch = { statusText: "未打卡", detailText: "计划 09:00", isRecorded: false, isPendingVerify: false };
      endPunch = { statusText: "未打卡", detailText: manualEnd ? `手动卡点 ${manualEnd}` : "卡点 18:12", isRecorded: false, isPendingVerify: false };
      break;
    case "flexibleStart":
      phase = "flexibleStart";
      title = "已过上班卡点";
      nowMs = hmToMs(9, 12, 0) + tickOffsetSeconds * 1000;
      seconds = Math.max(1, Math.floor((nowMs - shiftStart) / 1000));
      timeText = formatDuration(seconds);
      source = null;
      basisText = "上班 09:00 · 弹性至 09:30";
      startPunch = { statusText: "未打卡", detailText: "弹性至 09:30", isRecorded: false, isPendingVerify: false };
      overlay = { kind: "start", canDismiss: true, countdownSeconds: null, dismissiblePunch: "start" };
      break;
    case "pastFlexibleStart":
      phase = "pastFlexibleStart";
      title = "已超过弹性时段";
      nowMs = hmToMs(9, 32, 0) + tickOffsetSeconds * 1000;
      seconds = Math.floor((nowMs - shiftStart) / 1000);
      timeText = formatDuration(seconds);
      source = null;
      basisText = "上班 09:00 · 弹性至 09:30";
      startPunch = { statusText: "未打卡", detailText: "已过弹性 09:30", isRecorded: false, isPendingVerify: false };
      overlay = { kind: "start", canDismiss: true, countdownSeconds: null, dismissiblePunch: "start" };
      break;
    case "beforeEnd":
      phase = "beforeEnd";
      title = "距下班";
      seconds = Math.max(0, Math.ceil((plannedEndMs - nowMs) / 1000));
      timeText = formatDuration(seconds);
      break;
    case "beforeEndReference":
      phase = "beforeEnd";
      title = "距下班";
      source = manualEnd ? "manual" : "reference";
      canSetManualEnd = true;
      suggestedEndTime = "18:12";
      plannedEndMs = shiftEnd;
      if (manualEnd) {
        const [mh, mm] = manualEnd.split(":").map(Number);
        if (!Number.isNaN(mh) && !Number.isNaN(mm)) {
          plannedEndMs = hmToMs(mh, mm);
          basisText = `下班卡点 ${manualEnd} · 今日手动确认`;
        }
      } else {
        basisText = "暂按 18:00";
      }
      endPunch = {
        statusText: "未打卡",
        detailText: manualEnd ? `手动卡点 ${manualEnd}` : "参考 18:00",
        isRecorded: false,
        isPendingVerify: false,
      };
      seconds = Math.max(0, Math.ceil((plannedEndMs - nowMs) / 1000));
      timeText = (source === "reference" ? "≈ " : "") + formatDuration(seconds);
      break;
    case "needsEndConfirmation":
      phase = "needsEndConfirmation";
      title = "待核对";
      source = "reference";
      canSetManualEnd = true;
      suggestedEndTime = "18:12";
      plannedEndMs = shiftEnd;
      nowMs = hmToMs(18, 5, 0) + tickOffsetSeconds * 1000;
      basisText = "暂按 18:00";
      endPunch = { statusText: "未打卡", detailText: "参考 18:00", isRecorded: false, isPendingVerify: false };
      break;
    case "overtime":
      phase = "overtime";
      title = "加班中";
      nowMs = hmToMs(18, 19, 0) + tickOffsetSeconds * 1000;
      seconds = Math.max(1, Math.floor((nowMs - plannedEndMs) / 1000));
      timeText = formatDuration(seconds);
      overlay = { kind: "end", canDismiss: true, countdownSeconds: null, dismissiblePunch: "end" };
      break;
    case "completed":
      phase = "completed";
      title = "已打卡";
      nowMs = hmToMs(18, 30, 0);
      completedPunchTime = "18:24";
      overtimeSeconds = 720;
      endPunch = { statusText: "18:24", detailText: "加班 +12 分", isRecorded: true, isPendingVerify: false };
      break;
  }

  const isOverlayPollingSplit =
    scenario === "flexibleStart" || scenario === "pastFlexibleStart" || scenario === "overtime";

  const total = Math.max(1, plannedEndMs - shiftStart);
  const progress =
    scenario === "completed"
      ? 1
      : Math.min(1, Math.max(0, (nowMs - shiftStart) / total));

  return {
    today: "2026-12-08",
    headerDate: "12月8日 周二",
    skin,
    account,
    discoveredAccounts: null,
    connecting: false,
    syncing: false,
    connectionMessage: null,
    issue: null,
    issueMessage: null,
    punchIssue: null,
    punchIssueMessage: null,
    breakIssueMessage: null,
    needsReconnect: false,
    scheduleKind: scenario === "disconnected" ? "none" : scenario === "rest" ? "rest" : "work",
    shiftWindowLabel: scenario === "rest" ? "休息" : "09:00–18:00",
    breakSummary: scenario === "rest" ? "休息" : "12:00–13:30",
    basisText,
    canSetManualEnd,
    manualEndTimeValue: manualEnd,
    suggestedEndTime,
    targetSource: source,
    scheduleCheckedLabel: scenario === "disconnected" ? null : (isOverlayPollingSplit ? "09:05:12" : "16:30:08"),
    punchesCheckedLabel: scenario === "disconnected" ? null : "16:30:08",
    revision: 0,
    scheduleVerified: !!account,
    punchesVerified: !!account,
    autoRetry: false,
    offlineReminders: false,
    databaseIssue: null,
    startPunch,
    endPunch,
    timer: {
      phase,
      title,
      timeText,
      accessibilityText: `${title}${timeText ? ` ${timeText}` : ""}`,
      showsEndBasis: ["beforeEnd", "needsEndConfirmation", "endDue", "overtime", "completed"].includes(phase),
      seconds,
      source,
      completedPunchTime,
      overtimeSeconds,
    },
    dial:
      scenario === "disconnected" || scenario === "rest"
        ? null
        : {
            shiftStartEpochMs: shiftStart,
            shiftEndEpochMs: shiftEnd,
            plannedEndEpochMs: plannedEndMs,
            nowEpochMs: nowMs,
            shiftStartLabel: "09:00",
            plannedEndLabel:
              source === "reference"
                ? "18:00"
                : `${pad(Math.floor((plannedEndMs - DAY_BASE_MS) / 3600000))}:${pad(
                    Math.floor(((plannedEndMs - DAY_BASE_MS) % 3600000) / 60000)
                  )}`,
            endSource: source,
            progress,
            isOvertime: phase === "overtime",
            isCompleted: phase === "completed",
            breaks,
          },
    overlay,
    autostartEnabled,
    pillVisible,
    startReminderLeadMinutes,
    weekStartDay,
    cacheRevision,
    overtimeCacheRevision,
  };
}
