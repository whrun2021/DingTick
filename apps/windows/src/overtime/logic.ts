import type {
  AppliedOvertimeRecord,
  AttendanceHint,
  OvertimeCandidate,
  OvertimeHistory,
  SubmissionContext,
  OvertimeDraft,
  OvertimeDurationBreakdown,
  OvertimeDurationRule,
  OvertimeForecast,
  OvertimeFormSchema,
  OvertimeRule,
  OvertimeSkipFrame,
  OvertimeSubmissionConfirmation,
  OvertimeSubmitOutcome,
  OvertimeTemplate,
} from "../types/overtime";

export const FORECAST_PLACEHOLDER_REASON = "（预演占位）";

const BEIJING_OFFSET_MS = 8 * 3600 * 1000;

export function parseBeijingDateTime(raw: string): number | null {
  const trimmed = raw.trim().replace("T", " ");
  const match = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})(?::(\d{2}))?$/.exec(trimmed);
  if (!match) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = match[6] ? Number(match[6]) : 0;
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    return null;
  }
  const utcMs = Date.UTC(year, month - 1, day, hour, minute, second) - BEIJING_OFFSET_MS;
  const check = new Date(utcMs + BEIJING_OFFSET_MS);
  if (check.getUTCFullYear() !== year || check.getUTCMonth() + 1 !== month || check.getUTCDate() !== day) {
    return null;
  }
  return Math.floor(utcMs / 60_000) * 60_000;
}

export function formatBeijingDateTime(ms: number): string {
  const d = new Date(Math.floor(ms / 60_000) * 60_000 + BEIJING_OFFSET_MS);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
}

export function beijingDay(ms: number): string {
  return formatBeijingDateTime(ms).slice(0, 10);
}

export function formatRoundedHours(hours: number): string {
  if (Math.abs(hours - Math.floor(hours)) < 0.001) {
    return `${hours.toFixed(1)}h`;
  }
  const oneDec = Math.round(hours * 10) / 10;
  if (Math.abs(hours - oneDec) < 0.001) {
    return `${oneDec.toFixed(1)}h`;
  }
  return `${hours.toFixed(2)}h`;
}

export function calculateOvertimeDuration(
  startText: string,
  endText: string,
  rule: OvertimeDurationRule
): OvertimeDurationBreakdown | null {
  const startMs = parseBeijingDateTime(startText);
  const endMs = parseBeijingDateTime(endText);
  if (startMs === null || endMs === null || endMs <= startMs || endMs - startMs > 31 * 86_400_000) {
    return null;
  }

  const rawMinutes = Math.max(0, Math.floor((endMs - startMs) / 60_000));
  const meetsThreshold = rawMinutes >= Math.max(0, rule.startTime);

  const frameIntervals: { start: number; end: number; frame: OvertimeSkipFrame }[] = [];
  const startMidnight = parseBeijingDateTime(`${beijingDay(startMs)} 00:00`);
  const endMidnight = parseBeijingDateTime(`${beijingDay(endMs)} 00:00`);
  if (startMidnight !== null && endMidnight !== null) {
    let cursorMs = startMidnight - 86_400_000;
    while (cursorMs <= endMidnight) {
      const dayKey = beijingDay(cursorMs);
      for (const frame of rule.skipTimeByFrames) {
        const fs = parseBeijingDateTime(`${dayKey} ${frame.startTime}`);
        const rawFe = parseBeijingDateTime(`${dayKey} ${frame.endTime}`);
        if (fs === null || rawFe === null || rawFe === fs) continue;
        const fe = rawFe > fs ? rawFe : rawFe + 86_400_000;
        if (fe > startMs && fs < endMs) {
          frameIntervals.push({ start: fs, end: fe, frame });
        }
      }
      cursorMs += 86_400_000;
    }
  }

  frameIntervals.sort((a, b) => a.start - b.start);
  let mergeCursor = startMs;
  let skippedMs = 0;
  const deductedFrames: OvertimeSkipFrame[] = [];
  for (const item of frameIntervals) {
    const cs = Math.max(mergeCursor, item.start);
    const ce = Math.min(endMs, item.end);
    if (ce > cs) {
      skippedMs += ce - cs;
      if (
        !deductedFrames.some((f) => f.startTime === item.frame.startTime && f.endTime === item.frame.endTime)
      ) {
        deductedFrames.push(item.frame);
      }
    }
    mergeCursor = Math.max(mergeCursor, item.end);
  }

  const skippedMinutes = Math.max(0, Math.floor(skippedMs / 60_000));
  const effectiveMinutes = Math.max(0, rawMinutes - skippedMinutes);

  let roundedHours = 0;
  if (effectiveMinutes > 0) {
    const step = rule.stepValue > 0 ? rule.stepValue : 0.5;
    const stepMinutes = step * 60;
    if (rule.roundType === "none" || stepMinutes <= 0) {
      roundedHours = Math.round((effectiveMinutes / 60) * 100) / 100;
    } else {
      const steps = effectiveMinutes / stepMinutes;
      const raw =
        rule.roundType === "floor"
          ? Math.floor(steps + 1e-9) * step
          : rule.roundType === "ceil"
            ? Math.ceil(steps - 1e-9) * step
            : Math.round(steps) * step;
      roundedHours = Math.round(raw * 100) / 100;
    }
  }

  return {
    rawMinutes,
    skippedMinutes,
    effectiveMinutes,
    roundedHours,
    meetsThreshold,
    deductedFrames,
  };
}

