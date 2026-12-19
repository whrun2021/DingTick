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
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { isTauriRuntime, openOvertime } from "../bridge/client";

interface Day {
  day: string;
  start: string | null;
  end: string | null;
  endNextDay?: boolean;
  work: number | null;
  overtime: number | null;
  breakDeducted?: number | null;
  issues: string[];
  status: string;
}

interface Props {
  accountId: string;
  today: string;
  accountLabel: string;
  liveSyncKey?: string;
}

// Use UTC arithmetic on Beijing date keys so the computer's local timezone cannot shift a day.
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const shift = (day: string, n: number) => iso(Date.parse(day) + n * 86400000);
const offset = (day: string) => (new Date(day).getUTCDay() + 6) % 7;
const monday = (day: string) => shift(day, -offset(day));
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
  return `出勤 ${values.length} 天 · 日均 ${inlineDuration(avg)}`;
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
            className="font-medium text-slate-500 dark:text-slate-400"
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
          <span className="font-normal text-slate-500 dark:text-slate-400" style={{ fontSize: sc(secPx) }}>
            {parts.sec}
          </span>
        )}
      </span>
      {nextDay && (
        <span
          className="shrink-0 rounded-full font-medium leading-none bg-indigo-500/12 text-indigo-600 dark:text-indigo-400"
          style={{ fontSize: sc(10.5), padding: `${sc(2)} ${sc(5.5)}` }}
        >
          次日
        </span>
      )}
    </span>
  );
}

