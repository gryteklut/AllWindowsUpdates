import { defaultConfig, defaultSettings } from "../config";
import { logFor } from "../logs";
import type {
  HistoryItem,
  QueueItem,
  ScenarioId,
  UnifiedSettings,
  UpdateState,
  UserAction,
  WaitingItem,
  WindowsUpdateState,
  DeviceUpdateState,
} from "../types";

function iso(offsetMs = 0): string {
  return new Date(Date.now() + offsetMs).toISOString();
}

function todayAt(hour: number, minute: number): string {
  const d = new Date();
  d.setHours(hour, minute, 0, 0);
  return d.toISOString();
}

function summarize(state: UpdateState): UpdateState["summary"] {
  return {
    pending: state.queue.filter((q) => q.status === "queued").length,
    updating: state.queue.filter((q) => q.status === "downloading" || q.status === "installing" || q.status === "completed").length,
    waiting: state.waiting.filter((item) => !item.hidden).length,
    updated: state.history.filter((h) => h.result === "updated").length,
    failed: state.history.filter((h) => h.result === "failed").length,
  };
}

function withDerived(state: UpdateState): UpdateState {
  return { ...state, generatedAt: iso(), summary: summarize(state) };
}

function todayHistory(): HistoryItem[] {
  return [
    {
      id: "h-7zip",
      packageId: "7zip.7zip",
      name: "7-Zip",
      fromVersion: "24.08",
      toVersion: "24.09",
      result: "updated",
      startedAt: todayAt(9, 1),
      finishedAt: todayAt(9, 2),
      exitCode: 0,
      logFile: "7zip.7zip.log",
      message: "Successfully installed",
    },
    {
      id: "h-npp",
      packageId: "Notepad++.Notepad++",
      name: "Notepad++",
      fromVersion: "8.7.1",
      toVersion: "8.7.5",
      result: "updated",
      startedAt: todayAt(9, 3),
      finishedAt: todayAt(9, 4),
      exitCode: 0,
      logFile: "Notepad++.Notepad++.log",
      message: "Successfully installed",
    },
  ];
}

function failedHistory(): HistoryItem[] {
  return [
    {
      id: "h-vlc-fail",
      packageId: "VideoLAN.VLC",
      name: "VLC media player",
      fromVersion: "3.0.21",
      toVersion: "3.0.22",
      result: "failed",
      startedAt: todayAt(8, 12),
      finishedAt: todayAt(8, 13),
      exitCode: 1603,
      logFile: "VideoLAN.VLC.log",
      message: "Installer failed with exit code: 1603",
    },
  ];
}

function chromeWaiting(): WaitingItem {
  return {
    packageId: "Google.Chrome",
    name: "Google Chrome",
    currentVersion: "131.0.6778.86",
    availableVersion: "132.0.6834.84",
    processNames: ["chrome"],
    deferUntil: iso(60 * 60 * 1000),
    deferCount: 0,
    updateWhenClosed: false,
    hidden: true,
  };
}

function firefoxDownloading(progress = 62): QueueItem {
  return {
    packageId: "Mozilla.Firefox",
    name: "Mozilla Firefox",
    currentVersion: "133.0",
    availableVersion: "134.0",
    status: "downloading",
    progress,
    phase: "downloading",
    bytesPerSecond: 4_823_449,
    logFile: "Mozilla.Firefox.log",
  };
}

function microsoft365Queued(): QueueItem {
  return {
    packageId: "Office.Microsoft365",
    name: "Microsoft 365",
    currentVersion: "",
    availableVersion: "",
    status: "queued",
    progress: 0,
    phase: "queued",
    bytesPerSecond: null,
    logFile: "store-office.log",
    source: "office",
  };
}

function microsoft365Downloading(progress = 28): QueueItem {
  return {
    ...microsoft365Queued(),
    status: "downloading",
    progress,
    phase: "downloading",
  };
}

function dockFirmware(progress = 40): QueueItem {
  return {
    packageId: "device.dock-firmware",
    name: "Dock firmware",
    currentVersion: "",
    availableVersion: "",
    status: "downloading",
    progress,
    phase: "downloading",
    bytesPerSecond: null,
    logFile: "device-update.log",
    source: "device",
  };
}