export function defaultSelectValues(
  schema: OvertimeFormSchema,
  rule: OvertimeDurationRule,
  isHoliday = false
): Record<string, string> {
  const values: Record<string, string> = {};
  for (const field of schema.selectFields) {
    if (!field.options.length) continue;
    const label = field.label;
    if (label.includes("法定假日") || label.includes("节假日") || label.includes("假日")) {
      const target = isHoliday ? "是" : "否";
      if (field.options.includes(target)) {
        values[label] = target;
        continue;
      }
    }
    if (
      label.includes("核算") ||
      label.includes("补偿") ||
      label.includes("结算") ||
      label.includes("折算")
    ) {
      const redress = rule.overtimeRedressBy.toLowerCase();
      const keywords =
        redress.includes("money") || redress.includes("salary")
          ? ["加班费", "工资", "薪资"]
          : /vacation|rest/.test(redress) ? ["调休", "补休", "休假"] : [];
      const matched = field.options.find((opt) => keywords.some((kw) => opt.includes(kw)));
      if (matched) {
        values[label] = matched;
        continue;
      }
    }
  }
  return values;
}

export function buildPrefilledDraft(
  candidate: OvertimeCandidate,
  schema: OvertimeFormSchema | null,
  rule: OvertimeRule,
  restDays: string[] = []
): OvertimeDraft {
  return {
    day: candidate.day,
    startText: candidate.startText,
    endText: candidate.endText,
    selectValues: schema ? defaultSelectValues(schema, restDays.includes(candidate.day) ? rule.restDay : rule.workDay) : {},
    extraTextValues: {},
    // Reason MUST always start empty so the user types it themselves.
    reason: "",
  };
}

