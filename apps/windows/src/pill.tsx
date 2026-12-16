import { StrictMode, useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { bridge } from "./bridge/client";
import "./index.css";
import { FloatingPill } from "./pill/FloatingPill";
import type { AppStateDto } from "./types/attendance";

function PillApp() {
  const [state, update] = useState<AppStateDto | null>(null);
  const setState = (next: AppStateDto) =>
    update(previous => previous && previous.revision > next.revision ? previous : next);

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

  return (
    <div className="w-screen h-screen flex items-center justify-center">
      <FloatingPill state={state} onTogglePanel={() => void bridge.togglePanel()} />
    </div>
  );
}

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <PillApp />
  </StrictMode>
);