function deviceIdle(): DeviceUpdateState {
  return {
    vendor: "dell",
    status: "idle",
    queue: [],
    lastCheckAt: iso(-90_000),
    failed: false,
    failureLog: null,
  };
}

function deviceUpdating(progress = 40): DeviceUpdateState {
  return {
    vendor: "dell",
    status: "updating",
    queue: [dockFirmware(progress)],
    lastCheckAt: iso(-20_000),
    failed: false,
    failureLog: null,
  };
}

function deviceSilentFailure(): DeviceUpdateState {
  return {
    vendor: "dell",
    status: "idle",
    queue: [
      {
        packageId: "device.wifi-driver",
        name: "Wi-Fi driver",
        currentVersion: "",
        availableVersion: "",
        status: "failed",
        progress: 100,
        phase: "failed",
        bytesPerSecond: null,
        logFile: "device-update.log",
        source: "device",
      },
    ],
    lastCheckAt: iso(-40_000),
    failed: true,
    failureLog: "Dell Command Update returned 5",
  };
}

function vscodeQueued(): QueueItem {
  return {
    packageId: "Microsoft.VisualStudioCode",
    name: "Visual Studio Code",
    currentVersion: "1.96.2",
    availableVersion: "1.96.4",
    status: "queued",
    progress: 0,
    phase: "queued",
    bytesPerSecond: null,
    logFile: null,
  };
}

function windowsIdle(): WindowsUpdateState {
  return {
    status: "up_to_date",
    title: "Windows",
    progress: 0,
    phase: "idle",
    restartPending: false,
    deferredUntil: null,
    lastCheckAt: iso(-90_000),
    failed: false,
    failureLog: null,
  };
}

function windowsUpdating(progress = 48): WindowsUpdateState {
  return {
    status: "updating",
    title: "Windows security",
    progress,
    phase: progress >= 100 ? "installing" : "downloading",
    restartPending: false,
    deferredUntil: null,
    lastCheckAt: iso(-30_000),
    failed: false,
    failureLog: null,
  };
}

function windowsRestartTonight(): WindowsUpdateState {
  return {
    status: "restart_tonight",
    title: "Windows",
    progress: 100,
    phase: "restart",
    restartPending: true,
    deferredUntil: null,
    lastCheckAt: iso(-120_000),
    failed: false,
    failureLog: null,
  };
}

function windowsDeferred(): WindowsUpdateState {
  return {
    status: "deferred",
    title: "Windows",
    progress: 0,
    phase: "deferred",
    restartPending: false,
    deferredUntil: iso(24 * 60 * 60 * 1000),
    lastCheckAt: iso(-60_000),
    failed: false,
    failureLog: null,
  };
}

function windowsSilentFailure(): WindowsUpdateState {
  return {
    status: "up_to_date",
    title: "Windows",
    progress: 0,
    phase: "idle",
    restartPending: false,
    deferredUntil: null,
    lastCheckAt: iso(-40_000),
    failed: true,
    failureLog: "Windows Update agent returned 0x80240034",
  };
}

