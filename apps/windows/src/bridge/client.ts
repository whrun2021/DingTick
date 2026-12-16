import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { AppStateDto, SkinId } from "../types/attendance";
import { buildMockState, normalizeManualTime, type MockScenario } from "./mockBridge";

export const isTauriRuntime =
  typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

export interface BridgeClient {
  getState: () => Promise<AppStateDto>;
  subscribe: (onState: (state: AppStateDto) => void) => Promise<() => void>;
  refreshAttendance: (recheckBreaks?: boolean) => Promise<AppStateDto>;
  discoverAccounts: (signIn: boolean) => Promise<AppStateDto>;
  bindAccount: (accountId: string) => Promise<AppStateDto>;
  hideAccounts: () => Promise<AppStateDto>;
  setSkin: (skin: SkinId) => Promise<AppStateDto>;
  setStartReminderLeadMinutes: (minutes: number) => Promise<AppStateDto>;
  confirmManualEnd: (hhmm: string) => Promise<{ accepted: boolean; state: AppStateDto }>;
  clearManualEnd: () => Promise<AppStateDto>;
  dismissOverlay: () => Promise<AppStateDto>;
  setAutostart: (enabled: boolean) => Promise<AppStateDto>;
  togglePanel: () => Promise<void>;
  togglePill: () => Promise<AppStateDto>;
  quitApp: () => Promise<void>;
}

class MockClient implements BridgeClient {
  private scenario: MockScenario = "beforeEnd";
  private skin: SkinId = "default";
  private tick = 0;
  private manualEnd: string | null = null;
  private autostart = false;
  private pillVisible = true;
  private startReminderLeadMinutes = 60;
  private listeners = new Set<(state: AppStateDto) => void>();
  private timerId: number | null = null;

  setScenario(next: MockScenario) {
    this.scenario = next;
    this.tick = 0;
    this.emit();
  }

  getScenario(): MockScenario {
    return this.scenario;
  }

  private current(): AppStateDto {
    return buildMockState(
      this.scenario,
      this.skin,
      this.tick,
      this.manualEnd,
      this.autostart,
      this.pillVisible,
      this.startReminderLeadMinutes
    );
  }

  private emit() {
    const state = this.current();
    for (const listener of this.listeners) listener(state);
  }

  async getState() {
    return this.current();
  }

  async subscribe(onState: (state: AppStateDto) => void) {
    this.listeners.add(onState);
    if (this.timerId === null) {
      this.timerId = window.setInterval(() => {
        this.tick += 1;
        this.emit();
      }, 1000);
    }
    return () => {
      this.listeners.delete(onState);
      if (this.listeners.size === 0 && this.timerId !== null) {
        window.clearInterval(this.timerId);
        this.timerId = null;
      }
    };
  }

  async refreshAttendance() {
    this.emit();
    return this.current();
  }

  async discoverAccounts() {
    const state = this.current();
    return {
      ...state,
      discoveredAccounts: [
        {
          id: "corp:me",
          userId: "me",
          organization: "叮刻示例团队",
          name: "测试同学",
          label: "叮刻示例团队 · 测试同学",
        },
      ],
    };
  }

  async bindAccount() {
    this.scenario = "beforeEnd";
    this.emit();
    return this.current();
  }

  async hideAccounts() {
    return this.current();
  }

  async setSkin(skin: SkinId) {
    this.skin = skin;
    this.emit();
    return this.current();
  }

  async setStartReminderLeadMinutes(minutes: number) {
    this.startReminderLeadMinutes = Math.min(720, Math.max(0, Math.round(minutes)));
    this.emit();
    return this.current();
  }

  async confirmManualEnd(hhmm: string) {
    const normalized = normalizeManualTime(hhmm);
    if (normalized) {
      this.manualEnd = normalized;
      if (this.scenario === "needsEndConfirmation") {
        this.scenario = "overtime";
      }
      this.emit();
    }
    return { accepted: !!normalized, state: this.current() };
  }

  async clearManualEnd() {
    this.manualEnd = null;
    this.emit();
    return this.current();
  }

  async dismissOverlay() {
    this.emit();
    return this.current();
  }

  async setAutostart(enabled: boolean) {
    this.autostart = enabled;
    this.emit();
    return this.current();
  }

  async togglePanel() {}

  async togglePill() {
    this.pillVisible = !this.pillVisible;
    this.emit();
    return this.current();
  }

  async quitApp() {}
}

export const mockClient = new MockClient();

export const bridge: BridgeClient = isTauriRuntime
  ? {
      getState: () => invoke<AppStateDto>("get_state"),
      subscribe: async (onState) => {
        const unlisten = await listen<AppStateDto>("attendance://state", (event) => {
          onState(event.payload);
        });
        return unlisten;
      },
      refreshAttendance: (recheckBreaks = true) =>
        invoke<AppStateDto>("refresh_attendance", { recheckBreaks }),
      discoverAccounts: (signIn) =>
        invoke<AppStateDto>("discover_accounts", { signIn }),
      bindAccount: (accountId) =>
        invoke<AppStateDto>("bind_account", { accountId }),
      hideAccounts: () => invoke<AppStateDto>("hide_accounts"),
      setSkin: (skin) => invoke<AppStateDto>("set_skin", { skin }),
      setStartReminderLeadMinutes: (minutes) =>
        invoke<AppStateDto>("set_start_reminder_lead_minutes", { minutes }),
      confirmManualEnd: (hhmm) =>
        invoke<{ accepted: boolean; state: AppStateDto }>("confirm_manual_end", { hhmm }),
      clearManualEnd: () => invoke<AppStateDto>("clear_manual_end"),
      dismissOverlay: () => invoke<AppStateDto>("dismiss_overlay"),
      setAutostart: (enabled) => invoke<AppStateDto>("set_autostart", { enabled }),
      togglePanel: () => invoke<void>("toggle_panel"),
      togglePill: () => invoke<AppStateDto>("toggle_pill"),
      quitApp: () => invoke<void>("quit_app"),
    }
  : mockClient;

// Native previews are display-only and never replace the current AppStateDto.
export function previewOverlay(end: boolean) {
  return invoke<void>("preview_overlay", { end });
}

let statisticsPopup: Window | null = null;

export async function openStatistics() {
  if (isTauriRuntime) return invoke<void>("open_statistics");
  if (statisticsPopup && !statisticsPopup.closed) {
    statisticsPopup.focus();
    return;
  }
  const popup = window.open("statistics.html", "dingtick-statistics", "width=1120,height=780,resizable=yes");
  if (!popup) throw new Error("窗口被拦截");
  statisticsPopup = popup;
  popup.focus();
}
