import {
  AlertTriangle,
  ArrowLeft,
  CalendarClock,
  Check,
  ChevronRight,
  Clock,
  Coffee,
  MoonStar,
  Palette,
  Power,
  RefreshCw,
  Settings,
  Sparkles,
  Sunrise,
  Sunset,
  User,
} from "lucide-react";
import { useEffect, useState } from "react";
import { openOvertime, openStatistics } from "../bridge/client";
import { normalizeManualTime } from "../bridge/mockBridge";
import { ReminderPreview } from "./ReminderPreview";
import { PhaseGlyph } from "../pill/FloatingPill";
import { HeroSkinOverlay, PanelSkinBackdrop } from "../skins/FestiveBackdrop";
import { getPhaseStyle, getSkinPalette, SKIN_META } from "../skins/tokens";
import { WorkdayTimelineBar } from "../timeline/WorkdayTimelineBar";
import type { AppStateDto, PunchRecordDto, SkinId } from "../types/attendance";

interface AttendancePanelProps {
  state: AppStateDto;
  onRefresh: () => void;
  onDiscoverAccounts: (signIn: boolean) => void;
  onBindAccount: (accountId: string) => void;
  onHideAccounts: () => void;
  onSetSkin: (skin: SkinId) => void;
  onSetStartReminderLeadMinutes: (minutes: number) => void;
  onConfirmManualEnd: (hhmm: string) => Promise<boolean>;
  onClearManualEnd: () => void;
  onDismissOverlay: () => void;
  onSetAutostart: (enabled: boolean) => void;
  onTogglePill: () => void;
  onQuit: () => void;
}

const START_REMINDER_LEAD_OPTIONS = [0, 5, 15, 30, 60, 120, 180] as const;

function formatStartReminderLeadLabel(minutes: number): string {
  if (minutes <= 0) return "上班准点";
  if (minutes >= 60 && minutes % 60 === 0) return `提前 ${minutes / 60} 小时`;
  return `提前 ${minutes} 分钟`;
}

function formatClockDuration(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  return [h, m, r].map((v) => String(v).padStart(2, "0")).join(":");
}

function parseClockSeconds(label: string | null): number | null {
  if (!label) return null;
  const parts = label.split(":");
  if (parts.length !== 3) return null;
  const [h, m, s] = parts.map(Number);
  if ([h, m, s].some((v) => Number.isNaN(v))) return null;
  return h * 3600 + m * 60 + s;
}

function parseMinutesFromHHMM(label: string | undefined): number | null {
  if (!label) return null;
  const parts = label.split(":");
  if (parts.length !== 2) return null;
  const h = Number(parts[0]);
  const m = Number(parts[1]);
  if (Number.isNaN(h) || Number.isNaN(m)) return null;
  return h * 60 + m;
}

function syncDetailText(time: string | null, verified: boolean, failed: boolean): string {
  const pending = !verified && (!!time || failed);
  if (!time) return pending ? "待确认" : "尚未同步";
  return pending ? `${time} · 待确认` : time;
}