export function scenarioState(id: ScenarioId, settings: UnifiedSettings = defaultSettings): UpdateState {
  const base: UpdateState = {
    schemaVersion: 2,
    generatedAt: iso(),
    machine: "CONTOSO-LT-014",
    overallStatus: "up_to_date",
    lastCheckAt: iso(-90_000),
    lastSuccessAt: todayAt(9, 4),
    wingetPath:
      "C:\\Program Files\\WindowsApps\\Microsoft.DesktopAppInstaller_1.9.25200.0_x64__8wekyb3d8bbwe\\winget.exe",
    engine: defaultConfig.engine ?? "wau",
    queue: [],
    waiting: [],
    history: todayHistory(),
    summary: { pending: 0, updating: 0, waiting: 0, updated: 0, failed: 0 },
    windows: windowsIdle(),
    device: deviceIdle(),
    settings,
  };

  if (id === "both-updating") {
    base.queue = [firefoxDownloading(62), vscodeQueued()];
    base.waiting = [chromeWaiting()];
    base.windows = windowsUpdating(48);
    base.overallStatus = "updating";
  } else if (id === "all-updating") {
    base.queue = [firefoxDownloading(62), microsoft365Downloading(28)];
    base.windows = windowsUpdating(48);
    base.device = deviceUpdating(40);
    base.overallStatus = "updating";
  } else if (id === "apps-restart") {
    base.queue = [];
    base.windows = windowsRestartTonight();
    base.overallStatus = "up_to_date";
  } else if (id === "deferred") {
    base.queue = [];
    base.windows = windowsDeferred();
    base.settings = { ...settings, deferUpdates: "1day" };
    base.overallStatus = "up_to_date";
  } else if (id === "silent-failure") {
    base.queue = [
      {
        packageId: "VideoLAN.VLC",
        name: "VLC media player",
        currentVersion: "3.0.21",
        availableVersion: "3.0.22",
        status: "failed",
        progress: 100,
        phase: "failed",
        bytesPerSecond: null,
        logFile: "VideoLAN.VLC.log",
      },
    ];
    base.history = [...failedHistory(), ...todayHistory()];
    base.windows = windowsSilentFailure();
    base.device = deviceSilentFailure();
    base.overallStatus = "error";
  }

  return withDerived(base);
}

export class MockUnifiedEngine {
  state: UpdateState;
  logs = new Map<string, string>();
  private timer: number | null = null;
  private finishTimer: number | null = null;
  private installTicks = 0;
  private listeners = new Set<(state: UpdateState) => void>();

  constructor(initial: ScenarioId = "both-updating") {
    this.state = scenarioState(initial);
    this.seedLogs();
  }

  subscribe(fn: (state: UpdateState) => void): () => void {
    this.listeners.add(fn);
    fn(this.state);
    return () => this.listeners.delete(fn);
  }

  getLog(packageId: string): string {
    return this.logs.get(packageId) ?? logFor(packageId);
  }

  applyScenario(id: ScenarioId) {
    this.stop();
    this.state = scenarioState(id, this.state.settings);
    this.seedLogs();
    this.emit();
    if (id === "both-updating" || id === "all-updating") this.startLiveProgress();
  }

  startLiveProgress() {
    this.stop();
    this.timer = window.setInterval(() => this.tick(), 280);
  }

  stop() {
    if (this.timer != null) {
      window.clearInterval(this.timer);
      this.timer = null;
    }
    if (this.finishTimer != null) {
      window.clearTimeout(this.finishTimer);
      this.finishTimer = null;
    }
    this.installTicks = 0;
  }

  runUpdate() {
    const all = this.state.device?.status === "updating" || this.state.queue.some((item) => item.source === "office");
    this.applyScenario(all ? "all-updating" : "both-updating");
    this.state = withDerived({
      ...this.state,
      queue: all ? [firefoxDownloading(8), microsoft365Downloading(8)] : [firefoxDownloading(8), vscodeQueued()],
      waiting: all ? [] : [chromeWaiting()],
      windows: windowsUpdating(6),
      device: all ? deviceUpdating(12) : deviceIdle(),
      overallStatus: "updating",
    });
    this.emit();
    this.startLiveProgress();
  }