export function serializeOvertimeFormValues(
  draft: OvertimeDraft,
  schema: OvertimeFormSchema,
  forForecast: boolean
): { ok: true; json: string } | { ok: false; error: string } {
  if (!forForecast && !schema.isFullSupport) {
    return {
      ok: false,
      error: schema.degradedReasons.length
        ? `模板暂不支持直提：${schema.degradedReasons.join("；")}`
        : "当前审批模板包含暂不支持的控件，请在钉钉中打开提交。",
    };
  }
  if (!schema.dateRange) {
    return { ok: false, error: "审批模板缺少加班起止时间控件。" };
  }
  const startMs = parseBeijingDateTime(draft.startText);
  const endMs = parseBeijingDateTime(draft.endText);
  if (startMs === null || endMs === null || endMs <= startMs || endMs - startMs > 31 * 86_400_000) {
    return {
      ok: false,
      error: "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，且结束时间须晚于开始时间）。",
    };
  }

  const formattedStart = formatBeijingDateTime(startMs);
  const formattedEnd = formatBeijingDateTime(endMs);
  const map: Record<string, string> = {};

  const labelPair = JSON.stringify([schema.dateRange.startLabel, schema.dateRange.endLabel]);
  const valuePair = JSON.stringify([formattedStart, formattedEnd]);
  if (schema.dateRange.tableLabel) {
    map[schema.dateRange.tableLabel] = JSON.stringify([[{ name: labelPair, value: valuePair }]]);
  } else {
    map[labelPair] = valuePair;
  }

  for (const field of schema.selectFields) {
    const val = (draft.selectValues[field.label] ?? "").trim();
    if (!val) {
      if (!forForecast && field.required) {
        return { ok: false, error: `请填写必填项「${field.label}」。` };
      }
    } else {
      if (!field.options.includes(val)) return { ok: false, error: "请选择有效的" + field.label };
      map[field.label] = val;
    }
  }

  const trimmedReason = draft.reason.trim();
  if (!schema.reasonField) return { ok: false, error: "模板缺少明确的加班原因字段" };
  const reasonLabel = schema.reasonField.label;
  if (forForecast) {
    map[reasonLabel] = FORECAST_PLACEHOLDER_REASON;
  } else if (!trimmedReason) {
    return { ok: false, error: "请先由本人填写「加班原因」，系统不会自动代填。" };
  } else {
    map[reasonLabel] = trimmedReason;
  }

  if (!forForecast) {
    for (const extra of schema.extraTextFields) {
      const val = (draft.extraTextValues[extra.label] ?? "").trim();
      if (!val) {
        if (extra.required) {
          return { ok: false, error: `请填写必填项「${extra.label}」。` };
        }
      } else {
        map[extra.label] = val;
      }
    }
  }

  if (!forForecast && Object.values(map).some((v) => v.includes(FORECAST_PLACEHOLDER_REASON))) {
    return { ok: false, error: "请替换预演占位内容" };
  }
  const sorted: Record<string, string> = {};
  for (const key of Object.keys(map).sort()) {
    sorted[key] = map[key];
  }
  return { ok: true, json: JSON.stringify(sorted) };
}

export function buildForecastKey(
  accountId: string,
  deptId: string,
  draft: OvertimeDraft,
  schema: OvertimeFormSchema | null
): string | null {
  if (!accountId || !deptId || deptId === "-1" || !schema?.isFullSupport) return null;
  const serialized = serializeOvertimeFormValues(draft, schema, true);
  if (!serialized.ok) return null;
  return JSON.stringify([accountId, schema.processCode, deptId, serialized.json]);
}

export function buildDingTalkAppLink(corpId: string, processCode: string): string | null {
  const corp = corpId.trim();
  const code = processCode.trim();
  if (!corp || !code) return null;
  return `https://applink.dingtalk.com/approval/create?corpId=${encodeURIComponent(corp)}&processCode=${encodeURIComponent(code)}`;
}

export function resolveOpenDingTalkUrl(accountId: string, template: OvertimeTemplate | null): string | null {
  const raw = template?.submitUrl?.trim();
  if (raw && (raw.toLowerCase().startsWith("https://") || raw.toLowerCase().startsWith("dingtalk://"))) {
    return raw;
  }
  const corpId = accountId.split(":")[0] ?? "";
  if (!template?.processCode) return null;
  return buildDingTalkAppLink(corpId, template.processCode);
}

export function formatOvertimeSummary(
  draft: OvertimeDraft,
  schema: OvertimeFormSchema | null,
  breakdown: OvertimeDurationBreakdown | null,
  templateName?: string | null
): string {
  const lines: string[] = [];
  if (templateName) lines.push(`审批表单：${templateName}`);
  lines.push(`加班日期：${syncDay(draft).day}`);
  lines.push(`加班时间：${draft.startText} 至 ${draft.endText}`);
  if (breakdown) {
    let detail = `原始 ${breakdown.rawMinutes} 分钟`;
    if (breakdown.skippedMinutes > 0) detail += `，扣除 ${breakdown.skippedMinutes} 分钟`;
    detail += `，有效 ${breakdown.effectiveMinutes} 分钟（折算 ${formatRoundedHours(breakdown.roundedHours)}）`;
    lines.push(`时长明细：${detail}`);
  }
  if (schema) {
    for (const field of schema.selectFields) {
      const val = draft.selectValues[field.label];
      if (val) lines.push(`${field.label}：${val}`);
    }
  }
  for (const [label, value] of Object.entries(draft.extraTextValues))
    if (value.trim()) lines.push(label + "：" + value);
  const trimmed = draft.reason.trim();
  lines.push(`加班原因：${trimmed || "（待填写）"}`);
  return lines.join("\n");
}

