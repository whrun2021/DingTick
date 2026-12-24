export type SkinId = "default" | "christmas" | "springFestival";

export type WeekStartDay = "monday" | "sunday";

export interface CacheSummaryDto {
  statisticsDays: number;
  overtimeRecords: number;
  hasOvertimePreview: boolean;
}

export type TargetSource = "dingtalk" | "manual" | "reference";

export type TimerPhase =
  | "disconnected"
  | "pending"
  | "rest"
  | "beforeStart"
  | "startDue"
  | "flexibleStart"
  | "pastFlexibleStart"
  | "beforeEnd"
  | "needsEndConfirmation"
  | "endDue"
  | "overtime"
  | "completed";

export interface TimerDisplayDto {
  phase: TimerPhase;
  title: string;
  timeText: string | null;
  accessibilityText: string;
  showsEndBasis: boolean;
  seconds: number | null;
  source: TargetSource | null;
  completedPunchTime: string | null;
  overtimeSeconds: number | null;
}

export interface DialBreakDto {
  startEpochMs: number;
  endEpochMs: number;
  label: string;
}

export interface DialStateDto {
  shiftStartEpochMs: number;
  shiftEndEpochMs: number;
  plannedEndEpochMs: number;
  nowEpochMs: number;
  shiftStartLabel: string;
  plannedEndLabel: string;
  endSource: TargetSource | null;
  progress: number | null;
  isOvertime: boolean;
  isCompleted: boolean;
  breaks: DialBreakDto[];
}

export interface OverlayDto {
  kind: "start" | "countdown" | "end";
  canDismiss: boolean;
  countdownSeconds: number | null;
  dismissiblePunch: "start" | "end" | null;
}

export interface PunchRecordDto {
  recordedAtMs?: number | null;
  statusText: string;
  detailText: string | null;
  isRecorded: boolean;
  isPendingVerify: boolean;
}

export interface AccountDto {
  id: string;
  userId: string;
  organization: string;
  name: string;
  label: string;
}

export interface AppStateDto {
  today: string;
  headerDate: string;
  skin: SkinId;
  account: AccountDto | null;
  discoveredAccounts: AccountDto[] | null;
  connecting: boolean;
  syncing: boolean;
  connectionMessage: string | null;
  issue: string | null;
  issueMessage: string | null;
  punchIssue: string | null;
  punchIssueMessage: string | null;
  breakIssueMessage: string | null;
  needsReconnect: boolean;
  scheduleKind: "pending" | "rest" | "work" | "none";
  shiftWindowLabel: string;
  breakSummary: string;
  basisText: string | null;
  canSetManualEnd: boolean;
  manualEndTimeValue: string | null;
  suggestedEndTime: string | null;
  targetSource: TargetSource | null;
  scheduleCheckedLabel: string | null;
  punchesCheckedLabel: string | null;
  revision: number;
  scheduleVerified: boolean;
  punchesVerified: boolean;
  autoRetry: boolean;
  offlineReminders: boolean;
  databaseIssue: string | null;
  startPunch: PunchRecordDto;
  endPunch: PunchRecordDto;
  timer: TimerDisplayDto;
  dial: DialStateDto | null;
  overlay: OverlayDto | null;
  autostartEnabled: boolean;
  pillVisible: boolean;
  startReminderLeadMinutes: number;
  weekStartDay: WeekStartDay;
  cacheRevision: number;
  overtimeCacheRevision: number;
}
