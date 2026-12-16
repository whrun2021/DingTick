import type { SkinId, TimerDisplayDto } from "../types/attendance";

export interface SkinMeta {
  id: SkinId;
  displayName: string;
  subtitle: string;
  badgeText: string | null;
}

export const SKIN_META: SkinMeta[] = [
  { id: "default", displayName: "默认", subtitle: "原生静谧玻璃", badgeText: null },
  { id: "christmas", displayName: "圣诞限定", subtitle: "飘雪圣诞树 · 礼物铃铛", badgeText: "限定" },
  { id: "springFestival", displayName: "春节限定", subtitle: "大红喜庆 · 烟花鞭炮", badgeText: "限定" },
];

export interface SkinPalette {
  panelBackground: string;
  panelBorder: string;
  cardBackground: string;
  cardBorder: string;
  divider: string;
  footerBackground: string;
  pillFill: string;
  pillBorder: string;
  brandPrimary: string;
  brandSecondary: string;
  prominentForeground: string;
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  success: string;
  warning: string;
  overtime: string;
  startPunchAccent: string;
  endPunchAccent: string;
  timelineTrackFill: string;
  timelineBreakColor: string;
  timelineCompletedBase: string;
}

export interface PhaseStyle {
  accent: string;
  secondaryAccent: string;
  isLiveCounting: boolean;
}

export function getSkinPalette(skin: SkinId): SkinPalette {
  switch (skin) {
    case "christmas":
      return {
        panelBackground: "linear-gradient(155deg, rgba(11, 36, 28, 0.94), rgba(8, 25, 20, 0.96))",
        panelBorder: "rgba(252, 211, 77, 0.25)",
        cardBackground: "rgba(19, 56, 44, 0.62)",
        cardBorder: "rgba(52, 211, 153, 0.22)",
        divider: "rgba(52, 211, 153, 0.18)",
        footerBackground: "rgba(6, 25, 18, 0.56)",
        pillFill: "rgba(52, 211, 153, 0.14)",
        pillBorder: "rgba(252, 211, 77, 0.24)",
        brandPrimary: "#10B981",
        brandSecondary: "#D97706",
        prominentForeground: "#FFFFFF",
        textPrimary: "#F8FAFC",
        textSecondary: "rgba(226, 232, 240, 0.78)",
        textMuted: "rgba(148, 163, 184, 0.72)",
        success: "#34D399",
        warning: "#FCD34D",
        overtime: "#FB923C",
        startPunchAccent: "#38BDF8",
        endPunchAccent: "#F87171",
        timelineTrackFill: "rgba(52, 211, 153, 0.14)",
        timelineBreakColor: "#FCD34D",
        timelineCompletedBase: "rgba(16, 185, 129, 0.66)",
      };
    case "springFestival":
      return {
        panelBackground: "linear-gradient(155deg, rgba(164, 16, 26, 0.96), rgba(110, 10, 18, 0.98))",
        panelBorder: "rgba(253, 224, 71, 0.36)",
        cardBackground: "rgba(110, 10, 18, 0.64)",
        cardBorder: "rgba(253, 224, 71, 0.34)",
        divider: "rgba(253, 224, 71, 0.22)",
        footerBackground: "rgba(86, 7, 13, 0.62)",
        pillFill: "rgba(253, 224, 71, 0.16)",
        pillBorder: "rgba(253, 224, 71, 0.34)",
        brandPrimary: "#F59E0B",
        brandSecondary: "#FDE047",
        prominentForeground: "#4A070C",
        textPrimary: "#FFFBEB",
        textSecondary: "rgba(254, 243, 199, 0.82)",
        textMuted: "rgba(253, 230, 138, 0.66)",
        success: "#34D399",
        warning: "#FDE047",
        overtime: "#FDBA74",
        startPunchAccent: "#FDE047",
        endPunchAccent: "#FDBA74",
        timelineTrackFill: "rgba(42, 3, 6, 0.42)",
        timelineBreakColor: "#FDE047",
        timelineCompletedBase: "rgba(52, 211, 153, 0.72)",
      };
    case "default":
    default:
      return {
        panelBackground: "linear-gradient(160deg, rgba(24, 28, 37, 0.94), rgba(15, 18, 25, 0.96))",
        panelBorder: "rgba(255, 255, 255, 0.14)",
        cardBackground: "rgba(255, 255, 255, 0.06)",
        cardBorder: "rgba(255, 255, 255, 0.13)",
        divider: "rgba(255, 255, 255, 0.10)",
        footerBackground: "rgba(255, 255, 255, 0.03)",
        pillFill: "rgba(255, 255, 255, 0.08)",
        pillBorder: "rgba(255, 255, 255, 0.12)",
        brandPrimary: "#0A84FF",
        brandSecondary: "#6366F1",
        prominentForeground: "#FFFFFF",
        textPrimary: "#F8FAFC",
        textSecondary: "rgba(226, 232, 240, 0.76)",
        textMuted: "rgba(148, 163, 184, 0.72)",
        success: "#34D399",
        warning: "#FBBF24",
        overtime: "#FB923C",
        startPunchAccent: "#60A5FA",
        endPunchAccent: "#FB923C",
        timelineTrackFill: "rgba(255, 255, 255, 0.09)",
        timelineBreakColor: "#FBBF24",
        timelineCompletedBase: "rgba(52, 211, 153, 0.62)",
      };
  }
}