export function syncDay(draft: OvertimeDraft, normalize = false): OvertimeDraft {
  const a = parseBeijingDateTime(draft.startText),
    b = parseBeijingDateTime(draft.endText);
  return {
    ...draft,
    day: a === null ? "" : beijingDay(a),
    startText: normalize && a !== null ? formatBeijingDateTime(a) : draft.startText,
    endText: normalize && b !== null ? formatBeijingDateTime(b) : draft.endText,
  };
}

export function draftRule(draft: OvertimeDraft, rule: OvertimeRule, restDays: string[] = []) {
  return Object.entries(draft.selectValues).some(([k, v]) => k.includes("假日") && v === "是")
    ? rule.holiday
    : restDays.includes(draft.day) ? rule.restDay : rule.workDay;
}

export function updateRuleDefaults(
  draft: OvertimeDraft,
  schema: OvertimeFormSchema,
  activeRule: OvertimeDurationRule,
  edited: Set<string>
) {
  const selectValues = { ...draft.selectValues };
  const defaults = defaultSelectValues(schema, activeRule);
  let needsReview = false;
  for (const { label } of schema.selectFields) {
    if (!/核算|补偿|结算|折算/.test(label)) continue;
    if (!edited.has(label)) selectValues[label] = defaults[label] ?? "";
    else if (selectValues[label] !== defaults[label]) needsReview = true;
  }
  return { selectValues, needsReview };
}

// Preserve the requested date even when there is no eligible candidate.
export function manualDraft(
  day: string,
  hint: AttendanceHint | undefined,
  schema: OvertimeFormSchema | null,
  rule: OvertimeDurationRule
): { draft: OvertimeDraft; message: string } {
  const start = hint?.overtimeStartMs;
  const end = hint?.endMs;
  const arrival = hint?.startMs;
  const usable = arrival != null && start != null && end != null && end > arrival && end > start;
  const draft = {
    day,
    startText: usable ? formatBeijingDateTime(Math.max(start, arrival)) : day ? day + " " : "",
    endText: usable ? formatBeijingDateTime(end) : day ? day + " " : "",
    selectValues: schema ? defaultSelectValues(schema, rule) : {},
    reason: "",
    extraTextValues: {},
  };
  const duration = calculateOvertimeDuration(draft.startText, draft.endText, rule);
  const message = !day ? "" : !duration
    ? day + " " + (hint?.status ?? "未取得考勤") + "，缺少有效的打卡或计划时间，请核实后手动填写"
    : !duration.meetsThreshold ? day + " 仅 " + duration.rawMinutes + " 分钟，未达到起算门槛 " + rule.startTime + " 分钟"
    : !duration.roundedHours ? day + " 扣除休息或取整后为零，无法按原时段申请"
    : day + " 请核实考勤后手动调整";
  return { draft, message };
}

export function hasEdits(draft: OvertimeDraft, initial: OvertimeDraft) {
  const changed = (a: Record<string, string>, b: Record<string, string>) =>
    [...new Set([...Object.keys(a), ...Object.keys(b)])].some((key) => (a[key] ?? "") !== (b[key] ?? ""));
  return (
    draft.startText !== initial.startText ||
    draft.endText !== initial.endText ||
    draft.reason !== initial.reason ||
    changed(draft.selectValues, initial.selectValues) ||
    changed(draft.extraTextValues, initial.extraTextValues)
  );
}

export function hasEnteredText(draft: OvertimeDraft) {
  return !!draft.reason || Object.values(draft.extraTextValues).some(Boolean);
}

export function pendingReservations(history: OvertimeHistory, draft: OvertimeDraft, month: string) {
  const start = parseBeijingDateTime(draft.startText);
  const end = parseBeijingDateTime(draft.endText);
  return history.records.concat(history.boundaryRecords ?? []).filter(
    r => ["PENDING", "SENDING"].includes(r.status) && (r.day.startsWith(month) ||
      (start !== null && end !== null && start < r.endMs && r.startMs < end))
  );
}

