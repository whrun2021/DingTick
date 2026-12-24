import {
  AlertTriangle,
  Bell,
  Building2,
  CheckCircle2,
  HardDrive,
  Palette,
  Power,
  QrCode,
  RefreshCw,
  Settings,
  User,
  Users,
} from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { bridge } from "../bridge/client";
import { ReminderPreview } from "./ReminderPreview";
import { SoftwareUpdatePanel } from "./SoftwareUpdatePanel";
import {
  BRAND_ICON_STYLE,
  BTN_PROMINENT,
  BTN_SECONDARY,
  DESKTOP_COLORS,
  DESKTOP_PALETTE,
  glassCardStyle,
  statusPillStyle,
} from "../skins/desktopTheme";
import { SKIN_META } from "../skins/tokens";
import type { AppStateDto, CacheSummaryDto, SkinId, WeekStartDay } from "../types/attendance";

interface Props {
  active: boolean;
  state: AppStateDto | null;
  installing: boolean;
  setInstalling: (value: boolean) => void;
  onStateChange: (next: AppStateDto) => void;
}

const START_REMINDER_LEAD_OPTIONS = [0, 5, 15, 30, 60, 120, 180] as const;

function formatStartReminderLeadLabel(minutes: number): string {
  if (minutes <= 0) return "上班准点";
  if (minutes >= 60 && minutes % 60 === 0) return `提前 ${minutes / 60} 小时`;
  return `提前 ${minutes} 分钟`;
}

