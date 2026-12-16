import type { SkinPalette } from "../skins/tokens";
import type { DialStateDto } from "../types/attendance";

interface WorkdayTimelineBarProps {
  dial: DialStateDto;
  accent: string;
  secondaryAccent: string;
  palette: SkinPalette;
}

export function WorkdayTimelineBar({
  dial,
  accent,
  secondaryAccent,
  palette,
}: WorkdayTimelineBarProps) {
  const total = dial.plannedEndEpochMs - dial.shiftStartEpochMs;
  if (total <= 0) return null;

  const progress = dial.isCompleted
    ? 1
    : Math.min(1, Math.max(0, (dial.nowEpochMs - dial.shiftStartEpochMs) / total));

  const baseRatio = dial.isOvertime ? 82 : 100;

  return (
    <div
      className="flex flex-col gap-1.5 pt-0.5"
      title="横向时间轴展示今日上班至下班的整体进度，琥珀色标注午休时段，竖标为当前时刻。"
    >
      <div className="relative flex items-center h-3.5 w-full">
        <div
          className="relative h-2 w-full rounded-full overflow-hidden"
          style={{
            background: palette.timelineTrackFill,
            border: `0.5px solid ${palette.cardBorder}`,
          }}
        >
          {dial.isOvertime ? (
            <>
              <div
                className="absolute inset-y-0 left-0"
                style={{ width: `${baseRatio}%`, background: palette.timelineCompletedBase }}
              />
              {dial.breaks.map((brk, idx) => {
                const start = Math.max(brk.startEpochMs, dial.shiftStartEpochMs);
                const end = Math.min(brk.endEpochMs, dial.plannedEndEpochMs);
                if (end <= start) return null;
                const leftPct = ((start - dial.shiftStartEpochMs) / total) * baseRatio;
                const widthPct = Math.max(1.5, ((end - start) / total) * baseRatio);
                return (
                  <div
                    key={idx}
                    className="absolute inset-y-0"
                    style={{
                      left: `${leftPct}%`,
                      width: `${widthPct}%`,
                      background: palette.timelineBreakColor,
                      opacity: 0.78,
                    }}
                  />
                );
              })}
              <div
                className="absolute inset-y-0 right-0"
                style={{
                  left: `${baseRatio + 0.5}%`,
                  background: `linear-gradient(90deg, ${palette.overtime}d8, ${palette.overtime})`,
                }}
              />
            </>
          ) : (
            <>
              {progress > 0 && (
                <div
                  className="absolute inset-y-0 left-0"
                  style={{
                    width: `${progress * 100}%`,
                    background: `linear-gradient(90deg, ${secondaryAccent}, ${accent})`,
                  }}
                />
              )}
              {dial.breaks.map((brk, idx) => {
                const start = Math.max(brk.startEpochMs, dial.shiftStartEpochMs);
                const end = Math.min(brk.endEpochMs, dial.plannedEndEpochMs);
                if (end <= start) return null;
                const leftPct = ((start - dial.shiftStartEpochMs) / total) * 100;
                const widthPct = Math.max(1.5, ((end - start) / total) * 100);
                const reached = dial.isCompleted || dial.nowEpochMs >= brk.startEpochMs;
                return (
                  <div
                    key={idx}
                    className="absolute inset-y-0"
                    style={{
                      left: `${leftPct}%`,
                      width: `${widthPct}%`,
                      background: palette.timelineBreakColor,
                      opacity: reached ? 0.82 : 0.38,
                    }}
                  />
                );
              })}
              {dial.plannedEndEpochMs > dial.shiftEndEpochMs && (
                <div
                  className="absolute inset-y-0 w-px bg-white/35"
                  style={{
                    left: `${Math.min(
                      100,
                      Math.max(0, ((dial.shiftEndEpochMs - dial.shiftStartEpochMs) / total) * 100)
                    )}%`,
                  }}
                />
              )}
            </>
          )}
        </div>

        {(dial.isOvertime || (!dial.isCompleted && progress > 0 && progress < 1)) && (
          <div
            className="absolute top-0 h-3.5 w-[3px] rounded-full shadow"
            style={{
              left: dial.isOvertime
                ? "calc(100% - 3px)"
                : `clamp(0px, calc(${progress * 100}% - 1.5px), calc(100% - 3px))`,
              background: dial.isOvertime ? palette.overtime : accent,
              border: "1px solid rgba(255,255,255,0.85)",
            }}
          />
        )}
      </div>

      <div
        className="flex items-center justify-between gap-2 text-[10.5px] font-medium tabular-nums"
        style={{ color: palette.textSecondary }}
      >
        <span className="shrink-0">{dial.shiftStartLabel}</span>
        {dial.breaks.length > 0 && (
          <span className="flex items-center gap-1 truncate">
            <span
              className="inline-block w-1.5 h-1.5 rounded-full shrink-0"
              style={{ background: palette.timelineBreakColor }}
            />
            {dial.breaks.length === 1 ? dial.breaks[0].label : "含午休"}
          </span>
        )}
        <span className="flex items-center gap-1 shrink-0">
          <span>
            {dial.endSource === "reference" ? "≈ " : ""}
            {dial.plannedEndLabel}
          </span>
          {dial.isOvertime && <span style={{ color: palette.overtime }}>· 加班</span>}
        </span>
      </div>
    </div>
  );
}
