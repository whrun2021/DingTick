export type OvertimeRuleSource = "enterprise" | "default" | "partial";
export type OvertimeRoundType = "floor" | "ceil" | "round" | "none";
export type OvertimeTemplateSource = "attendance" | "oaSearch";
export type OvertimeNodeKind = "approval" | "cc" | "other";

export interface OvertimeSkipFrame {
  startTime: string;
  endTime: string;
}

export interface OvertimeDurationRule {
  enableAfterOffDuty: boolean;
  startTime: number;
  skipTimeByFrames: OvertimeSkipFrame[];
  roundType: OvertimeRoundType;
  stepValue: number;
  overtimeRedressBy: string;
}

export interface OvertimeRule {
  source: OvertimeRuleSource;
  workDay: OvertimeDurationRule;
  restDay: OvertimeDurationRule;
  holiday: OvertimeDurationRule;
}

export interface OvertimeDurationBreakdown {
  rawMinutes: number;
  skippedMinutes: number;
  effectiveMinutes: number;
  roundedHours: number;
  meetsThreshold: boolean;
  deductedFrames: OvertimeSkipFrame[];
}

export interface AppliedOvertimeRecord {
  startMs: number;
  endMs: number;
  day: string;
  instanceId: string;
  status: string;
  title: string | null;
}

export interface OvertimeCandidate {
  day: string;
  startMs: number;
  endMs: number;
  startText: string;
  endText: string;
  isOvernight: boolean;
  isLiveOngoing: boolean;
  breakdown: OvertimeDurationBreakdown;
  appliedRecord: AppliedOvertimeRecord | null;
}

export interface OvertimeTemplate {
  processCode: string;
  name: string;
  source: OvertimeTemplateSource;
  submitUrl: string | null;
}

export interface OvertimeDateRangeSpec {
  tableLabel: string | null;
  startLabel: string;
  endLabel: string;
  format: string;
}

export interface OvertimeSelectField {
  id: string;
  label: string;
  required: boolean;
  options: string[];
}

export interface OvertimeTextFieldSpec {
  id: string;
  label: string;
  placeholder: string | null;
  required: boolean;
  isMultiline: boolean;
}

export interface OvertimeFormSchema {
  processCode: string;
  name: string;
  isFullSupport: boolean;
  degradedReasons: string[];
  dateRange: OvertimeDateRangeSpec | null;
  selectFields: OvertimeSelectField[];
  reasonField: OvertimeTextFieldSpec | null;
  extraTextFields: OvertimeTextFieldSpec[];
}

export interface OvertimeDraft {
  day: string;
  startText: string;
  endText: string;
  selectValues: Record<string, string>;
  extraTextValues: Record<string, string>;
  reason: string;
}

export interface OvertimeForecastNode {
  activityId: string;
  name: string;
  kind: OvertimeNodeKind;
  targetSelect: boolean;
  required: boolean;
  actors: string[];
}

export interface OvertimeForecast {
  success: boolean;
  nodes: OvertimeForecastNode[];
  hasRequiredSelfSelect: boolean;
}

export interface OvertimeHistory {
  state: "verifiedEmpty" | "verifiedWithRecords" | "partial" | "unknown";
  records: AppliedOvertimeRecord[];
  boundaryRecords?: AppliedOvertimeRecord[];
  historyTruncated: boolean;
}

export interface SubmissionContext {
  accountId: string;
  corpId: string;
  deptId: string;
  generation: number;
  month: string;
  history: OvertimeHistory;
}

export type OvertimeSubmitOutcome =
  | { status: "submitted"; instanceId: string }
  | { status: "pending_verification" };

export interface OvertimeSubmissionConfirmation {
  draftVersion: number;
  context: SubmissionContext;
  schema: OvertimeFormSchema;
  draft: OvertimeDraft;
  forecast: OvertimeForecast;
  day: string;
  startText: string;
  endText: string;
  roundedHoursText: string;
  reason: string;
  formValuesJson: string;
  summaryText: string;
}

export interface AttendanceHint {
  day: string;
  startMs: number | null;
  endMs: number | null;
  overtimeStartMs: number | null;
  status: string;
}

export interface CachedOvertimeDto {
  rule: OvertimeRule;
  templateName: string | null;
  candidates: OvertimeCandidate[];
  records: AppliedOvertimeRecord[];
  restDays: string[];
  workDays: string[];
}

export interface OvertimeContextDto {
  cachedDays: string[];
  cachedRecords: AppliedOvertimeRecord[];
  cachedTemplateName: string | null;
  ledgerAvailable: boolean;
  attendanceDays: AttendanceHint[];
  restDays: string[];
  workDays: string[];
  rule: OvertimeRule;
  deptId: string;
  templates: OvertimeTemplate[];
  selectedProcessCode: string | null;
  schema: OvertimeFormSchema | null;
  candidates: OvertimeCandidate[];
  history: OvertimeHistory;
  generation: number;
  attendanceErrors: string[];
  loadError: string | null;
}