export function historyReview(history: OvertimeHistory, draft: OvertimeDraft) {
  const start = parseBeijingDateTime(draft.startText),
    end = parseBeijingDateTime(draft.endText);
  const overlap = history.records
    .concat(history.boundaryRecords ?? [])
    .filter((r) => start !== null && end !== null && start < r.endMs && r.startMs < end);
  const same = history.records.filter((r) => r.day === draft.day);
  const periods = (rows: OvertimeHistory["records"]) =>
    rows.map((r) => formatBeijingDateTime(r.startMs) + " – " + formatBeijingDateTime(r.endMs)).join("、");
  const incomplete = ["partial", "unknown"].includes(history.state);
  return {
    conflict: overlap.length ? "与已有时段重叠：" + periods(overlap) : "",
    warning: overlap.length ? "" : [
      incomplete
        ? (history.historyTruncated ? "历史列表已截断。" : "") + "未能完整核验历史申请，请自行确认勿重复提交"
        : "",
      same.length ? "同日已有申请，请确认分段提交：" + periods(same) : "",
    ]
      .filter(Boolean)
      .join("\n"),
    incomplete,
  };
}

export type SubmissionState =
  | { kind: "idle" }
  | { kind: "awaitingConfirmation"; confirmation: OvertimeSubmissionConfirmation }
  | { kind: "submitting"; confirmation: OvertimeSubmissionConfirmation }
  | { kind: "succeeded"; instanceId: string | null }
  | { kind: "failed"; message: string; canFallbackToDingTalk: true };

export async function submissionResult(request: Promise<OvertimeSubmitOutcome>) {
  try {
    const outcome = await request;
    if (outcome.status === "pending_verification") return outcome;
    if (outcome.status === "submitted" && outcome.instanceId.trim()) return outcome;
    return { status: "pending_verification" as const };
  } catch (error) {
    // Native Result::Err strings describe a preflight failure or a definite rejection.
    if (typeof error !== "string") return { status: "pending_verification" as const };
    return { status: "failed" as const, message: error };
  }
}

export function requestSubmissionConfirmation(
  current: SubmissionState,
  draft: OvertimeDraft,
  schema: OvertimeFormSchema,
  forecast: OvertimeForecast | null,
  rule: OvertimeDurationRule,
  context: SubmissionContext,
  draftVersion = 0
): { ok: true; next: SubmissionState } | { ok: false; error: string } {
  if (current.kind === "submitting") {
    return { ok: false, error: "正在提交加班申请，请勿重复操作。" };
  }
  if (current.kind === "succeeded") return { ok: false, error: "已提交" };
  if (forecast?.success !== true) return { ok: false, error: "请先完成审批流预演" };
  if (forecast.hasRequiredSelfSelect || forecast.nodes.some((n) => n.targetSelect && n.required)) {
    return {
      ok: false,
      error: "当前审批流包含必填自选审批人，暂不支持自动选人，请在钉钉中打开完成提交。",
    };
  }
  draft = syncDay(draft, true);
  if (!context?.deptId || context.deptId === "-1" || !draft.day.startsWith(context.month))
    return { ok: false, error: "部门或月份待核验" };
  const review = historyReview(context.history, draft);
  if (review.conflict) return { ok: false, error: review.conflict };
  const serialized = serializeOvertimeFormValues(draft, schema, false);
  if (!serialized.ok) return serialized;
  const breakdown = calculateOvertimeDuration(draft.startText, draft.endText, rule);
  if (!breakdown) {
    return {
      ok: false,
      error: "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，且结束时间须晚于开始时间）。",
    };
  }
  const startMs = parseBeijingDateTime(draft.startText)!;
  const endMs = parseBeijingDateTime(draft.endText)!;
  if (!breakdown.meetsThreshold || !breakdown.roundedHours)
    return { ok: false, error: "不足起算门槛或折算时长为零" };
  const confirmation: OvertimeSubmissionConfirmation = {
    draftVersion,
    context,
    draft,
    schema,
    forecast,
    day: draft.day,
    startText: formatBeijingDateTime(startMs),
    endText: formatBeijingDateTime(endMs),
    roundedHoursText: formatRoundedHours(breakdown.roundedHours),
    reason: draft.reason.trim(),
    formValuesJson: serialized.json,
    summaryText: formatOvertimeSummary(draft, schema, breakdown, schema.name),
  };
  return { ok: true, next: { kind: "awaitingConfirmation", confirmation: structuredClone(confirmation) } };
}

