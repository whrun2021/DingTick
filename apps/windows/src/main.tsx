import { StrictMode, useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge, isTauriRuntime, mockClient } from "./bridge/client";
import type { MockScenario } from "./bridge/mockBridge";
import "./index.css";
import { AttendancePanel } from "./panel/AttendancePanel";
import { FloatingPill } from "./pill/FloatingPill";
import type { AppStateDto } from "./types/attendance";

const SCENARIOS: { id: MockScenario; label: string }[] = [
  { id: "beforeStart", label: "距上班" },
  { id: "flexibleStart", label: "弹性时段" },
  { id: "pastFlexibleStart", label: "超弹性预警" },
  { id: "beforeEnd", label: "距下班(钉钉)" },
  { id: "beforeEndReference", label: "距下班(暂估)" },
  { id: "needsEndConfirmation", label: "待核对" },
  { id: "overtime", label: "加班中" },
  { id: "completed", label: "已打卡" },
  { id: "offline", label: "断网" },
  { id: "denied", label: "权限不足" },
  { id: "expired", label: "登录失效" },
  { id: "noShift", label: "排班待确认" },
  { id: "rest", label: "休息" },
  { id: "disconnected", label: "未连接" },
];

function MainApp() {
  const [state, update] = useState<AppStateDto | null>(null);
  const setState = (next: AppStateDto) =>
    update(previous => previous && previous.revision > next.revision ? previous : next);
  const [scenario, setScenario] = useState<MockScenario>(mockClient.getScenario());

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    bridge.getState().then(setState);
    bridge.subscribe(setState).then((fn) => {
      unlisten = fn;
    });
    return () => {
      unlisten?.();
    };
  }, []);

  if (!state) return null;

  const panel = (
    <AttendancePanel
      state={state}
      onRefresh={() => bridge.refreshAttendance(true).then(setState)}
      onDiscoverAccounts={(signIn) => bridge.discoverAccounts(signIn).then(setState)}
      onBindAccount={(accountId) => bridge.bindAccount(accountId).then(setState)}
      onHideAccounts={() => bridge.hideAccounts().then(setState)}
      onSetSkin={(skin) => bridge.setSkin(skin).then(setState)}
      onSetStartReminderLeadMinutes={(minutes) =>
        bridge.setStartReminderLeadMinutes(minutes).then(setState)
      }
      onConfirmManualEnd={async (hhmm) => {
        const res = await bridge.confirmManualEnd(hhmm);
        setState(res.state);
        return res.accepted;
      }}
      onClearManualEnd={() => bridge.clearManualEnd().then(setState)}
      onDismissOverlay={() => bridge.dismissOverlay().then(setState)}
      onSetAutostart={(enabled) => bridge.setAutostart(enabled).then(setState)}
      onTogglePill={() => bridge.togglePill().then(setState)}
      onQuit={() => {
        bridge.quitApp();
      }}
    />
  );

  if (isTauriRuntime) {
    return panel;
  }

  // macOS browser development workbench: preview both Main Panel & Floating Pill
  return (
    <div className="min-h-screen bg-slate-950 text-slate-100 p-6 flex flex-col items-center gap-6">
      <div className="flex flex-wrap items-center justify-center gap-2 max-w-2xl">
        <span className="text-xs text-slate-400 mr-1">浏览器预览状态切换:</span>
        {SCENARIOS.map((item) => (
          <button
            key={item.id}
            type="button"
            onClick={() => {
              setScenario(item.id);
              mockClient.setScenario(item.id);
            }}
            className={`px-2.5 py-1 rounded-full text-xs cursor-pointer transition ${
              scenario === item.id
                ? "bg-sky-500 text-white font-semibold"
                : "bg-slate-800 text-slate-300 hover:bg-slate-700"
            }`}
          >
            {item.label}
          </button>
        ))}
      </div>

      <div className="flex flex-wrap items-start justify-center gap-8">
        {panel}
        <div className="flex flex-col items-center gap-2">
          <span className="text-xs text-slate-400">桌面悬浮迷你胶囊（Pill Window）</span>
          <FloatingPill state={state} onTogglePanel={() => {}} />
        </div>
      </div>
    </div>
  );
}

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <MainApp />
  </StrictMode>
);
