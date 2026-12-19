import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge, isTauriRuntime } from "./bridge/client";
import "./index.css";
import { OvertimePanel } from "./panel/OvertimePanel";
import type { AppStateDto } from "./types/attendance";

function readInitialDayFromQuery(): string | null {
  try {
    const params = new URLSearchParams(window.location.search);
    return params.get("day");
  } catch {
    return null;
  }
}

function OvertimeWindow() {
  const [state, setState] = useState<AppStateDto | null>(null);
  const [failed, setFailed] = useState(false);
  const [navigation, setNavigation] = useState(0);
  const [initialDay, setInitialDay] = useState<string | null>(readInitialDayFromQuery);

  useEffect(() => {
    let revision = -1;
    let disposed = false;
    let unsubscribe: (() => void) | undefined;
    let unlistenDay: (() => void) | undefined;

    const receive = (next: AppStateDto) => {
      if (disposed || next.revision < revision) return;
      revision = next.revision;
      setFailed(false);
      setState((prev) =>
        prev &&
        prev.today === next.today &&
        prev.account?.id === next.account?.id &&
        prev.account?.label === next.account?.label
          ? prev
          : next
      );
    };

    bridge
      .subscribe(receive)
      .then((stop) => {
        if (disposed) stop();
        else unsubscribe = stop;
      })
      .catch(() => setFailed(true));
    bridge
      .getState()
      .then(receive)
      .catch(() => setFailed(true));

    function navigate(day: string) {
      if (disposed || !day) return;
      setInitialDay(day);
      setNavigation((n) => n + 1);
    }
    function receiveNavigation(e: MessageEvent) {
      if (e.origin === location.origin && typeof e.data?.overtimeDay === "string")
        navigate(e.data.overtimeDay);
    }
    window.addEventListener("message", receiveNavigation);
    if (isTauriRuntime) {
      listen<string>("overtime://select-day", (event) => {
        navigate(event.payload);
      })
        .then((stop) => {
          if (disposed) stop();
          else unlistenDay = stop;
        })
        .catch(() => {});
    }

    return () => {
      disposed = true;
      unsubscribe?.();
      unlistenDay?.();
      window.removeEventListener("message", receiveNavigation);
    };
  }, []);

  if (failed || !state?.account) {
    return (
      <div className="grid place-items-center h-screen bg-slate-50 dark:bg-slate-950 text-slate-600 dark:text-slate-300 text-sm">
        {failed ? "读取失败，请重新打开加班申请窗口" : state ? "请先在托盘面板中连接钉钉" : "正在读取考勤…"}
      </div>
    );
  }

  return (
    <OvertimePanel
      key={`${state.account.id}-${state.today}`}
      accountId={state.account.id}
      accountLabel={state.account.label}
      today={state.today}
      initialDay={initialDay}
      navigation={navigation}
      onClose={() => {
        if (isTauriRuntime) {
          void getCurrentWindow().close();
        } else {
          window.close();
        }
      }}
    />
  );
}

createRoot(document.getElementById("root")!).render(<OvertimeWindow />);
