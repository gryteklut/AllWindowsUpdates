import { useEffect, useMemo, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import {
  hideNativeFlyout,
  listenNativeFlyout,
  listenNativeState,
  loadNativeConfig,
  loadNativeState,
  resizeNativeFlyout,
  sendNativeAction,
} from "./bridge";
import { defaultConfig, defaultSettings } from "./config";
import { t } from "./i18n";
import { isTauriRuntime, MockUnifiedEngine } from "./mock/engine";
import { prefersReducedMotion, useDrawer } from "./motion";
import {
  defaultedSettings,
  heroIconFor,
  isResting,
  resolveTheme,
  shortName,
  todayLabel,
  trayIconFor,
  updatedTodayCount,
  updatedTodayItems,
  userFacingStatus,
  visibleQueue,
  windowsPhrase,
} from "./status";
import type {
  AppConfig,
  AppsSchedule,
  CheckFrequency,
  DeferUpdates,
  QueueItem,
  QuietHours,
  RestartMode,
  ScenarioId,
  ThemeMode,
  UnifiedSettings,
  UpdateState,
} from "./types";

function readQuery(): {
  scenario: ScenarioId | null;
  theme: ThemeMode | null;
  freeze: boolean;
  flyout: boolean | null;
  expand: boolean;
  settings: boolean;
} {
  const q = new URLSearchParams(window.location.search);
  const flyoutRaw = q.get("flyout");
  return {
    scenario: q.get("scenario") as ScenarioId | null,
    theme: q.get("theme") as ThemeMode | null,
    freeze: q.get("freeze") === "1",
    flyout: flyoutRaw == null ? null : flyoutRaw !== "0",
    expand: q.get("expand") === "1",
    settings: q.get("settings") === "1",
  };
}

function taskbarClock(): string {
  return new Date().toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
}

function RefreshIcon() {
  return (
    <svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true">
      <path d="M13.2 8A5.2 5.2 0 1 1 11.4 4" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" />
      <path d="M11.2 2.4v2.8H14" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
  );
}

function GearIcon() {
  return (
    <svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true">
      <path
        d="M6.4 1.8h3.2l.3 1.5 1.4.6 1.3-.8 1.6 1.6-.8 1.3.6 1.4 1.5.3v3.2l-1.5.3-.6 1.4.8 1.3-1.6 1.6-1.3-.8-1.4.6-.3 1.5H6.4l-.3-1.5-1.4-.6-1.3.8L1.8 12.7l.8-1.3-.6-1.4L.5 9.7V6.5l1.5-.3.6-1.4-.8-1.3L3.4 1.9l1.3.8 1.4-.6.3-1.5Z"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.2"
        strokeLinejoin="round"
      />
      <circle cx="8" cy="8" r="2.1" fill="none" stroke="currentColor" strokeWidth="1.2" />
    </svg>
  );
}

function CheckDraw() {
  return (
    <svg className="check-draw" width="14" height="14" viewBox="0 0 16 16" aria-hidden="true">
      <path d="M3.2 8.2 6.4 11.3 12.8 4.6" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
  );
}

export default function App() {
  const query = useMemo(() => readQuery(), []);
  const native = isTauriRuntime();
  const engineRef = useRef<MockUnifiedEngine | null>(null);
  const flyoutRef = useRef<HTMLElement | null>(null);

  const [config, setConfig] = useState<AppConfig>(defaultConfig);
  const [state, setState] = useState<UpdateState | null>(null);
  const [themeMode, setThemeMode] = useState<ThemeMode>(query.theme ?? (native ? "system" : "dark"));
  const [flyoutOpen, setFlyoutOpen] = useState(native ? false : (query.flyout ?? true));
  const closeTimerRef = useRef<number | null>(null);
  const [todayOpen, setTodayOpen] = useState(query.expand);
  const [settingsOpen, setSettingsOpen] = useState(query.settings);
  const todayDrawer = useDrawer(todayOpen, query.freeze);
  const settingsDrawer = useDrawer(settingsOpen, query.freeze);
  const [clock, setClock] = useState(taskbarClock);
  const [refreshSpin, setRefreshSpin] = useState(false);
  const [draft, setDraft] = useState<UnifiedSettings>(defaultSettings);

  useEffect(() => {
    document.documentElement.lang = "en";
    document.title = "UpdateDock";
    document.documentElement.classList.toggle("native-flyout", native);
  }, [native]);

  useEffect(() => {
    const apply = () => {
      document.documentElement.classList.toggle("dark", resolveTheme(themeMode) === "dark");
    };
    apply();
    if (themeMode !== "system") return;
    const media = window.matchMedia("(prefers-color-scheme: dark)");
    media.addEventListener("change", apply);
    return () => media.removeEventListener("change", apply);
  }, [themeMode]);

  useEffect(() => {
    const id = window.setInterval(() => setClock(taskbarClock()), 30_000);
    return () => window.clearInterval(id);
  }, []);

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      if (settingsOpen) {
        setSettingsOpen(false);
        return;
      }
      if (todayOpen) {
        setTodayOpen(false);
        return;
      }
      closeFlyout();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [settingsOpen, todayOpen, native]);

  useEffect(() => {
    let unsub = () => undefined as void;
    let stopListen = () => undefined as void;

    async function boot() {
      if (native) {
        const cfg = await loadNativeConfig();
        setConfig(cfg);
        setDraft(defaultedSettings(cfg.settings));
        const current = await loadNativeState();
        if (current) {
          setState(current);
          setDraft(defaultedSettings(current.settings ?? cfg.settings));
        }
        stopListen = await listenNativeState((next) => {
          setState(next);
          setDraft(defaultedSettings(next.settings));
        });
        return;
      }
      const engine = new MockUnifiedEngine(query.scenario ?? "both-updating");
      engineRef.current = engine;
      unsub = engine.subscribe((next) => {
        setState(next);
        setDraft(defaultedSettings(next.settings));
      });
      if ((query.scenario ?? "both-updating") === "both-updating" && !query.freeze) engine.startLiveProgress();
    }

    void boot();
    return () => {
      unsub();
      stopListen();
      engineRef.current?.stop();
    };
  }, [native, query.freeze, query.scenario]);

  useEffect(() => {
    if (!native || !flyoutRef.current) return;
    const node = flyoutRef.current;
    const sync = () => {
      const height = Math.ceil(node.getBoundingClientRect().height);
      void resizeNativeFlyout(height);
    };
    sync();
    const observer = new ResizeObserver(sync);
    observer.observe(node);
    return () => observer.disconnect();
  }, [native, state, todayOpen, settingsOpen]);

  useEffect(() => {
    if (!flyoutOpen || !flyoutRef.current) return;
    flyoutRef.current.focus({ preventScroll: true });
  }, [flyoutOpen]);

  useEffect(() => {
    if (!native) return;
    let stop = () => undefined as void;
    void listenNativeFlyout(
      () => openFlyout(),
      () => closeFlyout(),
    ).then((unsub) => {
      stop = unsub;
    });
    return () => stop();
  }, [native]);

  const shownQueue = visibleQueue(state?.queue ?? []);
  const status = userFacingStatus(state);
  const todayCount = updatedTodayCount(state);
  const todayItems = updatedTodayItems(state);
  const resting = isResting(state) && !settingsDrawer.present;
  const split = !isResting(state) && !settingsOpen;
  const appliedTheme = resolveTheme(themeMode);
  const restartPending = Boolean(state?.windows.restartPending && !state.windows.failed);

  async function act(action: Parameters<typeof sendNativeAction>[0]) {
    if (native) await sendNativeAction(action);
    else engineRef.current?.dispatch(action);
  }

  function applyScenario(id: ScenarioId) {
    engineRef.current?.applyScenario(id);
    openFlyout();
    setTodayOpen(false);
    setSettingsOpen(false);
  }

  function openFlyout() {
    if (closeTimerRef.current != null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
    setFlyoutOpen(true);
  }

  function closeFlyout() {
    if (closeTimerRef.current != null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
    setFlyoutOpen(false);
    setSettingsOpen(false);
    if (!native) return;
    if (prefersReducedMotion() || query.freeze) {
      void hideNativeFlyout();
      return;
    }
    closeTimerRef.current = window.setTimeout(() => {
      closeTimerRef.current = null;
      void hideNativeFlyout();
    }, 460);
  }

  function trackSpecular(event: ReactPointerEvent<HTMLElement>) {
    const rect = event.currentTarget.getBoundingClientRect();
    event.currentTarget.style.setProperty("--mx", `${event.clientX - rect.left}px`);
    event.currentTarget.style.setProperty("--my", `${event.clientY - rect.top}px`);
  }

  function saveDraft(next: UnifiedSettings) {
    setDraft(next);
    void act({ type: "save_settings", settings: next });
  }

  const todayText = todayLabel(todayCount);

  const flyout = (
    <section
      className={`flyout${resting ? " calm" : ""}${query.freeze ? " still" : ""}`}
      ref={flyoutRef}
      role="dialog"
      aria-modal="false"
      aria-label={config.branding.appName}
      id="updatedock-flyout"
      aria-hidden={!flyoutOpen}
      hidden={!flyoutOpen}
      tabIndex={-1}
      onPointerMove={trackSpecular}
    >
      <div className="flyout-specular" aria-hidden="true" />
      <div className="flyout-inner">
        {settingsDrawer.present ? (
          <div className={`pane-swap${query.freeze ? " still" : ""}`}>
            <header className="flyout-header">
              <button className="text-btn back-btn" onClick={() => setSettingsOpen(false)}>
                {t("back")}
              </button>
              <div className="header-phrase">{t("settings")}</div>
            </header>
            <div
              id="settings-drawer"
              className={`drawer${settingsDrawer.expanded ? " open" : ""}${query.freeze ? " still" : ""}`}
              hidden={settingsDrawer.hidden}
              onTransitionEnd={settingsDrawer.onTransitionEnd}
            >
              <SettingsPane
                draft={draft}
                restartPending={restartPending}
                onChange={saveDraft}
                onRestart={() => void act({ type: "restart_now" })}
              />
            </div>
          </div>
        ) : (
          <div className={`pane-swap${query.freeze ? " still" : ""}`}>
            <header className="flyout-header">
              {status === "up_to_date" ? <CheckDraw /> : <img src={heroIconFor(status)} alt="" width={16} height={16} />}
              <div className="header-phrase" aria-live="polite">
                {isResting(state) ? t("upToDate") : ""}
              </div>
              {todayText && (
                <button
                  className="today-btn"
                  aria-expanded={todayOpen}
                  aria-controls="today-drawer"
                  onClick={() => setTodayOpen((open) => !open)}
                >
                  {todayText}
                </button>
              )}
              <button
                className={`icon-btn${refreshSpin ? " spinning" : ""}`}
                onClick={() => {
                  setRefreshSpin(true);
                  void act({ type: "check_now" });
                }}
                onAnimationEnd={() => setRefreshSpin(false)}
                aria-label={t("checkNow")}
                title={t("checkNow")}
              >
                <RefreshIcon />
              </button>
              <button
                className="icon-btn"
                onClick={() => {
                  setSettingsOpen(true);
                  setTodayOpen(false);
                }}
                aria-label={t("settings")}
                title={t("settings")}
                aria-expanded={settingsOpen}
              >
                <GearIcon />
              </button>
            </header>

            {split && !settingsOpen && (
              <div className="flyout-body">
                <section className="split-section" aria-label={t("apps")}>
                  <p className="section-kicker">{t("apps")}</p>
                  {shownQueue.length > 0 ? (
                    shownQueue.map((item) => <QueueRow key={item.packageId} item={item} />)
                  ) : (
                    <p className="calm-line">{t("upToDate")}</p>
                  )}
                </section>

                <section className="split-section" aria-label={t("windows")}>
                  <p className="section-kicker">{t("windows")}</p>
                  <WindowsRow
                    state={state}
                    onResume={() => void act({ type: "resume_windows" })}
                  />
                </section>
              </div>
            )}

            <div
              id="today-drawer"
              className={`drawer today-pane${todayDrawer.expanded ? " open" : ""}${query.freeze ? " still" : ""}`}
              hidden={todayDrawer.hidden}
              onTransitionEnd={todayDrawer.onTransitionEnd}
            >
              {todayItems.map((item) => (
                <div key={item.id} className="today-row">
                  <span className="app-name">{shortName(item.name)}</span>
                </div>
              ))}
            </div>
          </div>
        )}
      </div>
    </section>
  );

  if (native) {
    return <div className="native-shell">{flyout}</div>;
  }

  return (
    <div
      className="preview-desktop"
      onClick={(event) => {
        if (!flyoutOpen) return;
        const target = event.target as HTMLElement;
        if (target.closest(".flyout, .demo-bar, .tray-btn")) return;
        closeFlyout();
      }}
    >
      <div className="preview-wallpaper" />
      {flyout}

      <div className="demo-bar" role="toolbar" aria-label={t("demoBar")}>
        <span className="label">{t("demoBar")}</span>
        <button className="chip" onClick={() => applyScenario("both-updating")}>{t("demoBoth")}</button>
        <button className="chip" onClick={() => applyScenario("apps-restart")}>{t("demoRestart")}</button>
        <button className="chip" onClick={() => applyScenario("deferred")}>{t("demoDeferred")}</button>
        <button className="chip" onClick={() => applyScenario("silent-failure")}>{t("demoSilent")}</button>
        <button className="chip" onClick={() => applyScenario("uptodate")}>{t("demoClean")}</button>
        <button className="chip" onClick={() => setThemeMode(appliedTheme === "dark" ? "light" : "dark")}>
          {appliedTheme === "dark" ? t("themeLight") : t("themeDark")}
        </button>
      </div>

      <footer className="taskbar">
        <div className="taskbar-start" aria-hidden>
          <span className="start-orb" />
        </div>
        <div className="taskbar-tray">
          <span className="taskbar-clock">{clock}</span>
          <button
            className={`tray-btn ${flyoutOpen ? "open" : ""}`}
            onClick={() => (flyoutOpen ? closeFlyout() : openFlyout())}
            aria-label={config.branding.appName}
            aria-expanded={flyoutOpen}
            aria-controls="updatedock-flyout"
            title={config.branding.appName}
          >
            <img src={trayIconFor(status)} alt="" width={18} height={18} />
          </button>
        </div>
      </footer>
    </div>
  );
}

function QueueRow({ item }: { item: QueueItem }) {
  const queued = item.status === "queued";
  const completed = item.status === "completed";
  const installing = item.status === "installing";
  const knownPercent = Number.isFinite(item.progress) && item.progress > 0;
  const indeterminate = installing || !knownPercent;
  const percent = Math.round(item.progress);
  return (
    <div className={`queue-row${queued ? " queued" : ""}${installing ? " installing" : ""}${completed ? " completed" : ""}`}>
      <div className="row-line">
        {completed && <CheckDraw />}
        <span className="app-name">{shortName(item.name)}</span>
        {!queued && !completed && !indeterminate && <span className="row-meta">{t("percent", { n: percent })}</span>}
      </div>
      {!queued && !completed && (
        <div
          className={`progress${indeterminate ? " indeterminate" : ""}`}
          role="progressbar"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={indeterminate ? undefined : percent}
          aria-valuetext={indeterminate ? t("installing") : t("percent", { n: percent })}
          aria-label={shortName(item.name)}
        >
          <span style={indeterminate ? undefined : { width: `${Math.max(percent, 4)}%` }} />
        </div>
      )}
    </div>
  );
}

function WindowsRow({
  state,
  onResume,
}: {
  state: UpdateState | null;
  onResume: () => void;
}) {
  const windows = state?.windows;
  const phrase = windowsPhrase(windows);
  const updating = Boolean(windows && !windows.failed && (windows.status === "updating" || windows.status === "checking"));
  const deferred = Boolean(windows && !windows.failed && windows.status === "deferred");
  const installing = windows?.phase === "installing";
  const knownPercent = Boolean(windows && windows.progress > 0);
  const indeterminate = Boolean(updating && (installing || !knownPercent));
  const percent = Math.round(windows?.progress ?? 0);

  return (
    <div className={`windows-row${deferred ? " deferred" : ""}`}>
      <div className="row-line">
        <span className="app-name">{phrase}</span>
        {updating && !indeterminate && <span className="row-meta">{t("percent", { n: percent })}</span>}
        {deferred && (
          <button className="text-btn resume-btn" onClick={onResume}>
            {t("resume")}
          </button>
        )}
      </div>
      {updating && (
        <div
          className={`progress${indeterminate ? " indeterminate" : ""}`}
          role="progressbar"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={indeterminate ? undefined : percent}
          aria-valuetext={indeterminate ? t("installing") : t("percent", { n: percent })}
          aria-label={phrase}
        >
          <span style={indeterminate ? undefined : { width: `${Math.max(percent, 4)}%` }} />
        </div>
      )}
    </div>
  );
}

function SettingsPane({
  draft,
  restartPending,
  onChange,
  onRestart,
}: {
  draft: UnifiedSettings;
  restartPending: boolean;
  onChange: (next: UnifiedSettings) => void;
  onRestart: () => void;
}) {
  return (
    <div className="settings-pane">
      <p className="section-kicker">{t("apps")}</p>
      <ChoiceRow
        label={t("schedule")}
        value={draft.appsSchedule}
        options={[
          ["Automatic", t("automatic")],
          ["Daily", t("daily")],
          ["Manual", t("manual")],
        ]}
        onPick={(value) => onChange({ ...draft, appsSchedule: value as AppsSchedule })}
      />

      <p className="section-kicker">{t("windows")}</p>
      <ChoiceRow
        label={t("checkFrequency")}
        value={draft.checkFrequency}
        options={[
          ["Daily", t("daily")],
          ["Weekly", t("weekly")],
          ["Manual", t("manual")],
        ]}
        onPick={(value) => onChange({ ...draft, checkFrequency: value as CheckFrequency })}
      />
      <ChoiceRow
        label={t("quietHours")}
        value={draft.quietHours}
        options={[
          ["08:00-18:00", t("quietDay")],
          ["07:00-22:00", t("quietLong")],
          ["AlwaysAsk", t("alwaysAsk")],
        ]}
        onPick={(value) => onChange({ ...draft, quietHours: value as QuietHours })}
      />
      <ChoiceRow
        label={t("restarts")}
        value={draft.restartMode}
        options={[
          ["Tonight", t("tonight")],
          ["AskMe", t("askMe")],
          ["Automatic", t("automatic")],
        ]}
        onPick={(value) => onChange({ ...draft, restartMode: value as RestartMode })}
      />
      <ChoiceRow
        label={t("deferUpdates")}
        value={draft.deferUpdates}
        options={[
          ["Off", t("off")],
          ["1day", t("oneDay")],
        ]}
        onPick={(value) => onChange({ ...draft, deferUpdates: value as DeferUpdates })}
      />
      {restartPending && (
        <button className="restart-btn" onClick={onRestart}>
          {t("restartNow")}
        </button>
      )}
    </div>
  );
}

function ChoiceRow({
  label,
  value,
  options,
  onPick,
}: {
  label: string;
  value: string;
  options: Array<[string, string]>;
  onPick: (value: string) => void;
}) {
  return (
    <div className="choice-block">
      <div className="choice-label">{label}</div>
      <div className="choice-row" role="radiogroup" aria-label={label}>
        {options.map(([id, text]) => (
          <button
            key={id}
            className={`choice${value === id ? " on" : ""}`}
            role="radio"
            aria-checked={value === id}
            onClick={() => onPick(id)}
          >
            {text}
          </button>
        ))}
      </div>
    </div>
  );
}