export function SettingsPanel({ active, state, installing, setInstalling, onStateChange }: Props) {
  const palette = DESKTOP_PALETTE;
  const [cacheSummary, setCacheSummary] = useState<CacheSummaryDto | null>(null);
  const [cacheFeedback, setCacheFeedback] = useState<{ text: string; isError: boolean } | null>(null);
  const [confirmClear, setConfirmClear] = useState<"statistics" | "overtime" | null>(null);
  const [clearing, setClearing] = useState(false);
  const didAutoLoadAccounts = useRef(false);

  const accountId = state?.account?.id ?? null;
  const cacheRevision = state?.cacheRevision ?? 0;
  const overtimeCacheRevision = state?.overtimeCacheRevision ?? 0;

  const reloadCacheSummary = useCallback(() => {
    bridge.getCacheSummary().then(setCacheSummary).catch(() => setCacheSummary(null));
  }, []);

  useEffect(() => {
    if (!active) return;
    reloadCacheSummary();
    if (!didAutoLoadAccounts.current && state && !state.discoveredAccounts && !state.connecting) {
      didAutoLoadAccounts.current = true;
      bridge.discoverAccounts(false).then(onStateChange).catch(() => {});
    }
  }, [active, state, reloadCacheSummary, onStateChange]);

  useEffect(() => {
    if (!active) return;
    reloadCacheSummary();
  }, [active, accountId, cacheRevision, overtimeCacheRevision, reloadCacheSummary]);

  useEffect(() => {
    setCacheFeedback(null);
    setConfirmClear(null);
  }, [accountId]);

  async function handleClearStatistics() {
    if (clearing || installing) return;
    setClearing(true);
    setCacheFeedback(null);
    try {
      const res = await bridge.clearStatisticsCache();
      onStateChange(res.state);
      setConfirmClear(null);
      reloadCacheSummary();
      setCacheFeedback({
        text: res.removed > 0 ? `已清除 ${res.removed} 天历史统计缓存，下次查看将重新同步。` : "已清理历史统计缓存。",
        isError: false,
      });
    } catch (err) {
      setCacheFeedback({
        text: typeof err === "string" && err.trim() ? err : "清除考勤统计缓存失败，请稍后重试。",
        isError: true,
      });
    } finally {
      setClearing(false);
    }
  }

  async function handleClearOvertime() {
    if (clearing || installing) return;
    setClearing(true);
    setCacheFeedback(null);
    try {
      const res = await bridge.clearOvertimeCache();
      onStateChange(res.state);
      setConfirmClear(null);
      reloadCacheSummary();
      setCacheFeedback({
        text: "已清除加班数据缓存，下次打开加班申请将重新同步。",
        isError: false,
      });
    } catch (err) {
      setCacheFeedback({
        text: typeof err === "string" && err.trim() ? err : "清除加班数据缓存失败，请稍后重试。",
        isError: true,
      });
    } finally {
      setClearing(false);
    }
  }

  const weekStartDay: WeekStartDay = state?.weekStartDay ?? "monday";
  const statsDays = cacheSummary?.statisticsDays ?? 0;
  const overtimeRecords = cacheSummary?.overtimeRecords ?? 0;
  const hasPreview = cacheSummary?.hasOvertimePreview ?? false;
  const overtimeSummaryText =
    overtimeRecords > 0 && hasPreview
      ? `已缓存 ${overtimeRecords} 条审批记录与规则预览`
      : overtimeRecords > 0
        ? `已缓存 ${overtimeRecords} 条审批记录`
        : hasPreview
          ? "已缓存加班规则预览"
          : "暂无本地加班缓存";

  return (
    <section
      hidden={!active}
      aria-labelledby="settings-title"
      className="flex h-full flex-col overflow-hidden tabular-nums"
    >
      <header className="flex shrink-0 items-center gap-2.5 px-3.5 pt-2.5 pb-3">
        <span
          className="grid h-[28px] w-[28px] shrink-0 place-items-center rounded-[8px] text-white"
          style={BRAND_ICON_STYLE}
        >
          <Settings size={14} aria-hidden="true" />
        </span>
        <h1 id="settings-title" className="min-w-0 flex-1 truncate text-[17px] font-bold leading-tight text-[#F8FAFC]">
          设置
        </h1>
      </header>

      <div className="min-h-0 flex-1 overflow-auto dingtick-scroll px-3.5 pb-4">
        <div className="flex w-full flex-col gap-3.5 text-[13px]">
        {/* 0. Autostart Hero Banner */}
        <div
          className="flex flex-wrap items-center justify-between gap-3 rounded-[15px] px-4 py-3"
          style={glassCardStyle(state?.autostartEnabled ? undefined : palette.warning)}
        >
          <div className="flex items-center gap-3 min-w-0 flex-1">
            <div
              className="grid h-8 w-8 shrink-0 place-items-center rounded-[9px]"
              style={{
                background: state?.autostartEnabled
                  ? "rgba(52, 211, 153, 0.16)"
                  : "rgba(251, 191, 36, 0.18)",
                color: state?.autostartEnabled ? palette.success : palette.warning,
              }}
            >
              {state?.autostartEnabled ? (
                <CheckCircle2 size={16} aria-hidden="true" />
              ) : (
                <Power size={15} aria-hidden="true" />
              )}
            </div>
            <div className="min-w-0">
              <div className="flex flex-wrap items-center gap-2">
                <span className="text-[14px] font-semibold text-[#F8FAFC]">登录 Windows 时自动启动</span>
                <span
                  className="rounded-full px-2 py-0.5 text-[10.5px] font-semibold"
                  style={statusPillStyle(state?.autostartEnabled ? palette.success : palette.warning)}
                >
                  {state?.autostartEnabled ? "已开启" : "推荐开启"}
                </span>
              </div>
              <p className="mt-0.5 text-xs text-slate-400">
                {state?.autostartEnabled
                  ? "开机自动后台运行，持续守护每日上班打卡预警与下班倒计时。"
                  : "未开启时，重启电脑后需手动打开叮刻，可能错过上班打卡全屏预警。"}
              </p>
            </div>
          </div>
          {state?.autostartEnabled ? (
            <label className="inline-flex items-center gap-2 text-xs text-slate-300 cursor-pointer shrink-0">
              <input
                type="checkbox"
                disabled={!state || installing}
                checked={true}
                onChange={(e) => bridge.setAutostart(e.target.checked).then(onStateChange).catch(() => {})}
                className="accent-sky-500 cursor-pointer"
              />
              <span>开启</span>
            </label>
          ) : (
            <button
              type="button"
              disabled={!state || installing}
              onClick={() => bridge.setAutostart(true).then(onStateChange).catch(() => {})}
              className="shrink-0 rounded-[8px] px-3 py-1.5 text-xs font-semibold cursor-pointer hover:brightness-110 active:opacity-80 transition disabled:opacity-50"
              style={{ background: palette.warning, color: "#0F172A" }}
            >
              立即开启
            </button>
          )}
        </div>

        <div className="grid w-full grid-cols-2 items-start gap-3.5">
          {/* Left column: Account & Attendance */}
          <div className="flex min-w-0 flex-col gap-3.5">
            {/* 1. Account & Organization */}
        <div className="rounded-[15px] p-4 flex flex-col gap-3" style={glassCardStyle()}>
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2 text-[13.5px] font-semibold text-[#F8FAFC]">
              <Users size={14} className="text-[#60A5FA]" aria-hidden="true" />
              <span>账号与组织</span>
            </div>
            {state?.account && (
              <span
                className="rounded-full px-2 py-0.5 text-[11px] font-semibold"
                style={statusPillStyle(state.needsReconnect ? palette.warning : palette.success)}
              >
                {state.needsReconnect ? "登录已失效" : "已连接"}
              </span>
            )}
          </div>

          {state?.account ? (
            <div className="flex items-center gap-2.5">
              <div
                className="grid h-8 w-8 shrink-0 place-items-center rounded-full"
                style={{ background: "rgba(10, 132, 255, 0.16)", color: "#60A5FA" }}
              >
                <Building2 size={14} aria-hidden="true" />
              </div>
              <div className="min-w-0">
                <div className="truncate text-[13.5px] font-semibold text-[#F8FAFC]">
                  {state.account.organization || state.account.label}
                </div>
                {state.account.name && state.account.name !== state.account.organization && (
                  <div className="truncate text-xs text-slate-400">{state.account.name}</div>
                )}
              </div>
            </div>
          ) : (
            <p className="text-[13px] text-slate-300/85">
              尚未绑定钉钉账号，请扫码登录或在下方选择已授权账号。
            </p>
          )}

          <div className="border-t border-white/[0.08] pt-3 flex flex-col gap-2">
            <div className="flex items-center justify-between gap-2">
              <span className="text-xs font-semibold text-slate-400">已授权账号与组织</span>
              <button
                type="button"
                disabled={!state || state.connecting || installing}
                onClick={() => bridge.discoverAccounts(false).then(onStateChange).catch(() => {})}
                className={`${BTN_SECONDARY} inline-flex items-center gap-1 rounded-[8px] px-2.5 py-1 text-xs`}
              >
                <RefreshCw
                  size={11.5}
                  className={state?.connecting ? "motion-safe:animate-spin" : ""}
                  aria-hidden="true"
                />
                {state?.connecting ? "读取中…" : "刷新列表"}
              </button>
            </div>

            {state?.connecting && (!state.discoveredAccounts || state.discoveredAccounts.length === 0) ? (
              <div className="flex items-center gap-2 py-1 text-xs text-slate-400">
                <RefreshCw size={12} className="motion-safe:animate-spin" aria-hidden="true" />
                <span>正在读取钉钉已授权账号，若正在扫码请在浏览器完成确认…</span>
              </div>
            ) : state?.discoveredAccounts && state.discoveredAccounts.length > 0 ? (
              <div className="flex flex-col gap-1.5">
                {state.discoveredAccounts.map((item) => {
                  const isCurrent = item.id === state.account?.id;
                  const canRevalidate = isCurrent && state.needsReconnect;
                  return (
                    <button
                      key={item.id}
                      type="button"
                      disabled={(isCurrent && !canRevalidate) || state.connecting || installing}
                      onClick={() => bridge.bindAccount(item.id, true).then(onStateChange).catch(() => {})}
                      className="flex w-full items-center gap-2.5 rounded-[10px] px-3 py-2 text-left transition cursor-pointer disabled:cursor-default"
                      style={{
                        background: isCurrent
                          ? canRevalidate ? "rgba(251, 191, 36, 0.12)" : "rgba(10, 132, 255, 0.14)"
                          : "rgba(255, 255, 255, 0.04)",
                        border: isCurrent
                          ? canRevalidate ? "1px solid rgba(251, 191, 36, 0.36)" : "1px solid rgba(10, 132, 255, 0.36)"
                          : "1px solid rgba(255, 255, 255, 0.08)",
                      }}
                    >
                      {canRevalidate ? (
                        <AlertTriangle size={14} className="shrink-0 text-[#FBBF24]" aria-hidden="true" />
                      ) : isCurrent ? (
                        <CheckCircle2 size={15} className="shrink-0 text-[#60A5FA]" aria-hidden="true" />
                      ) : (
                        <User size={14} className="shrink-0 text-slate-400" aria-hidden="true" />
                      )}
                      <div className="min-w-0 flex-1">
                        <div className="truncate text-[13px] font-medium text-[#F8FAFC]">
                          {item.organization || item.label}
                        </div>
                        {item.name && item.name !== item.organization && (
                          <div className="truncate text-[11.5px] text-slate-400">{item.name}</div>
                        )}
                      </div>
                      {canRevalidate ? (
                        <span
                          className="shrink-0 rounded-full px-2 py-0.5 text-[10.5px] font-semibold"
                          style={statusPillStyle(palette.warning)}
                        >
                          重新验证
                        </span>
                      ) : isCurrent ? (
                        <span
                          className="shrink-0 rounded-full px-2 py-0.5 text-[10.5px] font-semibold"
                          style={statusPillStyle(DESKTOP_COLORS.brandBright)}
                        >
                          当前使用
                        </span>
                      ) : (
                        <span className="shrink-0 text-xs text-slate-300">切换</span>
                      )}
                    </button>
                  );
                })}
              </div>
            ) : (
              <p className="text-xs text-slate-400">
                暂未读取到已授权账号，点击下方按钮扫码登录或授权其他组织。
              </p>
            )}
          </div>

          {state?.connectionMessage && (
            <div
              role="alert"
              className="flex items-center gap-2 rounded-[11px] px-3 py-2 text-xs"
              style={{ ...glassCardStyle(palette.warning), color: palette.warning }}
            >
              <AlertTriangle size={14} className="shrink-0" aria-hidden="true" />
              <span>{state.connectionMessage}</span>
            </div>
          )}

          <div>
            <button
              type="button"
              disabled={!state || state.connecting || state.syncing || installing}
              onClick={() => bridge.discoverAccounts(true).then(onStateChange).catch(() => {})}
              className={`${BTN_PROMINENT} inline-flex items-center gap-1.5 rounded-[8px] px-3 py-1.5 text-xs`}
            >
              <QrCode size={13} aria-hidden="true" />
              {state?.account ? "扫码添加账号 / 组织" : "扫码连接钉钉"}
            </button>
          </div>
        </div>

        {/* 2. Attendance & Reminders */}
        <div className="rounded-[15px] p-4 flex flex-col gap-3" style={glassCardStyle()}>
          <div className="flex items-center gap-2 text-[13.5px] font-semibold text-[#F8FAFC]">
            <Bell size={14} className="text-[#60A5FA]" aria-hidden="true" />
            <span>考勤与提醒</span>
          </div>

          <div className="flex flex-col gap-1">
            <div className="flex items-center justify-between gap-3">
              <span className="font-medium text-[#F8FAFC]">周首日</span>
              <div
                role="radiogroup"
                aria-label="周首日"
                className="relative grid w-[136px] grid-cols-2 rounded-[9px] border border-white/[0.10] bg-white/[0.04] p-0.5"
              >
                <span
                  aria-hidden="true"
                  className="week-start-thumb pointer-events-none absolute top-0.5 bottom-0.5 left-0.5 w-[calc(50%-2px)] rounded-[7px] border border-[#0A84FF]/40 bg-[#0A84FF]/25"
                  style={{
                    transform: weekStartDay === "sunday" ? "translateX(100%)" : "translateX(0%)",
                  }}
                />
                {([
                  ["monday", "周一"],
                  ["sunday", "周日"],
                ] as const).map(([value, label]) => {
                  const selected = weekStartDay === value;
                  return (
                    <button
                      key={value}
                      type="button"
                      role="radio"
                      aria-checked={selected}
                      disabled={!state || installing}
                      onClick={() => bridge.setWeekStartDay(value).then(onStateChange).catch(() => {})}
                      className={`week-start-option relative z-10 rounded-[7px] py-1 text-center text-xs font-semibold cursor-pointer ${
                        selected ? "text-[#60A5FA]" : "text-slate-300"
                      }`}
                    >
                      {label}
                    </button>
                  );
                })}
              </div>
            </div>
            <p className="text-xs text-slate-400">
              同时影响考勤统计日历排布与周工时统计区间（{weekStartDay === "sunday" ? "周日至周六" : "周一至周日"}）。
            </p>
          </div>

          <div className="border-t border-white/[0.08] pt-3 flex flex-col gap-2">
            <div className="flex items-center justify-between gap-3">
              <span className="font-medium text-[#F8FAFC]">上班打卡提醒</span>
              <select
                aria-label="上班打卡提醒"
                disabled={!state || installing}
                value={state?.startReminderLeadMinutes ?? 60}
                onChange={(e) =>
                  bridge.setStartReminderLeadMinutes(Number(e.target.value)).then(onStateChange).catch(() => {})
                }
                className="rounded-lg border border-white/[0.14] bg-white/[0.06] px-2.5 py-1 text-xs font-medium text-[#F8FAFC] cursor-pointer outline-none"
              >
                {state &&
                  !START_REMINDER_LEAD_OPTIONS.includes(
                    state.startReminderLeadMinutes as (typeof START_REMINDER_LEAD_OPTIONS)[number]
                  ) && (
                    <option value={state.startReminderLeadMinutes} className="bg-[#161B26] text-[#F8FAFC]">
                      {formatStartReminderLeadLabel(state.startReminderLeadMinutes)}
                    </option>
                  )}
                {START_REMINDER_LEAD_OPTIONS.map((minutes) => (
                  <option key={minutes} value={minutes} className="bg-[#161B26] text-[#F8FAFC]">
                    {formatStartReminderLeadLabel(minutes)}
                  </option>
                ))}
              </select>
            </div>
            <p className="text-xs text-slate-400">
              开机、解锁或到达该时段时，若未打上班卡将触发全屏红光提醒。
            </p>
            <div>
              <ReminderPreview
                busy={!!state?.overlay}
                muted="#94A3B8"
                fill="rgba(255,255,255,0.06)"
                border="rgba(255,255,255,0.12)"
              />
            </div>
          </div>
        </div>
          </div>

          {/* Right column: Appearance, Cache & Updates */}
          <div className="flex min-w-0 flex-col gap-3.5">
        {/* 3. Appearance & Startup */}
        <div className="rounded-[15px] p-4 flex flex-col gap-3" style={glassCardStyle()}>
          <div className="flex items-center gap-2 text-[13.5px] font-semibold text-[#F8FAFC]">
            <Palette size={14} className="text-[#60A5FA]" aria-hidden="true" />
            <span>主题外观</span>
          </div>

          <div className="flex flex-col gap-2">
            <div className="flex items-center justify-between text-xs">
              <span className="font-medium text-[#F8FAFC]">主题皮肤</span>
              <span className="text-slate-400">
                {SKIN_META.find((s) => s.id === state?.skin)?.subtitle ?? ""}
              </span>
            </div>
            <div className="grid grid-cols-3 gap-2">
              {SKIN_META.map((item) => {
                const selected = item.id === (state?.skin ?? "default");
                return (
                  <button
                    key={item.id}
                    type="button"
                    disabled={!state || installing}
                    onClick={() => bridge.setSkin(item.id as SkinId).then(onStateChange).catch(() => {})}
                    className="rounded-xl p-2.5 text-left cursor-pointer transition"
                    style={{
                      background: selected ? "rgba(10, 132, 255, 0.16)" : "rgba(255, 255, 255, 0.04)",
                      border: selected
                        ? "1px solid rgba(10, 132, 255, 0.45)"
                        : "1px solid rgba(255, 255, 255, 0.09)",
                    }}
                  >
                    <div className="flex items-center justify-between text-xs font-semibold text-[#F8FAFC]">
                      <span>{item.displayName}</span>
                      {item.badgeText && (
                        <span
                          className="rounded px-1 text-[9.5px]"
                          style={{ background: "rgba(251, 191, 36, 0.18)", color: palette.warning }}
                        >
                          {item.badgeText}
                        </span>
                      )}
                    </div>
                    <div className="mt-1 truncate text-[11px] text-slate-400">{item.subtitle}</div>
                  </button>
                );
              })}
            </div>
          </div>

          <div className="border-t border-white/[0.08] pt-3 flex flex-col gap-2.5">
            <label className="flex items-center justify-between text-[13px] cursor-pointer">
              <span className="font-medium text-[#F8FAFC]">显示桌面悬浮计时胶囊</span>
              <input
                type="checkbox"
                disabled={!state || installing}
                checked={state?.pillVisible ?? true}
                onChange={() => bridge.togglePill().then(onStateChange).catch(() => {})}
                className="accent-sky-500 cursor-pointer"
              />
            </label>
          </div>
        </div>

        {/* 4. Data & Cache */}
        <div className="rounded-[15px] p-4 flex flex-col gap-3" style={glassCardStyle()}>
          <div className="flex items-center gap-2 text-[13.5px] font-semibold text-[#F8FAFC]">
            <HardDrive size={14} className="text-[#60A5FA]" aria-hidden="true" />
            <span>数据与缓存</span>
          </div>

          {!state?.account ? (
            <p className="text-[13px] text-slate-400">连接钉钉账号后可管理当前账号的本地缓存。</p>
          ) : (
            <>
              <div className="flex flex-col gap-2">
                <div className="flex flex-wrap items-center justify-between gap-3">
                  <div className="min-w-0 flex-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-medium text-[#F8FAFC]">考勤统计缓存</span>
                      <span className="text-xs text-slate-400">
                        {statsDays > 0 ? `已缓存 ${statsDays} 天历史记录` : "暂无历史缓存"}
                      </span>
                    </div>
                    <p className="mt-0.5 text-xs text-slate-400">
                      默认保护今日排班、手动下班卡点及未来离线提醒排班；部分较早日期的午休时段明细清除后可能无法恢复。
                    </p>
                  </div>
                  <button
                    type="button"
                    disabled={clearing || installing || state.syncing || statsDays === 0}
                    onClick={() => {
                      setCacheFeedback(null);
                      setConfirmClear("statistics");
                    }}
                    className={`${BTN_SECONDARY} shrink-0 rounded-[8px] px-2.5 py-1.5 text-xs`}
                  >
                    清除统计缓存
                  </button>
                </div>
                {confirmClear === "statistics" && (
                  <div
                    className="flex flex-wrap items-center justify-between gap-2 rounded-[10px] px-3 py-2 text-xs"
                    style={glassCardStyle(palette.warning)}
                  >
                    <span style={{ color: palette.warning }}>
                      确认清除当前账号今日之前的统计缓存？今日与未来排班将被保留。
                    </span>
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        disabled={clearing}
                        onClick={() => setConfirmClear(null)}
                        className={`${BTN_SECONDARY} rounded-[7px] px-2.5 py-1 text-xs`}
                      >
                        取消
                      </button>
                      <button
                        type="button"
                        disabled={clearing}
                        onClick={handleClearStatistics}
                        className="rounded-[7px] px-2.5 py-1 text-xs font-semibold cursor-pointer bg-red-500/25 border border-red-400/40 text-red-200 hover:bg-red-500/35 disabled:opacity-50"
                      >
                        {clearing ? "清除中…" : "确认清除"}
                      </button>
                    </div>
                  </div>
                )}
              </div>

              <div className="border-t border-white/[0.08] pt-3 flex flex-col gap-2">
                <div className="flex flex-wrap items-center justify-between gap-3">
                  <div className="min-w-0 flex-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-medium text-[#F8FAFC]">加班数据缓存</span>
                      <span className="text-xs text-slate-400">{overtimeSummaryText}</span>
                    </div>
                    <p className="mt-0.5 text-xs text-slate-400">
                      仅清除已同步的加班审批与规则预览缓存，严格保留本地防重复提交记录。
                    </p>
                  </div>
                  <button
                    type="button"
                    disabled={clearing || installing || state.syncing || (overtimeRecords === 0 && !hasPreview)}
                    onClick={() => {
                      setCacheFeedback(null);
                      setConfirmClear("overtime");
                    }}
                    className={`${BTN_SECONDARY} shrink-0 rounded-[8px] px-2.5 py-1.5 text-xs`}
                  >
                    清除加班缓存
                  </button>
                </div>
                {confirmClear === "overtime" && (
                  <div
                    className="flex flex-wrap items-center justify-between gap-2 rounded-[10px] px-3 py-2 text-xs"
                    style={glassCardStyle(palette.warning)}
                  >
                    <span style={{ color: palette.warning }}>
                      确认清除加班审批与规则预览缓存？本地防重复提交记录将被保留。
                    </span>
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        disabled={clearing}
                        onClick={() => setConfirmClear(null)}
                        className={`${BTN_SECONDARY} rounded-[7px] px-2.5 py-1 text-xs`}
                      >
                        取消
                      </button>
                      <button
                        type="button"
                        disabled={clearing}
                        onClick={handleClearOvertime}
                        className="rounded-[7px] px-2.5 py-1 text-xs font-semibold cursor-pointer bg-red-500/25 border border-red-400/40 text-red-200 hover:bg-red-500/35 disabled:opacity-50"
                      >
                        {clearing ? "清除中…" : "确认清除"}
                      </button>
                    </div>
                  </div>
                )}
              </div>

              {cacheFeedback && (
                <div
                  role={cacheFeedback.isError ? "alert" : "status"}
                  className="flex items-center gap-2 text-xs"
                  style={{ color: cacheFeedback.isError ? palette.warning : palette.success }}
                >
                  {cacheFeedback.isError ? (
                    <AlertTriangle size={14} className="shrink-0" aria-hidden="true" />
                  ) : (
                    <CheckCircle2 size={14} className="shrink-0" aria-hidden="true" />
                  )}
                  <span>{cacheFeedback.text}</span>
                </div>
              )}
            </>
          )}
        </div>

        {/* 5. Software Update */}
        <SoftwareUpdatePanel active={active} installing={installing} setInstalling={setInstalling} embedded />
          </div>
        </div>
        </div>
      </div>

      {/* 6. Pinned Quit Footer */}
      <footer
        className="flex shrink-0 items-center justify-between border-t border-white/[0.08] px-4 py-2.5"
        style={{ background: "rgba(15, 18, 25, 0.72)" }}
      >
        <span className="text-xs text-slate-400">退出后将停止考勤倒计时与打卡提醒。</span>
        <button
          type="button"
          disabled={installing}
          onClick={() => bridge.quitApp().catch(() => {})}
          className="inline-flex items-center gap-1.5 rounded-[8px] px-3 py-1.5 text-xs font-semibold cursor-pointer bg-red-500/15 border border-red-400/30 text-red-200 hover:bg-red-500/25 disabled:opacity-50"
        >
          <Power size={12.5} aria-hidden="true" />
          退出叮刻
        </button>
      </footer>
    </section>
  );
}