async function readDays(accountId: string, start: string | null, today: string): Promise<Day[]> {
  if (isTauriRuntime) return invoke("attendance_statistics", { accountId, start });
  if (!start) return [];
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

export function StatisticsPanel({ accountId, today, accountLabel, liveSyncKey }: Props) {
  const [selected, select] = useState(today);
  const [rows, setRows] = useState<Record<string, Day>>({});
  const [loading, setLoading] = useState(true);
  const [loadingWeeks, setLoadingWeeks] = useState<Set<string>>(() => new Set());
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null);
  const [error, setError] = useState("");
  const [failedWeeks, setFailedWeeks] = useState(0);
  const [revision, refresh] = useState(0);
  const viewportRef = useRef<HTMLDivElement>(null);

  const fetchedWeeksRef = useRef<Set<string>>(new Set());
  const loadedRevisionRef = useRef(-1);
  const cacheSeededRef = useRef(false);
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
  const todayMonth = today.slice(0, 7);
  const first = month + "-01";
  const [year, number] = month.split("-").map(Number);
  const count = new Date(Date.UTC(year, number, 0)).getUTCDate();
  const dates = Array.from({ length: count }, (_, i) => shift(first, i));
  const last = dates[count - 1];
  const leadingOffset = offset(first);
  const rowCount = Math.ceil((leadingOffset + count) / 7);
  const gridStart = shift(first, -leadingOffset);
  const gridWeeks = Array.from({ length: rowCount }, (_, rowIdx) =>
    Array.from({ length: 7 }, (_, colIdx) => shift(gridStart, rowIdx * 7 + colIdx))
  );

  const days = dates.map(day => rows[day]).filter(Boolean);
  const selectedMonday = monday(selected);
  const isCurrentWeek = selectedMonday === monday(today);
  const isCurrentMonth = month === todayMonth;
  const week = Object.values(rows).filter(row => monday(row.day) === selectedMonday);
  const anomalies = days.filter(row => row.issues.length).reverse();
  const current = rows[selected];

  // Keyboard shortcut: Ctrl+R / Cmd+R to refresh
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "r") {
        event.preventDefault();
        if (!loading) refresh(v => v + 1);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [loading]);

  // Sync live punch/schedule updates for today without triggering a full reload
  useEffect(() => {
    if (liveSyncKey === initialLiveKeyRef.current) return;
    initialLiveKeyRef.current = liveSyncKey;
    let cancelled = false;
    readDays(accountId, null, today)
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
            : todayRow.status === "待确认" && existing?.status === "待补全"
              ? "待补全"
              : todayRow.status;
          return { ...prev, [today]: { ...todayRow, issues: mergedIssues, status: mergedStatus } };
        });
      })
      .catch(() => {});
    return () => { cancelled = true; };
  }, [liveSyncKey, accountId, today]);

  useEffect(() => {
    let cancelled = false;
    const forceRefresh = revision !== loadedRevisionRef.current;
    if (forceRefresh) {
      fetchedWeeksRef.current.clear();
      loadedRevisionRef.current = revision;
    }

    async function load() {
      if (!cacheSeededRef.current || forceRefresh) {
        try {
          const cached = await readDays(accountId, null, today);
          if (cancelled) return;
          cacheSeededRef.current = true;
          setRows(prev => {
            const next = { ...prev };
            for (const row of cached) {
              if (!next[row.day]) next[row.day] = row;
            }
            return next;
          });
        } catch {
          // Ignore cache seed error; live week fetches below will report errors if any.
        }
      }

      const weeks: string[] = [];
      for (let day = monday(first); day <= last && day <= today; day = shift(day, 7)) {
        weeks.push(day);
      }
      const pending = weeks.filter(w => forceRefresh || !fetchedWeeksRef.current.has(w));
      if (!pending.length) {
        if (!cancelled) {
          setLoading(false);
          setLoadingWeeks(new Set());
          setProgress(null);
        }
        return;
      }

      const focusMonday = monday(selectedRef.current);
      const ordered = [
        ...pending.filter(w => w === focusMonday),
        ...pending.filter(w => w !== focusMonday),
      ];

      setLoading(true);
      setError("");
      setFailedWeeks(0);
      setLoadingWeeks(new Set(ordered));
      setProgress({ done: 0, total: ordered.length });

      let cursor = 0;
      let completed = 0;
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
              setFailedWeeks(c => c + 1);
              setError(prev => prev || String(err));
            }
          } finally {
            if (!cancelled) {
              completed += 1;
              setProgress({ done: completed, total: ordered.length });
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
        setProgress(null);
      }
    }

    void load();
    return () => { cancelled = true; };
  }, [first, last, accountId, today, revision]);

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
      tone: "bg-indigo-500/10 text-indigo-500",
    },
    {
      label: isCurrentMonth ? "本月工时" : `${monthNumberPrefix(number)}工时`,
      seconds: totalSeconds(monthWorks),
      caption: averageCaption(monthWorks),
      icon: CalendarDays,
      tone: "bg-teal-500/10 text-teal-500",
    },
    {
      label: isCurrentMonth ? "本月加班" : `${monthNumberPrefix(number)}加班`,
      seconds: totalSeconds(monthOvertimes),
      caption: overtimeCaption(monthOvertimes, isCurrentMonth),
      icon: MoonStar,
      tone: "bg-orange-500/10 text-orange-500",
    },
  ];

  const cardClass = "bg-white dark:bg-slate-900 border border-slate-200/80 dark:border-slate-700";
  const cardStyle = { padding: sc(14), borderRadius: sc(14) };
  const muted = "text-slate-500 dark:text-slate-400";
  const buttonClass = "shrink-0 whitespace-nowrap cursor-pointer font-medium bg-slate-200/80 dark:bg-slate-800 hover:brightness-95 disabled:opacity-40 disabled:cursor-default transition-all";
  const buttonStyle = { fontSize: sc(13), padding: `${sc(6)} ${sc(12)}`, borderRadius: sc(8) };
  const navButtonStyle = { width: sc(30), height: sc(28), borderRadius: sc(8) };

  const currentHasIssue = !!current?.issues.length;
  const currentInProgress = !currentHasIssue && current?.work == null && current?.status === "待补全";
  const currentStatusText = current?.status ?? (loading ? "同步中" : error ? "待确认" : "无记录");
  const currentBadgeTone = currentHasIssue
    ? "bg-orange-500/12 text-orange-600 dark:text-orange-400"
    : current?.work != null
      ? "bg-green-500/12 text-green-600 dark:text-green-400"
      : currentInProgress
        ? "bg-indigo-500/12 text-indigo-600 dark:text-indigo-400"
        : "bg-slate-500/10 text-slate-500 dark:text-slate-400";

  return (
    <div
      ref={viewportRef}
      className="h-screen w-screen overflow-auto bg-[#f3f5fa] dark:bg-slate-950 text-slate-800 dark:text-slate-100 tabular-nums"
      style={{ fontSize: sc(13) }}
    >
      <main
        className="min-h-[680px] h-full min-w-[960px] w-full flex flex-col"
        style={{ padding: sc(16), gap: sc(12) }}
      >
        <header className="flex items-center shrink-0" style={{ gap: sc(12) }}>
          <span
            className="shrink-0 grid place-items-center bg-linear-to-br from-indigo-400 to-indigo-600 text-white"
            style={{ width: sc(38), height: sc(38), borderRadius: sc(11) }}
          >
            <ChartColumn style={{ width: sc(19), height: sc(19) }} />
          </span>
          <div className="min-w-0 flex-1">
            <h1 className="font-bold leading-tight" style={{ fontSize: sc(20) }}>考勤统计</h1>
            <p className={muted + " truncate"} style={{ fontSize: sc(12.5), marginTop: sc(2) }}>{accountLabel}</p>
          </div>
          {loading && progress && progress.total > 1 && (
            <span className={muted + " shrink-0 whitespace-nowrap"} style={{ fontSize: sc(12) }}>
              同步中 {progress.done}/{progress.total}
            </span>
          )}
          <button
            className="shrink-0 whitespace-nowrap cursor-pointer font-medium bg-orange-500/15 text-orange-600 dark:text-orange-400 hover:bg-orange-500/25 transition-all flex items-center"
            style={{ ...buttonStyle, gap: sc(5) }}
            onClick={() => void openOvertime(month)}
          >
            <MoonStar style={{ width: sc(13.5), height: sc(13.5) }} />
            加班申请
          </button>
          <button
            className={buttonClass}
            style={buttonStyle}
            disabled={selected === today}
            onClick={() => select(today)}
          >
            今天
          </button>
          <button
            className={buttonClass + " flex items-center"}
            style={{ ...buttonStyle, gap: sc(6) }}
            disabled={loading}
            onClick={() => refresh(v => v + 1)}
          >
            <RefreshCw style={{ width: sc(13.5), height: sc(13.5) }} className={loading ? "animate-spin" : ""} />刷新
          </button>
        </header>

        <section className="grid grid-cols-3 shrink-0" style={{ gap: sc(12) }}>
          {metrics.map(({ label, seconds, caption, icon: Icon, tone }) => (
            <div
              key={label}
              className={cardClass + " flex items-center justify-between"}
              style={{ ...cardStyle, gap: sc(10) }}
            >
              <div className="min-w-0">
                <div className={muted + " font-medium truncate"} style={{ fontSize: sc(13) }}>{label}</div>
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
                className={`${tone} rounded-full grid place-items-center shrink-0`}
                style={{ width: sc(38), height: sc(38) }}
              >
                <Icon style={{ width: sc(18), height: sc(18) }} />
              </span>
            </div>
          ))}
        </section>

        {error && (
          <div
            role="alert"
            className="shrink-0 flex items-center justify-between bg-orange-500/10 border border-orange-500/25 text-orange-600 dark:text-orange-400"
            style={{ gap: sc(10), padding: `${sc(9)} ${sc(14)}`, borderRadius: sc(10), fontSize: sc(12.5) }}
          >
            <span className="flex items-center min-w-0 truncate" style={{ gap: sc(8) }}>
              <AlertTriangle style={{ width: sc(14), height: sc(14) }} className="shrink-0" />
              <span className="truncate">
                {failedWeeks > 1
                  ? `${error}（${failedWeeks} 周未完成），仅显示已获取或缓存的记录。`
                  : `${error}，仅显示已获取或缓存的记录。`}
              </span>
            </span>
            <button
              className="shrink-0 cursor-pointer bg-orange-500/15 hover:bg-orange-500/25 font-medium disabled:opacity-40"
              style={{ fontSize: sc(12.5), padding: `${sc(5)} ${sc(11)}`, borderRadius: sc(7) }}
              disabled={loading}
              onClick={() => refresh(v => v + 1)}
            >
              重试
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
          <section className={cardClass + " flex flex-col min-h-0"} style={{ ...cardStyle, gap: sc(10) }}>
            <div className="flex items-center shrink-0" style={{ gap: sc(10) }}>
              <button
                className={buttonClass + " grid place-items-center"}
                style={navButtonStyle}
                onClick={() => move(-1)}
                aria-label="上个月"
              >
                <ChevronLeft style={{ width: sc(14), height: sc(14) }} />
              </button>
              <strong className="font-semibold whitespace-nowrap" style={{ fontSize: sc(17) }}>
                {monthTitle(year, number)}
              </strong>
              <button
                className={buttonClass + " grid place-items-center"}
                style={navButtonStyle}
                disabled={month >= todayMonth}
                onClick={() => move(1)}
                aria-label="下个月"
              >
                <ChevronRight style={{ width: sc(14), height: sc(14) }} />
              </button>
              <div
                className={`ml-auto flex items-center shrink-0 whitespace-nowrap ${muted}`}
                style={{ gap: sc(10), fontSize: sc(12) }}
              >
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full bg-green-500" style={{ width: sc(7), height: sc(7) }} />完整
                </span>
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full bg-indigo-500" style={{ width: sc(7), height: sc(7) }} />在岗
                </span>
                <span className="flex items-center" style={{ gap: sc(5) }}>
                  <span className="rounded-full bg-orange-400" style={{ width: sc(7), height: sc(7) }} />异常
                </span>
              </div>
            </div>
            <div className="grid grid-cols-7 text-center shrink-0" style={{ gap: sc(5) }}>
              {Array.from("一二三四五六日", (d, idx) => (
                <span
                  key={d}
                  className={`font-medium ${idx >= 5 ? "text-slate-400 dark:text-slate-500" : muted}`}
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
                    className={"grid grid-cols-7 flex-1 min-h-0 transition-colors "
                      + (isSelectedRow ? "bg-indigo-500/8 dark:bg-indigo-400/12" : "")}
                    style={{ gap: sc(5), padding: sc(3), borderRadius: sc(11) }}
                  >
                    {weekDays.map((day, colIdx) => {
                      const row = rows[day];
                      const inMonth = day.slice(0, 7) === month;
                      const isFuture = day > today;
                      const isWeekend = colIdx >= 5;
                      const issue = !!row?.issues.length;
                      const inProgress = !issue && row?.work == null && row?.status === "待补全";
                      const active = day === selected;
                      const isToday = day === today;
                      const tone = active
                        ? "bg-indigo-600 text-white"
                        : inMonth
                          ? "bg-slate-100/90 dark:bg-slate-800/90 enabled:hover:bg-indigo-100 dark:enabled:hover:bg-indigo-900/70"
                          : "bg-slate-100/45 dark:bg-slate-800/45 enabled:hover:bg-indigo-100/70 dark:enabled:hover:bg-indigo-900/50";
                      const dotClass = issue
                        ? (active ? "bg-amber-300" : "bg-orange-400")
                        : row?.work != null
                          ? (active ? "bg-emerald-300" : "bg-green-500")
                          : inProgress
                            ? (active ? "bg-white/90" : "bg-indigo-500")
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
                            borderRadius: sc(9),
                            boxShadow: isToday && !active ? `inset 0 0 0 max(1.5px, ${sc(1.5)}) rgb(99 102 241)` : undefined,
                          }}
                        >
                          {dotClass && (
                            <span
                              className={`absolute rounded-full ${dotClass}`}
                              style={{ width: sc(6.5), height: sc(6.5), top: sc(5), right: sc(5) }}
                            />
                          )}
                          <span
                            className={"font-semibold leading-tight "
                              + (!active && isToday ? "text-indigo-600 dark:text-indigo-400"
                                : !active && isWeekend ? "text-slate-500 dark:text-slate-400" : "")}
                            style={{ fontSize: sc(17) }}
                          >
                            {dayNum}
                          </span>
                          <span
                            className={"font-medium leading-tight max-w-full truncate min-h-[1em] "
                              + (active ? "text-white/90"
                                : issue ? "text-orange-500"
                                  : inProgress ? "text-indigo-500 dark:text-indigo-400"
                                    : muted)}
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
            <section className={cardClass} style={cardStyle}>
              <div className="flex items-center justify-between" style={{ gap: sc(8), marginBottom: sc(11) }}>
                <strong className="font-semibold truncate" style={{ fontSize: sc(15.5) }}>
                  {detailDateTitle(selected, today)}
                </strong>
                <span
                  className={"shrink-0 rounded-full font-medium " + currentBadgeTone}
                  style={{ fontSize: sc(12), padding: `${sc(3)} ${sc(9)}` }}
                >
                  {currentStatusText}
                </span>
              </div>
              <div className="grid grid-cols-2" style={{ columnGap: sc(12), rowGap: sc(11) }}>
                <div className="min-w-0">
                  <div className={muted} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>上班打卡</div>
                  <ClockTimeDisplay raw={rowOrNull(current?.start)} numberPx={17.5} secPx={12} />
                </div>
                <div className="min-w-0">
                  <div className={muted} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>下班打卡</div>
                  <ClockTimeDisplay
                    raw={rowOrNull(current?.end)}
                    nextDay={!!current?.endNextDay}
                    numberPx={17.5}
                    secPx={12}
                  />
                </div>
                <div
                  className="min-w-0 border-t border-slate-200 dark:border-slate-700"
                  style={{ paddingTop: sc(11) }}
                >
                  <div className={muted} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>工作时长</div>
                  <DurationDisplay seconds={current?.work} numberPx={17.5} unitPx={12} selectable />
                </div>
                <div
                  className="min-w-0 border-t border-slate-200 dark:border-slate-700"
                  style={{ paddingTop: sc(11) }}
                >
                  <div className={muted} style={{ fontSize: sc(12.5), marginBottom: sc(3) }}>加班时长</div>
                  <DurationDisplay seconds={current?.overtime} numberPx={17.5} unitPx={12} selectable />
                </div>
              </div>
              {current?.work != null && (
                <div
                  className={"border-t border-slate-200/70 dark:border-slate-700/70 flex items-center " + muted}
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
              {current?.overtime != null && current.overtime > 0 && (
                <button
                  type="button"
                  onClick={() => void openOvertime(selected)}
                  className="w-full cursor-pointer font-medium bg-orange-500/14 text-orange-600 dark:text-orange-400 hover:bg-orange-500/22 transition-all flex items-center justify-center"
                  style={{ marginTop: sc(10), padding: `${sc(7)} ${sc(10)}`, borderRadius: sc(8), gap: sc(6), fontSize: sc(12.5) }}
                >
                  <MoonStar style={{ width: sc(13), height: sc(13) }} />
                  申请当日加班
                </button>
              )}
            </section>

            <section
              className={cardClass + " flex flex-col flex-1 min-h-0 overflow-hidden"}
              style={{ ...cardStyle, gap: sc(10), minHeight: sc(140) }}
            >
              <div className="flex justify-between items-center shrink-0">
                <strong className="font-semibold" style={{ fontSize: sc(15.5) }}>缺卡与异常</strong>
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
                      className={"flex w-full items-center justify-between cursor-pointer hover:bg-indigo-500/10 transition-colors "
                        + (row.day === selected ? "bg-indigo-500/12" : "")}
                      style={{ gap: sc(8), padding: sc(9), borderRadius: sc(7) }}
                    >
                      <span className="flex items-center shrink-0" style={{ gap: sc(6) }}>
                        <span className="font-medium" style={{ fontSize: sc(13.5) }}>{anomalyDateLabel(row.day)}</span>
                        <span className={muted} style={{ fontSize: sc(12) }}>{weekdayLabel(row.day)}</span>
                      </span>
                      <span className="inline-flex items-center min-w-0" style={{ gap: sc(4) }}>
                        <span className="text-orange-500 truncate" style={{ fontSize: sc(13) }}>{row.status}</span>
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
          北京时间 · 周一至周日 · 工时扣除已知休息时段，无排班缓存的日期将在明细中标注。加班按确认卡点或打卡结果中的计划时间估算，缺少依据时不计入。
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
