import type { CSSProperties } from "react";
import { getSkinPalette } from "./tokens";

export const DESKTOP_PALETTE = getSkinPalette("default");

export const DESKTOP_COLORS = {
  brandPrimary: DESKTOP_PALETTE.brandPrimary,
  brandSecondary: DESKTOP_PALETTE.brandSecondary,
  brandBright: "#60A5FA",
  teal: "#2DD4BF",
  danger: "#F87171",
  windowBackground: "linear-gradient(160deg, #181C25 0%, #0F1219 100%)",
  sidebarBackground: "rgba(255, 255, 255, 0.028)",
  modalBackground: "linear-gradient(160deg, rgba(28, 33, 45, 0.98), rgba(16, 20, 29, 0.99))",
} as const;

export const BRAND_ICON_STYLE: CSSProperties = {
  background: `linear-gradient(135deg, ${DESKTOP_COLORS.brandPrimary}, ${DESKTOP_COLORS.brandSecondary})`,
  boxShadow: "0 4px 12px rgba(10, 132, 255, 0.28)",
};

export const SELECTED_PILL_STYLE: CSSProperties = {
  background: `linear-gradient(135deg, ${DESKTOP_COLORS.brandPrimary}, ${DESKTOP_COLORS.brandSecondary})`,
  boxShadow: "0 3px 10px rgba(10, 132, 255, 0.34), inset 0 1px 0 rgba(255, 255, 255, 0.22)",
  border: "1px solid rgba(255, 255, 255, 0.20)",
};

export function glassCardStyle(tint?: string): CSSProperties {
  return {
    background: tint
      ? `radial-gradient(circle at 100% 0%, ${tint}1A 0%, transparent 58%), rgba(255, 255, 255, 0.055)`
      : "rgba(255, 255, 255, 0.055)",
    border: "1px solid rgba(255, 255, 255, 0.12)",
    boxShadow: "0 4px 18px rgba(0, 0, 0, 0.28), inset 0 1px 0 rgba(255, 255, 255, 0.08)",
  };
}

export function statusPillStyle(color: string): CSSProperties {
  return {
    background: `${color}24`,
    border: `1px solid ${color}4D`,
    color,
  };
}

export const BTN_SECONDARY =
  "shrink-0 whitespace-nowrap cursor-pointer font-medium text-[#F8FAFC] bg-white/[0.08] border border-white/[0.15] hover:bg-white/[0.14] active:opacity-80 motion-safe:enabled:active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[#0A84FF] disabled:opacity-40 disabled:cursor-default transition-[background-color,border-color,opacity,transform,filter] duration-150 ease-out";

export const BTN_PROMINENT =
  "shrink-0 whitespace-nowrap cursor-pointer font-semibold text-white bg-gradient-to-b from-[#0A84FF] to-[#0070E0] border border-white/20 shadow-[0_2px_10px_rgba(10,132,255,0.28),inset_0_1px_0_rgba(255,255,255,0.22)] hover:brightness-110 active:opacity-85 motion-safe:enabled:active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[#0A84FF] disabled:opacity-40 disabled:cursor-not-allowed transition-[background-color,border-color,opacity,transform,filter] duration-150 ease-out";

export const BTN_OVERTIME =
  "shrink-0 whitespace-nowrap cursor-pointer font-semibold text-[#FB923C] bg-[#FB923C]/16 border border-[#FB923C]/35 hover:bg-[#FB923C]/24 active:opacity-80 motion-safe:enabled:active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[#0A84FF] disabled:opacity-40 disabled:cursor-default transition-[background-color,border-color,opacity,transform,filter] duration-150 ease-out";

export const BTN_WARNING =
  "shrink-0 whitespace-nowrap cursor-pointer font-semibold text-[#FBBF24] bg-[#FBBF24]/16 border border-[#FBBF24]/35 hover:bg-[#FBBF24]/24 active:opacity-80 motion-safe:enabled:active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[#0A84FF] disabled:opacity-40 disabled:cursor-default transition-[background-color,border-color,opacity,transform,filter] duration-150 ease-out";

export const BTN_TINTED_BLUE =
  "shrink-0 whitespace-nowrap cursor-pointer font-semibold text-[#60A5FA] bg-[#0A84FF]/16 border border-[#0A84FF]/35 hover:bg-[#0A84FF]/24 active:opacity-80 motion-safe:enabled:active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[#0A84FF] disabled:opacity-40 disabled:cursor-default transition-[background-color,border-color,opacity,transform,filter] duration-150 ease-out";

export const INPUT_CLASS =
  "rounded-lg bg-white/[0.07] border border-white/[0.15] text-[#F8FAFC] placeholder:text-slate-400/65 focus-visible:outline-2 focus-visible:outline-[#0A84FF] focus-visible:border-[#0A84FF]/60";

export const OPTION_CLASS = "bg-[#161B26] text-[#F8FAFC]";
