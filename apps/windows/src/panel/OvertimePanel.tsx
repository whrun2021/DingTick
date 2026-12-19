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
  overtimeDraftChanged,
  overtimeHistory,
  overtimeSubmitConfirmed,
} from "../bridge/client";
import {
  beginConfirmedSubmit,
  buildPrefilledDraft,
  calculateOvertimeDuration,
  formatBeijingDateTime,
  formatOvertimeSummary,
  formatRoundedHours,
  syncDay,
  draftRule,
  historyReview,
  hasEdits,
  hasEnteredText,
  submissionResult,
  defaultSelectValues,
  serializeOvertimeFormValues,
  parseBeijingDateTime,
  requestSubmissionConfirmation,
  resolveOpenDingTalkUrl,
  type SubmissionState,
} from "../overtime/logic";
import type {
  OvertimeHistory,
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
  navigation: number;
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

export function OvertimePanel({ accountId, accountLabel, today, initialDay, navigation, onClose }: Props) {
  const todayMonth = today.slice(0, 7);
  const [activeMonth, setActiveMonth] = useState(
    initialDay && initialDay.length >= 7 ? initialDay.slice(0, 7) : todayMonth
  );
  const [rule, setRule] = useState<OvertimeRule>(FALLBACK_RULE);
  const [deptId, setDeptId] = useState("");
  const [templates, setTemplates] = useState<OvertimeTemplate[]>([]);
  const [selectedProcessCode, setSelectedProcessCode] = useState("");
  const [schema, setSchema] = useState<OvertimeFormSchema | null>(null);
  const [candidates, setCandidates] = useState<OvertimeCandidate[]>([]);
  const [generation, setGeneration] = useState(0);
  const [errors, setErrors] = useState<string[]>([]);
  const [history, setHistory] = useState<OvertimeHistory>({
    records: [],
    state: "unknown",
    historyTruncated: false,
  });
  const [checkedMonth, setCheckedMonth] = useState("");
  const [ack, setAck] = useState(false);
  const [recheck, setRecheck] = useState(0);
  const verifying = useRef(false);
  const requestedCode = useRef<string | undefined>(undefined);
  const dialog = useRef<HTMLDialogElement>(null);
  const previewRevision = useRef(0);
  const draftVersion = useRef(0);
  const versionSync = useRef<Promise<boolean>>(Promise.resolve(false));
  const advanceVersion = (generation: number) => {
    const version = ++draftVersion.current;
    versionSync.current = overtimeDraftChanged(generation, version).then(
      () => true,
      () => false
    );
  };
  const lastValidDay = useRef("");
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
  const initialDraft = useRef(draft);
  const installDraft = (value: OvertimeDraft) => {
    initialDraft.current = structuredClone(value);
    setDraft(value);
  };
  const [forecast, setForecast] = useState<OvertimeForecast | null>(null);
  const [forecasting, setForecasting] = useState(false);
  const [forecastError, setForecastError] = useState<string | null>(null);
  const [submission, setSubmission] = useState<SubmissionState>({ kind: "idle" });
  const [submittingLock, setSubmittingLock] = useState(false);
  const [validationError, setValidationError] = useState<string | null>(null);
  const [copiedNotice, setCopiedNotice] = useState(false);
  const preferredDayRef = useRef<string | null>(initialDay?.length === 10 ? initialDay : null);
  const submittingRef = useRef(false);
  const templateReqSeqRef = useRef(0);

  const selectedTemplate = templates.find((t) => t.processCode === selectedProcessCode) ?? null;
  const openUrl = resolveOpenDingTalkUrl(accountId, selectedTemplate);
  const month = draft.day.slice(0, 7) || activeMonth;
  const ready = checkedMonth === month;
  const enrichedCandidates = candidates.map((c) => ({
    ...c,
    appliedRecord: history.records.find((r) => r.day === c.day) ?? null,
  }));
  const selectedCandidate = candidates.find((c) => c.day === selectedDay);
  const activeRule = draftRule(draft, rule);
  const currentBreakdown = useMemo(
    () => calculateOvertimeDuration(draft.startText, draft.endText, activeRule),
    [draft, activeRule]
  );
  const review = historyReview(history, draft);
  const dedupWarning = ready ? review.conflict || review.warning : "正在核验历史申请…";
  const unresolved = history.records.filter(
    (r) => ["PENDING", "SENDING"].includes(r.status) && r.day.startsWith(month)
  );
  const pending = unresolved.length > 0;
  const context = { accountId, corpId: accountId.split(":")[0], deptId, month, generation, history };
  const invalidate = () => {
    advanceVersion(generation);
    ++previewRevision.current;
    setForecast(null);
    setForecastError(null);
    setForecasting(false);
    setSubmission({ kind: "idle" });
    setValidationError(null);
    setAck(false);
    setCopiedNotice(false);
  };
  const mayDiscard = () =>
    !submittingRef.current &&
    (!hasEdits(draft, initialDraft.current) ||
      submission.kind === "succeeded" ||
      window.confirm("当前加班申请的所有修改将丢失，是否继续？"));
  const reload = (target = activeMonth, preferred: string | null = null, code?: string) => {
    if (!mayDiscard()) return;
    ++templateReqSeqRef.current;
    invalidate();
    setLoading(true);
    setSchema(null);
    setTemplates([]);
    setDeptId("");
    setSelectedProcessCode("");
    setCandidates([]);
    setSelectedDay(null);
    setErrors([]);
    setLoadError(null);
    installDraft({ day: "", startText: "", endText: "", reason: "", selectValues: {}, extraTextValues: {} });
    setCheckedMonth("");
    setHistory({ records: [], state: "unknown", historyTruncated: false });
    preferredDayRef.current = preferred;
    requestedCode.current = code;
    verifying.current = false;
    setActiveMonth(target);
    setReloadToken((n) => n + 1);
  };
  const selectCandidate = (c: OvertimeCandidate) => {
    if (submittingRef.current) return;
    document.getElementById("candidate-" + c.day)?.focus();
    if (c.day === selectedDay || !mayDiscard()) return;
    lastValidDay.current = c.day;
    invalidate();
    setSelectedDay(c.day);
    installDraft(buildPrefilledDraft(c, schema, rule));
  };
  const updateDraft = (update: (prev: OvertimeDraft) => OvertimeDraft) => {
    if (submittingRef.current) return;
    const next = syncDay(update(draft));
    if (next.day && lastValidDay.current && next.day !== lastValidDay.current && hasEnteredText(draft)) {
      if (!mayDiscard()) return;
      next.reason = "";
      next.extraTextValues = {};
    }
    if (next.day) lastValidDay.current = next.day;
    invalidate();
    setDraft(next);
  };

  useEffect(() => {
    if (!navigation || !initialDay || submittingRef.current) return;
    const match = candidates.find((c) => c.day === initialDay);
    if (match) selectCandidate(match);
    else reload(initialDay.slice(0, 7), initialDay.length === 10 ? initialDay : null);
  }, [navigation]);

  useEffect(() => {
    const seq = ++templateReqSeqRef.current;
    loadOvertimeContext(accountId, activeMonth, requestedCode.current)
      .then((ctx) => {
        if (seq !== templateReqSeqRef.current) return;
        advanceVersion(ctx.generation);
        setGeneration(ctx.generation);
        setRule(ctx.rule);
        setDeptId(ctx.deptId);
        setTemplates(ctx.templates);
        setSelectedProcessCode(ctx.selectedProcessCode ?? "");
        setSchema(ctx.schema);
        setHistory(ctx.history);
        setCheckedMonth(activeMonth);
        setCandidates(ctx.candidates);
        setLoadError(ctx.loadError);
        setErrors(ctx.attendanceErrors);
        const target = preferredDayRef.current;
        const pick = target
          ? ctx.candidates.find((c) => c.day === target)
          : (ctx.candidates.find((c) => !ctx.history.records.some((r) => r.day === c.day)) ??
            ctx.candidates[0]);
        lastValidDay.current = pick?.day ?? "";
        setSelectedDay(pick?.day ?? null);
        installDraft(
          pick
            ? buildPrefilledDraft(pick, ctx.schema, ctx.rule)
            : {
                day: "",
                startText: "",
                endText: "",
                reason: "",
                extraTextValues: {},
                selectValues: ctx.schema ? defaultSelectValues(ctx.schema, ctx.rule.workDay) : {},
              }
        );
        if (target && !pick) setValidationError(target + " 无候选记录，请核对考勤或手动填写");
        if (pick) requestAnimationFrame(() => document.getElementById("candidate-" + pick.day)?.focus());
      })
      .catch((err) => {
        if (seq === templateReqSeqRef.current) setLoadError(String(err));
      })
      .finally(() => {
        if (seq === templateReqSeqRef.current) setLoading(false);
      });
    return () => {
      ++templateReqSeqRef.current;
    };
  }, [accountId, activeMonth, reloadToken]);

  const verifyHistory = () => {
    if (submittingRef.current) return;
    invalidate();
    verifying.current = true;
    setCheckedMonth("");
    setRecheck((v) => v + 1);
  };
  useEffect(() => {
    if (loading || !schema || ready) return;
    const seq = templateReqSeqRef.current;
    let cancelled = false;
    const verify = verifying.current;
    verifying.current = false;
    setCheckedMonth("");
    overtimeHistory(accountId, selectedProcessCode, generation, month, verify)
      .then((result) => {
        if (cancelled || seq !== templateReqSeqRef.current) return;
        if (verify && (result.state === "partial" || result.state === "unknown")) {
          const retained = unresolved.filter(
            (r) => !result.records.some((other) => other.startMs === r.startMs && other.endMs === r.endMs)
          );
          if (retained.length) {
            setValidationError("历史尚未完整核实，请稍后再次核实");
            setCheckedMonth(month);
            return;
          }
        }
        setHistory(result);
        setCheckedMonth(month);
        if (verify)
          setValidationError(
            result.records.some((r) => ["SENDING", "PENDING"].includes(r.status) && r.day.startsWith(month))
              ? "结果待核实，请稍后再次核实"
              : "历史已更新，请核对时段"
          );
      })
      .catch((err) => {
        if (!cancelled && seq === templateReqSeqRef.current) setValidationError(String(err));
      });
    return () => {
      cancelled = true;
    };
  }, [accountId, month, generation, schema, loading, ready, recheck]);

  useEffect(() => {
    if (
      loading ||
      !ready ||
      !schema?.isFullSupport ||
      !currentBreakdown ||
      !deptId ||
      deptId === "-1" ||
      submittingRef.current
    )
      return;
    const rev = ++previewRevision.current;
    const version = draftVersion.current;
    setForecasting(true);
    const timer = window.setTimeout(async () => {
      try {
        if (!(await versionSync.current)) throw new Error("无法同步草稿，请刷新");
        if (rev !== previewRevision.current || version !== draftVersion.current) return;
        const result = await overtimeForecast(
          accountId,
          selectedProcessCode,
          deptId,
          syncDay(draft, true),
          schema,
          generation,
          version
        );
        if (rev === previewRevision.current) setForecast(result);
      } catch (err) {
        if (rev === previewRevision.current) setForecastError(String(err));
      } finally {
        if (rev === previewRevision.current) setForecasting(false);
      }
    }, 350);
    return () => {
      ++previewRevision.current;
      window.clearTimeout(timer);
    };
  }, [accountId, selectedProcessCode, generation, deptId, draft, schema, ready, loading]);

  const disabledReason = (() => {
    if (submittingLock) return "提交中，请勿重复操作";
    if (submission.kind === "succeeded") return "已提交到钉钉";
    if (loading) return "正在加载模板与考勤";
    if (!schema?.isFullSupport || schema.processCode !== selectedProcessCode) return "需在钉钉中打开";
    if (!deptId || deptId === "-1") return "部门未知，请刷新核实";
    if (!ready) return "正在核验历史申请";
    if (pending) return "结果待核实，暂不可重提";
    if (!currentBreakdown) return "请填写有效起止时间，最长 31 天";
    if (review.conflict) return review.conflict;
    if (!currentBreakdown.meetsThreshold) return "未达到起算门槛 " + activeRule.startTime + " 分钟";
    if (!currentBreakdown.roundedHours) return "扣除或取整后时长为零";
    if (!draft.reason.trim()) return "请填写加班原因";
    const payload = serializeOvertimeFormValues(draft, schema, false);
    if (!payload.ok) return payload.error;
    if (submission.kind === "failed") return "提交失败，请修改表单或在钉钉中打开";
    if (forecastError || forecast?.success === false) return "预演失败，请刷新或在钉钉中打开";
    if (forecasting || !forecast) return "审批流预演中";
    if (forecast.hasRequiredSelfSelect) return "需自选审批人，请在钉钉中打开";
    return "";
  })();
  const canRequestConfirm = !disabledReason;
  useEffect(() => {
    if (submission.kind !== "awaitingConfirmation") return;
    const modal = dialog.current;
    if (!modal) return;
    const opener = document.activeElement as HTMLElement | null;
    const trap = (event: KeyboardEvent) => {
      if (event.key !== "Tab") return;
      const controls = Array.from(modal.querySelectorAll<HTMLElement>("button:enabled,input:enabled"));
      const first = controls[0],
        last = controls[controls.length - 1];
      if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last?.focus();
      }
      if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first?.focus();
      }
    };
    modal.addEventListener("keydown", trap);
    modal.showModal();
    return () => {
      modal.removeEventListener("keydown", trap);
      modal.close();
      opener?.focus();
    };
  }, [submission.kind]);

  const adjustTime = (isStart: boolean, deltaMinutes: number) => {
    const raw = isStart ? draft.startText : draft.endText;
    const parsed = parseBeijingDateTime(raw);
    if (parsed === null) return;
    const next = formatBeijingDateTime(parsed + deltaMinutes * 60_000);
    updateDraft((prev) => (isStart ? { ...prev, startText: next } : { ...prev, endText: next }));
  };

  const handleCopySummary = async () => {
    if (!currentBreakdown) {
      setValidationError("请先核实起止时间");
      return false;
    }
    const rev = previewRevision.current;
    const text = formatOvertimeSummary(
      syncDay(draft, true),
      schema,
      currentBreakdown,
      selectedTemplate?.name
    );
    try {
      await navigator.clipboard.writeText(text);
      if (rev !== previewRevision.current) return false;
      setCopiedNotice(true);
      setValidationError("摘要已复制");
      window.setTimeout(() => {
        if (rev === previewRevision.current) setCopiedNotice(false);
      }, 1800);
      return true;
    } catch {
      if (rev !== previewRevision.current) return false;
      setCopiedNotice(false);
      setValidationError("复制到剪贴板失败，请手动选中复制。");
    }
  };

  const handleOpenDingTalk = async (copied = false) => {
    const rev = previewRevision.current;
    const prefix = copied ? "已复制摘要 · " : "";
    if (!openUrl || pending || review.conflict || submittingRef.current) return;
    try {
      await openExternalUrl(openUrl);
      if (rev === previewRevision.current) setValidationError(prefix + "已请求打开钉钉");
    } catch (err) {
      if (rev === previewRevision.current) setValidationError(prefix + `打开钉钉失败：${String(err)}`);
    }
  };

  const handleCopyAndOpen = async () => {
    const rev = previewRevision.current;
    if ((await handleCopySummary()) && rev === previewRevision.current && !submittingRef.current)
      await handleOpenDingTalk(true);
  };

  const handleRequestConfirm = () => {
    if (!schema || !canRequestConfirm) return;
    setAck(false);
    setValidationError(null);
    const res = requestSubmissionConfirmation(
      submission,
      draft,
      schema,
      forecast,
      activeRule,
      context,
      draftVersion.current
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
    const snap = began.confirmation;
    if (
      !canRequestConfirm ||
      snap.draftVersion !== draftVersion.current ||
      (review.warning && !ack) ||
      JSON.stringify([snap.context, snap.schema, snap.draft, snap.forecast]) !==
        JSON.stringify([context, schema, syncDay(draft, true), forecast])
    ) {
      invalidate();
      return;
    }
    submittingRef.current = true;
    setSubmittingLock(true);
    setSubmission(began.next);
    const seq = templateReqSeqRef.current;
    try {
      const outcome = await submissionResult(
        overtimeSubmitConfirmed(snap.context.accountId, snap.schema.processCode, snap.context.deptId, snap, ack)
      );
      if (seq !== templateReqSeqRef.current) return;
      setForecast(null);
      if (outcome.status === "failed") {
        setSubmission({ kind: "failed", message: outcome.message, canFallbackToDingTalk: true });
        setValidationError("提交失败：" + outcome.message);
        return;
      }
      const id = outcome.status === "submitted" ? outcome.instanceId : null;
      setSubmission(id ? { kind: "succeeded", instanceId: id } : { kind: "idle" });
      setHistory((prev) => ({
        ...prev,
        records: [
          {
            day: snap.day,
            startMs: parseBeijingDateTime(snap.startText)!,
            endMs: parseBeijingDateTime(snap.endText)!,
            instanceId: id ?? "",
            status: id ? "SUBMITTED" : "PENDING",
            title: snap.schema.name,
          },
          ...prev.records,
        ],
      }));
      if (id) setCheckedMonth("");
    } finally {
      submittingRef.current = false;
      setSubmittingLock(false);
    }
  };

  const framesText = activeRule.skipTimeByFrames.length
    ? activeRule.skipTimeByFrames.map((f) => `${f.startTime}–${f.endTime}`).join("、")
    : "无扣除时段";

  return (
    <div className="h-screen w-screen overflow-hidden bg-[#f3f5fa] dark:bg-slate-950 text-slate-800 dark:text-slate-100 flex flex-col p-4 gap-3 text-[13px] tabular-nums">
      <fieldset disabled={submittingLock || loading} className="contents">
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
            onClick={() => reload(activeMonth, selectedDay)}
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

        {errors.length > 0 && (
          <div className="text-xs text-orange-700 dark:text-orange-300 max-h-16 overflow-auto">
            考勤缺段 · {errors.join("；")}{" "}
            <button className="underline" onClick={() => reload(activeMonth, selectedDay)}>
              重试缺段
            </button>
          </div>
        )}
        {/* Main Content */}
        <div className="flex-1 min-h-0 grid grid-cols-[clamp(222px,29vw,264px)_minmax(0,1fr)] gap-3">
          {/* Left column */}
          <aside className="flex flex-col gap-2.5 min-h-0">
            <div className="flex-1 min-h-0 flex flex-col gap-2.5 p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800">
              <div className="flex items-center justify-between">
                <button
                  type="button"
                  disabled={loading}
                  onClick={() => reload(shiftMonth(activeMonth, -1))}
                  className="w-7 h-7 rounded-lg bg-slate-100 dark:bg-slate-800 grid place-items-center cursor-pointer disabled:opacity-40"
                  aria-label="上个月"
                >
                  <ChevronLeft size={14} />
                </button>
                <strong className="font-semibold text-sm">{monthTitle(activeMonth)}</strong>
                <button
                  type="button"
                  disabled={loading || activeMonth >= todayMonth}
                  onClick={() => reload(shiftMonth(activeMonth, 1))}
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
                      : errors.length
                        ? "考勤不完整，请重试缺段"
                        : `本月暂无满足起算门槛（≥${activeRule.startTime} 分钟）的加班记录`}
                  </span>
                </div>
              ) : (
                <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-1.5">
                  {enrichedCandidates.map((c) => {
                    const active = c.day === selectedDay;
                    return (
                      <button
                        key={c.day}
                        id={"candidate-" + c.day}
                        type="button"
                        onClick={() => selectCandidate(c)}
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
                            <span className="text-[11px] font-semibold px-1.5 py-0.5 rounded-full bg-current/10">
                              {c.appliedRecord?.status === "SUBMITTED"
                                ? "已提交"
                                : c.appliedRecord && ["PENDING", "SENDING"].includes(c.appliedRecord.status)
                                  ? "核验未知"
                                  : c.appliedRecord
                                    ? "已申请"
                                    : review.incomplete || !ready || month !== activeMonth
                                      ? "核验未知"
                                      : "未申请"}
                            </span>
                          </div>
                        </div>
                        {history.records
                          .filter((r) => r.day === c.day)
                          .map((r) => (
                            <div key={r.instanceId + r.startMs} className="text-[11px] mt-1">
                              审批时段 · {formatBeijingDateTime(r.startMs).slice(11)} –{" "}
                              {formatBeijingDateTime(r.endMs).slice(
                                r.day === formatBeijingDateTime(r.endMs).slice(0, 10) ? 11 : 5
                              )}
                            </div>
                          ))}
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
                起算门槛：{activeRule.startTime} 分钟 · {roundTypeLabel(activeRule.roundType)}（步长{" "}
                {activeRule.stepValue.toFixed(1)}h）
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
                    onChange={(e) => reload(activeMonth, selectedDay, e.target.value)}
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
              <div className="flex items-center gap-2 px-3 py-2 rounded-xl bg-orange-500/10 text-orange-700 dark:text-orange-300 text-xs whitespace-pre-wrap">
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
                <strong className="font-semibold">自动填充 · 时间可微调</strong>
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
              <div className="grid grid-cols-[repeat(auto-fit,minmax(223px,1fr))] gap-3">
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
                <div className="grid grid-cols-2 min-[880px]:grid-cols-4 gap-2">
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
                    <div className="font-semibold text-[13.5px]">
                      {currentBreakdown.effectiveMinutes} 分钟
                    </div>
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
                  需你填写 · 必填
                </span>
              </div>
              <textarea
                rows={3}
                value={draft.reason}
                onChange={(e) => updateDraft((p) => ({ ...p, reason: e.target.value }))}
                placeholder={schema?.reasonField?.placeholder ?? "请由本人填写具体加班事由（必填）"}
                className={`w-full rounded-xl p-2 text-xs bg-slate-50 dark:bg-slate-950 border outline-none resize-none ${
                  draft.reason.trim() ? "border-slate-300 dark:border-slate-700" : "border-orange-400/70"
                }`}
              />
              <div className="text-[11px] text-slate-500 dark:text-slate-400">
                系统不会代填原因。请填写具体事项，核对后再确认提交。
              </div>
            </div>

            {/* Forecast Preview */}
            <div className="p-3 rounded-2xl bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-800 flex flex-col gap-2">
              <div className="flex items-center justify-between">
                <strong className="font-semibold">审批流预览</strong>
                {forecasting ? (
                  <span className="text-xs text-slate-500">预演中…</span>
                ) : forecast ? (
                  <span
                    className={`text-xs font-medium ${forecast.success ? "text-green-600 dark:text-green-400" : "text-orange-500"}`}
                  >
                    {forecast.success ? "预演通过" : "预演未返回完整节点"}
                  </span>
                ) : null}
              </div>
              {forecast ? (
                <>
                  {forecast.hasRequiredSelfSelect && (
                    <div className="flex items-center gap-2 px-2.5 py-2 rounded-lg bg-orange-500/12 text-orange-600 dark:text-orange-400 text-xs">
                      <AlertTriangle size={14} className="shrink-0" />
                      <span>
                        当前流程包含必填自选审批人，当前版本暂不支持自动选人，请点击「在钉钉打开」完成提交。
                      </span>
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

        <div
          role="status"
          className="shrink-0 max-h-24 overflow-auto text-xs whitespace-pre-wrap break-words"
        >
          {pending && (
            <div className="rounded-lg p-2 bg-amber-500/15 text-amber-800 dark:text-amber-200 font-semibold">
              结果待核实 · 请勿重复提交{" "}
              {unresolved
                .map((r) => formatBeijingDateTime(r.startMs) + " – " + formatBeijingDateTime(r.endMs))
                .join("、")}{" "}
              <button disabled={!ready} className="underline" onClick={verifyHistory}>
                核实历史状态
              </button>
            </div>
          )}
          {validationError && <div>{validationError}</div>}
          {ready && !pending && review.warning && (
            <div className="text-orange-700 dark:text-orange-300">{review.warning}</div>
          )}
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
            disabled={!currentBreakdown}
            onClick={() => void handleCopySummary()}
            className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 cursor-pointer font-medium inline-flex items-center gap-1.5 disabled:opacity-40"
          >
            {copiedNotice ? <Check size={13} /> : <Copy size={13} />}
            {copiedNotice ? "已复制摘要" : "复制加班摘要"}
          </button>
          <button
            type="button"
            disabled={!openUrl || pending || !!review.conflict || loading}
            onClick={() => void handleOpenDingTalk()}
            className="px-3 py-1.5 rounded-lg bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 cursor-pointer font-medium inline-flex items-center gap-1.5 disabled:opacity-40"
          >
            <ExternalLink size={13} />
            在钉钉打开
          </button>
          <div className="flex-1 text-xs text-right max-h-14 overflow-auto">{disabledReason}</div>
          <button
            type="button"
            disabled={!canRequestConfirm}
            onClick={handleRequestConfirm}
            className="px-4 py-1.5 rounded-lg bg-orange-500 hover:bg-orange-600 text-white font-semibold cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
          >
            {submission.kind === "submitting" ? "提交中…" : "提交加班申请"}
          </button>
        </footer>
      </fieldset>
      {/* Secondary Confirmation Modal */}
      {submission.kind === "awaitingConfirmation" && (
        <dialog
          ref={dialog}
          aria-label="确认加班申请"
          className="m-auto bg-transparent text-inherit backdrop:bg-black/45"
          onCancel={() => setSubmission({ kind: "idle" })}
        >
          <div className="w-[480px] max-w-[90vw] max-h-[86vh] rounded-2xl bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-700 shadow-2xl p-5 flex flex-col gap-3">
            <div className="flex items-center gap-2 text-orange-600 dark:text-orange-400 font-bold text-base">
              <ShieldCheck size={18} />
              二次确认 · 提交加班申请
            </div>
            <p className="text-xs text-slate-500 dark:text-slate-400">
              请最后核对以下加班申请信息。点击「确认提交到钉钉」后将正式发起审批单。
            </p>
            <div className="overflow-y-auto min-h-0 break-all flex flex-col gap-3 text-xs">
              <pre className="whitespace-pre-wrap text-xs p-3 rounded-xl bg-slate-100 dark:bg-slate-800 select-text font-sans">
                {submission.confirmation.summaryText}
              </pre>
              {submission.confirmation.forecast.nodes.map((n) => (
                <div key={n.activityId}>
                  <b>
                    {n.kind === "cc" ? "抄送" : "审批"} · {n.name}
                  </b>{" "}
                  {n.actors.length} 人　{n.actors.join("、")}
                </div>
              ))}
              <div>
                抄送共{" "}
                {submission.confirmation.forecast.nodes
                  .filter((n) => n.kind === "cc")
                  .reduce((a, n) => a + n.actors.length, 0)}{" "}
                人
              </div>
              <div>
                历史核验 ·{" "}
                {
                  {
                    unknown: "未知",
                    partial: "部分完成",
                    verifiedEmpty: "未发现申请",
                    verifiedWithRecords: "已核验，有历史申请",
                  }[submission.confirmation.context.history.state]
                }
              </div>
              {review.warning && (
                <label className="bg-orange-500/15 text-orange-800 dark:text-orange-200 p-3 rounded-xl whitespace-pre-wrap">
                  <input type="checkbox" checked={ack} onChange={(e) => setAck(e.target.checked)} />{" "}
                  {review.warning}
                  {"\n"}我已核对，确认没有重复提交
                </label>
              )}
            </div>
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
                disabled={submittingLock || !canRequestConfirm || (!!review.warning && !ack)}
                onClick={() => void handleConfirmSubmit()}
                className="px-4 py-1.5 rounded-lg bg-orange-500 hover:bg-orange-600 text-white font-semibold cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
              >
                {submittingLock ? "提交中…" : "确认提交到钉钉"}
              </button>
            </div>
          </div>
        </dialog>
      )}
    </div>
  );
}
