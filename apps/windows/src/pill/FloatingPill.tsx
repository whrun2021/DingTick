import {
  AlertCircle,
  Bell,
  CheckCircle2,
  Clock,
  Clock3,
  Hourglass,
  MoonStar,
  RefreshCw,
  Sunrise,
  Sunset,
  Timer,
} from "lucide-react";
import type { CSSProperties } from "react";
import { getPhaseStyle, getSkinPalette } from "../skins/tokens";
import type { AppStateDto, TimerDisplayDto } from "../types/attendance";

export function PhaseGlyph({
  timer,
  size = 13,
  style,
}: {
  timer: TimerDisplayDto;
  size?: number;
  style?: CSSProperties;
}) {
  const props = { size, strokeWidth: 2, style };
  switch (timer.phase) {
    case "disconnected":
      return <Clock {...props} />;
    case "pending":
      return <RefreshCw {...props} />;
    case "rest":
      return <MoonStar {...props} />;
    case "beforeStart":
      return <Sunrise {...props} />;
    case "startDue":
    case "endDue":
      return <Bell {...props} />;
    case "flexibleStart":
      return <Hourglass {...props} />;
    case "pastFlexibleStart":
      return <AlertCircle {...props} />;
    case "beforeEnd":
      return timer.source === "reference" ? <Clock3 {...props} /> : <Sunset {...props} />;
    case "needsEndConfirmation":
      return <Clock3 {...props} />;
    case "overtime":
      return <Timer {...props} />;
    case "completed":
      return <CheckCircle2 {...props} />;
  }
}

interface FloatingPillProps {
  state: AppStateDto;
  onTogglePanel: () => void;
}

export function FloatingPill({ state, onTogglePanel }: FloatingPillProps) {
  const palette = getSkinPalette(state.skin);
  const phase = getPhaseStyle(state.timer, state.skin);
  const label = state.timer.timeText ?? state.timer.title;
  const isTimerText = state.timer.timeText !== null;

  return (
    <div
      data-tauri-drag-region
      className="h-[34px] px-2.5 rounded-full flex items-center gap-2 shadow-lg cursor-grab active:cursor-grabbing"
      style={{
        background: palette.panelBackground,
        border: `1px solid ${palette.panelBorder}`,
        color: palette.textPrimary,
      }}
      title={`${state.timer.accessibilityText}（拖动移动，点击图标打开考勤面板）`}
    >
      {phase.isLiveCounting && (
        <span
          className="w-1.5 h-1.5 rounded-full shrink-0 animate-pulse"
          style={{ background: phase.accent }}
        />
      )}
      <button
        type="button"
        onClick={onTogglePanel}
        className="flex items-center gap-1.5 bg-transparent border-0 p-0 cursor-pointer text-inherit hover:opacity-90"
        aria-label={`叮刻，${state.timer.accessibilityText}`}
      >
        <PhaseGlyph timer={state.timer} size={13} style={{ color: phase.accent }} />
        <span
          className={`text-[12.5px] font-semibold tracking-tight whitespace-nowrap ${
            isTimerText ? "font-timer-mono" : "tabular-nums"
          }`}
        >
          {label}
        </span>
      </button>
    </div>
  );
}
