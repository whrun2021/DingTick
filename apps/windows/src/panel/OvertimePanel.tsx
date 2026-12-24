import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  AlertTriangle,
  CalendarClock,
  Check,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  ChevronsUpDown,
  Copy,
  ExternalLink,
  Info,
  MoonStar,
  RefreshCw,
  ShieldCheck,
  XCircle,
} from "lucide-react";
import { useEffect, useImperativeHandle, useMemo, useRef, useState, type Ref } from "react";
import {
  BRAND_ICON_STYLE,
  BTN_PROMINENT,
  BTN_SECONDARY,
  BTN_TINTED_BLUE,
  BTN_WARNING,
  DESKTOP_COLORS,
  DESKTOP_PALETTE,
  INPUT_CLASS,
  OPTION_CLASS,
  SELECTED_PILL_STYLE,
  glassCardStyle,
  statusPillStyle,
} from "../skins/desktopTheme";
import {
  isTauriRuntime,
  loadCachedOvertimeContext,
  loadOvertimeContext,
  openExternalUrl,
  overtimeForecast,
  overtimeDraftChanged,
  overtimeHistory,
  overtimeSubmitConfirmed,
} from "../bridge/client";
import {
  beginConfirmedSubmit,
  buildForecastKey,
  buildPrefilledDraft,
  calculateOvertimeDuration,
  formatBeijingDateTime,
  formatOvertimeSummary,
  formatRoundedHours,
  syncDay,
  draftRule,
  historyReview,
  pendingReservations,
  hasEdits,
  hasEnteredText,
  submissionResult,
  manualDraft,
  updateRuleDefaults,
  serializeOvertimeFormValues,
  parseBeijingDateTime,
  requestSubmissionConfirmation,
  resolveOpenDingTalkUrl,
  type SubmissionState,
} from "../overtime/logic";
import type {
  AppliedOvertimeRecord,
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
  initialDay: string;
  actualEndMs?: number | null;
  canLeaveRef: Ref<() => boolean>;
  onClose: () => void;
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

export function OvertimePanel({ accountId, accountLabel, today, initialDay, actualEndMs, canLeaveRef, onClose }: Props) {
  const todayMonth = today.slice(0, 7);
  const [activeMonth, setActiveMonth] = useState(
    initialDay && initialDay.length >= 7 ? initialDay.slice(0, 7) : todayMonth
  );
  const [ledgerAvailable, setLedgerAvailable] = useState(true);
  const [restDays, setRestDays] = useState<string[]>([]);
  const [workDays, setWorkDays] = useState<string[]>([]);
  const editedSelects = useRef(new Set<string>());
  const [needsReview, setNeedsReview] = useState(false);
  const [historyError, setHistoryError] = useState("");
  const [rule, setRule] = useState<OvertimeRule>(FALLBACK_RULE);
  const [deptId, setDeptId] = useState("");
  const [templates, setTemplates] = useState<OvertimeTemplate[]>([]);
  const [selectedProcessCode, setSelectedProcessCode] = useState("");
  const [schema, setSchema] = useState<OvertimeFormSchema | null>(null);
  const [candidates, setCandidates] = useState<OvertimeCandidate[]>([]);
  const [cachedDays, setCachedDays] = useState<string[]>([]);
  const [cachedRecords, setCachedRecords] = useState<AppliedOvertimeRecord[]>([]);
  const [cachedTemplateName, setCachedTemplateName] = useState<string | null>(null);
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
  const forecastDoneVersionRef = useRef<number | null>(null);
  const forecastCacheRef = useRef(new Map<string, OvertimeForecast>());
  const [composingTime, setComposingTime] = useState(false);
  const [forecastRetryToken, setForecastRetryToken] = useState(0);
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
    editedSelects.current.clear();
    setNeedsReview(false);
    initialDraft.current = structuredClone(value);
    setDraft(value);
  };
  const [forecast, setForecast] = useState<OvertimeForecast | null>(null);
  const [forecastKey, setForecastKey] = useState<string | null>(null);
  const [forecasting, setForecasting] = useState(false);
  const [forecastError, setForecastError] = useState<string | null>(null);
  const draftRef = useRef(draft);
  draftRef.current = draft;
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
  // Keep the preview out of historyReview, forecast and the submission confirmation.
  const showingCache = cachedDays.length > 0 || cachedRecords.length > 0 || (!selectedTemplate && !!cachedTemplateName);
  const enrichedCandidates = candidates.map((c) => {
    const current = history.records.filter(r => r.day === c.day);
    const records = current.length ? current : cachedRecords.filter(r => r.day === c.day);
    return { ...c, records, cachedApproval: !current.length && records.length > 0, appliedRecord: records[0] ?? null };
  });
  const selectedCandidate = candidates.find((c) => c.day === selectedDay);
  const activeRule = draftRule(draft, rule, restDays);
  const dayKind = activeRule === rule.holiday ? "法定假日" : activeRule === rule.restDay ? "排班休息日"
    : workDays.includes(draft.day) ? "工作日" : "排班未知，按工作日暂算";
  const succeeded = submission.kind === "succeeded";
  const currentBreakdown = useMemo(
    () => calculateOvertimeDuration(draft.startText, draft.endText, activeRule),
    [draft, activeRule]
  );
  const review = historyReview(history, draft);
  const checkingHistory = !ready && !historyError && !!schema;
  const unresolved = pendingReservations(history, draft, month);
  const pending = unresolved.length > 0;
  const pendingConflict = pending && !!historyReview({ ...history, records: unresolved, boundaryRecords: [] }, draft).conflict;
  const desiredForecastKey = useMemo(() => {
    if (
      loading ||
      !ready ||
      !schema?.isFullSupport ||
      schema.processCode !== selectedProcessCode ||
      succeeded ||
      !ledgerAvailable ||
      !currentBreakdown?.meetsThreshold ||
      !currentBreakdown.roundedHours ||
      review.conflict ||
      !deptId ||
      deptId === "-1"
    ) {
      return null;
    }
    return buildForecastKey(accountId, deptId, draft, schema);
  }, [
    loading,
    ready,
    schema,
    selectedProcessCode,
    succeeded,
    ledgerAvailable,
    currentBreakdown,
    review.conflict,
    deptId,
    accountId,
    draft,
  ]);
  const forecastMatches = desiredForecastKey !== null && forecastKey === desiredForecastKey;
  const activeForecast = forecastMatches ? forecast : null;
  const activeForecastError = forecastMatches ? forecastError : null;
  const context = { accountId, corpId: accountId.split(":")[0], deptId, month, generation, history };
  const invalidateSubmissionOnly = () => {
    setSubmission({ kind: "idle" });
    setValidationError(null);
    setAck(false);
    setCopiedNotice(false);
  };
  const invalidateForecast = (clearDisplay = false) => {
    advanceVersion(generation);
    ++previewRevision.current;
    forecastDoneVersionRef.current = null;
    setForecastKey(null);
    if (clearDisplay) setForecast(null);
    setForecastError(null);
    setForecasting(false);
    invalidateSubmissionOnly();
  };
  const retryForecast = () => {
    if (!desiredForecastKey || submittingRef.current) return;
    forecastCacheRef.current.delete(desiredForecastKey);
    invalidateForecast(false);
    setForecastRetryToken((n) => n + 1);
  };
  const mayDiscard = () =>
    !submittingRef.current &&
    (!hasEdits(draft, initialDraft.current) ||
      submission.kind === "succeeded" ||
      window.confirm("当前加班申请的所有修改将丢失，是否继续？"));
  const dirty = useRef(false);
  dirty.current = !succeeded && hasEdits(draft, initialDraft.current);
  const closeGuard = useRef<() => boolean>(() => true);
  closeGuard.current = () => submission.kind !== "awaitingConfirmation" && mayDiscard();
  useEffect(() => {
    if (!isTauriRuntime) {
      const beforeUnload = (event: BeforeUnloadEvent) => {
        if (submittingRef.current || dirty.current) {
          event.preventDefault();
          event.returnValue = true;
        }
      };
      window.addEventListener("beforeunload", beforeUnload);
      return () => window.removeEventListener("beforeunload", beforeUnload);
    }
    const listener = getCurrentWindow().onCloseRequested(event => {
      if (!closeGuard.current()) event.preventDefault();
    });
    return () => { void listener.then(unlisten => unlisten()); };
  }, []);
  const lastToday = useRef(today);
  useEffect(() => {
    if (today === lastToday.current || submittingLock || loading || succeeded) return;
    lastToday.current = today;
    forecastCacheRef.current.clear();
    invalidateForecast(true);
    setCheckedMonth("");
    setRecheck(value => value + 1);
    setValidationError("已跨日，已保留原申请日期和内容，请核对时段");
  }, [today, submittingLock, loading, succeeded]);
  useImperativeHandle(canLeaveRef, () => () => closeGuard.current(), []);
  const reload = (target = activeMonth, preferred: string | null = null, code?: string) => {
    if (!mayDiscard()) return;
    ++templateReqSeqRef.current;
    forecastCacheRef.current.clear();
    invalidateForecast(true);
    setLoading(true);
    setSchema(null);
    setTemplates([]);
    setDeptId("");
    setSelectedProcessCode("");
    setCandidates([]);
    setCachedDays([]);
    setCachedRecords([]);
    setCachedTemplateName(null);
    setRule(FALLBACK_RULE);
    setSelectedDay(null);
    setErrors([]);
    setLoadError(null);
    setHistoryError("");
    installDraft({ day: "", startText: "", endText: "", reason: "", selectValues: {}, extraTextValues: {} });
    setCheckedMonth("");
    setHistory({ records: [], state: "unknown", historyTruncated: false });
    forecastDoneVersionRef.current = null;
    setComposingTime(false);
    preferredDayRef.current = preferred;
    requestedCode.current = code;
    verifying.current = false;
    setActiveMonth(target);
    setReloadToken((n) => n + 1);
  };
  const selectCandidate = (c: OvertimeCandidate) => {
    if (submittingRef.current) return;
    document.getElementById("candidate-" + c.day)?.focus();
    if ((c.day === selectedDay && c.day === draft.day) || !mayDiscard()) return;
    lastValidDay.current = c.day;
    invalidateForecast(false);
    setSelectedDay(c.day);
    installDraft(buildPrefilledDraft(c, schema, rule, restDays));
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
    if (schema && next.day) {
      const defaults = updateRuleDefaults(next, schema, draftRule(next, rule, restDays), editedSelects.current);
      next.selectValues = defaults.selectValues;
      setNeedsReview(defaults.needsReview);
    }
    const prevKey = buildForecastKey(accountId, deptId, draft, schema);
    const nextKey = buildForecastKey(accountId, deptId, next, schema);
    if (prevKey !== nextKey) {
      invalidateForecast(false);
    } else {
      invalidateSubmissionOnly();
    }
    setDraft(next);
  };

  useEffect(() => {
    const seq = ++templateReqSeqRef.current;
    const code = requestedCode.current;
    async function load() {
      try {
        const preview = await loadCachedOvertimeContext(accountId, activeMonth, code).catch(() => null);
        if (seq !== templateReqSeqRef.current) return;
        const target = preferredDayRef.current;
        if (preview) {
          setCandidates(preview.candidates);
          setCachedDays(preview.candidates.map(c => c.day));
          setCachedRecords(preview.records);
          setCachedTemplateName(preview.templateName);
          setRule(preview.rule);
          setRestDays(preview.restDays);
          setWorkDays(preview.workDays);
          const pick = target ? preview.candidates.find(c => c.day === target)
            : preview.candidates.find(c => !c.isLiveOngoing && !preview.records.some(r => r.day === c.day));
          if (pick) {
            setSelectedDay(pick.day);
            installDraft(buildPrefilledDraft(pick, null, preview.rule, preview.restDays));
          }
        }
        const ctx = await loadOvertimeContext(accountId, activeMonth, code);
        if (seq !== templateReqSeqRef.current) return;
        setCachedDays(ctx.cachedDays);
        setCachedRecords(ctx.cachedRecords);
        setCachedTemplateName(ctx.cachedTemplateName);
        advanceVersion(ctx.generation);
        setGeneration(ctx.generation);
        setLedgerAvailable(ctx.ledgerAvailable);
        setRestDays(ctx.restDays);
        setWorkDays(ctx.workDays);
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
        const pick = target
          ? ctx.candidates.find((c) => c.day === target)
          : ctx.candidates.find(c => !c.isLiveOngoing && !ctx.history.records.some(r => r.day === c.day)
            && !ctx.cachedRecords.some(r => r.day === c.day));
        lastValidDay.current = pick?.day ?? target ?? "";
        setSelectedDay(pick?.day ?? null);
        if (pick) {
          installDraft(buildPrefilledDraft(pick, ctx.schema, ctx.rule, ctx.restDays));
        } else {
          const fallback = manualDraft(target ?? "", ctx.attendanceDays.find(d => d.day === target), ctx.schema,
            target && ctx.restDays.includes(target) ? ctx.rule.restDay : ctx.rule.workDay);
          installDraft(fallback.draft);
          setValidationError(fallback.message || (ctx.candidates.some(c => c.isLiveOngoing)
            ? "今天尚未打下班卡，可在左侧候选加班日列表选择暂估时段" : null));
        }
      } catch (err) {
        if (seq === templateReqSeqRef.current) setLoadError(String(err));
      } finally {
        if (seq === templateReqSeqRef.current) setLoading(false);
      }
    }
    void load();
    return () => {
      ++templateReqSeqRef.current;
    };
  }, [accountId, activeMonth, reloadToken]);

  // A verified punch may arrive while the user edits an estimate or reviews a confirmation.
  useEffect(() => {
    if (loading || submittingLock || succeeded || !actualEndMs) return;
    const live = candidates.find(c => c.day === today && c.isLiveOngoing);
    if (!live) return;
    const endText = formatBeijingDateTime(actualEndMs);
    const breakdown = calculateOvertimeDuration(live.startText, endText, rule.workDay);
    const eligible = breakdown?.meetsThreshold && breakdown.roundedHours > 0;
    setCandidates(candidates.flatMap(c => c !== live ? [c] : !eligible ? [] : [{
      ...c, endText, endMs: actualEndMs, breakdown, isLiveOngoing: false, isOvernight: !endText.startsWith(today),
    }]));
    if (selectedDay !== today || draft.day !== today) return;
    const untouched = draft.endText === live.endText;
    if (untouched) {
      invalidateForecast(false);
      initialDraft.current = { ...initialDraft.current, endText };
      setDraft({ ...draft, endText });
    } else {
      invalidateSubmissionOnly();
    }
    setValidationError("已收到下班打卡 " + endText + (untouched ? "，已更新暂估时间，请核对" : "，已保留手动结束时间，请核对"));
  }, [actualEndMs, today, candidates, loading, submittingLock, succeeded]);

  const verifyHistory = () => {
    if (submittingRef.current) return;
    invalidateForecast(false);
    verifying.current = true;
    setCheckedMonth("");
    setRecheck((v) => v + 1);
  };
  useEffect(() => {
    if (loading || succeeded || !schema || ready) return;
    const seq = templateReqSeqRef.current;
    let cancelled = false;
    setHistoryError("");
    const verify = verifying.current;
    verifying.current = false;
    setCheckedMonth("");
    overtimeHistory(accountId, selectedProcessCode, generation, month, verify)
      .then((result) => {
        if (cancelled || seq !== templateReqSeqRef.current) return;
        setHistory(result);
        if (month === activeMonth) setCachedRecords([]);
        setCheckedMonth(month);
        if (verify)
          setValidationError(
            pendingReservations(result, draftRef.current, month).length
              ? "结果待核实，请稍后再次核实"
              : "历史已更新，请核对时段"
          );
      })
      .catch((err) => {
        if (!cancelled && seq === templateReqSeqRef.current) setHistoryError(String(err));
      });
    return () => {
      cancelled = true;
    };
  }, [accountId, month, generation, schema, loading, ready, recheck, succeeded]);

  useEffect(() => {
    if (
      composingTime ||
      !desiredForecastKey ||
      !schema ||
      submittingRef.current ||
      forecastDoneVersionRef.current === draftVersion.current
    )
      return;
    const rev = ++previewRevision.current;
    const version = draftVersion.current;
    const key = desiredForecastKey;
    const snapshotDraft = syncDay(draftRef.current, true);
    const isCached = forecastCacheRef.current.has(key);
    const run = async () => {
      if (rev !== previewRevision.current || version !== draftVersion.current) return;
      if (!isCached) setForecasting(true);
      try {
        if (!(await versionSync.current)) throw new Error("无法同步草稿，请刷新");
        if (rev !== previewRevision.current || version !== draftVersion.current) return;
        const result = await overtimeForecast(
          accountId,
          selectedProcessCode,
          deptId,
          snapshotDraft,
          schema,
          generation,
          version
        );
        if (rev === previewRevision.current) {
          if (result.success) forecastCacheRef.current.set(key, result);
          forecastDoneVersionRef.current = version;
          setForecast(result);
          setForecastKey(key);
          setForecastError(null);
        }
      } catch (err) {
        if (rev === previewRevision.current) {
          forecastDoneVersionRef.current = version;
          setForecast(null);
          setForecastKey(key);
          setForecastError(String(err));
        }
      } finally {
        if (rev === previewRevision.current) setForecasting(false);
      }
    };
    if (isCached) {
      void run();
      return () => {
        ++previewRevision.current;
      };
    }
    const timer = window.setTimeout(() => void run(), 500);
    return () => {
      ++previewRevision.current;
      window.clearTimeout(timer);
    };
  }, [composingTime, desiredForecastKey, forecastRetryToken, accountId, selectedProcessCode, generation, deptId, schema]);

  const disabledReason = (() => {
    if (submittingLock) return "提交中，请勿重复操作";
    if (submission.kind === "succeeded") return "已提交到钉钉";
    if (loading) return "正在加载模板与考勤";
    if (!schema?.isFullSupport || schema.processCode !== selectedProcessCode) return "需在钉钉中打开";
    if (!deptId || deptId === "-1") return "部门未知，请刷新核实";
    if (!ledgerAvailable) return "防重记录不可用，暂不可提交";
    if (!ready) return historyError ? "历史核验失败" : "正在核验历史申请";
    if (pendingConflict) return "结果待核实，暂不可重提";
    if (!currentBreakdown) return "请填写有效起止时间，最长 31 天";
    if (review.conflict) return review.conflict;
    if (!currentBreakdown.meetsThreshold) return "未达到起算门槛 " + activeRule.startTime + " 分钟";
    if (!currentBreakdown.roundedHours) return "扣除或取整后时长为零";
    if (!draft.reason.trim()) return "请填写加班原因";
    const payload = serializeOvertimeFormValues(draft, schema, false);
    if (!payload.ok) return payload.error;
    if (submission.kind === "failed") return "提交失败，请修改表单或在钉钉中打开";
    if (activeForecastError || activeForecast?.success === false) return "预演失败，请刷新或在钉钉中打开";
    if (forecasting || !activeForecast) return "审批流预演中";
    if (activeForecast.hasRequiredSelfSelect) return "需自选审批人，请在钉钉中打开";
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
    if (!openUrl || !ledgerAvailable || pendingConflict || review.conflict || submittingRef.current) return;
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
      activeForecast,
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
        JSON.stringify([context, schema, syncDay(draft, true), activeForecast])
    ) {
      invalidateForecast(false);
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
        advanceVersion(generation);
        forecastDoneVersionRef.current = null;
        setForecastKey(null);
        setForecastError(null);
        setForecasting(false);
        setForecastRetryToken((n) => n + 1);
        setSubmission({ kind: "failed", message: outcome.message, canFallbackToDingTalk: true });
        setValidationError("提交失败：" + outcome.message);
        return;
      }
      const id = outcome.status === "submitted" ? outcome.instanceId : null;
      installDraft({ ...draft, reason: "", extraTextValues: {} });
      setSubmission(id ? { kind: "succeeded", instanceId: id } : { kind: "idle" });
      if (!id) {
        advanceVersion(generation);
        forecastDoneVersionRef.current = null;
        setForecastKey(null);
        setForecastError(null);
        setForecasting(false);
        setCheckedMonth("");
      }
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

    } finally {
      submittingRef.current = false;
      setSubmittingLock(false);
    }
  };

  if (submission.kind === "succeeded") {
    const next = enrichedCandidates.find(c => !c.isLiveOngoing && !c.appliedRecord && c.day !== draft.day);
    return (
      <section className="h-full overflow-auto p-8 text-[#F8FAFC]">
        <div
          role="status"
          className="mx-auto mt-10 max-w-lg rounded-2xl p-6"
          style={glassCardStyle(DESKTOP_PALETTE.success)}
        >
          <h1 className="flex items-center gap-2 text-lg font-semibold text-[#34D399]">
            <CheckCircle2 size={20} /> 加班申请已提交到钉钉
          </h1>
          <div className="mt-4 space-y-2 text-sm text-[#F8FAFC] select-text break-words">
            <p>{accountLabel} · {selectedTemplate?.name}</p>
            <p>{draft.startText} 至 {draft.endText}</p>
            <p>审批实例编号：{submission.instanceId}</p>
            <p className="text-slate-400">请在钉钉“我发起的”中查看审批进度。</p>
          </div>
          <div className="mt-6 flex gap-3 text-sm">
            <button
              type="button"
              autoFocus
              className={BTN_PROMINENT + " rounded-[9px] px-4 py-2"}
              onClick={onClose}
            >
              返回考勤统计
            </button>
            <button
              type="button"
              className={BTN_SECONDARY + " rounded-[9px] px-4 py-2"}
              onClick={() => reload(activeMonth, next?.day ?? null)}
            >
              {next ? "继续申请 " + shortDate(next.day) : "返回候选列表"}
            </button>
          </div>
        </div>
      </section>
    );
  }

  const framesText = activeRule.skipTimeByFrames.length
    ? activeRule.skipTimeByFrames.map((f) => `${f.startTime}–${f.endTime}`).join("、")
    : "无扣除时段";
  const historyVerified = ready && !review.incomplete && month === activeMonth;
  const unappliedCount = historyVerified
    ? enrichedCandidates.filter((c) => !c.appliedRecord).length
    : 0;

  return (
    <div className="h-full w-full overflow-hidden flex flex-col text-[13px] tabular-nums text-[#F8FAFC]">
      <div className="flex-1 min-h-0 flex flex-col px-3.5 pt-2.5 pb-3 gap-2.5">
        {/* Header */}
        <header className="flex items-center gap-2.5 shrink-0">
          <span
            className="grid h-[28px] w-[28px] shrink-0 place-items-center rounded-[8px] text-white"
            style={BRAND_ICON_STYLE}
          >
            <MoonStar size={14} aria-hidden="true" />
          </span>
          <h1 className="min-w-0 flex-1 truncate text-[17px] font-bold leading-tight text-[#F8FAFC]">
            加班申请
          </h1>
          {(loading || showingCache) && (
            <span role="status" className="text-xs text-slate-400">
              {loading ? (showingCache ? "已显示缓存，正在更新…" : "读取中…") : "部分数据来自本地缓存"}
            </span>
          )}
          <button
            type="button"
            disabled={loading || submittingLock || submission.kind === "awaitingConfirmation"}
            onClick={() => reload(activeMonth, selectedDay)}
            className={BTN_SECONDARY + " px-2.5 py-1 rounded-[8px] text-xs flex items-center gap-1.5"}
          >
            <RefreshCw size={13} className={loading ? "animate-spin" : ""} />
            刷新
          </button>
        </header>

        <fieldset disabled={submittingLock || loading} className="contents">
          {loadError && (
            <div
              className="shrink-0 flex items-center gap-2 px-3 py-2 rounded-xl text-[#FBBF24] text-xs"
              style={glassCardStyle(DESKTOP_PALETTE.warning)}
            >
              <AlertTriangle size={14} className="shrink-0" />
              <span>{loadError}</span>
            </div>
          )}

          {errors.length > 0 && (
            <div
              className="shrink-0 flex items-center gap-2 px-3 py-2 rounded-xl text-[#FBBF24] text-xs"
              style={glassCardStyle(DESKTOP_PALETTE.warning)}
            >
              <AlertTriangle size={14} className="shrink-0" />
              <div className="min-w-0 flex-1 max-h-14 overflow-auto">
                考勤缺段 · {errors.join("；")}
              </div>
              <button
                type="button"
                className={BTN_WARNING + " rounded-[7px] px-2.5 py-1 text-[11.5px]"}
                onClick={() => reload(activeMonth, selectedDay)}
              >
                重试缺段
              </button>
            </div>
          )}
          <div className="grid min-h-0 flex-1 grid-cols-[clamp(236px,24.5%,272px)_minmax(0,1fr)_clamp(284px,31%,360px)] gap-3">
            {/* Column 1: Permanent Candidate Overtime List */}
            <aside
              aria-label="候选加班日"
              className="min-h-0 min-w-0 flex flex-col rounded-[15px] p-3.5 gap-2.5"
              style={glassCardStyle()}
            >
              <div className="flex items-center justify-between gap-2 shrink-0">
                <strong className="font-semibold text-[13.5px] text-[#F8FAFC]">候选加班日</strong>
                {unappliedCount > 0 ? (
                  <span
                    className="shrink-0 rounded-full px-2 py-0.5 text-[10.5px] font-semibold"
                    style={statusPillStyle(DESKTOP_COLORS.brandBright)}
                  >
                    待申请 {unappliedCount}/{enrichedCandidates.length}
                  </span>
                ) : (
                  <span className="shrink-0 rounded-full border border-white/[0.12] bg-white/[0.06] px-2 py-0.5 text-[10.5px] font-semibold text-slate-300">
                    {enrichedCandidates.length} 天
                  </span>
                )}
              </div>

              <div className="flex items-center justify-between shrink-0">
                <button
                  type="button"
                  disabled={loading}
                  onClick={() => reload(shiftMonth(activeMonth, -1))}
                  className={BTN_SECONDARY + " w-7 h-7 rounded-[8px] grid place-items-center"}
                  aria-label="上个月"
                >
                  <ChevronLeft size={14} />
                </button>
                <strong className="font-semibold text-[13.5px] text-[#F8FAFC]">{monthTitle(activeMonth)}</strong>
                <button
                  type="button"
                  disabled={loading || activeMonth >= todayMonth}
                  onClick={() => reload(shiftMonth(activeMonth, 1))}
                  className={BTN_SECONDARY + " w-7 h-7 rounded-[8px] grid place-items-center"}
                  aria-label="下个月"
                >
                  <ChevronRight size={14} />
                </button>
              </div>

              <div className="border-t border-white/[0.08] shrink-0" />

              {draft.day && draft.day !== selectedDay && (
                <div className="shrink-0 rounded-[8px] border border-[#0A84FF]/25 bg-[#0A84FF]/14 px-2 py-1 text-[11px] font-medium text-[#60A5FA] truncate">
                  手动时段 · {draft.day}
                </div>
              )}

              {enrichedCandidates.length === 0 ? (
                <div className="flex-1 flex flex-col items-center justify-center text-center gap-2 text-xs text-slate-400 px-2">
                  <CalendarClock size={24} />
                  <span>
                    {loading
                      ? "正在扫描本月打卡记录…"
                      : errors.length
                        ? "考勤不完整，请重试缺段"
                        : `本月暂无满足起算门槛（≥${activeRule.startTime} 分钟）的加班记录`}
                  </span>
                </div>
              ) : (
                <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-1.5 pr-0.5">
                  {enrichedCandidates.map((c) => {
                    const active = c.day === selectedDay && c.day === draft.day;
                    const statusLabel = c.cachedApproval
                      ? (["PENDING", "SENDING"].includes(c.appliedRecord.status) ? "待核实" : "本地有申请")
                      : c.appliedRecord?.status === "SUBMITTED"
                      ? "已提交"
                      : c.appliedRecord && ["PENDING", "SENDING"].includes(c.appliedRecord.status)
                        ? "核验未知"
                        : c.appliedRecord
                          ? "已申请"
                          : review.incomplete || !ready || month !== activeMonth
                            ? "核验未知"
                            : "未申请";
                    const statusColor = statusLabel === "未申请"
                      ? DESKTOP_COLORS.brandBright
                      : statusLabel === "已提交" || statusLabel === "已申请"
                        ? DESKTOP_PALETTE.success
                        : DESKTOP_PALETTE.warning;
                    return (
                      <button
                        key={c.day}
                        id={"candidate-" + c.day}
                        aria-pressed={active}
                        type="button"
                        onClick={() => selectCandidate(c)}
                        className={`w-full text-left p-2.5 rounded-[10px] border transition cursor-pointer ${
                          active
                            ? "text-white"
                            : "bg-white/[0.05] border-white/[0.09] text-[#F8FAFC] hover:bg-[#0A84FF]/15 hover:border-[#0A84FF]/28"
                        }`}
                        style={active ? SELECTED_PILL_STYLE : undefined}
                      >
                        <div className="flex items-center gap-1.5">
                          <span className="font-semibold text-[13.5px]">{shortDate(c.day)}</span>
                          <span className={active ? "text-white/80 text-xs" : "text-slate-400 text-xs"}>
                            {weekdayLabel(c.day)}
                          </span>
                          <div className="ml-auto">
                            <span
                              className={`text-[10.5px] font-semibold px-1.5 py-0.5 rounded-full border ${
                                active ? "bg-white/20 border-white/25 text-white" : ""
                              }`}
                              style={active ? undefined : statusPillStyle(statusColor)}
                            >
                              {statusLabel}
                            </span>
                          </div>
                        </div>
                        {c.records.map((r) => (
                            <div
                              key={r.instanceId + ":" + r.startMs + ":" + r.endMs}
                              className={`text-[11px] mt-1 ${active ? "text-white/85" : "text-slate-400"}`}
                            >
                              审批时段 · {formatBeijingDateTime(r.startMs).slice(11)} –{" "}
                              {formatBeijingDateTime(r.endMs).slice(
                                r.day === formatBeijingDateTime(r.endMs).slice(0, 10) ? 11 : 5
                              )}
                            </div>
                          ))}
                        <div
                          className={`flex items-center justify-between gap-1 text-[11.5px] mt-1.5 ${
                            active ? "text-white/90" : "text-slate-400"
                          }`}
                        >
                          <span className="flex items-center gap-1 min-w-0 truncate">
                            {cachedDays.includes(c.day) && <span className="text-[10px]">缓存</span>}
                            {c.startText.slice(11)}–{c.endText.slice(11)}
                            {c.isOvernight && (
                              <span
                                className={`shrink-0 text-[9.5px] font-semibold px-1.5 py-0.5 rounded-full ${
                                  active ? "bg-white/20 text-white" : "bg-[#0A84FF]/18 text-[#60A5FA]"
                                }`}
                              >
                                次日
                              </span>
                            )}
                            {c.isLiveOngoing && (
                              <span
                                className={`shrink-0 text-[9.5px] font-semibold px-1.5 py-0.5 rounded-full ${
                                  active ? "bg-white/20 text-white" : "bg-[#FBBF24]/18 text-[#FBBF24]"
                                }`}
                              >
                                暂估
                              </span>
                            )}
                          </span>
                          <span className="shrink-0 whitespace-nowrap flex items-baseline gap-0.5">
                            <span className={`font-bold text-[12.5px] ${active ? "text-white" : "text-[#F8FAFC]"}`}>
                              {formatRoundedHours(c.breakdown.roundedHours)}
                            </span>
                            <span className={`text-[10.5px] ${active ? "text-white/75" : "text-slate-400"}`}>
                              ({c.breakdown.effectiveMinutes}m)
                            </span>
                          </span>
                        </div>
                      </button>
                    );
                  })}
                </div>
              )}
            </aside>

            {/* Column 2: Application Form */}
            <section aria-label="填写加班申请" className="min-h-0 min-w-0 space-y-2.5 overflow-y-auto dingtick-scroll p-0.5">
              {/* Template card */}
              <div
                className="p-3.5 rounded-[15px] flex items-center justify-between gap-3"
                style={glassCardStyle()}
              >
                <div className="min-w-0 flex-1">
                  <div className="flex items-center gap-2">
                    <span
                      className={`text-xs font-semibold ${
                        templates.length > 1 ? "text-[#F8FAFC]" : "text-slate-400"
                      }`}
                    >
                      审批模板
                    </span>
                    {selectedTemplate && (
                      <span className="shrink-0 text-[10.5px] px-2 py-0.5 rounded-full bg-white/[0.08] border border-white/[0.12] text-slate-300">
                        {selectedTemplate.source === "attendance" ? "考勤加班模板" : "OA 检索模板"}
                      </span>
                    )}
                  </div>
                  {templates.length <= 1 && (
                    <div className="font-semibold text-[13.5px] text-[#F8FAFC] mt-1 truncate">
                      {selectedTemplate?.name ?? (cachedTemplateName ? cachedTemplateName + "（缓存）"
                        : loading ? "正在发现加班审批模板…" : "未找到加班审批模板")}
                    </div>
                  )}
                </div>
                {templates.length > 1 && (
                  <div className="relative w-[204px] shrink-0">
                    <select
                      aria-label="审批模板"
                      value={selectedProcessCode}
                      onChange={(e) => reload(activeMonth, selectedDay, e.target.value)}
                      className={
                        INPUT_CLASS +
                        " appearance-none w-full h-[30px] pl-2.5 pr-7 text-xs font-medium text-right [text-align-last:right] truncate cursor-pointer hover:bg-white/[0.10] transition-colors"
                      }
                    >
                      {templates.map((t) => (
                        <option key={t.processCode} value={t.processCode} className={OPTION_CLASS + " text-left"}>
                          {t.name}
                        </option>
                      ))}
                    </select>
                    <ChevronsUpDown
                      size={12}
                      aria-hidden="true"
                      className="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-slate-400"
                    />
                  </div>
                )}
              </div>

              {checkingHistory && (
                <div
                  className="flex items-center gap-2 px-3 py-2 rounded-xl text-[#FBBF24] text-xs whitespace-pre-wrap"
                  style={glassCardStyle(DESKTOP_PALETTE.warning)}
                >
                  <Info size={13} className="shrink-0" />
                  <span>正在核验历史申请…</span>
                </div>
              )}

              {schema && !schema.isFullSupport && (
                <div
                  className="p-3.5 rounded-[15px] flex flex-col gap-2"
                  style={glassCardStyle(DESKTOP_PALETTE.warning)}
                >
                  <div className="flex items-center gap-1.5 text-[#FBBF24] font-semibold">
                    <AlertTriangle size={14} />
                    当前模板需在钉钉客户端提交（已自动启用降级模式）
                  </div>
                  {schema.degradedReasons.map((r) => (
                    <div key={r} className="text-xs text-slate-300">
                      • {r}
                    </div>
                  ))}
                  <div>
                    <button
                      type="button"
                      onClick={() => void handleCopyAndOpen()}
                      className="px-3 py-1.5 rounded-[9px] bg-gradient-to-b from-[#FB923C] to-[#EA580C] border border-white/20 text-white shadow-[0_2px_10px_rgba(251,146,60,0.28)] text-xs font-semibold cursor-pointer inline-flex items-center gap-1.5 hover:brightness-110 transition-all"
                    >
                      <ExternalLink size={13} />
                      复制摘要并在钉钉打开
                    </button>
                  </div>
                </div>
              )}

              {/* Time card */}
              <div
                className="p-3.5 rounded-[15px] flex flex-col gap-2.5"
                style={glassCardStyle()}
              >
                <div className="flex items-center justify-between gap-2">
                  <div className="flex items-center gap-2 min-w-0">
                    <strong className="font-semibold text-[#F8FAFC] shrink-0">加班时段</strong>
                    {draft.day && (
                      <span
                        className="shrink-0 rounded-full px-2 py-0.5 text-[10.5px] font-semibold"
                        style={statusPillStyle(DESKTOP_COLORS.brandBright)}
                      >
                        {shortDate(draft.day)} {weekdayLabel(draft.day)}
                      </span>
                    )}
                  </div>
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
                      className={BTN_TINTED_BLUE + " rounded-[7px] px-2.5 py-1 text-[11.5px]"}
                    >
                      恢复 {shortDate(selectedCandidate.day)} {selectedCandidate.isLiveOngoing ? "暂估时间" : "考勤时间"}
                    </button>
                  )}
                </div>
                {selectedCandidate?.isLiveOngoing && draft.day === selectedDay && (
                  <p className="text-xs text-[#FBBF24]">尚未打下班卡，加载时暂估至 {selectedCandidate.endText.slice(11)}。请核对实际结束时间。</p>
                )}
                <div className="flex flex-col gap-2.5">
                  <div className="flex flex-col gap-1">
                    <label htmlFor="overtime-start" className="text-xs text-slate-400">
                      {schema?.dateRange?.startLabel ?? "开始时间"}
                    </label>
                    <div className="flex items-center gap-1.5">
                      <input
                        type="text"
                        id="overtime-start"
                        value={draft.startText}
                        placeholder="yyyy-MM-dd HH:mm"
                        onCompositionStart={() => setComposingTime(true)}
                        onCompositionEnd={() => setComposingTime(false)}
                        onChange={(e) => updateDraft((p) => ({ ...p, startText: e.target.value }))}
                        className={INPUT_CLASS + " flex-1 min-w-0 h-[30px] px-2.5 text-xs font-medium"}
                      />
                      <button
                        type="button"
                        onClick={() => adjustTime(true, -15)}
                        className={BTN_SECONDARY + " h-[30px] px-2.5 rounded-[7px] text-[11px]"}
                      >
                        −15
                      </button>
                      <button
                        type="button"
                        onClick={() => adjustTime(true, 15)}
                        className={BTN_SECONDARY + " h-[30px] px-2.5 rounded-[7px] text-[11px]"}
                      >
                        +15
                      </button>
                    </div>
                  </div>
                  <div className="flex flex-col gap-1">
                    <label htmlFor="overtime-end" className="text-xs text-slate-400">
                      {schema?.dateRange?.endLabel ?? "结束时间"}
                    </label>
                    <div className="flex items-center gap-1.5">
                      <input
                        type="text"
                        id="overtime-end"
                        value={draft.endText}
                        placeholder="yyyy-MM-dd HH:mm"
                        onCompositionStart={() => setComposingTime(true)}
                        onCompositionEnd={() => setComposingTime(false)}
                        onChange={(e) => updateDraft((p) => ({ ...p, endText: e.target.value }))}
                        className={INPUT_CLASS + " flex-1 min-w-0 h-[30px] px-2.5 text-xs font-medium"}
                      />
                      <button
                        type="button"
                        onClick={() => adjustTime(false, -15)}
                        className={BTN_SECONDARY + " h-[30px] px-2.5 rounded-[7px] text-[11px]"}
                      >
                        −15
                      </button>
                      <button
                        type="button"
                        onClick={() => adjustTime(false, 15)}
                        className={BTN_SECONDARY + " h-[30px] px-2.5 rounded-[7px] text-[11px]"}
                      >
                        +15
                      </button>
                    </div>
                  </div>
                </div>

                {!currentBreakdown && (draft.startText || draft.endText) && (
                  <p className="text-xs text-[#FBBF24]">
                    时间格式须为 yyyy-MM-dd HH:mm，且结束时间晚于开始时间（支持跨午夜）。
                  </p>
                )}
              </div>

              {/* Dynamic Fields */}
              {schema && (schema.selectFields.length > 0 || schema.extraTextFields.length > 0) && (
                <div
                  className="p-3.5 rounded-[15px] flex flex-col gap-1.5"
                  style={glassCardStyle()}
                >
                  <strong className="font-semibold text-[#F8FAFC] mb-0.5">表单选项</strong>
                  <div className="divide-y divide-white/[0.07]">
                    {schema.selectFields.map((field) => {
                      const currentValue = draft.selectValues[field.label] ?? "";
                      const hasVal = field.options.includes(currentValue);
                      return (
                        <div key={field.id} className="flex items-center justify-between gap-3 py-2 first:pt-0.5 last:pb-0">
                          <span className="min-w-0 flex-1 text-xs font-medium text-slate-200">
                            {field.label}
                            {field.required && <span className="text-[#F87171] ml-0.5">*</span>}
                          </span>
                          <div className="relative w-[204px] shrink-0">
                            <select
                              aria-label={field.label}
                              value={currentValue}
                              onChange={(e) => {
                                editedSelects.current.add(field.label);
                                updateDraft(p => ({ ...p, selectValues: { ...p.selectValues, [field.label]: e.target.value } }));
                              }}
                              className={
                                INPUT_CLASS +
                                " appearance-none w-full h-[30px] pl-2.5 pr-7 text-xs text-right [text-align-last:right] truncate cursor-pointer hover:bg-white/[0.10] transition-colors " +
                                (hasVal ? "font-medium text-[#F8FAFC]" : "text-slate-400")
                              }
                            >
                              <option value="" disabled={field.required} className={OPTION_CLASS + " text-left"}>
                                {field.required ? "请选择" : "不填"}
                              </option>
                              {field.options.map((opt) => (
                                <option key={opt} value={opt} className={OPTION_CLASS + " text-left"}>
                                  {opt}
                                </option>
                              ))}
                            </select>
                            <ChevronsUpDown
                              size={12}
                              aria-hidden="true"
                              className="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-slate-400"
                            />
                          </div>
                        </div>
                      );
                    })}
                    {schema.extraTextFields.map((extra) => (
                      <div key={extra.id} className="flex items-center justify-between gap-3 py-2 first:pt-0.5 last:pb-0">
                        <span className="min-w-0 flex-1 text-xs font-medium text-slate-200">
                          {extra.label}{" "}
                          <span className={extra.required ? "text-[#F87171]" : "text-slate-400/80 text-[10.5px]"}>
                            {extra.required ? "*" : "选填"}
                          </span>
                        </span>
                        <input
                          type="text"
                          aria-label={extra.label}
                          placeholder={extra.placeholder ?? (extra.required ? "请填写" : "留空则不提交")}
                          value={draft.extraTextValues[extra.label] ?? ""}
                          onChange={(e) =>
                            updateDraft((p) => ({
                              ...p,
                              extraTextValues: { ...p.extraTextValues, [extra.label]: e.target.value },
                            }))
                          }
                          className={
                            INPUT_CLASS +
                            " w-[204px] h-[30px] shrink-0 px-2.5 text-xs text-right hover:bg-white/[0.10] transition-colors"
                          }
                        />
                      </div>
                    ))}
                  </div>
                  {needsReview && <p role="status" className="text-xs text-[#FBBF24] pt-1">已保留手选核算方式，请核对是否适用于{dayKind}。</p>}
                </div>
              )}

              {/* Reason (ALWAYS blank initially, mandatory user input) */}
              <div
                className="p-3.5 rounded-[15px] flex flex-col gap-1.5"
                style={glassCardStyle()}
              >
                <div className="flex items-center gap-2">
                  <strong className="font-semibold text-[#F8FAFC]">{schema?.reasonField?.label ?? "加班原因"}</strong>
                  <span className="text-xs text-slate-400">必填</span>
                </div>
                <textarea
                  rows={3}
                  value={draft.reason}
                  onChange={(e) => updateDraft((p) => ({ ...p, reason: e.target.value }))}
                  placeholder={schema?.reasonField?.placeholder ?? "请由本人填写具体加班事由（必填）"}
                  aria-label={schema?.reasonField?.label ?? "加班原因"}
                  className={INPUT_CLASS + " w-full rounded-[9px] p-2.5 text-xs"}
                />
              </div>

            </section>

            <aside aria-label="加班申请预览" className="min-h-0 min-w-0 space-y-2.5 overflow-y-auto dingtick-scroll p-0.5">
              {submission.kind === "failed" && (
                <div
                  className="p-3.5 rounded-[15px] flex flex-col gap-2"
                  style={glassCardStyle(DESKTOP_COLORS.danger)}
                >
                  <div className="flex items-center gap-1.5 text-[#F87171] font-semibold">
                    <XCircle size={15} />
                    提交失败：{submission.message}
                  </div>
                  <div>
                    <button
                      type="button"
                      onClick={() => void handleCopyAndOpen()}
                      className="px-3 py-1.5 rounded-[9px] bg-gradient-to-b from-[#FB923C] to-[#EA580C] border border-white/20 text-white shadow-[0_2px_10px_rgba(251,146,60,0.28)] text-xs font-semibold cursor-pointer inline-flex items-center gap-1.5 hover:brightness-110 transition-all"
                    >
                      <ExternalLink size={13} />
                      复制摘要并在钉钉打开
                    </button>
                  </div>
                </div>
              )}
              <div
                className="shrink-0 space-y-3 rounded-[15px] p-3.5"
                style={glassCardStyle(DESKTOP_COLORS.brandPrimary)}
              >
                <div className="rounded-xl bg-[#0A84FF]/14 border border-[#0A84FF]/30 px-3.5 py-3">
                  <div className="text-sm font-semibold text-slate-300">可申请折算</div>
                  <div className="mt-0.5 text-3xl font-bold text-[#60A5FA]">
                    {currentBreakdown ? formatRoundedHours(currentBreakdown.meetsThreshold ? currentBreakdown.roundedHours : 0).replace(/h$/, " 小时") : "—"}
                  </div>
                </div>
                <h2 className="font-semibold text-[#F8FAFC]">申请时段预览</h2>
                {currentBreakdown ? (
                  <>
                    <dl className="grid grid-cols-[auto_minmax(0,1fr)] items-baseline gap-x-4 gap-y-1.5 text-xs">
                      <dt className="text-slate-400">开始</dt>
                      <dd className="break-words text-right font-medium text-[#F8FAFC]">{draft.startText}</dd>
                      <dt className="text-slate-400">结束</dt>
                      <dd className="break-words text-right font-medium text-[#F8FAFC]">{draft.endText}</dd>
                    </dl>
                    <dl className="grid grid-cols-3 gap-1.5">
                      <div className="rounded-[9px] bg-white/[0.055] border border-white/[0.09] px-2 py-1.5">
                        <dt className="text-[10.5px] text-slate-400">原始时长</dt>
                        <dd className="font-semibold text-[12.5px] text-[#F8FAFC]">{currentBreakdown.rawMinutes} 分钟</dd>
                      </div>
                      <div className="rounded-[9px] bg-white/[0.055] border border-white/[0.09] px-2 py-1.5">
                        <dt className="text-[10.5px] text-slate-400">扣除时长</dt>
                        <dd className="font-semibold text-[12.5px] text-[#F8FAFC]">{currentBreakdown.skippedMinutes ? "−" : ""}{currentBreakdown.skippedMinutes} 分钟</dd>
                      </div>
                      <div className="rounded-[9px] bg-white/[0.055] border border-white/[0.09] px-2 py-1.5">
                        <dt className="text-[10.5px] text-slate-400">有效时长</dt>
                        <dd className="font-semibold text-[12.5px] text-[#F8FAFC]">{currentBreakdown.effectiveMinutes} 分钟</dd>
                      </div>
                    </dl>
                    {currentBreakdown.deductedFrames.length > 0 && (
                      <p className="text-xs text-slate-400">
                        已扣除：{currentBreakdown.deductedFrames.map((frame) => frame.startTime + "–" + frame.endTime).join("、")}
                      </p>
                    )}
                  </>
                ) : (
                  <p className="text-xs text-slate-400">填写有效的起止时间后显示预览。</p>
                )}
              </div>

              {/* Forecast Preview */}
              {(() => {
                const isUpdatingForecast = desiredForecastKey !== null && !forecastMatches;
                const renderNodes = (item: OvertimeForecast, dimmed = false) => (
                  <div className={dimmed ? "flex flex-col gap-2 opacity-45 transition-opacity" : "flex flex-col gap-2"}>
                    {item.hasRequiredSelfSelect && (
                      <div className="flex items-center gap-2 px-2.5 py-2 rounded-lg bg-[#FBBF24]/14 border border-[#FBBF24]/28 text-[#FBBF24] text-xs">
                        <AlertTriangle size={14} className="shrink-0" />
                        <span>
                          当前流程包含必填自选审批人，当前版本暂不支持自动选人，请点击「在钉钉打开」完成提交。
                        </span>
                      </div>
                    )}
                    {item.nodes.length === 0 ? (
                      <div className="text-xs text-slate-400">审批节点将按企业审批流自动路由。</div>
                    ) : (
                      <div className="flex flex-col gap-1.5">
                        {item.nodes.map((node) => (
                          <div key={node.activityId} className="flex items-center gap-2 text-xs">
                            <span
                              className="text-[10.5px] font-semibold px-1.5 py-0.5 rounded-full"
                              style={statusPillStyle(node.kind === "cc" ? DESKTOP_COLORS.teal : DESKTOP_COLORS.brandBright)}
                            >
                              {node.kind === "cc" ? "抄送" : node.kind === "approval" ? "审批" : "节点"}
                            </span>
                            <span className="font-medium text-[#F8FAFC]">{node.name}</span>
                            {node.actors.length > 0 ? (
                              <span className="text-slate-400">
                                {node.actors.join("、")}
                              </span>
                            ) : node.targetSelect && node.required ? (
                              <span className="text-[#FBBF24] font-semibold">需自选（必填）</span>
                            ) : null}
                          </div>
                        ))}
                      </div>
                    )}
                  </div>
                );
                return (
                  <div
                    className="p-3.5 rounded-[15px] flex flex-col gap-2"
                    style={glassCardStyle()}
                  >
                    <div className="flex items-center justify-between gap-2">
                      <strong className="font-semibold text-[#F8FAFC]">审批流预览</strong>
                      {forecasting || isUpdatingForecast ? (
                        <span className="inline-flex items-center gap-1 text-xs font-medium text-[#60A5FA]">
                          <RefreshCw size={12} className="animate-spin" />
                          {forecast ? "更新中…" : "预演中…"}
                        </span>
                      ) : activeForecast ? (
                        <div className="flex items-center gap-2">
                          <span
                            className={`text-xs font-medium ${activeForecast.success ? "text-[#34D399]" : "text-[#FBBF24]"}`}
                          >
                            {activeForecast.success ? "预演通过" : "预演未返回完整节点"}
                          </span>
                          {activeForecast.success ? (
                            <button
                              type="button"
                              title="重新预演审批流"
                              aria-label="重新预演"
                              disabled={submittingLock}
                              onClick={retryForecast}
                              className={BTN_SECONDARY + " w-6 h-6 rounded-[7px] grid place-items-center"}
                            >
                              <RefreshCw size={12} />
                            </button>
                          ) : (
                            <button
                              type="button"
                              disabled={submittingLock}
                              onClick={retryForecast}
                              className={BTN_WARNING + " rounded-[7px] px-2 py-0.5 text-[11px]"}
                            >
                              重试预演
                            </button>
                          )}
                        </div>
                      ) : null}
                    </div>
                    {activeForecast ? (
                      renderNodes(activeForecast)
                    ) : activeForecastError ? (
                      <div className="flex flex-col items-start gap-2">
                        <div className="text-xs text-slate-400">审批流预演暂不可用：{activeForecastError}</div>
                        <button
                          type="button"
                          disabled={submittingLock}
                          onClick={retryForecast}
                          className={BTN_WARNING + " rounded-[7px] px-2.5 py-1 text-[11px]"}
                        >
                          重试预演
                        </button>
                      </div>
                    ) : desiredForecastKey !== null ? (
                      forecast ? (
                        <div className="flex flex-col gap-1.5">
                          <div className="text-xs text-slate-400">正在按当前时段与选项刷新审批流…</div>
                          {renderNodes(forecast, true)}
                        </div>
                      ) : (
                        <div className="text-xs text-slate-400">输入完成后将自动预演审批流…</div>
                      )
                    ) : review.conflict ? (
                      <div className="text-xs text-slate-400">当前时段与已有申请重叠，调整时段后将自动预演审批流。</div>
                    ) : currentBreakdown && (!currentBreakdown.meetsThreshold || !currentBreakdown.roundedHours) ? (
                      <div className="text-xs text-slate-400">达到起算门槛且折算时长大于零后将自动预演审批流。</div>
                    ) : (
                      <div className="text-xs text-slate-400">选择候选加班日后自动预演审批人与抄送节点。</div>
                    )}
                  </div>
                );
              })()}

              {/* Rule summary */}
              <div
                className="p-3.5 rounded-[15px] flex flex-col gap-1"
                style={glassCardStyle()}
              >
                <div className="flex items-center justify-between">
                  <span className="text-xs font-semibold text-slate-300">加班计算规则</span>
                  <span
                    className="text-[10.5px] font-semibold px-2 py-0.5 rounded-full"
                    style={
                      rule.source === "enterprise"
                        ? statusPillStyle(DESKTOP_COLORS.brandBright)
                        : statusPillStyle("#94A3B8")
                    }
                  >
                    {rule.source === "enterprise" ? "企业规则" : rule.source === "partial" ? "部分使用默认规则" : "默认规则"}
                  </span>
                </div>
                <div className="text-[11.5px] text-slate-400">
                  {dayKind} · 起算门槛：{activeRule.startTime} 分钟 · {roundTypeLabel(activeRule.roundType)}（步长{" "}
                  {activeRule.stepValue}h）
                </div>
                <div className="text-[11.5px] text-slate-400 truncate" title={framesText}>
                  扣除时段：{framesText}
                </div>
              </div>
            </aside>
          </div>
        </fieldset>
      </div>

      {/* Edge-to-edge Glass Footer Dock */}
      <fieldset disabled={submittingLock || loading} className="contents">
        <div className="shrink-0 border-t border-white/[0.10] bg-white/[0.03] px-4 py-3">
          <div
            role="status"
            className="shrink-0 max-h-24 overflow-auto text-xs whitespace-pre-wrap break-words empty:hidden mb-2 space-y-1.5"
          >
            {pending && (
              <div className="rounded-[10px] p-2.5 bg-[#FBBF24]/14 border border-[#FBBF24]/30 text-[#FDE68A] font-semibold">
                结果待核实 · 请勿重复提交{" "}
                {unresolved
                  .map((r) => formatBeijingDateTime(r.startMs) + " – " + formatBeijingDateTime(r.endMs))
                  .join("、")}{" "}
                <button disabled={!ready} className="underline text-[#FBBF24] cursor-pointer disabled:opacity-50" onClick={verifyHistory}>
                  核实历史状态
                </button>
              </div>
            )}
            {historyError && (
              <div className="text-[#F87171]">
                历史核验失败：{historyError}{" "}
                <button className="underline cursor-pointer" onClick={verifyHistory}>重试核验</button>
              </div>
            )}
            {validationError && <div className="text-[#FBBF24] font-medium">{validationError}</div>}
            {ready && !pendingConflict && review.warning && (
              <div className="text-[#FBBF24]">{review.warning}</div>
            )}
          </div>
          <footer className="flex items-center gap-2">
            <div className="flex-1 text-xs text-slate-400 max-h-14 overflow-auto">{disabledReason}</div>
            <button
              type="button"
              disabled={!currentBreakdown}
              onClick={() => void handleCopySummary()}
              className={BTN_SECONDARY + " px-3 py-1.5 rounded-[9px] inline-flex items-center gap-1.5"}
            >
              {copiedNotice ? <Check size={13} /> : <Copy size={13} />}
              {copiedNotice ? "已复制摘要" : "复制加班摘要"}
            </button>
            <button
              type="button"
              disabled={!openUrl || !ledgerAvailable || pendingConflict || !!review.conflict || loading}
              onClick={() => void handleOpenDingTalk()}
              className={BTN_SECONDARY + " px-3 py-1.5 rounded-[9px] inline-flex items-center gap-1.5"}
            >
              <ExternalLink size={13} />
              在钉钉打开
            </button>
            <button
              type="button"
              disabled={!canRequestConfirm}
              onClick={handleRequestConfirm}
              className={BTN_PROMINENT + " px-4 py-1.5 rounded-[9px]"}
            >
              {submission.kind === "submitting" ? "提交中…" : "提交加班申请"}
            </button>
          </footer>
        </div>
      </fieldset>
      {/* Secondary Confirmation Modal */}
      {submission.kind === "awaitingConfirmation" && (
        <dialog
          ref={dialog}
          aria-label="确认加班申请"
          className="m-auto bg-transparent text-[#F8FAFC] backdrop:bg-black/60 backdrop:backdrop-blur-[2px]"
          onCancel={() => setSubmission({ kind: "idle" })}
        >
          <div
            className="w-[480px] max-w-[90vw] max-h-[86vh] rounded-2xl border border-white/[0.14] shadow-2xl p-5 flex flex-col gap-3"
            style={{ background: DESKTOP_COLORS.modalBackground, colorScheme: "dark" }}
          >
            <div className="flex items-center gap-2 text-[#60A5FA] font-bold text-base">
              <ShieldCheck size={18} />
              二次确认 · 提交加班申请
            </div>
            <p className="text-xs text-slate-400">
              请最后核对以下加班申请信息。点击「确认提交到钉钉」后将正式发起审批单。
            </p>
            <div className="overflow-y-auto dingtick-scroll min-h-0 break-all flex flex-col gap-3 text-xs">
              <pre className="whitespace-pre-wrap text-xs p-3 rounded-[10px] bg-white/[0.06] border border-white/[0.10] text-[#F8FAFC] select-text font-sans">
                {accountLabel} · {dayKind}{"\n"}{submission.confirmation.summaryText}
              </pre>
              {submission.confirmation.forecast.nodes.map((n) => (
                <div key={n.activityId} className="text-slate-200">
                  <b>
                    {n.kind === "cc" ? "抄送" : "审批"} · {n.name}
                  </b>{" "}
                  {n.actors.length} 人　{n.actors.join("、")}
                </div>
              ))}
              <div className="text-slate-300">
                抄送共{" "}
                {submission.confirmation.forecast.nodes
                  .filter((n) => n.kind === "cc")
                  .reduce((a, n) => a + n.actors.length, 0)}{" "}
                人
              </div>
              <div className="text-slate-300">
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
                <label className="bg-[#FBBF24]/14 border border-[#FBBF24]/30 text-[#FDE68A] p-3 rounded-xl whitespace-pre-wrap cursor-pointer">
                  <input type="checkbox" checked={ack} onChange={(e) => setAck(e.target.checked)} className="accent-[#0A84FF]" />{" "}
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
                className={BTN_SECONDARY + " px-3 py-1.5 rounded-[9px]"}
              >
                返回修改
              </button>
              <button
                type="button"
                disabled={submittingLock || !canRequestConfirm || (!!review.warning && !ack)}
                onClick={() => void handleConfirmSubmit()}
                className={BTN_PROMINENT + " px-4 py-1.5 rounded-[9px]"}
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
