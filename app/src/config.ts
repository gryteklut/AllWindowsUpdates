import type { AppConfig, UnifiedSettings } from "./types";

export const defaultSettings: UnifiedSettings = {
  appsSchedule: "Automatic",
  checkFrequency: "Daily",
  quietHours: "08:00-18:00",
  restartMode: "Tonight",
  deferUpdates: "Off",
  appEngine: "Auto",
  autoStart: true,
  includeStoreOffice: "On",
  driversFirmware: "Automatic",
  updateStore: true,
  updateOffice: true,
  updateDrivers: true,
};

export const defaultConfig: AppConfig = {
  schemaVersion: 1,
  engine: "wau",
  silenceWauToasts: true,
  branding: {
    appName: "UpdateDock",
    orgName: "",
    orgBadge: "",
    accentColor: "#0067C0",
  },
  schedule: {
    intervalHours: 4,
    runAtStartup: true,
    quietHours: { enabled: true, start: "08:00", end: "18:00" },
  },
  policy: {
    mode: "blocklist",
    allowlist: [],
    blocklist: ["Microsoft.WindowsStore", "Microsoft.DesktopAppInstaller"],
    autoUpdate: true,
    deferralMinutes: 60,
    maxDeferralCount: 3,
    hiddenDeferral: true,
    killRunningApps: false,
  },
  ui: { theme: "system" },
  settings: defaultSettings,
  wau: {
    scheduleLabel: "Automatic",
    notificationLevel: "None",
    toastsSilenced: true,
    excluded: [],
    included: [],
    listPath: null,
    updatesInterval: "Daily",
    updatesAtLogon: true,
  },
};