export function beginConfirmedSubmit(
  current: SubmissionState
):
  | { ok: true; confirmation: OvertimeSubmissionConfirmation; next: SubmissionState }
  | { ok: false; error: string } {
  if (current.kind === "submitting") {
    return { ok: false, error: "正在提交加班申请，请勿重复操作。" };
  }
  if (current.kind !== "awaitingConfirmation") {
    return { ok: false, error: "请先在二次确认弹窗中确认加班信息后再提交。" };
  }
  return {
    ok: true,
    confirmation: current.confirmation,
    next: { kind: "submitting", confirmation: current.confirmation },
  };
}

export function invalidateSubmission(current: SubmissionState): SubmissionState {
  if (current.kind === "submitting" || current.kind === "idle") return current;
  return { kind: "idle" };
}

export type LocalRecordStatusTone = "warning" | "brand" | "success" | "muted";

export function localRecordStatusMeta(status: string): {
  label: string;
  tone: LocalRecordStatusTone;
  inactive: boolean;
} {
  switch (status.toUpperCase()) {
    case "PENDING":
    case "SENDING":
      return { label: "待核实", tone: "warning", inactive: false };
    case "SUBMITTED":
      return { label: "已提交", tone: "brand", inactive: false };
    case "RUNNING":
    case "NEW":
      return { label: "审批中", tone: "brand", inactive: false };
    case "COMPLETED":
      return { label: "已通过", tone: "success", inactive: false };
    case "INACTIVE":
      return { label: "已失效", tone: "muted", inactive: true };
    default:
      return { label: "已申请", tone: "brand", inactive: false };
  }
}

export function formatElapsedDuration(minutes: number): string {
  const mins = Math.max(0, Math.round(minutes));
  if (mins === 0) return "";
  if (mins < 60) return `${mins}m`;
  if (mins % 60 === 0) return `${mins / 60}h`;
  return `${Math.floor(mins / 60)}h ${mins % 60}m`;
}

export function describeRecordSpan(startMs: number, endMs: number): {
  startDay: string;
  timeRange: string;
  isNextDay: boolean;
  elapsedMinutes: number;
  elapsedLabel: string;
} {
  const startText = formatBeijingDateTime(startMs);
  const endText = formatBeijingDateTime(endMs);
  const startDay = startText.slice(0, 10);
  const endDay = endText.slice(0, 10);
  const startClock = startText.slice(11, 16);
  const endClock = endText.slice(11, 16);
  const dayDiff = Math.round(
    (Date.parse(`${endDay}T00:00:00Z`) - Date.parse(`${startDay}T00:00:00Z`)) / 86_400_000
  );
  const timeRange =
    dayDiff === 0 || dayDiff === 1
      ? `${startClock}–${endClock}`
      : `${startClock}–${endDay.slice(5)} ${endClock}`;
  const elapsedMinutes = Math.max(0, Math.round((endMs - startMs) / 60_000));
  return {
    startDay,
    timeRange,
    isNextDay: dayDiff === 1,
    elapsedMinutes,
    elapsedLabel: formatElapsedDuration(elapsedMinutes),
  };
}

export function summarizeLocalRecords(records: AppliedOvertimeRecord[]): {
  totalCount: number;
  activeCount: number;
  inactiveCount: number;
  activeMinutes: number;
  activeDurationLabel: string;
} {
  let activeCount = 0;
  let activeMinutes = 0;
  for (const record of records) {
    if (localRecordStatusMeta(record.status).inactive) continue;
    activeCount += 1;
    activeMinutes += Math.max(0, Math.round((record.endMs - record.startMs) / 60_000));
  }
  return {
    totalCount: records.length,
    activeCount,
    inactiveCount: records.length - activeCount,
    activeMinutes,
    activeDurationLabel: formatElapsedDuration(activeMinutes),
  };
}
