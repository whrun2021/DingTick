import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge } from "./bridge/client";
import { StatisticsPanel } from "./panel/StatisticsPanel";
import type { AppStateDto } from "./types/attendance";
import "./index.css";

function StatisticsWindow() {
  const [state, setState] = useState<AppStateDto | null>(null);
  const [failed, setFailed] = useState(false);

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

  if (failed || !state?.account) {
    return (
      <div className="grid place-items-center h-screen bg-slate-50 dark:bg-slate-950 text-slate-600 dark:text-slate-300">
        {failed ? "读取失败，请重新打开统计窗口" : state ? "请先在托盘面板中连接钉钉" : "正在读取考勤…"}
      </div>
    );
  }
  const liveSyncKey = `${state.startPunch.statusText}|${state.endPunch.statusText}|${state.scheduleKind}|${state.punchesCheckedLabel ?? ""}`;
  return (
    <StatisticsPanel
      key={state.account.id + state.today}
      accountId={state.account.id}
      accountLabel={state.account.label}
      today={state.today}
      liveSyncKey={liveSyncKey}
    />
  );
}

createRoot(document.getElementById("root")!).render(<StatisticsWindow />);
