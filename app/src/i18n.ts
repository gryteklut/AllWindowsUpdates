export const copy = {
  upToDate: "Up to date",
  apps: "Apps",
  windows: "Windows",
  device: "Device",
  settings: "Settings",
  schedule: "Schedule",
  automatic: "Automatic",
  daily: "Daily",
  weekly: "Weekly",
  manual: "Manual",
  checkFrequency: "Check frequency",
  quietHours: "Quiet hours",
  quietDay: "08:00–18:00",
  quietLong: "07:00–22:00",
  alwaysAsk: "Always ask",
  restarts: "Restarts",
  tonight: "Tonight",
  askMe: "Ask me",
  deferUpdates: "Defer updates",
  off: "Off",
  oneDay: "1 day",
  restartTonight: "Restart tonight",
  deferredOneDay: "Deferred 1 day",
  resume: "Resume",
  restartNow: "Restart now",
  windowsSecurity: "Windows security",
  checkNow: "Check now",
  checking: "Checking…",
  checkingForUpdates: "Checking for updates…",
  checkingApps: "Checking apps…",
  checkingStore: "Checking Store…",
  checkingOffice: "Checking Office…",
  checkingWindows: "Checking Windows updates…",
  checkingDrivers: "Checking drivers…",
  updating: "Updating…",
  updatingApps: "Updating apps…",
  noNewUpdates: "No new updates",
  store: "Store",
  office: "Office",
  drivers: "Drivers",
  percent: "{n}%",
  installing: "Installing",
  demoBar: "Preview",
  demoBoth: "Both updating",
  demoAll: "All updating",
  demoRestart: "Apps + Restart tonight",
  demoDeferred: "Deferred 1 day",
  demoSilent: "Silent failure",
  demoClean: "Up to date",
  themeLight: "Light",
  themeDark: "Dark",
  back: "Back",
  includeStoreOffice: "Include Store & Office",
  driversFirmware: "Drivers & firmware",
  on: "On",
} as const;

export type MessageKey = keyof typeof copy;

export function t(key: MessageKey, vars?: Record<string, string | number>): string {
  let text: string = copy[key];
  if (vars) {
    for (const [k, v] of Object.entries(vars)) {
      text = text.replaceAll(`{${k}}`, String(v));
    }
  }
  return text;
}