  dispatch(action: UserAction) {
    if (action.type === "check_now") {
      const idle =
        this.state.overallStatus === "up_to_date" &&
        this.state.queue.length === 0 &&
        (this.state.windows.status === "up_to_date" || this.state.windows.status === "deferred") &&
        (this.state.device?.status ?? "idle") === "idle";
      const phases: Array<{ phase: NonNullable<UpdateState["checkPhase"]>; text: string }> = [
        { phase: "starting", text: "Checking for updates…" },
        { phase: "apps", text: "Checking apps…" },
      ];
      if (this.state.settings.includeStoreOffice !== "Off") {
        if (this.state.settings.updateStore !== false) phases.push({ phase: "store", text: "Checking Store…" });
        if (this.state.settings.updateOffice !== false) phases.push({ phase: "office", text: "Checking Office…" });
      }
      phases.push({ phase: "windows", text: "Checking Windows updates…" });
      if (this.state.settings.driversFirmware !== "Off" && this.state.device?.vendor && this.state.device.vendor !== "none") {
        phases.push({ phase: "drivers", text: "Checking drivers…" });
      }
      const paint = (index: number) => {
        const step = phases[index];
        this.state = withDerived({
          ...this.state,
          overallStatus: "checking",
          checkPhase: step.phase,
          checkStatusText: step.text,
          lastCheckAt: iso(),
        });
        this.emit();
      };
      paint(0);
      phases.forEach((_, index) => {
        if (index === 0) return;
        window.setTimeout(() => paint(index), index * 220);
      });
      window.setTimeout(() => {
        if (idle && this.state.windows.status !== "deferred") {
          this.state = withDerived({
            ...this.state,
            overallStatus: "up_to_date",
            checkPhase: null,
            checkStatusText: null,
            lastCheckAt: iso(),
          });
          this.emit();
          return;
        }
        if (this.state.windows.status === "deferred") {
          this.state = withDerived({
            ...this.state,
            queue: [firefoxDownloading(8), vscodeQueued()],
            waiting: [chromeWaiting()],
            overallStatus: "updating",
            checkPhase: null,
            checkStatusText: null,
            lastCheckAt: iso(),
          });
          this.emit();
          this.startLiveProgress();
          return;
        }
        this.runUpdate();
      }, Math.max(700, phases.length * 220 + 180));
      return;
    }
    if (action.type === "save_settings" && action.settings) {
      const include = action.settings.includeStoreOffice ?? "On";
      const drivers = action.settings.driversFirmware ?? "Automatic";
      const settings = {
        ...action.settings,
        includeStoreOffice: include,
        driversFirmware: drivers,
        updateStore: include === "On",
        updateOffice: include === "On",
        updateDrivers: drivers === "Automatic",
      };
      this.state = withDerived({ ...this.state, settings });
      const windowsBusy =
        this.state.windows.status === "updating" || this.state.windows.status === "restart_tonight";
      if (action.settings.deferUpdates === "1day" && !windowsBusy) {
        this.state = withDerived({
          ...this.state,
          windows: windowsDeferred(),
        });
      }
      if (action.settings.deferUpdates === "Off" && this.state.windows.status === "deferred") {
        this.state = withDerived({ ...this.state, windows: windowsIdle() });
      }
      this.emit();
      return;
    }
    if (action.type === "resume_windows") {
      this.state = withDerived({
        ...this.state,
        windows: windowsUpdating(12),
        overallStatus: "updating",
        settings: { ...this.state.settings, deferUpdates: "Off" },
      });
      this.emit();
      this.startLiveProgress();
      return;
    }
    if (action.type === "restart_now") {
      this.state = withDerived({
        ...this.state,
        windows: windowsIdle(),
        overallStatus: "up_to_date",
      });
      this.emit();
    }
  }

