import { invoke } from "@tauri-apps/api/core";
import {
  AlertTriangle,
  CalendarDays,
  ChartColumn,
  ChevronLeft,
  ChevronRight,
  Clock,
  Coffee,
  Info,
  MoonStar,
  RefreshCw,
  Sunrise,
  Sunset,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { isTauriRuntime } from "../bridge/client";
import {
  BRAND_ICON_STYLE,
  BTN_SECONDARY,
  BTN_WARNING,
  DESKTOP_COLORS,
  DESKTOP_PALETTE,
  SELECTED_PILL_STYLE,
  glassCardStyle,
  statusPillStyle,
} from "../skins/desktopTheme";

import type { WeekStartDay } from "../types/attendance";

interface Day {
  day: string;
  start: string | null;
  end: string | null;
  endNextDay?: boolean;
  restDay?: boolean;
  work: number | null;
  overtime: number | null;
  breakDeducted?: number | null;
  issues: string[];
  status: string;
}

interface Props {
  accountId: string;
  today: string;
  weekStartDay: WeekStartDay;
  cacheRevision: number;
  liveSyncKey?: string;
  punchesVerified?: boolean;
  active: boolean;
  selectedMonthRef: { current: string };
}

// Use UTC arithmetic on Beijing date keys so the computer's local timezone cannot shift a day.
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const shift = (day: string, n: number) => iso(Date.parse(day) + n * 86400000);
const offset = (day: string) => (new Date(day).getUTCDay() + 6) % 7;
const weekOffset = (day: string, weekStartDay: WeekStartDay) =>
  weekStartDay === "sunday" ? new Date(day).getUTCDay() : offset(day);
const weekStartOf = (day: string, weekStartDay: WeekStartDay) =>
  shift(day, -weekOffset(day, weekStartDay));
const weekdayLabel = (day: string) => "周" + "一二三四五六日"[offset(day)];

interface DurationSegment {
  value: string;
  unit: string;
}

const BASE_WIDTH = 960;
const BASE_HEIGHT = 680;
const sc = (px: number) => `calc(${px}px * var(--s, 1))`;

const computeScale = (w: number, h: number): number =>
  Math.min(2, Math.max(1, Math.min(Math.max(w, BASE_WIDTH) / BASE_WIDTH, Math.max(h, BASE_HEIGHT) / BASE_HEIGHT)));

function durationSegments(seconds: number | null | undefined): DurationSegment[] | null {
  if (seconds == null) return null;
  if (seconds <= 0) return [{ value: "0", unit: "分钟" }];
  if (seconds < 60) return [{ value: "<1", unit: "分钟" }];
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor(seconds / 60) % 60;
  if (hours === 0) return [{ value: String(minutes), unit: "分钟" }];
  if (minutes === 0) return [{ value: String(hours), unit: "小时" }];
  return [
    { value: String(hours), unit: "小时" },
    { value: String(minutes), unit: "分" },
  ];
}

function inlineDuration(seconds: number | null | undefined): string {
  const segments = durationSegments(seconds);
  return segments ? segments.map(seg => seg.value + seg.unit).join("") : "—";
}

function compactDuration(seconds: number | null | undefined): string {
  if (seconds == null) return "—";
  if (seconds <= 0) return "0m";
  if (seconds < 60) return "<1m";
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor(seconds / 60) % 60;
  if (hours === 0) return `${minutes}m`;
  if (minutes === 0) return `${hours}h`;
  return `${hours}h${minutes}m`;
}

function clockTimeParts(raw: string | null | undefined): { hm: string; sec: string | null } | null {
  if (!raw) return null;
  const parts = raw.split(":");
  if (parts.length < 2) return { hm: raw, sec: null };
  const hm = `${parts[0].padStart(2, "0")}:${parts[1].padStart(2, "0")}`;
  if (parts.length >= 3 && parts[2] !== "00") {
    return { hm, sec: `:${parts[2].padStart(2, "0")}` };
  }
  return { hm, sec: null };
}

function monthTitle(year: number, monthNum: number): string {
  return `${year}年${monthNum}月`;
}

function detailDateTitle(day: string, today: string): string {
  const [, mRaw, dRaw] = day.split("-");
  const base = `${Number(mRaw)}月${Number(dRaw)}日 ${weekdayLabel(day)}`;
  if (day.slice(0, 4) === today.slice(0, 4)) return base;
  return `${day.slice(0, 4)}年${base}`;
}

function anomalyDateLabel(day: string): string {
  const parts = day.split("-");
  return parts.length === 3 ? `${parts[1]}月${parts[2]}日` : day.slice(5);
}

function dayTooltip(day: string, today: string, row?: Day): string {
  const title = detailDateTitle(day, today);
  if (!row) return `${title} · 无记录`;
  if (row.issues.length) return `${title} · ${row.status}`;
  if (row.work != null) {
    const parts = [`${title} · 工时 ${inlineDuration(row.work)}`];
    if (row.overtime != null && row.overtime > 0) {
      parts.push(`加班 ${inlineDuration(row.overtime)}`);
    }
    return parts.join(" · ");
  }
  return `${title} · ${row.status}`;
}

function sumValues(rows: Day[], field: "work" | "overtime"): number[] {
  return rows.map(row => row[field]).filter((n): n is number => n != null);
}

function totalSeconds(values: number[]): number | null {
  return values.length ? values.reduce((a, b) => a + b, 0) : null;
}

function averageCaption(values: number[]): string {
  if (!values.length) return "暂无完整记录";
  const avg = Math.floor(values.reduce((a, b) => a + b, 0) / values.length);
  return `完整打卡 ${values.length} 天 · 日均 ${inlineDuration(avg)}`;
}

function overtimeCaption(values: number[], isCurrentMonth: boolean): string {
  if (!values.length) return "缺少卡点依据";
  const count = values.filter(v => v > 0).length;
  return count > 0 ? `加班 ${count} 天` : (isCurrentMonth ? "本月暂无加班" : "当月暂无加班");
}

function DurationDisplay({
  seconds,
  numberPx,
  unitPx,
  selectable = false,
}: {
  seconds: number | null | undefined;
  numberPx: number;
  unitPx: number;
  selectable?: boolean;
}) {
  const segments = durationSegments(seconds);
  const baseClass = `inline-flex items-baseline whitespace-nowrap tabular-nums leading-tight ${selectable ? "select-text" : ""}`;
  if (!segments) {
    return (
      <span className={`${baseClass} font-semibold`} style={{ fontSize: sc(numberPx) }}>
        —
      </span>
    );
  }
  return (
    <span className={baseClass}>
      {segments.map((seg, idx) => (
        <span
          key={seg.unit}
          className="inline-flex items-baseline"
          style={idx > 0 ? { marginLeft: sc(5) } : undefined}
        >
          <span className="font-semibold" style={{ fontSize: sc(numberPx) }}>{seg.value}</span>
          <span
            className="font-medium text-slate-400/80"
            style={{ fontSize: sc(unitPx), marginLeft: sc(2) }}
          >
            {seg.unit}
          </span>
        </span>
      ))}
    </span>
  );
}

function ClockTimeDisplay({
  raw,
  nextDay = false,
  numberPx,
  secPx,
}: {
  raw: string | null | undefined;
  nextDay?: boolean;
  numberPx: number;
  secPx: number;
}) {
  const parts = clockTimeParts(raw);
  if (!parts) {
    return (
      <span className="font-medium tabular-nums select-text leading-tight" style={{ fontSize: sc(numberPx) }}>
        —
      </span>
    );
  }
  return (
    <span className="inline-flex items-baseline whitespace-nowrap leading-tight" style={{ gap: sc(5) }}>
      <span className="inline-flex items-baseline tabular-nums select-text">
        <span className="font-semibold" style={{ fontSize: sc(numberPx) }}>{parts.hm}</span>
        {parts.sec && (
          <span className="font-normal text-slate-400/80" style={{ fontSize: sc(secPx) }}>
            {parts.sec}
          </span>
        )}
      </span>
      {nextDay && (
        <span
          className="shrink-0 rounded-full font-semibold leading-none"
          style={{
            ...statusPillStyle(DESKTOP_COLORS.brandBright),
            fontSize: sc(10.5),
            padding: `${sc(2)} ${sc(5.5)}`,
          }}
        >
          次日
        </span>
      )}
    </span>
  );
}

async function readDays(accountId: string, start: string, today: string, cachedThrough?: string): Promise<Day[]> {
  if (isTauriRuntime) return invoke("attendance_statistics", { accountId, start, cachedThrough });
  if (cachedThrough) return [];
  return Array.from({ length: 7 }, (_, i) => shift(start, i))
    .filter(day => day <= today && offset(day) < 5)
    .map(day => {
      const missing = day.endsWith("04") && day < today;
      const late = day.endsWith("02");
      const exactEight = day.endsWith("03");
      const overnight = day.endsWith("05") && day < today;
      const issues = missing ? ["缺下班卡"] : late ? ["迟到"] : [];
      return {
        day,
        start: late ? "09:35:18" : exactEight ? "09:02:18" : "09:00:00",
        end: missing ? null : overnight ? "00:25:10" : exactEight ? "18:02:18" : "18:25:42",
        endNextDay: overnight,
        work: missing ? null : exactEight ? 480 * 60 : overnight ? 540 * 60 : (late ? 525 : 565) * 60,
        overtime: missing ? null : overnight ? 23110 : exactEight ? 0 : 1542,
        breakDeducted: missing ? null : exactEight ? null : 3600,
        issues,
        status: issues[0] ?? "已完成",
      };
    });
}

export function StatisticsPanel({
  accountId,
  today,
  weekStartDay,
  cacheRevision,
  liveSyncKey,
  punchesVerified = false,
  active,
  selectedMonthRef,
}: Props) {
  const [selected, select] = useState(today);
  const [rows, setRows] = useState<Record<string, Day>>({});
  const [loading, setLoading] = useState(true);
  const [loadingWeeks, setLoadingWeeks] = useState<Set<string>>(() => new Set());
  const [failures, setFailures] = useState<Record<string, string>>({});
  const [retry, retryMissing] = useState(0);
  const [revision, refresh] = useState(0);
  const viewportRef = useRef<HTMLDivElement>(null);

  const fetchedWeeksRef = useRef<Set<string>>(new Set());
  const loadedRevisionRef = useRef(-1);
  const loadedWeekStartRef = useRef<WeekStartDay>(weekStartDay);
  const loadedCacheRevisionRef = useRef(cacheRevision);
  const pendingReloadRef = useRef(false);
  const initialLiveKeyRef = useRef(liveSyncKey);
  const selectedRef = useRef(selected);
  selectedRef.current = selected;

  useEffect(() => {
    const el = viewportRef.current;
    if (!el) return;
    const apply = (w: number, h: number) => {
      el.style.setProperty("--s", computeScale(w, h).toFixed(4));
    };
    apply(el.clientWidth, el.clientHeight);
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(entries => {
      for (const entry of entries) {
        const { width, height } = entry.contentRect;
        apply(width, height);
      }
    });
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  const month = selected.slice(0, 7);
  selectedMonthRef.current = month;
  const todayMonth = today.slice(0, 7);
  const first = month + "-01";
  const [year, number] = month.split("-").map(Number);
  const count = new Date(Date.UTC(year, number, 0)).getUTCDate();
  const dates = Array.from({ length: count }, (_, i) => shift(first, i));
  const last = dates[count - 1];
  const leadingOffset = weekOffset(first, weekStartDay);
  const rowCount = Math.ceil((leadingOffset + count) / 7);
  const gridStart = shift(first, -leadingOffset);
  const gridWeeks = Array.from({ length: rowCount }, (_, rowIdx) =>
    Array.from({ length: 7 }, (_, colIdx) => shift(gridStart, rowIdx * 7 + colIdx))
  );
  const weekdayHeaders = weekStartDay === "sunday" ? "日一二三四五六" : "一二三四五六日";
  const isWeekendCol = (idx: number) => (weekStartDay === "sunday" ? idx === 0 || idx === 6 : idx >= 5);

  const days = dates.map(day => rows[day]).filter(Boolean);
  const weeks = gridWeeks.map(group => group[0]).filter(w => w <= today);
  const missingWeeks = weeks.filter(w => failures[w]);
  const failedWeeks = missingWeeks.length;
  const error = failures[missingWeeks[0]];
  const synced = weeks.filter(w => fetchedWeeksRef.current.has(w)).length;
  const cached = days.filter(d => !fetchedWeeksRef.current.has(weekStartOf(d.day, weekStartDay)));
  const gross = days.filter(d => d.work != null && d.breakDeducted == null);
  const selectedWeekStart = weekStartOf(selected, weekStartDay);
  const isCurrentWeek = selectedWeekStart === weekStartOf(today, weekStartDay);
  const isCurrentMonth = month === todayMonth;
  const week = Object.values(rows).filter(row => weekStartOf(row.day, weekStartDay) === selectedWeekStart);
  const anomalies = days.filter(row => row.issues.length).reverse();
  const current = rows[selected];

  // Keyboard shortcut: Ctrl+R / Cmd+R to refresh
  useEffect(() => {
    if (!active) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "r") {
        event.preventDefault();
        if (!loading) refresh(v => v + 1);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [active, loading]);

  // Sync live punch/schedule updates for today without triggering a full reload
  useEffect(() => {
    if (liveSyncKey === initialLiveKeyRef.current) return;
    initialLiveKeyRef.current = liveSyncKey;
    let cancelled = false;
    readDays(accountId, today, today, today)
      .then(cached => {
        if (cancelled) return;
        const todayRow = cached.find(r => r.day === today);
        if (!todayRow) return;
        setRows(prev => {
          const existing = prev[today];
          const keepFlags = (existing?.issues ?? []).filter(f => f === "迟到" || f === "早退");
          const mergedIssues = Array.from(new Set([...todayRow.issues, ...keepFlags]));
          const mergedStatus = mergedIssues.length
            ? mergedIssues.join(" · ")
            : todayRow.status === "待确认" && (existing?.status === "待补全" || punchesVerified)
              ? "待补全"
              : todayRow.status;
          return { ...prev, [today]: { ...todayRow, issues: mergedIssues, status: mergedStatus } };
        });
      })
      .catch(() => {});
    return () => { cancelled = true; };
  }, [liveSyncKey, accountId, today, punchesVerified]);

  useEffect(() => {
    let cancelled = false;
    const weekStartChanged = weekStartDay !== loadedWeekStartRef.current;
    const cacheCleared = cacheRevision !== loadedCacheRevisionRef.current;
    const forceRefresh =
      pendingReloadRef.current || revision !== loadedRevisionRef.current || weekStartChanged || cacheCleared;
    if (forceRefresh) {
      fetchedWeeksRef.current.clear();
      setFailures({});
      loadedRevisionRef.current = revision;
      loadedWeekStartRef.current = weekStartDay;
      if (cacheCleared) {
        loadedCacheRevisionRef.current = cacheRevision;
        setRows(prev => (prev[today] ? { [today]: prev[today] } : {}));
      }
      if (!active) {
        pendingReloadRef.current = true;
        return;
      }
      pendingReloadRef.current = false;
    }
    if (!active) return;

    async function load() {
      try {
        const cached = await readDays(accountId, gridStart, today, shift(gridStart, rowCount * 7 - 1));
        if (cancelled) return;
        setRows(prev => {
          const next = { ...prev };
          for (const row of cached) {
            if (!next[row.day]) next[row.day] = row;
          }
          return next;
        });
      } catch {
        // Live week fetches below will report any network errors.
      }

      const pending = weeks.filter(w => forceRefresh || !fetchedWeeksRef.current.has(w));
      if (!pending.length) {
        if (!cancelled) {
          setLoading(false);
          setLoadingWeeks(new Set());
        }
        return;
      }

      const focusWeekStart = weekStartOf(selectedRef.current, weekStartDay);
      const ordered = [
        ...pending.filter(w => w === focusWeekStart),
        ...pending.filter(w => w !== focusWeekStart),
      ];

      setLoading(true);
      setFailures(prev => Object.fromEntries(Object.entries(prev).filter(([w]) => !pending.includes(w))));
      setLoadingWeeks(new Set(ordered));

      let cursor = 0;
      const concurrency = Math.min(3, ordered.length);

      async function worker() {
        while (!cancelled) {
          const idx = cursor++;
          if (idx >= ordered.length) return;
          const start = ordered[idx];
          try {
            const result = await readDays(accountId, start, today);
            if (cancelled) return;
            fetchedWeeksRef.current.add(start);
            setRows(prev => ({
              ...prev,
              ...Object.fromEntries(result.map(row => [row.day, row])),
            }));
          } catch (err) {
            if (!cancelled) {
              setFailures(prev => ({ ...prev, [start]: String(err) || "同步失败" }));
            }
          } finally {
            if (!cancelled) {
              setLoadingWeeks(prev => {
                const next = new Set(prev);
                next.delete(start);
                return next;
              });
            }
          }
        }
      }

      await Promise.all(Array.from({ length: concurrency }, () => worker()));
      if (!cancelled) {
        setLoading(false);
        setLoadingWeeks(new Set());
      }
    }

    void load();
    return () => { cancelled = true; };
  }, [first, last, accountId, today, weekStartDay, cacheRevision, revision, retry, active]);

  function move(delta: number) {
    const max = new Date(Date.UTC(year, number + delta, 0)).getUTCDate();
    const next = iso(Date.UTC(year, number + delta - 1, Math.min(max, Number(selected.slice(-2)))));
    select(next > today ? today : next);
  }

  const weekWorks = sumValues(week, "work");
  const monthWorks = sumValues(days, "work");
  const monthOvertimes = sumValues(days, "overtime");

  const metrics = [
    {
      label: isCurrentWeek ? "本周工时" : "所选周工时",
      seconds: totalSeconds(weekWorks),
      caption: averageCaption(weekWorks),
      icon: Clock,
      tint: DESKTOP_COLORS.brandPrimary,
    },
    {
      label: isCurrentMonth ? "本月工时" : `${monthNumberPrefix(number)}工时`,
      seconds: totalSeconds(monthWorks),
      caption: averageCaption(monthWorks),
      icon: CalendarDays,
      tint: DESKTOP_COLORS.teal,
    },
    {
      label: (isCurrentMonth ? "本月" : monthNumberPrefix(number)) + "加班估算",
      seconds: totalSeconds(monthOvertimes),
      caption: overtimeCaption(monthOvertimes, isCurrentMonth),
      icon: MoonStar,
      tint: DESKTOP_PALETTE.overtime,
    },
  ];

  const cardStyle = { padding: sc(14), borderRadius: sc(15) };
  const secondaryText = "text-slate-300/75";
  const muted = "text-slate-400/75";
  const buttonStyle = { fontSize: sc(12.5), padding: `${sc(5)} ${sc(11)}`, borderRadius: sc(8) };
  const navButtonStyle = { width: sc(30), height: sc(28), borderRadius: sc(8) };

  const currentHasIssue = !!current?.issues.length;
  const currentInProgress = !currentHasIssue && current?.work == null && current?.status === "待补全";
  const currentStatusText = current?.status ?? (loading ? "同步中" : error ? "待确认" : "无记录");
  const currentBadgeColor = currentHasIssue
    ? DESKTOP_PALETTE.warning
    : current?.work != null
      ? DESKTOP_PALETTE.success
      : currentInProgress
        ? DESKTOP_COLORS.brandBright
        : "#94A3B8";
  const detailTint = currentHasIssue
    ? DESKTOP_PALETTE.warning
    : current?.work != null
      ? DESKTOP_PALETTE.success
      : undefined;

  return (
    <div
      ref={viewportRef}
      className="h-full w-full overflow-auto bg-transparent text-[#F8FAFC] tabular-nums"
      style={{ fontSize: sc(13) }}
    >
      <main
        className="min-h-[680px] h-full min-w-[960px] w-full flex flex-col"
        style={{ padding: `${sc(10)} ${sc(14)} ${sc(12)}`, gap: sc(10) }}
      >
        <header className="flex items-center shrink-0" style={{ gap: sc(10) }}>
          <span
            className="shrink-0 grid place-items-center text-white"
            style={{ ...BRAND_ICON_STYLE, width: sc(28), height: sc(28), borderRadius: sc(8) }}
          >
            <ChartColumn style={{ width: sc(14), height: sc(14) }} />
          </span>
          <h1 className="min-w-0 flex-1 font-bold leading-tight text-[#F8FAFC] truncate" style={{ fontSize: sc(17) }}>
            考勤统计
          </h1>
          <div className={muted + " flex shrink-0 flex-col items-end"} style={{ fontSize: sc(12) }}>
            <span role="status">{loading ? "同步中" : "已同步"} {synced}/{weeks.length} 周</span>
            <div className="flex gap-2">
              <button
                className="enabled:underline enabled:cursor-pointer enabled:hover:text-[#F8FAFC] disabled:opacity-60"
                disabled={!gross.length}
                title="定位未扣休息的首日"
                onClick={() => select(gross[0].day)}
              >
                未扣休息 {gross.length} 天
              </button>
              <button
                className="enabled:underline enabled:cursor-pointer enabled:hover:text-[#F8FAFC] disabled:opacity-60"
                disabled={!cached.length}
                title="定位缓存记录"
                onClick={() => select(cached[0].day)}
              >
                缓存 {cached.length} 天
              </button>
            </div>
          </div>
          <button
            className={BTN_SECONDARY}
            style={buttonStyle}
            disabled={selected === today}
            onClick={() => select(today)}
          >
            今天
          </button>
          <button
            className={BTN_SECONDARY + " flex items-center"}
            style={{ ...buttonStyle, gap: sc(6) }}
            disabled={loading}
            onClick={() => refresh(v => v + 1)}
          >
            <RefreshCw style={{ width: sc(13.5), height: sc(13.5) }} className={loading ? "animate-spin" : ""} />刷新
          </button>
        </header>

        <section className="grid grid-cols-3 shrink-0" style={{ gap: sc(12) }}>
          {metrics.map(({ label, seconds, caption, icon: Icon, tint }) => (
            <div
              key={label}
              className="flex items-center justify-between"
              style={{ ...glassCardStyle(tint), ...cardStyle, gap: sc(10) }}
            >
              <div className="min-w-0">
                <div className={secondaryText + " font-medium truncate"} style={{ fontSize: sc(13) }}>{label}</div>
                <div style={{ marginTop: sc(3) }}>
                  <DurationDisplay seconds={seconds} numberPx={24} unitPx={13} />
                </div>
                <div
                  className={muted + " truncate"}
                  style={{ fontSize: sc(12), marginTop: sc(3) }}
                  title={caption}
                >
                  {caption}
                </div>
              </div>
              <span
                className="grid place-items-center shrink-0"
                style={{
                  ...statusPillStyle(tint),
                  width: sc(38),
                  height: sc(38),
                  borderRadius: sc(11),
                }}
              >
                <Icon style={{ width: sc(18), height: sc(18) }} />
              </span>
            </div>
          ))}
        </section>

        {error && (
          <div
            role="alert"
            className="shrink-0 flex items-center justify-between text-[#FBBF24]"
            style={{
              ...glassCardStyle(DESKTOP_PALETTE.warning),
              gap: sc(10),
              padding: `${sc(9)} ${sc(14)}`,
              borderRadius: sc(12),
              fontSize: sc(12.5),
            }}
          >
            <span className="flex items-center min-w-0 truncate" style={{ gap: sc(8) }}>
              <AlertTriangle style={{ width: sc(14), height: sc(14) }} className="shrink-0" />
              <button className="shrink-0 cursor-pointer underline" onClick={() => select(missingWeeks[0] < first ? first : missingWeeks[0])}>
                定位 {missingWeeks[0].slice(5)} 所在周
              </button>
              <span className="truncate">
                {failedWeeks > 1
                  ? `${error}（${failedWeeks} 周未完成），仅显示已获取或缓存的记录。`
                  : `${error}，仅显示已获取或缓存的记录。`}
              </span>
            </span>
            <button
              className={BTN_WARNING}
              style={{ fontSize: sc(12.5), padding: `${sc(5)} ${sc(11)}`, borderRadius: sc(7) }}
              disabled={loading}
              onClick={() => retryMissing(v => v + 1)}
            >
              重试缺段
            </button>
          </div>
        )}

        <div
          className="grid flex-1 min-h-0"
          style={{
            gap: sc(12),
            gridTemplateColumns: `minmax(0, 1fr) minmax(${sc(320)}, 32%)`,
          }}
        >
          <section
            className="flex flex-col min-h-0"
            style={{ ...glassCardStyle(), ...cardStyle, borderRadius: sc(16), gap: sc(10) }}
          >
            <div className="flex items-center shrink-0" style={{ gap: sc(10) }}>
              <button
                className={BTN_SECONDARY + " grid place-items-center"}
                style={navButtonStyle}
                onClick={() => move(-1)}
                aria-label="上个月"
              >
                <ChevronLeft style={{ width: sc(14), height: sc(14) }} />
              </button>
              <strong className="font-semibold whitespace-nowrap text-[#F8FAFC]" style={{ fontSize: sc(17) }}>
                {monthTitle(year, number)}
              </strong>
              <button
                className={BTN_SECONDARY + " grid place-items-center"}
                style={navButtonStyle}
                disabled={month >= todayMonth}
                onClick={() => move(1)}
                aria-label="下个月"
              >
                <ChevronRight style={{ width: sc(14), height: sc(14) }} />
              </button>
              <div
                className={`ml-auto flex items-center shrink-0 whitespace-nowrap ${secondaryText}`}
                style={{ gap: sc(10), fontSize: sc(12) }}
              >
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full" style={{ width: sc(7), height: sc(7), background: DESKTOP_PALETTE.success }} />完整
                </span>
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full" style={{ width: sc(7), height: sc(7), background: DESKTOP_COLORS.brandPrimary }} />在岗
                </span>
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full" style={{ width: sc(7), height: sc(7), background: DESKTOP_PALETTE.warning }} />异常
                </span>
              </div>
            </div>
            <div className="grid grid-cols-7 text-center shrink-0" style={{ gap: sc(5) }}>
              {Array.from(weekdayHeaders, (d, idx) => (
                <span
                  key={d}
                  className={`font-medium ${isWeekendCol(idx) ? "text-slate-500/80" : muted}`}
                  style={{ fontSize: sc(13.5) }}
                >
                  {d}
                </span>
              ))}
            </div>
            <div className="flex flex-col flex-1 min-h-0" style={{ gap: sc(4) }}>
              {gridWeeks.map(weekDays => {
                const weekStart = weekDays[0];
                const isSelectedRow = weekDays.includes(selected);
                const isRowLoading = loadingWeeks.has(weekStart);
                return (
                  <div
                    key={weekStart}
                    className={"grid grid-cols-7 flex-1 min-h-0 border transition-colors "
                      + (isSelectedRow ? "bg-[#0A84FF]/[0.13] border-[#0A84FF]/24" : "border-transparent")}
                    style={{ gap: sc(5), padding: sc(3), borderRadius: sc(11) }}
                  >
                    {weekDays.map((day, colIdx) => {
                      const row = rows[day];
                      const inMonth = day.slice(0, 7) === month;
                      const isFuture = day > today;
                      const isWeekend = isWeekendCol(colIdx);
                      const issue = !!row?.issues.length;
                      const inProgress = !issue && row?.work == null && row?.status === "待补全";
                      const active = day === selected;
                      const isToday = day === today;
                      const tone = active
                        ? "text-white"
                        : inMonth && !isFuture
                          ? "bg-white/[0.055] border border-white/[0.08] text-[#F8FAFC] enabled:hover:bg-[#0A84FF]/18 enabled:hover:border-[#0A84FF]/32"
                          : "bg-white/[0.025] border border-white/[0.04] text-slate-300 enabled:hover:bg-[#0A84FF]/14";
                      const dotColor = issue
                        ? (active ? "#FDE047" : DESKTOP_PALETTE.warning)
                        : row?.work != null
                          ? (active ? "#6EE7B7" : DESKTOP_PALETTE.success)
                          : inProgress
                            ? (active ? "rgba(255,255,255,0.92)" : DESKTOP_COLORS.brandPrimary)
                            : "";
                      const subtitle = row?.work != null
                        ? compactDuration(row.work)
                        : issue
                          ? "异常"
                          : inProgress
                            ? "在岗"
                            : row?.status === "休息"
                              ? "休"
                              : isRowLoading && !isFuture && !row
                                ? "…"
                                : "";
                      const dayNum = Number(day.slice(-2));
                      return (
                        <button
                          key={day}
                          aria-label={day + " " + (row?.status ?? "无记录")}
                          aria-pressed={active}
                          title={dayTooltip(day, today, row)}
                          disabled={isFuture}
                          onClick={() => select(day)}
                          className={`relative flex flex-col justify-center items-center cursor-pointer disabled:opacity-30 disabled:cursor-default transition-colors `
                            + tone
                            + (!inMonth && !isFuture ? " opacity-50" : "")}
                          style={{
                            gap: sc(2.5),
                            padding: `${sc(4)} ${sc(3)}`,
                            borderRadius: sc(10),
                            ...(active ? SELECTED_PILL_STYLE : {}),
                            ...(isToday && !active
                              ? { boxShadow: `inset 0 0 0 max(1.5px, ${sc(1.5)}) ${DESKTOP_COLORS.brandPrimary}` }
                              : {}),
                          }}
                        >
                          {dotColor && (
                            <span
                              className="absolute rounded-full"
                              style={{
                                width: sc(6.5),
                                height: sc(6.5),
                                top: sc(5),
                                right: sc(5),
                                background: dotColor,
                              }}
                            />
                          )}
                          <span
                            className={"font-semibold leading-tight "
                              + (!active && isToday ? "text-[#60A5FA]"
                                : !active && isWeekend ? "text-slate-300/70" : "")}
                            style={{ fontSize: sc(17) }}
                          >
                            {dayNum}
                          </span>
                          <span
                            className={"font-medium leading-tight max-w-full truncate min-h-[1em] "
                              + (active ? "text-white/90"
                                : issue ? "text-[#FBBF24]"
                                  : inProgress ? "text-[#60A5FA]"
                                    : "text-slate-400/80")}
                            style={{ fontSize: sc(12.5), paddingInline: sc(2) }}
                          >
                            {subtitle}
                          </span>
                        </button>
                      );
                    })}
                  </div>
                );
              })}
            </div>
          </section>

          <aside className="grid grid-rows-[auto_minmax(0,1fr)] min-h-0" style={{ gap: sc(12) }}>
            <section style={{ ...glassCardStyle(detailTint), ...cardStyle }}>
              <div className="flex items-center justify-between" style={{ gap: sc(8), marginBottom: sc(11) }}>
                <strong className="font-semibold truncate text-[#F8FAFC]" style={{ fontSize: sc(15.5) }}>
                  {detailDateTitle(selected, today)}
                </strong>
                <span
                  className="shrink-0 rounded-full font-semibold"
                  style={{ ...statusPillStyle(currentBadgeColor), fontSize: sc(12), padding: `${sc(3)} ${sc(9)}` }}
                >
                  {currentStatusText}
                </span>
              </div>
              <div className="grid grid-cols-2" style={{ columnGap: sc(12), rowGap: sc(11) }}>
                <div className="min-w-0">
                  <div className={"flex items-center " + secondaryText} style={{ fontSize: sc(12.5), marginBottom: sc(4), gap: sc(5) }}>
                    <span
                      className="grid place-items-center shrink-0"
                      style={{
                        width: sc(18),
                        height: sc(18),
                        borderRadius: sc(5),
                        background: `${DESKTOP_PALETTE.startPunchAccent}28`,
                        color: DESKTOP_PALETTE.startPunchAccent,
                      }}
                    >
                      <Sunrise style={{ width: sc(10), height: sc(10) }} />
                    </span>
                    上班打卡
                  </div>
                  <ClockTimeDisplay raw={rowOrNull(current?.start)} numberPx={17.5} secPx={12} />
                </div>
                <div className="min-w-0">
                  <div className={"flex items-center " + secondaryText} style={{ fontSize: sc(12.5), marginBottom: sc(4), gap: sc(5) }}>
                    <span
                      className="grid place-items-center shrink-0"
                      style={{
                        width: sc(18),
                        height: sc(18),
                        borderRadius: sc(5),
                        background: `${DESKTOP_PALETTE.endPunchAccent}28`,
                        color: DESKTOP_PALETTE.endPunchAccent,
                      }}
                    >
                      <Sunset style={{ width: sc(10), height: sc(10) }} />
                    </span>
                    下班打卡
                  </div>
                  <ClockTimeDisplay
                    raw={rowOrNull(current?.end)}
                    nextDay={!!current?.endNextDay}
                    numberPx={17.5}
                    secPx={12}
                  />
                </div>
                <div
                  className="min-w-0 border-t border-white/[0.10]"
                  style={{ paddingTop: sc(11) }}
                >
                  <div className={secondaryText} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>工作时长</div>
                  <DurationDisplay seconds={current?.work} numberPx={17.5} unitPx={12} selectable />
                </div>
                <div
                  className="min-w-0 border-t border-white/[0.10]"
                  style={{ paddingTop: sc(11) }}
                >
                  <div className={secondaryText} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>加班估算</div>
                  <DurationDisplay seconds={current?.overtime} numberPx={17.5} unitPx={12} selectable />
                </div>
              </div>
              {current?.work != null && (
                <div
                  className={"border-t border-white/[0.10] flex items-center " + muted}
                  style={{ marginTop: sc(10), paddingTop: sc(8), gap: sc(5), fontSize: sc(12) }}
                >
                  {current.breakDeducted != null ? (
                    <>
                      <Coffee style={{ width: sc(13), height: sc(13) }} className="shrink-0" />
                      <span className="truncate">
                        {current.breakDeducted > 0
                          ? `已扣除休息 ${inlineDuration(current.breakDeducted)}`
                          : "当日无休息时段"}
                      </span>
                    </>
                  ) : (
                    <>
                      <Info style={{ width: sc(13), height: sc(13) }} className="shrink-0" />
                      <span className="truncate">未扣休息时段（无当日排班缓存）</span>
                    </>
                  )}
                </div>
              )}
            </section>

            <section
              className="flex flex-col flex-1 min-h-0 overflow-hidden"
              style={{ ...glassCardStyle(), ...cardStyle, gap: sc(10), minHeight: sc(140) }}
            >
              <div className="flex justify-between items-center shrink-0">
                <strong className="font-semibold text-[#F8FAFC]" style={{ fontSize: sc(15.5) }}>缺卡与异常</strong>
                <span className={muted} style={{ fontSize: sc(13) }}>{anomalies.length} 天</span>
              </div>
              {!anomalies.length ? (
                <div className={muted + " flex-1 grid place-items-center"} style={{ fontSize: sc(13) }}>
                  {loading ? "同步中…" : error ? "暂无可确认的异常记录" : "本月暂无异常记录"}
                </div>
              ) : (
                <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col" style={{ gap: sc(4) }}>
                  {anomalies.map(row => (
                    <button
                      key={row.day}
                      onClick={() => select(row.day)}
                      className={"flex w-full items-center justify-between cursor-pointer border transition-colors hover:bg-[#0A84FF]/12 "
                        + (row.day === selected ? "bg-[#0A84FF]/16 border-[#0A84FF]/30" : "border-transparent")}
                      style={{ gap: sc(8), padding: sc(9), borderRadius: sc(8) }}
                    >
                      <span className="flex items-center shrink-0" style={{ gap: sc(6) }}>
                        <span className="font-medium text-[#F8FAFC]" style={{ fontSize: sc(13.5) }}>{anomalyDateLabel(row.day)}</span>
                        <span className={muted} style={{ fontSize: sc(12) }}>{weekdayLabel(row.day)}</span>
                      </span>
                      <span className="inline-flex items-center min-w-0" style={{ gap: sc(4) }}>
                        <span className="text-[#FBBF24] font-medium truncate" style={{ fontSize: sc(13) }}>{row.status}</span>
                        <ChevronRight style={{ width: sc(12), height: sc(12) }} className={muted + " shrink-0"} />
                      </span>
                    </button>
                  ))}
                </div>
              )}
            </section>
          </aside>
        </div>

        <footer className={muted + " shrink-0"} style={{ fontSize: sc(11.5) }}>
          北京时间 · {weekStartDay === "sunday" ? "周日至周六" : "周一至周日"} · 工时扣除已知休息时段，无排班缓存的日期将在明细中标注。休息日按完整打卡估算加班，其他按确认或计划卡点估算，申请时另行折算。
        </footer>
      </main>
    </div>
  );
}

function monthNumberPrefix(num: number): string {
  return `${num}月`;
}

function rowOrNull(val: string | null | undefined): string | null {
  return val ?? null;
}