export function getPhaseStyle(timer: TimerDisplayDto, skin: SkinId): PhaseStyle {
  if (skin === "springFestival") {
    switch (timer.phase) {
      case "beforeStart":
        return { accent: "#FDE68A", secondaryAccent: "#FBBF24", isLiveCounting: true };
      case "startDue":
      case "flexibleStart":
        return { accent: "#FDBA74", secondaryAccent: "#F59E0B", isLiveCounting: true };
      case "pastFlexibleStart":
        return { accent: "#FCA5A5", secondaryAccent: "#F87171", isLiveCounting: true };
      case "endDue":
      case "completed":
        return {
          accent: "#34D399",
          secondaryAccent: "#FCD34D",
          isLiveCounting: timer.phase === "endDue",
        };
      case "rest":
        return { accent: "#F9A8D4", secondaryAccent: "#FCD34D", isLiveCounting: false };
      case "pending":
      case "disconnected":
        return { accent: "#FDE68A", secondaryAccent: "#F59E0B", isLiveCounting: false };
      default:
        return {
          accent: "#FCD34D",
          secondaryAccent: "#F59E0B",
          isLiveCounting: timer.phase !== "needsEndConfirmation",
        };
    }
  }

  if (skin === "christmas") {
    switch (timer.phase) {
      case "beforeStart":
        return { accent: "#38BDF8", secondaryAccent: "#7DD3FC", isLiveCounting: true };
      case "startDue":
      case "flexibleStart":
      case "overtime":
        return { accent: "#F59E0B", secondaryAccent: "#FBBF24", isLiveCounting: true };
      case "pastFlexibleStart":
        return { accent: "#F87171", secondaryAccent: "#FCA5A5", isLiveCounting: true };
      case "beforeEnd":
        return timer.source === "reference"
          ? { accent: "#F59E0B", secondaryAccent: "#10B981", isLiveCounting: true }
          : { accent: "#10B981", secondaryAccent: "#0D9488", isLiveCounting: true };
      case "needsEndConfirmation":
        return { accent: "#F59E0B", secondaryAccent: "#10B981", isLiveCounting: false };
      case "endDue":
      case "completed":
        return {
          accent: "#10B981",
          secondaryAccent: "#FBBF24",
          isLiveCounting: timer.phase === "endDue",
        };
      case "rest":
        return { accent: "#C084FC", secondaryAccent: "#F472B6", isLiveCounting: false };
      case "pending":
      case "disconnected":
        return { accent: "#6EE7B7", secondaryAccent: "#A7F3D0", isLiveCounting: false };
    }
  }

  switch (timer.phase) {
    case "beforeStart":
      return { accent: "#60A5FA", secondaryAccent: "#7DD3FC", isLiveCounting: true };
    case "startDue":
    case "flexibleStart":
      return { accent: "#FBBF24", secondaryAccent: "#FDE68A", isLiveCounting: true };
    case "pastFlexibleStart":
      return { accent: "#F87171", secondaryAccent: "#FCA5A5", isLiveCounting: true };
    case "beforeEnd":
      return timer.source === "reference"
        ? { accent: "#F59E0B", secondaryAccent: "#818CF8", isLiveCounting: true }
        : { accent: "#0A84FF", secondaryAccent: "#6366F1", isLiveCounting: true };
    case "needsEndConfirmation":
      return { accent: "#F59E0B", secondaryAccent: "#818CF8", isLiveCounting: false };
    case "endDue":
      return { accent: "#34D399", secondaryAccent: "#2DD4BF", isLiveCounting: true };
    case "overtime":
      return { accent: "#FB923C", secondaryAccent: "#FBBF24", isLiveCounting: true };
    case "completed":
      return { accent: "#34D399", secondaryAccent: "#2DD4BF", isLiveCounting: false };
    case "rest":
      return { accent: "#A78BFA", secondaryAccent: "#C4B5FD", isLiveCounting: false };
    case "pending":
    case "disconnected":
      return { accent: "#94A3B8", secondaryAccent: "#CBD5E1", isLiveCounting: false };
  }
}
