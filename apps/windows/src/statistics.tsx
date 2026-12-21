import { CalendarDays, Clock, Download } from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge } from "./bridge/client";
import { OvertimePanel } from "./panel/OvertimePanel";
import { SoftwareUpdatePanel } from "./panel/SoftwareUpdatePanel";
import { StatisticsPanel } from "./panel/StatisticsPanel";
import { BRAND_ICON_STYLE, DESKTOP_COLORS } from "./skins/desktopTheme";
import type { AppStateDto } from "./types/attendance";
import "./index.css";

type WorkbenchPage =
  | { kind: "statistics" | "updates" }
  | { kind: "overtime"; accountId: string; initialDay: string };

function WorkbenchWindow() {
  const [state, setState] = useState<AppStateDto | null>(null);
  const [failed, setFailed] = useState(false);
  const [installing, setInstalling] = useState(false);
  const [route, setRoute] = useState<WorkbenchPage | null>(null);
  const account = state?.account;
  const accountId = account?.id;
  const selectedMonth = useRef("");
  const canLeaveOvertime = useRef<(() => boolean) | null>(null);
  const statisticsButton = useRef<HTMLButtonElement>(null);
  const overtimeButton = useRef<HTMLButtonElement>(null);
  const updatesButton = useRef<HTMLButtonElement>(null);
  const page = route?.kind === "overtime" && route.accountId !== accountId ? null : route;
  const selectedPage = page?.kind ?? (state && !account ? "updates" : "statistics");
  const showingStatistics = selectedPage === "statistics";
  const showingOvertime = selectedPage === "overtime";
  const showingUpdates = selectedPage === "updates";

  useEffect(() => {
    let revision = -1;
    let disposed = false;
    let unsubscribe: (() => void) | undefined;
    const receive = (next: AppStateDto) => {
      if (disposed || next.revision < revision) return;
      revision = next.revision;
      setFailed(false);
      // Ignore one-second timer ticks while account, day, and today's punch/schedule state are unchanged.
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
        ? prev : next);
    };
    bridge.subscribe(receive).then(stop => {
      if (disposed) stop();
      else unsubscribe = stop;
    }).catch(() => setFailed(true));
    bridge.getState().then(receive).catch(() => setFailed(true));
    return () => { disposed = true; unsubscribe?.(); };
  }, []);

  useEffect(() => {
    setRoute(current => current?.kind === "overtime" && current.accountId !== accountId ? null : current);
  }, [accountId]);

  useLayoutEffect(() => {
    const buttons = { statistics: statisticsButton, overtime: overtimeButton, updates: updatesButton };
    buttons[selectedPage].current?.focus();
  }, [selectedPage]);

  function navigate(kind: "statistics" | "updates") {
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
          <div
            title={account.label}
            aria-label={`当前账号，${account.label}`}
            className="mb-2.5 rounded-[9px] border border-white/[0.09] bg-white/[0.05] px-2.5 py-2"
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
          </div>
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
        </div>
        <div className="mt-auto pt-3">
          <button
            ref={updatesButton}
            type="button"
            aria-current={showingUpdates ? "page" : undefined}
            className={navButton}
            onClick={() => navigate("updates")}
          >
            <Download size={16} aria-hidden="true" />
            软件更新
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
              liveSyncKey={`${state.startPunch.statusText}|${state.endPunch.statusText}|${state.scheduleKind}|${state.punchesCheckedLabel ?? ""}`}
              active={showingStatistics}
            />
          </div>
        ) : showingStatistics && (
          <div role="status" className="grid h-full place-items-center text-sm text-[#CBD5E1]">
            {failed ? "读取失败，请重新打开工作台" : state ? "请先在托盘面板中连接钉钉" : "正在读取考勤…"}
          </div>
        )}
        {page?.kind === "overtime" && state && account && (
          <OvertimePanel
            accountId={account.id}
            accountLabel={account.label}
            today={state.today}
            initialDay={page.initialDay}
            actualEndMs={state.punchesVerified ? state.endPunch.recordedAtMs : null}
            canLeaveRef={canLeaveOvertime}
            onClose={() => setRoute({ kind: "statistics" })}
          />
        )}
        <SoftwareUpdatePanel active={showingUpdates} installing={installing} setInstalling={setInstalling} />
      </div>
    </div>
  );
}

createRoot(document.getElementById("root")!).render(<WorkbenchWindow />);