export function AttendancePanel({
  state,
  onRefresh,
  onDiscoverAccounts,
  onBindAccount,
  onHideAccounts,
  onSetSkin,
  onSetStartReminderLeadMinutes,
  onConfirmManualEnd,
  onClearManualEnd,
  onDismissOverlay,
  onSetAutostart,
  onTogglePill,
  onQuit,
}: AttendancePanelProps) {
  const [statisticsError, setStatisticsError] = useState("");
  const [showSettings, setShowSettings] = useState(false);
  const [editing, setEditing] = useState(false);
  const [manualTime, setManualTime] = useState("18:00");
  const [manualError, setManualError] = useState(false);

  const palette = getSkinPalette(state.skin);
  const phase = getPhaseStyle(state.timer, state.skin);

  useEffect(() => {
    setEditing(false);
    setManualError(false);
  }, [state.today, state.account?.id]);

  useEffect(() => {
    if (!state.canSetManualEnd) {
      setEditing(false);
      setManualError(false);
    }
  }, [state.canSetManualEnd]);

  const beginEditing = () => {
    setManualTime(state.manualEndTimeValue ?? state.dial?.plannedEndLabel ?? "18:00");
    setManualError(false);
    setEditing(true);
  };

  const stepManualTime = (deltaMinutes: number) => {
    const baseStr =
      normalizeManualTime(manualTime) ??
      state.manualEndTimeValue ??
      state.dial?.plannedEndLabel ??
      "18:00";
    const baseMin = parseMinutesFromHHMM(baseStr) ?? 18 * 60;
    const shiftStartStr = state.dial?.shiftStartLabel ?? state.shiftWindowLabel.split("–")[0];
    const shiftStartMin = parseMinutesFromHHMM(shiftStartStr) ?? 0;
    const maxMin = 23 * 60 + 59;
    const minMin = Math.min(maxMin, shiftStartMin + 1);
    const nextMin = Math.max(minMin, Math.min(maxMin, baseMin + deltaMinutes));
    const hh = String(Math.floor(nextMin / 60)).padStart(2, "0");
    const mm = String(nextMin % 60).padStart(2, "0");
    setManualTime(`${hh}:${mm}`);
    setManualError(false);
  };

  const saveManualTime = async () => {
    const ok = await onConfirmManualEnd(manualTime);
    setEditing(!ok);
    setManualError(!ok);
  };

  const renderProgressSummary = () => {
    if (!state.dial) return null;
    switch (state.timer.phase) {
      case "completed":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: palette.success }}>
            今日已完工
          </span>
        );
      case "overtime":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: palette.overtime }}>
            加班进行中
          </span>
        );
      case "endDue":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: phase.accent }}>
            已到下班点
          </span>
        );
      case "needsEndConfirmation":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: phase.accent }}>
            待核对下班
          </span>
        );
      case "beforeEnd":
        if (state.dial.progress !== null && state.dial.progress > 0) {
          const pct = Math.min(99, Math.max(1, Math.round(state.dial.progress * 100)));
          return (
            <span className="text-[11.5px] font-semibold tabular-nums" style={{ color: palette.textSecondary }}>
              今日进度 <span style={{ color: phase.accent }}>{pct}%</span>
            </span>
          );
        }
        return (
          <span className="text-[11.5px] font-medium" style={{ color: palette.textSecondary }}>
            已打卡 · 待开班
          </span>
        );
      case "startDue":
      case "flexibleStart":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: phase.accent }}>
            待打上班卡
          </span>
        );
      case "pastFlexibleStart":
        return (
          <span className="text-[11.5px] font-semibold" style={{ color: phase.accent }}>
            未打上班卡
          </span>
        );
      case "beforeStart":
        return (
          <span className="text-[11.5px] font-medium" style={{ color: palette.textSecondary }}>
            尚未开始
          </span>
        );
      default:
        return null;
    }
  };

  const renderHeroValue = () => {
    if (state.timer.timeText) {
      return (
        <div className="text-[36px] leading-tight font-bold tabular-nums tracking-tight">
          {state.timer.timeText}
        </div>
      );
    }
    if (state.timer.phase === "completed" && state.timer.completedPunchTime) {
      const ot = state.timer.overtimeSeconds;
      const badgeColor = ot !== null ? (ot > 0 ? palette.overtime : phase.accent) : palette.textSecondary;
      return (
        <div className="flex items-baseline gap-2.5">
          <span className="text-[36px] leading-tight font-bold tabular-nums tracking-tight">
            {state.timer.completedPunchTime}
          </span>
          <span
            className="text-[11px] font-semibold tabular-nums px-2 py-0.5 rounded-full"
            style={{ color: badgeColor, background: `${badgeColor}22` }}
          >
            {ot !== null ? `加班 +${formatClockDuration(ot)}` : "加班时长待确认"}
          </span>
        </div>
      );
    }
    const headlineMap: Record<string, string> = {
      rest: "无需考勤打卡",
      pending: "等待排班数据",
      needsEndConfirmation: "请确认下班时间",
      disconnected: "未连接钉钉",
    };
    const subtitleMap: Record<string, string> = {
      rest: "今日为非工作日排班",
      pending: "正在从钉钉获取今日班次",
      needsEndConfirmation: "已过参考卡点，点击下方按钮手动确认",
      disconnected: "连接后开始考勤同步",
    };
    return (
      <div className="flex flex-col gap-0.5">
        <div className="text-[22px] font-bold">{headlineMap[state.timer.phase] ?? state.timer.title}</div>
        <div className="text-xs" style={{ color: palette.textSecondary }}>
          {subtitleMap[state.timer.phase] ?? ""}
        </div>
      </div>
    );
  };

  const renderPunchCard = (title: string, kind: "start" | "end", record: PunchRecordDto) => {
    const iconTint = kind === "start" ? palette.startPunchAccent : palette.endPunchAccent;
    const borderTint = record.isRecorded
      ? `${palette.success}55`
      : record.isPendingVerify
        ? `${palette.warning}55`
        : palette.cardBorder;

    return (
      <div
        className="flex-1 rounded-[14px] p-3 flex flex-col gap-1.5"
        style={{ background: palette.cardBackground, border: `1px solid ${borderTint}` }}
      >
        <div className="flex items-center gap-1.5">
          <div
            className="w-5 h-5 rounded-md flex items-center justify-center"
            style={{ background: `${iconTint}22`, color: iconTint }}
          >
            {kind === "start" ? <Sunrise size={11} /> : <Sunset size={11} />}
          </div>
          <span className="text-xs font-semibold" style={{ color: palette.textSecondary }}>
            {title}
          </span>
          <div className="ml-auto">
            {record.isRecorded ? (
              <span
                className="w-4 h-4 rounded-full flex items-center justify-center"
                style={{ background: `${palette.success}28`, color: palette.success }}
              >
                <Check size={10} strokeWidth={2.5} />
              </span>
            ) : (
              <span
                className="block w-1.5 h-1.5 rounded-full"
                style={{
                  background: record.isPendingVerify ? palette.warning : "rgba(148,163,184,0.45)",
                }}
              />
            )}
          </div>
        </div>
        <div className="flex flex-col gap-0.5">
          <div
            className={`tabular-nums leading-6 truncate ${
              record.isRecorded ? "text-[20px] font-bold" : "text-[14.5px] font-semibold"
            }`}
            style={{ color: record.isRecorded ? palette.textPrimary : palette.textSecondary }}
          >
            {record.statusText}
          </div>
          {record.detailText && (
            <div
              className="text-[11px] font-medium tabular-nums truncate"
              style={{ color: palette.textMuted }}
            >
              {record.detailText}
            </div>
          )}
        </div>
      </div>
    );
  };

  const renderConnectionBlock = () => {
    if (state.discoveredAccounts && state.discoveredAccounts.length > 0) {
      return (
        <div className="flex flex-col gap-2">
          <div className="text-xs font-semibold">选择要绑定的钉钉账号</div>
          <div className="max-h-28 overflow-y-auto dingtick-scroll flex flex-col gap-1.5">
            {state.discoveredAccounts.map((acc) => (
              <button
                key={acc.id}
                type="button"
                onClick={() => {
                  onBindAccount(acc.id);
                  setShowSettings(false);
                }}
                className="w-full flex items-center gap-2 px-2.5 py-2 rounded-lg text-left text-xs cursor-pointer transition hover:opacity-90"
                style={{
                  background: "rgba(255,255,255,0.08)",
                  border: `1px solid ${palette.cardBorder}`,
                  color: palette.textPrimary,
                }}
              >
                <User size={13} style={{ color: phase.accent }} />
                <span className="flex-1 truncate">{acc.label}</span>
                <ChevronRight size={13} style={{ color: palette.textMuted }} />
              </button>
            ))}
          </div>
          <button
            type="button"
            onClick={onHideAccounts}
            className="self-start text-xs px-2.5 py-1 rounded-md cursor-pointer"
            style={{ background: palette.pillFill, color: palette.textSecondary }}
          >
            取消选择
          </button>
        </div>
      );
    }

    if (state.connecting) {
      return (
        <div className="flex items-center gap-2 text-xs" style={{ color: palette.textSecondary }}>
          <RefreshCw size={13} className="animate-spin" />
          <span>请在浏览器完成钉钉扫码和组织选择。</span>
        </div>
      );
    }

    return (
      <div className="flex flex-col gap-2.5">
        {state.connectionMessage && (
          <div className="flex items-center gap-1.5 text-xs" style={{ color: palette.warning }}>
            <AlertTriangle size={13} />
            <span>{state.connectionMessage}</span>
          </div>
        )}
        <div className="flex items-center gap-2">
          <button
            type="button"
            disabled={state.syncing}
            onClick={() => onDiscoverAccounts(true)}
            className="px-3 py-1.5 rounded-lg text-xs font-semibold cursor-pointer disabled:opacity-50"
            style={{ background: palette.brandPrimary, color: palette.prominentForeground }}
          >
            {state.account ? "重新连接钉钉" : "扫码连接钉钉"}
          </button>
          {(state.account === null || state.needsReconnect) && (
            <button
              type="button"
              disabled={state.syncing}
              onClick={() => onDiscoverAccounts(false)}
              className="px-3 py-1.5 rounded-lg text-xs font-semibold cursor-pointer disabled:opacity-50"
              style={{
                background: palette.pillFill,
                border: `1px solid ${palette.pillBorder}`,
                color: palette.textPrimary,
              }}
            >
              使用已登录账号
            </button>
          )}
        </div>
      </div>
    );
  };

  return (
    <div
      className="relative w-[400px] h-[568px] rounded-2xl overflow-hidden flex flex-col shadow-2xl"
      style={{
        background: palette.panelBackground,
        border: `1px solid ${palette.panelBorder}`,
        color: palette.textPrimary,
      }}
    >
      <PanelSkinBackdrop
        skin={state.skin}
        accent={phase.accent}
        secondaryAccent={phase.secondaryAccent}
      />

      {statisticsError && <div role="alert" className="relative px-4 py-1 text-xs" style={{ color: palette.warning }}>{statisticsError}</div>}
      {/* Header */}
      {showSettings ? (
        <div
          data-tauri-drag-region
          className="relative z-10 h-12 px-4 flex items-center justify-between shrink-0"
          style={{ borderBottom: `1px solid ${palette.divider}` }}
        >
          <button
            type="button"
            onClick={() => setShowSettings(false)}
            className="flex items-center gap-1 px-2.5 py-1 rounded-lg text-xs font-semibold cursor-pointer"
            style={{
              background: palette.pillFill,
              border: `1px solid ${palette.pillBorder}`,
              color: palette.textPrimary,
            }}
          >
            <ArrowLeft size={13} />
            返回考勤
          </button>
          <span className="text-sm font-semibold">设置</span>
        </div>
      ) : (
        <div
          data-tauri-drag-region
          className="relative z-10 h-12 px-4 flex items-center justify-between shrink-0"
          style={{ borderBottom: `1px solid ${palette.divider}` }}
        >
          <div className="flex items-center gap-2 pointer-events-none">
            <div
              className="w-6 h-6 rounded-[7px] flex items-center justify-center shadow"
              style={{
                background: `linear-gradient(135deg, ${
                  state.account ? phase.accent : palette.brandPrimary
                }, ${state.account ? phase.secondaryAccent : palette.brandSecondary})`,
                color: palette.prominentForeground,
              }}
            >
              {state.account ? <PhaseGlyph timer={state.timer} size={13} /> : <Clock size={12} />}
            </div>
            <div className="flex items-baseline gap-1.5">
              <span className="text-sm font-semibold tracking-tight">叮刻</span>
              <span className="text-[11.5px]" style={{ color: palette.textMuted }}>
                ·
              </span>
              <span
                className="text-[11.5px] font-medium tabular-nums whitespace-nowrap"
                style={{ color: palette.textSecondary }}
              >
                {state.headerDate}
              </span>
            </div>
          </div>

          <div className="flex items-center gap-1.5">
            {state.account && (
              <>
                <button
                  type="button"
                  title="加班申请（自动填充 · 确认后提交）"
                  onClick={() => {
                    setStatisticsError("");
                    openOvertime().catch(() => setStatisticsError("加班申请窗口打开失败，请重试"));
                  }}
                  className="h-6 flex items-center gap-1 px-2 rounded-lg text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                  style={{
                    background: palette.pillFill,
                    border: `1px solid ${palette.pillBorder}`,
                    color: palette.textPrimary,
                  }}
                >
                  <MoonStar size={12} />
                  加班
                </button>
                <button
                  type="button"
                  title="考勤统计"
                  onClick={() => {
                    setStatisticsError("");
                    openStatistics().catch(() => setStatisticsError("统计窗口打开失败，请重试"));
                  }}
                  className="h-6 flex items-center gap-1 px-2 rounded-lg text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                  style={{
                    background: palette.pillFill,
                    border: `1px solid ${palette.pillBorder}`,
                    color: palette.textPrimary,
                  }}
                >
                  <CalendarClock size={12} />
                  统计
                </button>
              </>
            )}
            <button
              type="button"
              onClick={() => {
                const idx = SKIN_META.findIndex((s) => s.id === state.skin);
                const next = SKIN_META[(idx + 1) % SKIN_META.length];
                onSetSkin(next.id);
              }}
              className="w-7 h-6 flex items-center justify-center rounded-lg cursor-pointer hover:brightness-110 active:opacity-80 transition"
              style={{
                background: palette.pillFill,
                border: `1px solid ${palette.pillBorder}`,
                color: state.skin === "default" ? palette.textSecondary : phase.accent,
              }}
              title={`切换主题皮肤（当前：${SKIN_META.find((s) => s.id === state.skin)?.displayName ?? "默认"}）`}
              aria-label={`切换皮肤，当前：${SKIN_META.find((s) => s.id === state.skin)?.displayName ?? "默认"}`}
            >
              <Palette size={12} />
            </button>
          </div>
        </div>
      )}

      {/* Body */}
      <div className="relative z-10 min-h-0 flex-1 overflow-y-auto dingtick-scroll px-4 py-2.5">
        {showSettings ? (
          <div className="flex flex-col gap-2.5">
            {/* Skin Picker */}
            <div
              className="rounded-[15px] p-3 flex flex-col gap-2"
              style={{ background: palette.cardBackground, border: `1px solid ${palette.cardBorder}` }}
            >
              <div className="text-xs font-semibold" style={{ color: palette.textSecondary }}>
                主题皮肤
              </div>
              <div className="grid grid-cols-3 gap-2">
                {SKIN_META.map((item) => {
                  const selected = item.id === state.skin;
                  return (
                    <button
                      key={item.id}
                      type="button"
                      onClick={() => onSetSkin(item.id)}
                      className="rounded-xl p-2 text-left cursor-pointer transition"
                      style={{
                        background: selected ? `${phase.accent}24` : "rgba(255,255,255,0.04)",
                        border: `1px solid ${selected ? phase.accent : palette.cardBorder}`,
                      }}
                    >
                      <div className="text-xs font-semibold flex items-center justify-between">
                        <span>{item.displayName}</span>
                        {item.badgeText && (
                          <span
                            className="text-[9px] px-1 rounded"
                            style={{ background: `${palette.warning}26`, color: palette.warning }}
                          >
                            {item.badgeText}
                          </span>
                        )}
                      </div>
                      <div className="text-[10px] mt-1 truncate" style={{ color: palette.textMuted }}>
                        {item.subtitle}
                      </div>
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Account */}
            <div
              className="rounded-[15px] p-3 flex flex-col gap-2"
              style={{ background: palette.cardBackground, border: `1px solid ${palette.cardBorder}` }}
            >
              <div className="text-xs font-semibold" style={{ color: palette.textSecondary }}>
                钉钉账号
              </div>
              {state.account ? (
                <div className="flex items-center gap-2 text-xs font-medium">
                  <div
                    className="w-6 h-6 rounded-full flex items-center justify-center"
                    style={{ background: `${phase.accent}24`, color: phase.accent }}
                  >
                    <User size={12} />
                  </div>
                  <span>{state.account.label}</span>
                </div>
              ) : (
                <div className="text-xs" style={{ color: palette.textSecondary }}>
                  尚未绑定钉钉账号
                </div>
              )}
              {renderConnectionBlock()}
            </div>

            {/* Windows Behavior */}
            <div
              className="rounded-[15px] p-3 flex flex-col gap-2.5"
              style={{ background: palette.cardBackground, border: `1px solid ${palette.cardBorder}` }}
            >
              <div className="text-xs font-semibold" style={{ color: palette.textSecondary }}>
                提醒与启动
              </div>
              <div className="flex flex-col gap-1">
                <div className="flex items-center justify-between gap-2 text-xs">
                  <span>上班打卡提醒</span>
                  <select
                    aria-label="上班打卡提醒"
                    value={state.startReminderLeadMinutes}
                    onChange={(e) => onSetStartReminderLeadMinutes(Number(e.target.value))}
                    className="rounded-lg px-2 py-1 text-xs font-medium cursor-pointer outline-none"
                    style={{
                      background: palette.pillFill,
                      border: `1px solid ${palette.pillBorder}`,
                      color: palette.textPrimary,
                    }}
                  >
                    {!START_REMINDER_LEAD_OPTIONS.includes(
                      state.startReminderLeadMinutes as (typeof START_REMINDER_LEAD_OPTIONS)[number]
                    ) && (
                      <option
                        value={state.startReminderLeadMinutes}
                        style={{ background: palette.cardBackground, color: palette.textPrimary }}
                      >
                        {formatStartReminderLeadLabel(state.startReminderLeadMinutes)}
                      </option>
                    )}
                    {START_REMINDER_LEAD_OPTIONS.map((minutes) => (
                      <option
                        key={minutes}
                        value={minutes}
                        style={{ background: palette.cardBackground, color: palette.textPrimary }}
                      >
                        {formatStartReminderLeadLabel(minutes)}
                      </option>
                    ))}
                  </select>
                </div>
                <div className="text-[11px]" style={{ color: palette.textMuted }}>
                  开机、解锁或到达该时段时，若未打上班卡将触发全屏红光提醒。
                </div>
              </div>
              <ReminderPreview
                busy={!!state.overlay}
                muted={palette.textMuted}
                fill={palette.pillFill}
                border={palette.pillBorder}
              />
              <div style={{ borderTop: `1px solid ${palette.divider}` }} />
              <label className="flex items-center justify-between text-xs cursor-pointer">
                <span>显示桌面悬浮计时胶囊</span>
                <input
                  type="checkbox"
                  checked={state.pillVisible}
                  onChange={onTogglePill}
                  className="accent-sky-500 cursor-pointer"
                />
              </label>
              <div style={{ borderTop: `1px solid ${palette.divider}` }} />
              <label className="flex items-center justify-between text-xs cursor-pointer">
                <span>登录 Windows 时启动</span>
                <input
                  type="checkbox"
                  checked={state.autostartEnabled}
                  onChange={(e) => onSetAutostart(e.target.checked)}
                  className="accent-sky-500 cursor-pointer"
                />
              </label>
            </div>

          </div>
        ) : state.account === null ? (
          <div
            className="rounded-[18px] p-4 flex flex-col gap-4 mt-1"
            style={{ background: palette.cardBackground, border: `1px solid ${palette.cardBorder}` }}
          >
            <div className="flex items-center gap-3">
              <div
                className="w-11 h-11 rounded-xl flex items-center justify-center shadow"
                style={{
                  background: `linear-gradient(135deg, ${palette.brandPrimary}, ${palette.brandSecondary})`,
                  color: palette.prominentForeground,
                }}
              >
                <Clock size={20} />
              </div>
              <div>
                <div className="text-base font-semibold">连接钉钉考勤</div>
                <div className="text-xs mt-0.5" style={{ color: palette.textSecondary }}>
                  连接后可查看今日考勤计时与打卡记录。
                </div>
              </div>
            </div>
            {renderConnectionBlock()}
          </div>
        ) : (
          <div className="flex flex-col gap-2.5">
            {/* Hero Card */}
            <div
              className="relative overflow-hidden rounded-[18px] px-4 py-3 flex flex-col gap-2.5"
              style={{
                background: palette.cardBackground,
                border: `1px solid ${palette.cardBorder}`,
              }}
            >
              <HeroSkinOverlay skin={state.skin} />
              <div className="relative z-10 flex items-center justify-between gap-2">
                <div
                  className="inline-flex items-center gap-1.5 px-2 py-0.5 rounded-full text-[11.5px] font-semibold"
                  style={{
                    background: `${phase.accent}22`,
                    border: `1px solid ${phase.accent}44`,
                    color: phase.accent,
                  }}
                >
                  {phase.isLiveCounting && (
                    <span
                      className="w-1.5 h-1.5 rounded-full motion-safe:animate-pulse"
                      style={{ background: phase.accent }}
                    />
                  )}
                  <PhaseGlyph timer={state.timer} size={12} />
                  <span>{state.timer.title}</span>
                </div>
                {renderProgressSummary()}
              </div>

              <div className="relative z-10">{renderHeroValue()}</div>

              {state.basisText && (
                <div className="relative z-10 flex items-center justify-between gap-2 text-[11.5px]">
                  <span className="truncate" style={{ color: palette.textSecondary }}>
                    {state.basisText}
                  </span>
                  {!editing && state.canSetManualEnd && (
                    state.targetSource === "manual" ? (
                      <div className="flex items-center gap-1.5 shrink-0">
                        <button
                          type="button"
                          onClick={beginEditing}
                          className="px-2 py-0.5 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                          style={{
                            background: `${phase.accent}24`,
                            border: `1px solid ${phase.accent}48`,
                            color: phase.accent,
                          }}
                        >
                          修改
                        </button>
                        <button
                          type="button"
                          onClick={() => {
                            setEditing(false);
                            setManualError(false);
                            onClearManualEnd();
                          }}
                          className="px-2 py-0.5 rounded-md text-[11px] font-medium cursor-pointer hover:brightness-110 active:opacity-80 transition"
                          style={{
                            background: palette.pillFill,
                            border: `1px solid ${palette.pillBorder}`,
                            color: palette.textSecondary,
                          }}
                        >
                          恢复
                        </button>
                      </div>
                    ) : state.targetSource === "reference" ? (
                      <button
                        type="button"
                        onClick={beginEditing}
                        className="px-2 py-0.5 rounded-md text-[11px] font-semibold shrink-0 cursor-pointer hover:brightness-110 active:opacity-80 transition"
                        style={{
                          background: `${phase.accent}24`,
                          border: `1px solid ${phase.accent}48`,
                          color: phase.accent,
                        }}
                      >
                        {state.timer.showsEndBasis ? "确认今日卡点" : "预设下班"}
                      </button>
                    ) : null
                  )}
                </div>
              )}

              {editing && state.canSetManualEnd && (
                <div
                  className="relative z-10 rounded-[11px] p-2.5 flex flex-col gap-1.5"
                  style={{
                    background: `${phase.accent}18`,
                    border: `1px solid ${phase.accent}44`,
                  }}
                >
                  <div className="flex items-center gap-1.5">
                    <input
                      type="text"
                      value={manualTime}
                      onChange={(e) => {
                        setManualTime(e.target.value);
                        setManualError(false);
                      }}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") {
                          e.preventDefault();
                          void saveManualTime();
                        } else if (e.key === "Escape") {
                          e.preventDefault();
                          setEditing(false);
                          setManualError(false);
                        }
                      }}
                      placeholder="HH:mm"
                      aria-label="今日下班卡点"
                      className="w-[72px] px-2 py-1 rounded-md text-xs tabular-nums bg-black/25 border border-white/20 outline-none"
                    />
                    <button
                      type="button"
                      onClick={() => stepManualTime(-5)}
                      className="px-2 py-1 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                      style={{
                        background: palette.pillFill,
                        border: `1px solid ${palette.pillBorder}`,
                        color: palette.textPrimary,
                      }}
                    >
                      −5
                    </button>
                    <button
                      type="button"
                      onClick={() => stepManualTime(5)}
                      className="px-2 py-1 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                      style={{
                        background: palette.pillFill,
                        border: `1px solid ${palette.pillBorder}`,
                        color: palette.textPrimary,
                      }}
                    >
                      +5
                    </button>
                    <div className="flex-1" />
                    <button
                      type="button"
                      onClick={() => void saveManualTime()}
                      className="px-2.5 py-1 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                      style={{ background: phase.accent, color: palette.prominentForeground }}
                    >
                      保存
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        setEditing(false);
                        setManualError(false);
                      }}
                      className="px-2.5 py-1 rounded-md text-[11px] cursor-pointer hover:brightness-110 active:opacity-80 transition"
                      style={{
                        background: palette.pillFill,
                        border: `1px solid ${palette.pillBorder}`,
                        color: palette.textSecondary,
                      }}
                    >
                      取消
                    </button>
                  </div>

                  {state.suggestedEndTime &&
                    state.suggestedEndTime !== normalizeManualTime(manualTime) && (
                      <button
                        type="button"
                        onClick={() => {
                          setManualTime(state.suggestedEndTime!);
                          setManualError(false);
                        }}
                        className="self-start flex items-center gap-1 px-2 py-0.5 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                        style={{
                          background: `${phase.accent}24`,
                          border: `1px solid ${phase.accent}48`,
                          color: phase.accent,
                        }}
                      >
                        <Sparkles size={11} />
                        按打卡推算 {state.suggestedEndTime}
                      </button>
                    )}

                  {manualError && (
                    <div className="text-[11px]" style={{ color: palette.warning }}>
                      请输入同一天内晚于上班卡点的时间（如 18:30 或 1830）。
                    </div>
                  )}
                </div>
              )}

              {state.dial && (
                <div className="relative z-10">
                  <WorkdayTimelineBar
                    dial={state.dial}
                    accent={phase.accent}
                    secondaryAccent={phase.secondaryAccent}
                    palette={palette}
                  />
                </div>
              )}

              {(state.timer.phase === "overtime" ||
                (state.timer.phase === "completed" &&
                  (state.timer.overtimeSeconds ?? 0) >= 1800)) && (
                <div className="relative z-10 flex items-center justify-between gap-2 pt-0.5">
                  <span
                    className="flex items-center gap-1.5 text-[11.5px] font-medium truncate"
                    style={{ color: palette.textSecondary }}
                  >
                    <MoonStar size={11} style={{ color: palette.overtime }} />
                    已进入加班时段，可自动填充加班申请单
                  </span>
                  <button
                    type="button"
                    onClick={() => {
                      setStatisticsError("");
                      openOvertime(state.today).catch(() =>
                        setStatisticsError("加班申请窗口打开失败，请重试")
                      );
                    }}
                    className="shrink-0 px-2 py-0.5 rounded-md text-[11px] font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
                    style={{
                      background: `${palette.overtime}24`,
                      border: `1px solid ${palette.overtime}48`,
                      color: palette.overtime,
                    }}
                  >
                    填加班单
                  </button>
                </div>
              )}
            </div>

            {/* Overlay Banner */}
            {state.overlay?.dismissiblePunch && (
              <div
                className="rounded-[14px] px-3 py-2 flex items-center justify-between gap-2 text-xs"
                style={{
                  background: palette.cardBackground,
                  border: `1px solid ${
                    state.overlay.dismissiblePunch === "start" ? "#F8717155" : "#34D39955"
                  }`,
                }}
              >
                <div className="flex items-center gap-2 truncate">
                  <Sparkles
                    size={13}
                    style={{
                      color: state.overlay.dismissiblePunch === "start" ? "#F87171" : "#34D399",
                    }}
                  />
                  <span className="truncate font-medium">
                    {state.overlay.dismissiblePunch === "start"
                      ? "上班打卡全屏预警提醒中"
                      : "下班时间已到，全屏提醒中"}
                  </span>
                </div>
                <button
                  type="button"
                  onClick={onDismissOverlay}
                  className="px-2.5 py-1 rounded-md text-[11px] font-semibold shrink-0 cursor-pointer"
                  style={{
                    background:
                      state.overlay.dismissiblePunch === "start"
                        ? "rgba(248,113,113,0.18)"
                        : "rgba(52,211,153,0.18)",
                    color: state.overlay.dismissiblePunch === "start" ? "#FCA5A5" : "#6EE7B7",
                  }}
                >
                  {state.overlay.dismissiblePunch === "start" ? "关闭红色预警" : "停止绿色提醒"}
                </button>
              </div>
            )}

            {/* Sync Issues */}
            {(state.needsReconnect || state.issueMessage || state.punchIssueMessage) && (
              <div
                className="rounded-[14px] p-3 flex flex-col gap-2 text-xs"
                style={{
                  background: palette.cardBackground,
                  border: `1px solid ${palette.warning}55`,
                }}
              >
                {state.needsReconnect ? (
                  <>
                    <div className="flex items-center gap-1.5" style={{ color: palette.warning }}>
                      <AlertTriangle size={13} />
                      <span>钉钉登录已失效，请重新登录。</span>
                    </div>
                    {renderConnectionBlock()}
                  </>
                ) : (
                  <>
                    {state.issueMessage && (
                      <div className="flex items-center gap-1.5" style={{ color: palette.warning }}>
                        <AlertTriangle size={13} />
                        <span>{state.issueMessage}</span>
                      </div>
                    )}
                    {state.punchIssueMessage && (
                      <div className="flex items-center gap-1.5" style={{ color: palette.warning }}>
                        <AlertTriangle size={13} />
                        <span>{state.punchIssueMessage}</span>
                      </div>
                    )}
                    {state.autoRetry && <span>将自动重试</span>}
                  </>
                )}
              </div>
            )}

            {/* Punch Cards */}
            <div className="flex gap-2.5">
              {renderPunchCard("上班打卡", "start", state.startPunch)}
              {renderPunchCard("下班打卡", "end", state.endPunch)}
            </div>

            {/* Details */}
            <div
              className="rounded-[15px] overflow-hidden"
              style={{ background: palette.cardBackground, border: `1px solid ${palette.cardBorder}` }}
            >
              <div
                className="px-3.5 pt-2.5 pb-2 text-xs font-semibold"
                style={{ color: palette.textSecondary }}
              >
                考勤详情
              </div>
              <div
                className="px-3.5 py-2.5 flex flex-col gap-2 text-xs"
                style={{ borderTop: `1px solid ${palette.divider}` }}
              >
                <div className="flex items-center justify-between">
                  <span className="flex items-center gap-1.5" style={{ color: palette.textSecondary }}>
                    <CalendarClock size={12} />
                    原班次卡点
                  </span>
                  <span className="tabular-nums font-medium">{state.shiftWindowLabel}</span>
                </div>
                <div className="flex items-center justify-between">
                  <span className="flex items-center gap-1.5" style={{ color: palette.textSecondary }}>
                    <Coffee size={12} />
                    午休时段
                  </span>
                  <span className="tabular-nums font-medium">{state.breakSummary}</span>
                </div>
                <div className="flex items-center justify-between">
                  <span className="flex items-center gap-1.5" style={{ color: palette.textMuted }}>
                    <RefreshCw size={11} />
                    排班同步
                  </span>
                  <span className="tabular-nums" style={{ color: palette.textSecondary }}>
                    {syncDetailText(state.scheduleCheckedLabel, state.scheduleVerified, !!state.issue)}
                  </span>
                </div>
                <div className="flex items-center justify-between">
                  <span className="flex items-center gap-1.5" style={{ color: palette.textMuted }}>
                    <Check size={11} />
                    打卡同步
                  </span>
                  <span className="tabular-nums" style={{ color: palette.textSecondary }}>
                    {syncDetailText(state.punchesCheckedLabel, state.punchesVerified, !!state.punchIssue)}
                  </span>
                </div>
              </div>
            </div>
          </div>
        )}
      </div>

      {/* Footer */}
      {showSettings ? (
        <footer
          className="relative z-10 flex h-[50px] shrink-0 items-center px-4"
          style={{ borderTop: `1px solid ${palette.divider}`, background: palette.footerBackground }}
        >
          <button
            type="button"
            onClick={onQuit}
            className="w-full py-2 rounded-xl text-xs font-semibold flex items-center justify-center gap-1.5 cursor-pointer"
            style={{
              background: "rgba(239, 68, 68, 0.14)",
              border: "1px solid rgba(239, 68, 68, 0.32)",
              color: "#FCA5A5",
            }}
          >
            <Power size={13} />
            退出叮刻
          </button>
        </footer>
      ) : (
        <div
          className="relative z-10 h-[50px] px-4 flex items-center justify-between shrink-0"
          style={{
            borderTop: `1px solid ${palette.divider}`,
            background: palette.footerBackground,
          }}
        >
          <div className="flex items-center gap-2 text-[11.5px]" style={{ color: palette.textSecondary }}>
            {state.account === null ? (
              <span>未连接账号</span>
            ) : (() => {
              const schedulePending = !state.scheduleVerified && (!!state.scheduleCheckedLabel || !!state.issue);
              const punchesPending = !state.punchesVerified && (!!state.punchesCheckedLabel || !!state.punchIssue);
              const sSec = parseClockSeconds(state.scheduleCheckedLabel);
              const pSec = parseClockSeconds(state.punchesCheckedLabel);
              const diff = sSec !== null && pSec !== null ? Math.abs(sSec - pSec) : null;
              const closeInTime = diff !== null && (diff <= 10 || Math.abs(86400 - diff) <= 10);
              const latestLabel =
                sSec !== null && pSec !== null
                  ? (Math.abs(sSec - pSec) > 43200
                      ? (sSec < pSec ? state.scheduleCheckedLabel : state.punchesCheckedLabel)
                      : (sSec >= pSec ? state.scheduleCheckedLabel : state.punchesCheckedLabel))
                  : (state.scheduleCheckedLabel ?? state.punchesCheckedLabel);
              const tooltip = `排班 ${syncDetailText(state.scheduleCheckedLabel, state.scheduleVerified, !!state.issue)} · 打卡 ${syncDetailText(state.punchesCheckedLabel, state.punchesVerified, !!state.punchIssue)}`;

              if (state.scheduleVerified && state.punchesVerified && closeInTime && latestLabel) {
                return (
                  <div title={tooltip} className="flex items-center gap-1.5 text-[11px] tabular-nums whitespace-nowrap">
                    <span className="w-1.5 h-1.5 rounded-full" style={{ background: palette.success }} />
                    <span>已同步</span>
                    <span>{latestLabel}</span>
                  </div>
                );
              }
              if (!schedulePending && !punchesPending && !state.scheduleCheckedLabel && !state.punchesCheckedLabel) {
                return (
                  <div title={tooltip} className="flex items-center gap-1.5 text-[11px] whitespace-nowrap">
                    <span className="w-1.5 h-1.5 rounded-full" style={{ background: palette.textMuted }} />
                    <span>尚未同步</span>
                  </div>
                );
              }
              if (
                schedulePending &&
                punchesPending &&
                ((!state.scheduleCheckedLabel && !state.punchesCheckedLabel) || closeInTime)
              ) {
                return (
                  <div title={tooltip} className="flex items-center gap-1.5 text-[11px] tabular-nums whitespace-nowrap">
                    <span className="w-1.5 h-1.5 rounded-full" style={{ background: palette.warning }} />
                    {latestLabel && <span>{latestLabel}</span>}
                    <span style={{ color: palette.warning }}>待确认</span>
                  </div>
                );
              }
              return (
                <div title={tooltip} className="flex flex-col gap-0.5 text-[11px] tabular-nums">
                  {([
                    ["排班", state.scheduleCheckedLabel, state.scheduleVerified, state.issue],
                    ["打卡", state.punchesCheckedLabel, state.punchesVerified, state.punchIssue],
                  ] as const).map(([title, time, verified, error]) => {
                    const pending = !verified && !!(time || error);
                    return (
                      <div key={title} className="flex items-center gap-1.5 whitespace-nowrap">
                        <span
                          className="w-1.5 h-1.5 rounded-full"
                          style={{
                            background: pending ? palette.warning : verified ? palette.success : palette.textMuted,
                          }}
                        />
                        <span>{title}</span>
                        <span>{time ?? "尚未同步"}</span>
                        {pending && <span style={{ color: palette.warning }}>待确认</span>}
                      </div>
                    );
                  })}
                </div>
              );
            })()}
          </div>

          <div className="flex items-center gap-2">
            {state.account !== null && !state.needsReconnect && (
              <button
                type="button"
                disabled={state.syncing || state.connecting}
                onClick={onRefresh}
                className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg text-xs font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition disabled:opacity-50"
                style={{ background: phase.accent, color: palette.prominentForeground }}
              >
                <RefreshCw size={12} className={state.syncing ? "animate-spin" : ""} />
                {state.syncing ? "同步中" : state.overlay ? "立即同步" : "刷新"}
              </button>
            )}
            <button
              type="button"
              onClick={() => {
                setEditing(false);
                setManualError(false);
                setShowSettings(true);
              }}
              className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg text-xs font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition"
              style={{
                background: palette.pillFill,
                border: `1px solid ${palette.pillBorder}`,
                color: palette.textPrimary,
              }}
            >
              <Settings size={12} />
              设置
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