  private tick() {
    const queue = this.state.queue.map((item) => ({ ...item }));
    let windows = { ...this.state.windows };
    let device = {
      ...this.state.device,
      queue: (this.state.device?.queue ?? []).map((item) => ({ ...item })),
    };
    if (windows.status === "updating" && !windows.failed) {
      windows.progress = Math.min(100, windows.progress + 2 + Math.random() * 3);
      if (windows.progress >= 100) {
        windows = windowsRestartTonight();
      } else {
        windows.phase = windows.progress > 70 ? "installing" : "downloading";
      }
    }
    if (device.status === "updating" && !device.failed && device.queue[0]) {
      const item = device.queue[0];
      item.progress = Math.min(100, item.progress + 2 + Math.random() * 3);
      item.status = item.progress > 70 ? "installing" : "downloading";
      item.phase = item.status;
      if (item.progress >= 100) {
        device = deviceIdle();
      }
    }

    for (const item of queue) {
      if (item.status !== "downloading") continue;
      const currentBusy = queue.find((q) => q.status === "downloading" || q.status === "installing");
      if (item === currentBusy) continue;
      item.progress = Math.min(96, item.progress + 2 + Math.random() * 3);
    }

    const current = queue.find((q) => q.status === "downloading" || q.status === "installing");
    if (!current) {
      if (queue.some((q) => q.status === "completed") || this.finishTimer != null) {
        this.state = withDerived({ ...this.state, windows, device });
        this.emit();
        return;
      }
      const next = queue.find((q) => q.status === "queued");
      if (next) {
        next.status = "downloading";
        next.phase = "downloading";
        next.progress = 4;
        this.installTicks = 0;
        this.state = withDerived({ ...this.state, queue, windows, device, overallStatus: "updating" });
        this.emit();
        return;
      }
      if (windows.status === "updating" || device.status === "updating") {
        this.state = withDerived({
          ...this.state,
          queue: [],
          windows,
          device,
          overallStatus: "updating",
        });
        this.emit();
        return;
      }
      this.stop();
      this.state = withDerived({
        ...this.state,
        queue: [],
        windows,
        device: deviceIdle(),
        overallStatus: "up_to_date",
        lastSuccessAt: iso(),
      });
      this.emit();
      return;
    }

    if (current.status === "downloading") {
      current.progress = Math.min(100, current.progress + 3 + Math.random() * 4);
      if (current.progress >= 100) {
        current.status = "installing";
        current.phase = "installing";
        current.progress = 100;
        current.bytesPerSecond = null;
        this.installTicks = 0;
      }
    } else if (current.status === "installing") {
      current.progress = 100;
      this.installTicks += 1;
      if (this.installTicks < 5) {
        this.state = withDerived({ ...this.state, queue, windows, device, overallStatus: "updating" });
        this.emit();
        return;
      }
      current.status = "completed";
      current.phase = "completed";
      this.state = withDerived({ ...this.state, queue, windows, device, overallStatus: "updating" });
      this.emit();
      const packageId = current.packageId;
      this.finishTimer = window.setTimeout(() => this.settleCompleted(packageId), 780);
      return;
    }

    this.state = withDerived({ ...this.state, queue, windows, device, overallStatus: "updating" });
    this.emit();
  }

  private settleCompleted(packageId: string) {
    this.finishTimer = null;
    const current = this.state.queue.find((item) => item.packageId === packageId);
    if (!current) return;
    const finished: HistoryItem = {
      id: `h-${current.packageId}-${Date.now()}`,
      packageId: current.packageId,
      name: current.name,
      fromVersion: current.currentVersion,
      toVersion: current.availableVersion,
      result: "updated",
      startedAt: iso(-20_000),
      finishedAt: iso(),
      exitCode: 0,
      logFile: `${current.packageId}.log`,
      message: "Successfully installed",
    };
    this.logs.set(current.packageId, logFor(current.packageId));
    const rest = this.state.queue.filter((item) => item.packageId !== packageId);
    this.installTicks = 0;
    if (rest.length === 0) {
      const windowsBusy = this.state.windows.status === "updating";
      const deviceBusy = this.state.device?.status === "updating";
      if (!windowsBusy && !deviceBusy) this.stop();
      this.state = withDerived({
        ...this.state,
        queue: [],
        history: [finished, ...this.state.history],
        overallStatus: windowsBusy || deviceBusy ? "updating" : "up_to_date",
        lastSuccessAt: iso(),
      });
      this.emit();
      if (windowsBusy || deviceBusy) this.startLiveProgress();
      return;
    }
    this.state = withDerived({
      ...this.state,
      queue: rest,
      history: [finished, ...this.state.history],
      lastSuccessAt: iso(),
    });
    this.emit();
    this.startLiveProgress();
  }

  private seedLogs() {
    for (const item of [...this.state.history, ...this.state.queue]) {
      this.logs.set(item.packageId, logFor(item.packageId));
    }
    if (this.state.windows.failureLog) {
      this.logs.set("windows", this.state.windows.failureLog);
    }
  }

  private emit() {
    for (const fn of this.listeners) fn(this.state);
  }
}

export function isTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}
