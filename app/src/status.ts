import type {
  HistoryItem,
  OverallStatus,
  QueueItem,
  ScenarioId,
  ThemeMode,
  UnifiedSettings,
  UpdateState,
  WindowsUpdateState,
  DeviceUpdateState,
} from "./types";
import { t } from "./i18n";

export function publicAsset(path: string): string {
  const base = import.meta.env.BASE_URL || "/";
  return `${base}${path.replace(/^\//, "")}`;
}

export function visibleWaiting(waiting: UpdateState["waiting"]): UpdateState["waiting"] {
  return waiting.filter((item) => !item.hidden);
}

export function visibleHistory(history: HistoryItem[]): HistoryItem[] {
  return history.filter((item) => item.result === "updated");
}

export function visibleQueue(queue: QueueItem[]): QueueItem[] {
  return queue.filter((item) => item.status !== "failed" && item.status !== "waiting_for_close");
}

export function appsAreActive(state: Pick<UpdateState, "queue"> | null): boolean {
  if (!state) return false;
  return visibleQueue(state.queue).some(
    (item) =>
      item.status === "queued" ||
      item.status === "downloading" ||
      item.status === "installing" ||
      item.status === "completed",
  );
}

export function windowsAreActive(windows: WindowsUpdateState | null | undefined): boolean {
  if (!windows || windows.failed) return false;
  return windows.status === "updating" || windows.status === "checking";
}

export function visibleDeviceQueue(device: DeviceUpdateState | null | undefined): QueueItem[] {
  if (!device || device.failed) return [];
  return visibleQueue(device.queue ?? []).filter(
    (item) => item.status === "queued" || item.status === "downloading" || item.status === "installing",
  );
}

export function deviceAreActive(device: DeviceUpdateState | null | undefined): boolean {
  return visibleDeviceQueue(device).some(
    (item) => item.status === "downloading" || item.status === "installing" || item.status === "queued",
  );
}

export function isActiveWork(state: UpdateState | null): boolean {
  if (!state) return true;
  if (state.overallStatus === "checking" || state.overallStatus === "updating") return true;
  if (state.checkStatusText?.trim()) return true;
  return appsAreActive(state) || windowsAreActive(state.windows) || deviceAreActive(state.device);
}

export function userFacingStatus(state: UpdateState | null): OverallStatus {
  if (!state) return "checking";
  if (isActiveWork(state)) return "updating";
  return "up_to_date";
}

export function trayIconFor(status: OverallStatus): string {
  switch (status) {
    case "updating":
    case "checking":
      return publicAsset("tela/emblem-synchronizing.svg");
    default:
      return publicAsset("tela/emblem-default.svg");
  }
}

export function heroIconFor(status: OverallStatus): string {
  switch (status) {
    case "updating":
    case "checking":
      return publicAsset("tela/emblem-downloads.svg");
    default:
      return publicAsset("tela/emblem-default.svg");
  }
}

export function shortName(name: string): string {
  if (/microsoft\s*365/i.test(name) || /^microsoft office$/i.test(name)) return "Microsoft 365";
  if (/snipping tool/i.test(name)) return "Snipping Tool";
  const stripped = name.replace(/^Google /, "").replace(/^Mozilla /, "").replace(/^Microsoft /, "");
  if (stripped === "Visual Studio Code") return "VS Code";
  if (stripped === "VLC media player") return "VLC";
  return stripped;
}

export function windowsPhrase(windows: WindowsUpdateState | null | undefined): string {
  if (!windows || windows.failed) return t("upToDate");
  if (windows.status === "updating" || windows.status === "checking") return windows.title || t("windowsSecurity");
  if (windows.status === "restart_tonight") return t("restartTonight");
  if (windows.status === "deferred") return t("deferredOneDay");
  return t("upToDate");
}

export function checkedSourcesLine(
  state: UpdateState | null,
  settings?: UnifiedSettings | null,
): string {
  const resolved = settings ?? state?.settings;
  const parts = [t("apps")];
  if (resolved?.includeStoreOffice !== "Off") {
    parts.push(t("store"));
  }
  parts.push(t("windows"));
  const vendor = state?.device?.vendor;
  if (resolved?.driversFirmware !== "Off" && vendor && vendor !== "none") {
    parts.push(t("drivers"));
  }
  return `${t("noNewUpdates")} · ${parts.join(", ")}`;
}

export function liveCheckStatusText(state: UpdateState | null, fallback = t("checkingForUpdates")): string {
  const text = state?.checkStatusText?.trim();
  if (text) return text;
  if (state?.overallStatus === "updating") return t("updating");
  return fallback;
}

export function shouldDisplayCheckStatus(state: UpdateState | null): boolean {
  if (!state) return false;
  if (appsAreActive(state) || deviceAreActive(state.device) || windowsAreActive(state.windows)) return false;
  if (state.overallStatus === "checking" || state.overallStatus === "updating") return true;
  return Boolean(state.checkStatusText?.trim());
}

export function isResting(state: UpdateState | null): boolean {
  if (!state) return false;
  if (shouldDisplayCheckStatus(state)) return false;
  if (state.overallStatus === "checking" || state.overallStatus === "updating") return false;
  if (state.checkStatusText?.trim()) return false;
  if (appsAreActive(state) || windowsAreActive(state.windows) || deviceAreActive(state.device)) return false;
  const windows = state.windows;
  if (windows && !windows.failed && (windows.status === "restart_tonight" || windows.status === "deferred")) {
    return false;
  }
  return true;
}

export function containsBannedUiCopy(text: string): boolean {
  return (
    /\bKB\d{6,}\b/i.test(text) ||
    /\bthis week\b/i.test(text) ||
    /\bManaged by IT\b/i.test(text) ||
    /\bWAU\b/.test(text) ||
    /\bC2R\b/.test(text) ||
    /\bUWP\b/.test(text) ||
    /\b\d+\.\d+\.\d+/.test(text)
  );
}

export const SCENARIO_IDS: ScenarioId[] = [
  "both-updating",
  "all-updating",
  "apps-restart",
  "deferred",
  "silent-failure",
  "uptodate",
];

export function resolveTheme(mode: ThemeMode): "dark" | "light" {
  if (mode === "dark" || mode === "light") return mode;
  return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

export function defaultedSettings(settings?: UnifiedSettings): UnifiedSettings {
  return {
    appsSchedule: settings?.appsSchedule ?? "Automatic",
    checkFrequency: settings?.checkFrequency ?? "Daily",
    quietHours: settings?.quietHours ?? "08:00-18:00",
    restartMode: settings?.restartMode ?? "Tonight",
    deferUpdates: settings?.deferUpdates ?? "Off",
    appEngine: settings?.appEngine ?? "Auto",
    autoStart: settings?.autoStart ?? true,
    includeStoreOffice: settings?.includeStoreOffice ?? "On",
    driversFirmware: settings?.driversFirmware ?? "Automatic",
    updateStore: settings?.updateStore ?? settings?.includeStoreOffice !== "Off",
    updateOffice: settings?.updateOffice ?? settings?.includeStoreOffice !== "Off",
    updateDrivers: settings?.updateDrivers ?? settings?.driversFirmware !== "Off",
  };
}
