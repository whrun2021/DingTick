import {
  AlertTriangle,
  CalendarClock,
  Check,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Copy,
  ExternalLink,
  Info,
  MoonStar,
  RefreshCw,
  ShieldCheck,
  XCircle,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import {
  loadOvertimeContext,
  openExternalUrl,
  overtimeForecast,
  overtimeSelectTemplate,
  overtimeSubmitConfirmed,
} from "../bridge/client";
import {
  beginConfirmedSubmit,
  buildPrefilledDraft,
  calculateOvertimeDuration,
  formatBeijingDateTime,
  formatOvertimeSummary,
  formatRoundedHours,
  invalidateSubmission,
  parseBeijingDateTime,
  requestSubmissionConfirmation,
  resolveOpenDingTalkUrl,
  type SubmissionState,
} from "../overtime/logic";
import type {
  AppliedOvertimeRecord,
  OvertimeCandidate,
  OvertimeDraft,
  OvertimeForecast,
  OvertimeFormSchema,
  OvertimeRule,
  OvertimeTemplate,
} from "../types/overtime";

interface Props {
  accountId: string;
  accountLabel: string;
  today: string;
  initialDay?: string | null;
  onClose?: () => void;
}

const FALLBACK_RULE: OvertimeRule = {
  source: "default",
  workDay: {
    enableAfterOffDuty: true,
    startTime: 30,
    skipTimeByFrames: [],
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
    overtimeRedressBy: "vacation",
  },
};

function shiftMonth(monthKey: string, delta: number): string {
  const [y, m] = monthKey.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 + delta, 1));
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}`;
}

function monthTitle(monthKey: string): string {
  const [y, m] = monthKey.split("-").map(Number);
  return `${y}年${m}月`;
}

function shortDate(day: string): string {
  const parts = day.split("-");
  return parts.length === 3 ? `${parts[1]}月${parts[2]}日` : day;
}

function weekdayLabel(day: string): string {
  const idx = (new Date(`${day}T00:00:00Z`).getUTCDay() + 6) % 7;
  return `周${"一二三四五六日"[idx] ?? ""}`;
}

function appliedLabel(status: string): string {
  const upper = status.toUpperCase();
  if (upper === "RUNNING" || upper === "NEW") return "审批中";
  if (upper === "COMPLETED") return "已通过";
  return "已申请";
}

function roundTypeLabel(rt: OvertimeRule["workDay"]["roundType"]): string {
  switch (rt) {
    case "floor":
      return "向下取整";
    case "ceil":
      return "向上取整";
    case "round":
      return "四舍五入";
    case "none":
      return "精确计时";
  }
}

export function OvertimePanel({
  accountId,
  accountLabel,
  today,
  initialDay,
  onClose,
}: Props) {
  const todayMonth = today.slice(0, 7);
  const [activeMonth, setActiveMonth] = useState(
    initialDay && initialDay.length >= 7 ? initialDay.slice(0, 7) : todayMonth
  );
  const [rule, setRule] = useState<OvertimeRule>(FALLBACK_RULE);
  const [deptId, setDeptId] = useState("-1");
  const [templates, setTemplates] = useState<OvertimeTemplate[]>([]);
  const [selectedProcessCode, setSelectedProcessCode] = useState("");
  const [schema, setSchema] = useState<OvertimeFormSchema | null>(null);
  const [candidates, setCandidates] = useState<OvertimeCandidate[]>([]);
  const [appliedByDay, setAppliedByDay] = useState<Record<string, AppliedOvertimeRecord>>({});
  const [dedupWarning, setDedupWarning] = useState<string | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [reloadToken, setReloadToken] = useState(0);

  const [selectedDay, setSelectedDay] = useState<string | null>(initialDay ?? null);
  const [draft, setDraft] = useState<OvertimeDraft>({
    day: "",
    startText: "",
    endText: "",
    selectValues: {},
    extraTextValues: {},
    reason: "",
  });
  const [forecast, setForecast] = useState<OvertimeForecast | null>(null);
  const [forecasting, setForecasting] = useState(false);
  const [forecastError, setForecastError] = useState<string | null>(null);
  const [submission, setSubmission] = useState<SubmissionState>({ kind: "idle" });
  const [submittingLock, setSubmittingLock] = useState(false);
  const [validationError, setValidationError] = useState<string | null>(null);
  const [copiedNotice, setCopiedNotice] = useState(false);
  const preferredDayRef = useRef<string | null>(initialDay ?? null);
  const submittingRef = useRef(false);
  const templateReqSeqRef = useRef(0);

  useEffect(() => {
    if (initialDay) {
      preferredDayRef.current = initialDay;
      const m = initialDay.slice(0, 7);
      if (m !== activeMonth) {
        setActiveMonth(m);
      } else {
        const match = candidates.find((c) => c.day === initialDay);
        if (match) selectCandidate(match, schema, rule);
      }
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [initialDay]);

  const selectedTemplate = useMemo(
    () => templates.find((t) => t.processCode === selectedProcessCode) ?? templates[0] ?? null,
    [templates, selectedProcessCode]
  );

  const enrichedCandidates = useMemo(
    () =>
      candidates.map((c) => ({
        ...c,
        appliedRecord: appliedByDay[c.day] ?? c.appliedRecord,
      })),
    [candidates, appliedByDay]
  );

  const selectedCandidate = useMemo(
    () => enrichedCandidates.find((c) => c.day === selectedDay) ?? null,
    [enrichedCandidates, selectedDay]
  );

  const currentBreakdown = useMemo(
    () => calculateOvertimeDuration(draft.startText, draft.endText, rule.workDay),
    [draft.startText, draft.endText, rule.workDay]
  );

  const openUrl = useMemo(
    () => resolveOpenDingTalkUrl(accountId, selectedTemplate),
    [accountId, selectedTemplate]
  );

  const selectCandidate = (
    candidate: OvertimeCandidate,
    activeSchema: OvertimeFormSchema | null,
    activeRule: OvertimeRule
  ) => {
    setSelectedDay(candidate.day);
    setDraft(buildPrefilledDraft(candidate, activeSchema, activeRule));
    setSubmission((prev) => invalidateSubmission(prev));
    setValidationError(null);
  };

  // Load monthly overtime context
  useEffect(() => {
    let cancelled = false;
    async function load() {
      setLoading(true);
      setLoadError(null);
      setDedupWarning(null);
      try {
        const ctx = await loadOvertimeContext(accountId, activeMonth);
        if (cancelled) return;
        setRule(ctx.rule);
        setDeptId(ctx.deptId);
        setTemplates(ctx.templates);
        setSelectedProcessCode(ctx.selectedProcessCode ?? ctx.templates[0]?.processCode ?? "");
        setSchema(ctx.schema);
        setCandidates(ctx.candidates);
        setAppliedByDay(ctx.appliedByDay);
        setDedupWarning(ctx.dedupWarning);
        setLoadError(ctx.loadError);

        const preferred = preferredDayRef.current;
        const pick =
          (preferred && ctx.candidates.find((c) => c.day === preferred)) ||
          ctx.candidates.find((c) => !ctx.appliedByDay[c.day] && !c.appliedRecord) ||
          ctx.candidates[0] ||
          null;
        if (pick) {
          selectCandidate(pick, ctx.schema, ctx.rule);
        } else {
          setSelectedDay(null);
          setDraft({
            day: "",
            startText: "",
            endText: "",
            selectValues: {},
            extraTextValues: {},
            reason: "",
          });
        }
      } catch (err) {
        if (!cancelled) {
          setLoadError(String(err));
        }
      } finally {
        if (!cancelled) setLoading(false);
      }
    }
    void load();
    return () => {
      cancelled = true;
      templateReqSeqRef.current += 1;
    };
  }, [accountId, activeMonth, reloadToken]);

  const handleSelectTemplate = async (processCode: string) => {
    const tpl = templates.find((t) => t.processCode === processCode);
    if (!tpl || processCode === selectedProcessCode) return;
    const reqSeq = ++templateReqSeqRef.current;
    setSelectedProcessCode(processCode);
    setLoading(true);
    setLoadError(null);
    try {
      const detail = await overtimeSelectTemplate(accountId, tpl, activeMonth);
      if (reqSeq !== templateReqSeqRef.current) return;
      setSchema(detail.schema);
      setAppliedByDay(detail.appliedByDay);
      setDedupWarning(detail.dedupWarning);
      setLoadError(detail.loadError);
      if (selectedCandidate) {
        selectCandidate(selectedCandidate, detail.schema, rule);
      }
    } catch (err) {
      if (reqSeq !== templateReqSeqRef.current) return;
      setLoadError(String(err));
    } finally {
      if (reqSeq === templateReqSeqRef.current) {
        setLoading(false);
      }
    }
  };

  const selectKey = useMemo(
    () =>
      Object.entries(draft.selectValues)
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([k, v]) => `${k}=${v}`)
        .join("|"),
    [draft.selectValues]
  );

  // Debounced read-only forecast-process
  useEffect(() => {
    if (
      !selectedTemplate ||
      !schema ||
      !schema.isFullSupport ||
      !currentBreakdown
    ) {
      setForecasting(false);
      setForecast(null);
      setForecastError(null);
      return;
    }
    let cancelled = false;
    setForecasting(false);
    const timer = window.setTimeout(async () => {
      setForecasting(true);
      setForecastError(null);
      try {
        const res = await overtimeForecast(
          accountId,
          selectedTemplate.processCode,
          deptId,
          draft,
          schema
        );
        if (!cancelled) setForecast(res);
      } catch (err) {
        if (!cancelled) {
          setForecast(null);
          setForecastError(String(err));
        }
      } finally {
        if (!cancelled) setForecasting(false);
      }
    }, 350);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
      setForecasting(false);
    };
    // Intentionally exclude draft.reason so typing doesn't spam forecast;
    // backend uses internal placeholder when empty and never touches draft.reason.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accountId, selectedTemplate?.processCode, deptId, draft.startText, draft.endText, selectKey, schema]);

  const canRequestConfirm = useMemo(() => {
    if (!schema || !schema.isFullSupport) return false;
    if (submission.kind === "submitting") return false;
    if (!currentBreakdown) return false;
    if (!draft.reason.trim()) return false;
    if (forecast?.hasRequiredSelfSelect) return false;
    for (const f of schema.selectFields) {
      if (f.required && !(draft.selectValues[f.label] ?? "").trim()) return false;
    }
    for (const ex of schema.extraTextFields) {
      if (ex.required && !(draft.extraTextValues[ex.label] ?? "").trim()) return false;
    }
    return true;
  }, [schema, submission.kind, currentBreakdown, draft, forecast]);

  const updateDraft = (updater: (prev: OvertimeDraft) => OvertimeDraft) => {
    setDraft(updater);
    setSubmission((prev) => invalidateSubmission(prev));
    setValidationError(null);
  };

  const adjustTime = (isStart: boolean, deltaMinutes: number) => {
    const raw = isStart ? draft.startText : draft.endText;
    const parsed = parseBeijingDateTime(raw);
    if (parsed === null) return;
    const next = formatBeijingDateTime(parsed + deltaMinutes * 60_000);
    updateDraft((prev) => (isStart ? { ...prev, startText: next } : { ...prev, endText: next }));
  };

  const handleCopySummary = async () => {
    const text = formatOvertimeSummary(
      draft,
      schema,
      currentBreakdown,
      selectedTemplate?.name
    );
    try {
      await navigator.clipboard.writeText(text);
      setCopiedNotice(true);
      window.setTimeout(() => setCopiedNotice(false), 1800);
    } catch {
      setValidationError("复制到剪贴板失败，请手动选中复制。");
    }
  };

  const handleOpenDingTalk = async () => {
    if (!openUrl) return;
    try {
      await openExternalUrl(openUrl);
    } catch (err) {
      setValidationError(`打开钉钉失败：${String(err)}`);
    }
  };

  const handleCopyAndOpen = async () => {
    await handleCopySummary();
    await handleOpenDingTalk();
  };

  const handleRequestConfirm = () => {
    if (!schema) return;
    setValidationError(null);
    const res = requestSubmissionConfirmation(
      submission,
      draft,
      schema,
      forecast,
      rule.workDay
    );
    if (!res.ok) {
      setValidationError(res.error);
      return;
    }
    setSubmission(res.next);
  };

  const handleConfirmSubmit = async () => {
    if (submittingRef.current || !selectedTemplate) return;
    const began = beginConfirmedSubmit(submission);
    if (!began.ok) {
      setValidationError(began.error);
      return;
    }
    submittingRef.current = true;
    setSubmittingLock(true);
    setSubmission(began.next);
    try {
      const instanceId = await overtimeSubmitConfirmed(
        accountId,
        selectedTemplate.processCode,
        deptId,
        began.confirmation
      );
      setSubmission({ kind: "succeeded", instanceId });
      setAppliedByDay((prev) => ({
        ...prev,
        [began.confirmation.day]: {
          day: began.confirmation.day,
          instanceId: instanceId ?? "submitted",
          status: "RUNNING",
          title: selectedTemplate.name,
        },
      }));
    } catch (err) {
      setSubmission({
        kind: "failed",
        message: String(err),
        canFallbackToDingTalk: true,
      });
    } finally {
      submittingRef.current = false;
      setSubmittingLock(false);
    }
  };

  const framesText = rule.workDay.skipTimeByFrames.length
    ? rule.workDay.skipTimeByFrames.map((f) => `${f.startTime}–${f.endTime}`).join("、")
    : "无扣除时段";

  return (
    <div className="h-screen w-screen overflow-hidden bg-[#f3f5fa] dark:bg-slate-950 text-slate-800 dark:text-slate-100 flex flex-col p-4 gap-3 text-[13px] tabular-nums">
      {/* Header */}
      <header className="flex items-center gap-3 shrink-0">
        <span className="w-9 h-9 rounded-xl bg-linear-to-br from-amber-400 to-orange-500 text-white grid place-items-center shrink-0">
          <MoonStar size={18} />
        </span>
        <div className="min-w-0 flex-1">
          <h1 className="text-[19px] font-bold leading-tight">加班申请</h1>
          <p className="text-xs text-slate-500 dark:text-slate-400 truncate">
            {accountLabel} · 自动填充数据，原因由本人填写，二次确认后提交
          </p>
        </div>
        {loading && <span className="text-xs text-slate-500 dark:text-slate-400">读取中…</span>}
        <button
          type="button"
          disabled={loading || submission.kind === "submitting"}
          onClick={() => setReloadToken((v) => v + 1)}
          className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 disabled:opacity-40 cursor-pointer flex items-center gap-1.5 font-medium"
        >
          <RefreshCw size={13} className={loading ? "animate-spin" : ""} />
          刷新
        </button>
      </header>

      {loadError && (
        <div className="shrink-0 flex items-center gap-2 px-3 py-2 rounded-xl bg-orange-500/10 border border-orange-500/25 text-orange-600 dark:text-orange-400 text-xs">
          <AlertTriangle size={14} className="shrink-0" />
          <span>{loadError}</span>
        </div>
      )}

      {/* Main Content */}
      <div className="flex-1 min-h-0 grid grid-cols-[264px_minmax(0,1fr)] gap-3">
        {/* Left column */}
        <aside className="flex flex-col gap-2.5 min-h-0">
          <div className="flex-1 min-h-0 flex flex-col gap-2.5 p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800">
            <div className="flex items-center justify-between">
              <button
                type="button"
                disabled={loading}
                onClick={() => setActiveMonth((m) => shiftMonth(m, -1))}
                className="w-7 h-7 rounded-lg bg-slate-100 dark:bg-slate-800 grid place-items-center cursor-pointer disabled:opacity-40"
                aria-label="上个月"
              >
                <ChevronLeft size={14} />
              </button>
              <strong className="font-semibold text-sm">{monthTitle(activeMonth)}</strong>
              <button
                type="button"
                disabled={loading || activeMonth >= todayMonth}
                onClick={() => setActiveMonth((m) => shiftMonth(m, 1))}
                className="w-7 h-7 rounded-lg bg-slate-100 dark:bg-slate-800 grid place-items-center cursor-pointer disabled:opacity-40"
                aria-label="下个月"
              >
                <ChevronRight size={14} />
              </button>
            </div>

            <div className="flex items-center justify-between text-xs text-slate-500 dark:text-slate-400 pt-1 border-t border-slate-200/70 dark:border-slate-800">
              <span className="font-semibold">候选加班日</span>
              <span>{enrichedCandidates.length} 天</span>
            </div>

            {enrichedCandidates.length === 0 ? (
              <div className="flex-1 flex flex-col items-center justify-center text-center gap-2 text-xs text-slate-500 dark:text-slate-400 px-2">
                <CalendarClock size={22} />
                <span>
                  {loading
                    ? "正在扫描本月打卡记录…"
                    : `本月暂无满足起算门槛（≥${rule.workDay.startTime} 分钟）的加班记录`}
                </span>
              </div>
            ) : (
              <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-1.5">
                {enrichedCandidates.map((c) => {
                  const active = c.day === selectedDay;
                  return (
                    <button
                      key={c.day}
                      type="button"
                      onClick={() => selectCandidate(c, schema, rule)}
                      className={`w-full text-left p-2.5 rounded-xl transition cursor-pointer ${
                        active
                          ? "bg-orange-500 text-white"
                          : "bg-slate-100/80 dark:bg-slate-800/80 hover:bg-orange-500/12"
                      }`}
                    >
                      <div className="flex items-center gap-1.5">
                        <span className="font-semibold text-[13.5px]">{shortDate(c.day)}</span>
                        <span className={active ? "text-white/80 text-xs" : "text-slate-500 text-xs"}>
                          {weekdayLabel(c.day)}
                        </span>
                        <div className="ml-auto">
                          {c.appliedRecord ? (
                            <span
                              className={`text-[10.5px] font-semibold px-1.5 py-0.5 rounded-full ${
                                active
                                  ? "bg-white/20 text-white"
                                  : "bg-green-500/15 text-green-600 dark:text-green-400"
                              }`}
                            >
                              {appliedLabel(c.appliedRecord.status)}
                            </span>
                          ) : c.isLiveOngoing ? (
                            <span
                              className={`text-[10.5px] font-semibold px-1.5 py-0.5 rounded-full ${
                                active
                                  ? "bg-white/20 text-white"
                                  : "bg-orange-500/15 text-orange-600 dark:text-orange-400"
                              }`}
                            >
                              进行中
                            </span>
                          ) : null}
                        </div>
                      </div>
                      <div
                        className={`flex items-center justify-between text-xs mt-1 ${
                          active ? "text-white/90" : "text-slate-500 dark:text-slate-400"
                        }`}
                      >
                        <span className="flex items-center gap-1">
                          {c.startText.slice(11)}–{c.endText.slice(11)}
                          {c.isOvernight && (
                            <span
                              className={`text-[10px] px-1 rounded ${
                                active ? "bg-white/20" : "bg-indigo-500/15 text-indigo-500"
                              }`}
                            >
                              次日
                            </span>
                          )}
                        </span>
                        <span className="font-semibold">
                          {c.breakdown.effectiveMinutes}m · {formatRoundedHours(c.breakdown.roundedHours)}
                        </span>
                      </div>
                    </button>
                  );
                })}
              </div>
            )}
          </div>

          {/* Rule summary */}
          <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-1">
            <div className="flex items-center justify-between">
              <span className="text-xs font-semibold text-slate-500 dark:text-slate-400">加班计算规则</span>
              <span
                className={`text-[10.5px] font-semibold px-2 py-0.5 rounded-full ${
                  rule.source === "enterprise"
                    ? "bg-indigo-500/15 text-indigo-600 dark:text-indigo-400"
                    : "bg-slate-500/15 text-slate-500 dark:text-slate-400"
                }`}
              >
                {rule.source === "enterprise" ? "企业规则" : "默认规则"}
              </span>
            </div>
            <div className="text-[11.5px] text-slate-500 dark:text-slate-400">
              起算门槛：{rule.workDay.startTime} 分钟 · {roundTypeLabel(rule.workDay.roundType)}（步长{" "}
              {rule.workDay.stepValue.toFixed(1)}h）
            </div>
            <div className="text-[11.5px] text-slate-500 dark:text-slate-400 truncate" title={framesText}>
              扣除时段：{framesText}
            </div>
          </div>
        </aside>

        {/* Right column */}
        <section className="min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-2.5 pr-0.5">
          {/* Template card */}
          <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex items-center justify-between gap-3">
            <div className="min-w-0">
              <div className="text-[11px] font-semibold text-slate-500 dark:text-slate-400">审批模板</div>
              {templates.length > 1 ? (
                <select
                  aria-label="审批模板"
                  value={selectedProcessCode}
                  onChange={(e) => void handleSelectTemplate(e.target.value)}
                  className="mt-1 rounded-lg px-2 py-1 text-xs font-semibold bg-slate-100 dark:bg-slate-800 border border-slate-300/70 dark:border-slate-700"
                >
                  {templates.map((t) => (
                    <option key={t.processCode} value={t.processCode}>
                      {t.name}
                    </option>
                  ))}
                </select>
              ) : (
                <div className="font-semibold text-[13.5px] mt-0.5">
                  {selectedTemplate?.name ?? (loading ? "正在发现加班审批模板…" : "未找到加班审批模板")}
                </div>
              )}
            </div>
            {selectedTemplate && (
              <span className="shrink-0 text-[11px] px-2 py-0.5 rounded-full bg-slate-500/10 text-slate-500 dark:text-slate-400">
                {selectedTemplate.source === "attendance" ? "考勤加班模板" : "OA 检索模板"}
              </span>
            )}
          </div>

          {dedupWarning && (
            <div className="flex items-center gap-2 px-3 py-2 rounded-xl bg-slate-500/10 text-slate-600 dark:text-slate-400 text-xs">
              <Info size={13} className="shrink-0" />
              <span>{dedupWarning}</span>
            </div>
          )}

          {schema && !schema.isFullSupport && (
            <div className="p-3 rounded-2xl bg-orange-500/10 border border-orange-500/30 flex flex-col gap-2">
              <div className="flex items-center gap-1.5 text-orange-600 dark:text-orange-400 font-semibold">
                <AlertTriangle size={14} />
                当前模板需在钉钉客户端提交（已自动启用降级模式）
              </div>
              {schema.degradedReasons.map((r) => (
                <div key={r} className="text-xs text-slate-600 dark:text-slate-300">
                  • {r}
                </div>
              ))}
              <div>
                <button
                  type="button"
                  onClick={() => void handleCopyAndOpen()}
                  className="px-3 py-1.5 rounded-lg bg-orange-500 text-white text-xs font-semibold cursor-pointer inline-flex items-center gap-1.5"
                >
                  <ExternalLink size={13} />
                  复制摘要并在钉钉打开
                </button>
              </div>
            </div>
          )}

          {/* Time & Duration card */}
          <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-2.5">
            <div className="flex items-center justify-between">
              <strong className="font-semibold">加班时间区间</strong>
              {selectedCandidate && (
                <button
                  type="button"
                  onClick={() =>
                    updateDraft((prev) => ({
                      ...prev,
                      startText: selectedCandidate.startText,
                      endText: selectedCandidate.endText,
                    }))
                  }
                  className="text-xs text-orange-600 dark:text-orange-400 hover:underline cursor-pointer"
                >
                  恢复打卡时间
                </button>
              )}
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="flex flex-col gap-1">
                <label className="text-xs text-slate-500 dark:text-slate-400">
                  {schema?.dateRange?.startLabel ?? "开始时间"}
                </label>
                <div className="flex items-center gap-1">
                  <input
                    type="text"
                    value={draft.startText}
                    placeholder="yyyy-MM-dd HH:mm"
                    onChange={(e) => updateDraft((p) => ({ ...p, startText: e.target.value }))}
                    className="flex-1 min-w-0 px-2 py-1 rounded-lg bg-slate-100 dark:bg-slate-800 border border-slate-300/70 dark:border-slate-700 text-xs font-medium"
                  />
                  <button
                    type="button"
                    onClick={() => adjustTime(true, -15)}
                    className="px-1.5 py-1 rounded-md bg-slate-200/80 dark:bg-slate-800 text-[11px] cursor-pointer"
                  >
                    −15
                  </button>
                  <button
                    type="button"
                    onClick={() => adjustTime(true, 15)}
                    className="px-1.5 py-1 rounded-md bg-slate-200/80 dark:bg-slate-800 text-[11px] cursor-pointer"
                  >
                    +15
                  </button>
                </div>
              </div>
              <div className="flex flex-col gap-1">
                <label className="text-xs text-slate-500 dark:text-slate-400">
                  {schema?.dateRange?.endLabel ?? "结束时间"}
                </label>
                <div className="flex items-center gap-1">
                  <input
                    type="text"
                    value={draft.endText}
                    placeholder="yyyy-MM-dd HH:mm"
                    onChange={(e) => updateDraft((p) => ({ ...p, endText: e.target.value }))}
                    className="flex-1 min-w-0 px-2 py-1 rounded-lg bg-slate-100 dark:bg-slate-800 border border-slate-300/70 dark:border-slate-700 text-xs font-medium"
                  />
                  <button
                    type="button"
                    onClick={() => adjustTime(false, -15)}
                    className="px-1.5 py-1 rounded-md bg-slate-200/80 dark:bg-slate-800 text-[11px] cursor-pointer"
                  >
                    −15
                  </button>
                  <button
                    type="button"
                    onClick={() => adjustTime(false, 15)}
                    className="px-1.5 py-1 rounded-md bg-slate-200/80 dark:bg-slate-800 text-[11px] cursor-pointer"
                  >
                    +15
                  </button>
                </div>
              </div>
            </div>

            {currentBreakdown ? (
              <div className="grid grid-cols-4 gap-2">
                <div className="px-2.5 py-1.5 rounded-lg bg-slate-100/80 dark:bg-slate-800/80">
                  <div className="text-[10.5px] text-slate-500">原始时长</div>
                  <div className="font-semibold text-[13.5px]">{currentBreakdown.rawMinutes} 分钟</div>
                </div>
                <div className="px-2.5 py-1.5 rounded-lg bg-slate-100/80 dark:bg-slate-800/80">
                  <div className="text-[10.5px] text-slate-500 truncate">
                    {currentBreakdown.deductedFrames.length
                      ? `扣除（${currentBreakdown.deductedFrames.map((f) => `${f.startTime}–${f.endTime}`).join("、")}）`
                      : "扣除时段"}
                  </div>
                  <div className="font-semibold text-[13.5px]">−{currentBreakdown.skippedMinutes} 分钟</div>
                </div>
                <div className="px-2.5 py-1.5 rounded-lg bg-slate-100/80 dark:bg-slate-800/80">
                  <div className="text-[10.5px] text-slate-500">有效时长</div>
                  <div className="font-semibold text-[13.5px]">{currentBreakdown.effectiveMinutes} 分钟</div>
                </div>
                <div className="px-2.5 py-1.5 rounded-lg bg-orange-500/12">
                  <div className="text-[10.5px] text-slate-500">折算时长</div>
                  <div className="font-semibold text-[13.5px] text-orange-600 dark:text-orange-400">
                    {formatRoundedHours(currentBreakdown.roundedHours)}
                  </div>
                </div>
              </div>
            ) : (
              (draft.startText || draft.endText) && (
                <div className="text-xs text-orange-500">
                  时间格式须为 yyyy-MM-dd HH:mm，且结束时间晚于开始时间（支持跨午夜）。
                </div>
              )
            )}
          </div>

          {/* Dynamic Fields */}
          {schema && (schema.selectFields.length > 0 || schema.extraTextFields.length > 0) && (
            <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-2">
              <strong className="font-semibold">表单选项</strong>
              {schema.selectFields.map((field) => (
                <div key={field.id} className="flex items-center justify-between gap-3">
                  <span className="text-xs font-medium">
                    {field.label}
                    {field.required && <span className="text-red-500 ml-0.5">*</span>}
                  </span>
                  <select
                    aria-label={field.label}
                    value={draft.selectValues[field.label] ?? ""}
                    onChange={(e) =>
                      updateDraft((p) => ({
                        ...p,
                        selectValues: { ...p.selectValues, [field.label]: e.target.value },
                      }))
                    }
                    className="w-52 px-2 py-1 rounded-lg bg-slate-100 dark:bg-slate-800 border border-slate-300/70 dark:border-slate-700 text-xs"
                  >
                    {!field.required && <option value="">不填</option>}
                    {field.options.map((opt) => (
                      <option key={opt} value={opt}>
                        {opt}
                      </option>
                    ))}
                  </select>
                </div>
              ))}
              {schema.extraTextFields.map((extra) => (
                <div key={extra.id} className="flex items-center justify-between gap-3">
                  <span className="text-xs font-medium">
                    {extra.label}{" "}
                    <span className={extra.required ? "text-red-500" : "text-slate-400 text-[11px]"}>
                      {extra.required ? "*" : "选填"}
                    </span>
                  </span>
                  <input
                    type="text"
                    placeholder={extra.placeholder ?? (extra.required ? "请填写" : "留空则不提交")}
                    value={draft.extraTextValues[extra.label] ?? ""}
                    onChange={(e) =>
                      updateDraft((p) => ({
                        ...p,
                        extraTextValues: { ...p.extraTextValues, [extra.label]: e.target.value },
                      }))
                    }
                    className="w-56 px-2 py-1 rounded-lg bg-slate-100 dark:bg-slate-800 border border-slate-300/70 dark:border-slate-700 text-xs"
                  />
                </div>
              ))}
            </div>
          )}

          {/* Reason (ALWAYS blank initially, mandatory user input) */}
          <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-1.5">
            <div className="flex items-center gap-2">
              <strong className="font-semibold">{schema?.reasonField?.label ?? "加班原因"}</strong>
              <span
                className={`text-[10.5px] font-semibold px-2 py-0.5 rounded-full ${
                  draft.reason.trim()
                    ? "bg-green-500/15 text-green-600 dark:text-green-400"
                    : "bg-orange-500/15 text-orange-600 dark:text-orange-400"
                }`}
              >
                必填 · 由本人填写
              </span>
            </div>
            <textarea
              rows={3}
              value={draft.reason}
              onChange={(e) => updateDraft((p) => ({ ...p, reason: e.target.value }))}
              placeholder={schema?.reasonField?.placeholder ?? "请由本人填写具体加班事由（必填）"}
              className={`w-full rounded-xl p-2 text-xs bg-slate-50 dark:bg-slate-950 border outline-none resize-none ${
                draft.reason.trim()
                  ? "border-slate-300 dark:border-slate-700"
                  : "border-orange-400/70"
              }`}
            />
            <div className="text-[11px] text-slate-500 dark:text-slate-400">
              加班原因始终留空，由您本人填写具体事项；点击提交后还需二次确认才会发起审批。
            </div>
          </div>

          {/* Forecast Preview */}
          <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-2">
            <div className="flex items-center justify-between">
              <strong className="font-semibold">审批流预览</strong>
              {forecasting ? (
                <span className="text-xs text-slate-500">预演中…</span>
              ) : forecast ? (
                <span className={`text-xs font-medium ${forecast.success ? "text-green-600 dark:text-green-400" : "text-orange-500"}`}>
                  {forecast.success ? "预演通过" : "预演未返回完整节点"}
                </span>
              ) : null}
            </div>
            {forecast ? (
              <>
                {forecast.hasRequiredSelfSelect && (
                  <div className="flex items-center gap-2 px-2.5 py-2 rounded-lg bg-orange-500/12 text-orange-600 dark:text-orange-400 text-xs">
                    <AlertTriangle size={14} className="shrink-0" />
                    <span>当前流程包含必填自选审批人，当前版本暂不支持自动选人，请点击「在钉钉打开」完成提交。</span>
                  </div>
                )}
                {forecast.nodes.length === 0 ? (
                  <div className="text-xs text-slate-500">审批节点将按企业审批流自动路由。</div>
                ) : (
                  <div className="flex flex-col gap-1.5">
                    {forecast.nodes.map((node) => (
                      <div key={node.activityId} className="flex items-center gap-2 text-xs">
                        <span
                          className={`text-[10.5px] font-semibold px-1.5 py-0.5 rounded-full ${
                            node.kind === "cc"
                              ? "bg-teal-500/15 text-teal-600 dark:text-teal-400"
                              : "bg-indigo-500/15 text-indigo-600 dark:text-indigo-400"
                          }`}
                        >
                          {node.kind === "cc" ? "抄送" : node.kind === "approval" ? "审批" : "节点"}
                        </span>
                        <span className="font-medium">{node.name}</span>
                        {node.actors.length > 0 ? (
                          <span className="text-slate-500 dark:text-slate-400">
                            {node.actors.join("、")}
                          </span>
                        ) : node.targetSelect && node.required ? (
                          <span className="text-orange-500 font-semibold">需自选（必填）</span>
                        ) : null}
                      </div>
                    ))}
                  </div>
                )}
              </>
            ) : forecastError ? (
              <div className="text-xs text-slate-500">审批流预演暂不可用：{forecastError}</div>
            ) : (
              <div className="text-xs text-slate-500">选择候选加班日后自动预演审批人与抄送节点。</div>
            )}
          </div>

          {validationError && (
            <div className="flex items-center gap-2 px-3 py-2 rounded-xl bg-orange-500/12 text-orange-600 dark:text-orange-400 text-xs">
              <AlertTriangle size={14} className="shrink-0" />
              <span>{validationError}</span>
            </div>
          )}

          {submission.kind === "succeeded" && (
            <div className="p-3 rounded-2xl bg-green-500/12 border border-green-500/30 text-green-700 dark:text-green-400 flex flex-col gap-1">
              <div className="flex items-center gap-1.5 font-semibold">
                <CheckCircle2 size={15} />
                加班申请已提交到钉钉
              </div>
              {submission.instanceId && (
                <div className="text-xs select-text">审批实例编号：{submission.instanceId}</div>
              )}
            </div>
          )}

          {submission.kind === "failed" && (
            <div className="p-3 rounded-2xl bg-red-500/10 border border-red-500/30 flex flex-col gap-2">
              <div className="flex items-center gap-1.5 text-red-600 dark:text-red-400 font-semibold">
                <XCircle size={15} />
                提交失败：{submission.message}
              </div>
              <div>
                <button
                  type="button"
                  onClick={() => void handleCopyAndOpen()}
                  className="px-3 py-1.5 rounded-lg bg-orange-500 text-white text-xs font-semibold cursor-pointer inline-flex items-center gap-1.5"
                >
                  <ExternalLink size={13} />
                  复制摘要并在钉钉打开
                </button>
              </div>
            </div>
          )}
        </section>
      </div>

      {/* Footer Actions */}
      <footer className="shrink-0 flex items-center gap-2 pt-2 border-t border-slate-200/80 dark:border-slate-800">
        <button
          type="button"
          disabled={submission.kind === "submitting"}
          onClick={() => onClose?.()}
          className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 cursor-pointer font-medium disabled:opacity-40"
        >
          取消
        </button>
        <button
          type="button"
          disabled={!draft.startText || !draft.endText}
          onClick={() => void handleCopySummary()}
          className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 cursor-pointer font-medium inline-flex items-center gap-1.5 disabled:opacity-40"
        >
          {copiedNotice ? <Check size={13} /> : <Copy size={13} />}
          {copiedNotice ? "已复制摘要" : "复制加班摘要"}
        </button>
        <button
          type="button"
          disabled={!openUrl}
          onClick={() => void handleOpenDingTalk()}
          className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 cursor-pointer font-medium inline-flex items-center gap-1.5 disabled:opacity-40"
        >
          <ExternalLink size={13} />
          在钉钉打开
        </button>
        <div className="flex-1" />
        <button
          type="button"
          disabled={!canRequestConfirm}
          onClick={handleRequestConfirm}
          className="px-4 py-1.5 rounded-lg bg-orange-500 hover:bg-orange-600 text-white font-semibold cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
        >
          {submission.kind === "submitting" ? "提交中…" : "提交加班申请"}
        </button>
      </footer>

      {/* Secondary Confirmation Modal */}
      {submission.kind === "awaitingConfirmation" && (
        <div className="fixed inset-0 z-50 bg-black/45 grid place-items-center p-4">
          <div className="w-full max-w-md rounded-2xl bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-700 shadow-2xl p-5 flex flex-col gap-3">
            <div className="flex items-center gap-2 text-orange-600 dark:text-orange-400 font-bold text-base">
              <ShieldCheck size={18} />
              二次确认 · 提交加班申请
            </div>
            <p className="text-xs text-slate-500 dark:text-slate-400">
              请最后核对以下加班申请信息。点击「确认提交到钉钉」后将正式发起审批单。
            </p>
            <pre className="whitespace-pre-wrap text-xs p-3 rounded-xl bg-slate-100 dark:bg-slate-800 select-text font-sans">
              {submission.confirmation.summaryText}
            </pre>
            {forecast && forecast.nodes.length > 0 && (
              <div className="text-xs text-slate-500 dark:text-slate-400">
                审批路径：
                {forecast.nodes
                  .map((n) => `${n.kind === "cc" ? "抄送" : "审批"}：${n.name}`)
                  .join(" → ")}
              </div>
            )}
            <div className="flex justify-end gap-2 pt-1">
              <button
                type="button"
                disabled={submittingLock}
                onClick={() => setSubmission({ kind: "idle" })}
                className="px-3 py-1.5 rounded-lg bg-slate-200 dark:bg-slate-800 font-medium cursor-pointer disabled:opacity-40"
              >
                返回修改
              </button>
              <button
                type="button"
                disabled={submittingLock}
                onClick={() => void handleConfirmSubmit()}
                className="px-4 py-1.5 rounded-lg bg-orange-500 hover:bg-orange-600 text-white font-semibold cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
              >
                {submittingLock ? "提交中…" : "确认提交到钉钉"}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
