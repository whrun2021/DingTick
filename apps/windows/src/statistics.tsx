import { CalendarDays, ClipboardList, Clock, Settings } from "lucide-react";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge, subscribeWorkbenchNavigate } from "./bridge/client";
import { ApprovalsPanel } from "./panel/ApprovalsPanel";
import { OvertimePanel } from "./panel/OvertimePanel";
import { SettingsPanel } from "./panel/SettingsPanel";
import { StatisticsPanel } from "./panel/StatisticsPanel";
import { BRAND_ICON_STYLE, DESKTOP_COLORS } from "./skins/desktopTheme";
import type { AppStateDto } from "./types/attendance";
import "./index.css";

type WorkbenchPage =
  | { kind: "statistics" | "approvals" | "settings" }
  | { kind: "overtime"; accountId: string; initialDay: string };

function readInitialRoute(): WorkbenchPage | null {
  const hash = window.location.hash.replace(/^#/, "");
  if (hash === "settings") return { kind: "settings" };
  if (hash === "statistics") return { kind: "statistics" };
  return null;
}

function WorkbenchWindow() {
  const [state, setState] = useState<AppStateDto | null>(null);
  const [failed, setFailed] = useState(false);
  const [installing, setInstalling] = useState(false);
  const installingRef = useRef(false);
  installingRef.current = installing;
  const revisionRef = useRef(-1);
  const [route, setRoute] = useState<WorkbenchPage | null>(readInitialRoute);
  const account = state?.account;
  const accountId = account?.id;
  const selectedMonth = useRef("");
  const canLeaveOvertime = useRef<(() => boolean) | null>(null);
  const statisticsButton = useRef<HTMLButtonElement>(null);
  const overtimeButton = useRef<HTMLButtonElement>(null);
  const approvalsButton = useRef<HTMLButtonElement>(null);
  const settingsButton = useRef<HTMLButtonElement>(null);
  const page =
    route?.kind === "overtime" && route.accountId !== accountId
      ? null
      : route?.kind === "approvals" && !accountId
        ? null
        : route;
  const selectedPage = page?.kind ?? (state && !account ? "settings" : "statistics");
  const showingStatistics = selectedPage === "statistics";
  const showingOvertime = selectedPage === "overtime";
  const showingApprovals = selectedPage === "approvals";
  const showingSettings = selectedPage === "settings";
  const showingOvertimeRef = useRef(showingOvertime);
  showingOvertimeRef.current = showingOvertime;

  const receiveState = useCallback((next: AppStateDto) => {
    if (next.revision < revisionRef.current) return;
    revisionRef.current = next.revision;
    setFailed(false);
    // Ignore pure 1-second countdown ticks while account, day, settings, and sync metadata are unchanged.
    setState(prev => prev
      && prev.today === next.today
      && prev.account?.id === next.account?.id
      && prev.account?.label === next.account?.label
      && prev.startPunch.statusText === next.startPunch.statusText
      && prev.endPunch.statusText === next.endPunch.statusText
      && prev.endPunch.recordedAtMs === next.endPunch.recordedAtMs
      && prev.punchesVerified === next.punchesVerified
      && prev.scheduleKind === next.scheduleKind
      && prev.punchesCheckedLabel === next.punchesCheckedLabel
      && prev.manualEndTimeValue === next.manualEndTimeValue
      && prev.targetSource === next.targetSource
      && prev.breakSummary === next.breakSummary
      && prev.issue === next.issue
      && prev.skin === next.skin
      && prev.weekStartDay === next.weekStartDay
      && prev.cacheRevision === next.cacheRevision
      && prev.overtimeCacheRevision === next.overtimeCacheRevision
      && prev.autostartEnabled === next.autostartEnabled
      && prev.pillVisible === next.pillVisible
      && prev.startReminderLeadMinutes === next.startReminderLeadMinutes
      && prev.connecting === next.connecting
      && prev.syncing === next.syncing
      && prev.needsReconnect === next.needsReconnect
      && prev.connectionMessage === next.connectionMessage
      && prev.overlay?.kind === next.overlay?.kind
      && prev.discoveredAccounts?.length === next.discoveredAccounts?.length
      && (prev.discoveredAccounts ?? []).every((a, i) => a.id === next.discoveredAccounts?.[i]?.id)
      ? prev : next);
  }, []);

  useEffect(() => {
    let disposed = false;
    let unsubscribe: (() => void) | undefined;
    let unlistenNavigate: (() => void) | undefined;
    const receive = (next: AppStateDto) => {
      if (disposed) return;
      receiveState(next);
    };
    bridge.subscribe(receive).then(stop => {
      if (disposed) stop();
      else unsubscribe = stop;
    }).catch(() => setFailed(true));
    bridge.getState().then(receive).catch(() => setFailed(true));
    subscribeWorkbenchNavigate(target => {
      if (disposed || installingRef.current) return;
      if (showingOvertimeRef.current && !canLeaveOvertime.current?.()) return;
      setRoute({ kind: target });
    }).then(stop => {
      if (disposed) stop();
      else unlistenNavigate = stop;
    }).catch(() => {});
    return () => {
      disposed = true;
      unsubscribe?.();
      unlistenNavigate?.();
    };
  }, [receiveState]);

  useEffect(() => {
    setRoute(current =>
      (current?.kind === "overtime" && current.accountId !== accountId) ||
      (current?.kind === "approvals" && !accountId)
        ? null
        : current
    );
  }, [accountId]);

  useLayoutEffect(() => {
    const buttons = {
      statistics: statisticsButton,
      overtime: overtimeButton,
      approvals: approvalsButton,
      settings: settingsButton,
    };
    buttons[selectedPage].current?.focus();
  }, [selectedPage]);

  function navigate(kind: "statistics" | "approvals" | "settings") {
    if (showingOvertime && !canLeaveOvertime.current?.()) return;
    setRoute({ kind });
  }

  const navButton =
    "flex w-full items-center gap-2.5 rounded-[9px] border border-transparent px-2.5 py-2 text-left text-[13px] font-medium text-slate-300/80 cursor-pointer transition-[background-color,border-color,color,opacity] duration-150 ease-out hover:bg-white/[0.07] hover:text-[#F8FAFC] focus-visible:outline-2 focus-visible:outline-[#0A84FF] aria-[current=page]:border-[#0A84FF]/36 aria-[current=page]:bg-[#0A84FF]/18 aria-[current=page]:font-semibold aria-[current=page]:text-[#60A5FA] disabled:cursor-default disabled:opacity-40 disabled:hover:bg-transparent";

  return (
    <div
      className="relative flex h-screen w-screen overflow-hidden text-[#F8FAFC]"
      style={{ background: DESKTOP_COLORS.windowBackground, colorScheme: "dark" }}
    >
      <div
        className="pointer-events-none absolute inset-0 z-0"
        style={{
          background:
            "radial-gradient(circle at 100% 0%, rgba(10, 132, 255, 0.14) 0%, transparent 52%), radial-gradient(circle at 0% 100%, rgba(99, 102, 241, 0.10) 0%, transparent 48%)",
        }}
      />
      <div
        className="pointer-events-none absolute top-0 left-0 right-0 z-20"
        style={{ height: "0.5px", background: "rgba(255, 255, 255, 0.12)" }}
      />
      <nav
        inert={installing}
        aria-label="工作台导航"
        className={`relative z-10 flex w-[176px] shrink-0 flex-col border-r border-white/[0.10] px-3 pt-2.5 pb-3 transition-opacity duration-150 ease-out ${installing ? "opacity-45" : ""}`}
        style={{ background: DESKTOP_COLORS.sidebarBackground }}
      >
        <div className="flex items-center gap-2 px-1.5 pb-2 pt-0">
          <span
            className="grid h-[26px] w-[26px] shrink-0 place-items-center rounded-[7.5px] text-white"
            style={BRAND_ICON_STYLE}
          >
            <Clock size={13} aria-hidden="true" />
          </span>
          <span className="text-[15px] font-bold tracking-tight text-[#F8FAFC]">叮刻</span>
        </div>
        {account?.label && (
          <button
            type="button"
            onClick={() => navigate("settings")}
            title={`${account.label}（点击前往账号与组织设置）`}
            aria-label={`当前账号，${account.label}，点击前往设置`}
            className="mb-2.5 w-full rounded-[9px] border border-white/[0.09] bg-white/[0.05] px-2.5 py-2 text-left cursor-pointer transition hover:bg-white/[0.09]"
          >
            {account.organization ? (
              <>
                <div className="text-[11.5px] font-medium leading-snug text-slate-200/90 line-clamp-2 break-words">
                  {account.organization}
                </div>
                {account.name && account.name !== account.organization && (
                  <div className="mt-0.5 truncate text-[11px] text-slate-400">
                    {account.name}
                  </div>
                )}
              </>
            ) : (
              <div className="text-[11.5px] font-medium leading-snug text-slate-200/90 line-clamp-2 break-words">
                {account.label}
              </div>
            )}
          </button>
        )}
        <div className="mb-2 border-t border-white/[0.08]" />
        <div className="space-y-1">
          <button
            ref={statisticsButton}
            type="button"
            aria-current={showingStatistics ? "page" : undefined}
            className={navButton}
            onClick={() => navigate("statistics")}
          >
            <CalendarDays size={16} aria-hidden="true" />
            考勤统计
          </button>
          <button
            ref={overtimeButton}
            type="button"
            disabled={!account}
            aria-current={showingOvertime ? "page" : undefined}
            className={navButton}
            onClick={() => {
              if (!showingOvertime && state && account) {
                setRoute({ kind: "overtime", accountId: account.id, initialDay: selectedMonth.current || state.today.slice(0, 7) });
              }
            }}
          >
            <Clock size={16} aria-hidden="true" />
            加班申请
          </button>
          <button
            ref={approvalsButton}
            type="button"
            disabled={!account}
            aria-current={showingApprovals ? "page" : undefined}
            className={navButton}
            onClick={() => {
              if (account) navigate("approvals");
            }}
          >
            <ClipboardList size={16} aria-hidden="true" />
            我的审批
          </button>
        </div>
        <div className="mt-auto pt-3">
          <button
            ref={settingsButton}
            type="button"
            aria-current={showingSettings ? "page" : undefined}
            className={navButton}
            onClick={() => navigate("settings")}
          >
            <Settings size={16} aria-hidden="true" />
            设置
          </button>
        </div>
      </nav>
      <div className="relative z-10 min-w-0 flex-1">
        {state && account ? (
          <div inert={!showingStatistics} className={showingStatistics ? "h-full" : "invisible absolute inset-0"}>
            <StatisticsPanel
              key={`${account.id}:${state.today}`}
              selectedMonthRef={selectedMonth}
              accountId={account.id}
              today={state.today}
              weekStartDay={state.weekStartDay}
              cacheRevision={state.cacheRevision}
              liveSyncKey={`${state.startPunch.statusText}|${state.endPunch.statusText}|${state.scheduleKind}|${state.punchesCheckedLabel ?? ""}|${state.manualEndTimeValue ?? ""}|${state.targetSource ?? ""}|${state.breakSummary}`}
              punchesVerified={state.punchesVerified}
              active={showingStatistics}
            />
          </div>
        ) : showingStatistics && (
          <div role="status" className="grid h-full place-items-center text-sm text-[#CBD5E1]">
            {failed ? "读取失败，请重新打开工作台" : state ? (
              <div className="flex flex-col items-center gap-3">
                <span>尚未连接钉钉账号</span>
                <button
                  type="button"
                  onClick={() => navigate("settings")}
                  className="rounded-[8px] bg-[#0A84FF] px-3.5 py-1.5 text-xs font-semibold text-white cursor-pointer hover:brightness-110"
                >
                  前往设置
                </button>
              </div>
            ) : "正在读取考勤…"}
          </div>
        )}
        {page?.kind === "overtime" && state && account && (
          <OvertimePanel
            key={`${account.id}:${state.overtimeCacheRevision}`}
            accountId={account.id}
            accountLabel={account.label}
            today={state.today}
            initialDay={page.initialDay}
            actualEndMs={state.punchesVerified ? state.endPunch.recordedAtMs : null}
            canLeaveRef={canLeaveOvertime}
            onClose={() => setRoute({ kind: "statistics" })}
          />
        )}
        {showingApprovals && state && account && (
          <ApprovalsPanel key={account.id} accountId={account.id} today={state.today} />
        )}
        <SettingsPanel
          active={showingSettings}
          state={state}
          installing={installing}
          setInstalling={setInstalling}
          onStateChange={receiveState}
        />
      </div>
    </div>
  );
}

createRoot(document.getElementById("root")!).render(<WorkbenchWindow />);
