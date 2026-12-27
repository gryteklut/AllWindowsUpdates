export type OverallStatus = "up_to_date" | "checking" | "updating" | "waiting" | "error";
export type QueueStatus =
  | "queued"
  | "downloading"
  | "installing"
  | "completed"
  | "failed"
  | "waiting_for_close";
export type HistoryResult = "updated" | "failed" | "skipped" | "deferred";
export type ThemeMode = "system" | "dark" | "light";
export type ScenarioId =
  | "both-updating"
  | "all-updating"
  | "apps-restart"
  | "deferred"
  | "silent-failure"
  | "uptodate";
export type AppsSchedule = "Automatic" | "Daily" | "Manual";
export type CheckFrequency = "Daily" | "Weekly" | "Manual";
export type QuietHours = "08:00-18:00" | "07:00-22:00" | "AlwaysAsk";
export type RestartMode = "Tonight" | "AskMe" | "Automatic";
export type DeferUpdates = "Off" | "1day";
export type AppEnginePref = "Auto" | "WAU" | "Standalone";
export type WindowsStatus = "up_to_date" | "updating" | "restart_tonight" | "deferred" | "checking";
export type IncludeStoreOffice = "On" | "Off";
export type DriversFirmware = "Automatic" | "Off";

export interface Branding {
  appName: string;
  orgName: string;
  orgBadge: string;
  accentColor: string;
}

export interface Policy {
  mode: "allowlist" | "blocklist";
  allowlist: string[];
  blocklist: string[];
  autoUpdate: boolean;
  deferralMinutes: number;
  maxDeferralCount: number;
  hiddenDeferral?: boolean;
  killRunningApps: boolean;
}

export interface Schedule {
  intervalHours: number;
  runAtStartup: boolean;
  quietHours: { enabled: boolean; start: string; end: string };
}

export type EngineId = "wau" | "standalone";

export interface WauConfig {
  scheduleLabel: string;
  notificationLevel: string;
  toastsSilenced: boolean;
  excluded: string[];
  included?: string[];
  listPath?: string | null;
  updatesInterval?: string;
  updatesAtLogon?: boolean;
}

export interface UnifiedSettings {
  appsSchedule: AppsSchedule;
  checkFrequency: CheckFrequency;
  quietHours: QuietHours;
  restartMode: RestartMode;
  deferUpdates: DeferUpdates;
  appEngine: AppEnginePref;
  autoStart: boolean;
  includeStoreOffice: IncludeStoreOffice;
  driversFirmware: DriversFirmware;
  updateStore?: boolean;
  updateOffice?: boolean;
  updateDrivers?: boolean;
}

export interface AppConfig {
  schemaVersion: number;
  branding: Branding;
  schedule: Schedule;
  policy: Policy;
  ui?: { theme?: ThemeMode };
  managedBy?: string;
  engine?: EngineId;
  silenceWauToasts?: boolean;
  centralConfigUrl?: string | null;
  wau?: WauConfig;
  settings?: UnifiedSettings;
}

export interface QueueItem {
  packageId: string;
  name: string;
  currentVersion: string;
  availableVersion: string;
  status: QueueStatus;
  progress: number;
  phase: string;
  bytesPerSecond: number | null;
  logFile: string | null;
  source?: "winget" | "store" | "office" | "device";
}

export interface WaitingItem {
  packageId: string;
  name: string;
  currentVersion: string;
  availableVersion: string;
  processNames: string[];
  deferUntil: string | null;
  deferCount: number;
  updateWhenClosed: boolean;
  hidden?: boolean;
}

export interface HistoryItem {
  id: string;
  packageId: string;
  name: string;
  fromVersion: string;
  toVersion: string;
  result: HistoryResult;
  startedAt: string;
  finishedAt: string;
  exitCode: number;
  logFile: string | null;
  message: string | null;
}

export interface DeviceUpdateState {
  vendor: string;
  status: "idle" | "updating" | "checking";
  queue: QueueItem[];
  lastCheckAt: string | null;
  failed: boolean;
  failureLog: string | null;
}

export interface WindowsUpdateState {
  status: WindowsStatus;
  title: string;
  progress: number;
  phase: string;
  restartPending: boolean;
  deferredUntil: string | null;
  lastCheckAt: string | null;
  failed: boolean;
  failureLog: string | null;
}

export interface UpdateState {
  schemaVersion: number;
  generatedAt: string;
  machine?: string;
  engine?: EngineId;
  overallStatus: OverallStatus;
  checkPhase?: "starting" | "apps" | "store" | "office" | "windows" | "drivers" | null;
  checkStatusText?: string | null;
  lastCheckAt: string | null;
  lastSuccessAt: string | null;
  wingetPath: string | null;
  policySnapshot?: Record<string, unknown>;
  queue: QueueItem[];
  waiting: WaitingItem[];
  history: HistoryItem[];
  summary: {
    pending: number;
    updating: number;
    waiting: number;
    updated: number;
    failed: number;
  };
  windows: WindowsUpdateState;
  device: DeviceUpdateState;
  settings: UnifiedSettings;
}

export interface UserAction {
  type:
    | "defer"
    | "update_when_closed"
    | "check_now"
    | "pause"
    | "resume_windows"
    | "restart_now"
    | "save_settings";
  packageId?: string;
  settings?: UnifiedSettings;
}
