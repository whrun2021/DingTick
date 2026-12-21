import { Sunrise, Sunset } from "lucide-react";
import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { isTauriRuntime, previewOverlay } from "../bridge/client";

interface Props {
  busy: boolean;
  muted: string;
  fill: string;
  border: string;
}

export function ReminderPreview({ busy, muted, fill, border }: Props) {
  const [error, setError] = useState("");
  const [demo, setDemo] = useState<{ end: boolean; start: number } | null>(null);
  const [elapsed, setElapsed] = useState(0);

  useEffect(() => {
    if (busy) {
      setDemo(null);
      setError("");
      return;
    }
    if (!demo) return;
    const timer = window.setInterval(() => {
      const seconds = Math.floor((performance.now() - demo.start) / 1000);
      if (seconds >= (demo.end ? 7 : 4)) setDemo(null);
      else setElapsed(seconds);
    }, 100);
    return () => window.clearInterval(timer);
  }, [demo, busy]);

  async function preview(end: boolean) {
    setError("");
    if (!isTauriRuntime) {
      setElapsed(0);
      setDemo({ end, start: performance.now() });
      return;
    }
    try {
      await previewOverlay(end);
    } catch (err) {
      setError(String(err));
    }
  }

  const countdown = demo?.end && elapsed < 3;
  const color = demo?.end && !countdown ? "#7af5c4" : "#ffa3a6";
  return (
    <>
      <div className="flex gap-2">
        {[false, true].map((end) => (
          <button
            key={String(end)}
            type="button"
            disabled={busy}
            onClick={() => preview(end)}
            className="flex flex-1 items-center justify-center gap-1.5 rounded-lg py-2 text-xs font-medium cursor-pointer hover:brightness-110 active:opacity-80 transition disabled:opacity-50 disabled:cursor-default"
            style={{ background: fill, border: `1px solid ${border}` }}
          >
            {end ? <Sunset size={14} /> : <Sunrise size={14} />}
            {end ? "预览下班提醒" : "预览上班提醒"}
          </button>
        ))}
      </div>
      <div role="status" className="text-[11px]" style={{ color: muted }}>
        {busy ? "当前正在提醒，结束后可预览。" : error || "预览会自动结束，不影响实际提醒。下班预览含 3 秒倒计时。"}
      </div>
      {demo && !busy && createPortal(
        <div className="fixed inset-0 z-50 pointer-events-none grid place-items-center">
          {!countdown && <div className="absolute inset-0 preview-glow" style={{
            boxShadow: `inset 0 0 52px 5px ${demo.end ? "#0fe394" : "#ff3847"}`,
          }} />}
          <div className="absolute top-9 rounded-full px-5 py-2 font-semibold bg-[#141a24]"
            style={{ color, border: `1px solid ${color}` }}>
            预览 · {countdown ? "下班倒计时" : demo.end ? "请打下班卡" : "请打上班卡"}
          </div>
          {countdown && (
            <div className="relative grid place-items-center rounded-full bg-[#121721f0] font-semibold text-white font-timer-mono"
              style={{ width: "min(30vmin, 320px)", aspectRatio: 1, fontSize: "min(14.1vmin, 150px)" }}>
              <svg className="absolute inset-0 -rotate-90" viewBox="0 0 100 100" fill="none" strokeWidth="3.2" aria-hidden="true">
                <circle cx="50" cy="50" r="45" stroke="#ffffff29" />
                <circle cx="50" cy="50" r="45" stroke="#ff6963" strokeLinecap="round"
                  pathLength="3" strokeDasharray="3" strokeDashoffset={elapsed}
                  className="motion-safe:transition-[stroke-dashoffset] motion-safe:duration-[240ms] motion-safe:ease-out" />
              </svg>
              {3 - elapsed}
            </div>
          )}
        </div>, document.body
      )}
    </>
  );
}
