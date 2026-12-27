import { describe, expect, it } from "vitest";
import { copy, t } from "./i18n";
import { scenarioState, MockUnifiedEngine } from "./mock/engine";
import {
  checkedSourcesLine,
  containsBannedUiCopy,
  isResting,
  isActiveWork,
  liveCheckStatusText,
  shouldDisplayCheckStatus,
  publicAsset,
  shortName,
  trayIconFor,
  userFacingStatus,
  visibleDeviceQueue,
  visibleHistory,
  visibleQueue,
  windowsPhrase,
} from "./status";

describe("i18n", () => {
  it("uses everyday English with no jargon", () => {
    expect(t("upToDate")).toBe("Up to date");
    expect(copy.restartTonight).toBe("Restart tonight");
    expect(copy.checkingForUpdates).toBe("Checking for updates…");
    expect(copy.checkingApps).toBe("Checking apps…");
    expect(copy.noNewUpdates).toBe("No new updates");
    expect(copy.deferredOneDay).toBe("Deferred 1 day");
    expect(containsBannedUiCopy(Object.values(copy).join(" "))).toBe(false);
    expect(Object.values(copy).join(" ")).not.toMatch(/\btoday\b/i);
  });
});

describe("status", () => {
  it("maps tray icons to Tela emblems and never to a failure mark", () => {
    expect(trayIconFor("up_to_date")).toContain("emblem-default");
    expect(trayIconFor("updating")).toContain("emblem-synchronizing");
    expect(trayIconFor("error")).toContain("emblem-default");
    expect(publicAsset("tela/emblem-default.svg")).toBe(`${import.meta.env.BASE_URL}tela/emblem-default.svg`);
  });

  it("shows both updating sections from the live scenario", () => {
    const state = scenarioState("both-updating");
    expect(userFacingStatus(state)).toBe("updating");
    expect(visibleQueue(state.queue).map((item) => shortName(item.name))).toEqual(["Firefox", "VS Code"]);
    expect(windowsPhrase(state.windows)).toBe("Windows security");
    expect(isResting(state)).toBe(false);
    expect(visibleDeviceQueue(state.device)).toHaveLength(0);
  });

  it("shows Apps, Windows, and Device from the all-updating scenario", () => {
    const state = scenarioState("all-updating");
    expect(userFacingStatus(state)).toBe("updating");
    expect(visibleQueue(state.queue).map((item) => shortName(item.name))).toEqual(["Firefox", "Microsoft 365"]);
    expect(windowsPhrase(state.windows)).toBe("Windows security");
    expect(visibleDeviceQueue(state.device).map((item) => item.name)).toEqual(["Dock firmware"]);
    expect(isResting(state)).toBe(false);
    expect(shortName("Microsoft 365")).toBe("Microsoft 365");
  });

  it("hides Device when it is idle", () => {
    const state = scenarioState("both-updating");
    expect(visibleDeviceQueue(state.device)).toHaveLength(0);
  });

  it("keeps restart tonight calm and free of decision copy", () => {
    const state = scenarioState("apps-restart");
    expect(windowsPhrase(state.windows)).toBe("Restart tonight");
    expect(state.windows.restartPending).toBe(true);
    expect(isResting(state)).toBe(false);
  });

  it("hides silent failures from the flyout and tray", () => {
    const state = scenarioState("silent-failure");
    expect(state.history.some((item) => item.result === "failed")).toBe(true);
    expect(state.windows.failed).toBe(true);
    expect(userFacingStatus(state)).toBe("up_to_date");
    expect(windowsPhrase(state.windows)).toBe("Up to date");
    expect(trayIconFor(userFacingStatus(state))).toContain("emblem-default");
    expect(visibleQueue(state.queue)).toHaveLength(0);
    expect(visibleDeviceQueue(state.device)).toHaveLength(0);
    expect(isResting(state)).toBe(true);
  });

  it("builds a short checked-sources line and omits disabled sources", () => {
    const state = scenarioState("uptodate");
    expect(checkedSourcesLine(state, state.settings)).toBe("No new updates · Apps, Store, Windows, Drivers");
    expect(
      checkedSourcesLine(state, {
        ...state.settings,
        includeStoreOffice: "Off",
        driversFirmware: "Off",
      }),
    ).toBe("No new updates · Apps, Windows");
    expect(
      checkedSourcesLine(
        { ...state, device: { ...state.device, vendor: "none" } },
        state.settings,
      ),
    ).toBe("No new updates · Apps, Store, Windows");
    expect(containsBannedUiCopy(checkedSourcesLine(state, state.settings))).toBe(false);
  });

  it("keeps successful history off the resting flyout copy", () => {
    const state = scenarioState("uptodate");
    expect(visibleHistory(state.history).map((item) => shortName(item.name))).toEqual(["7-Zip", "Notepad++"]);
    expect(isResting(state)).toBe(true);
  });

  it("shows the live check phrase when a check is already in progress", () => {
    const state = {
      ...scenarioState("uptodate"),
      overallStatus: "checking" as const,
      checkStatusText: "Checking Store...",
      queue: [],
    };
    expect(shouldDisplayCheckStatus(state)).toBe(true);
    expect(liveCheckStatusText(state)).toBe("Checking Store...");
    expect(isResting(state)).toBe(false);
  });

  it("never treats an active empty queue as up to date", () => {
    const updating = {
      ...scenarioState("uptodate"),
      overallStatus: "updating" as const,
      checkStatusText: null,
      queue: [],
    };
    expect(isActiveWork(updating)).toBe(true);
    expect(userFacingStatus(updating)).toBe("updating");
    expect(shouldDisplayCheckStatus(updating)).toBe(true);
    expect(liveCheckStatusText(updating)).toBe("Updating…");
    expect(isResting(updating)).toBe(false);

    const checking = {
      ...scenarioState("uptodate"),
      overallStatus: "checking" as const,
      checkStatusText: "",
      queue: [],
    };
    expect(shouldDisplayCheckStatus(checking)).toBe(true);
    expect(liveCheckStatusText(checking)).toBe("Checking for updates…");
    expect(isResting(checking)).toBe(false);
    expect(userFacingStatus(checking)).toBe("updating");
  });
});

describe("mock engine", () => {
  it("resumes a deferred Windows update", () => {
    const engine = new MockUnifiedEngine("deferred");
    expect(engine.state.windows.status).toBe("deferred");
    engine.dispatch({ type: "resume_windows" });
    expect(engine.state.windows.status).toBe("updating");
  });

  it("keeps a one-day deferral when checking for updates", () => {
    const engine = new MockUnifiedEngine("deferred");
    engine.dispatch({ type: "check_now" });
    expect(engine.state.windows.status).toBe("deferred");
  });

  it("does not replace a pending restart with a deferral", () => {
    const engine = new MockUnifiedEngine("apps-restart");
    engine.dispatch({
      type: "save_settings",
      settings: { ...engine.state.settings, deferUpdates: "1day" },
    });
    expect(engine.state.windows.status).toBe("restart_tonight");
    expect(engine.state.settings.deferUpdates).toBe("1day");
  });

  it("saves everyday settings", () => {
    const engine = new MockUnifiedEngine("uptodate");
    engine.dispatch({
      type: "save_settings",
      settings: { ...engine.state.settings, restartMode: "AskMe", appsSchedule: "Manual" },
    });
    expect(engine.state.settings.restartMode).toBe("AskMe");
    expect(engine.state.settings.appsSchedule).toBe("Manual");
  });

  it("saves Store, Office, and Device toggles", () => {
    const engine = new MockUnifiedEngine("uptodate");
    engine.dispatch({
      type: "save_settings",
      settings: {
        ...engine.state.settings,
        includeStoreOffice: "Off",
        driversFirmware: "Off",
      },
    });
    expect(engine.state.settings.includeStoreOffice).toBe("Off");
    expect(engine.state.settings.updateStore).toBe(false);
    expect(engine.state.settings.updateOffice).toBe(false);
    expect(engine.state.settings.driversFirmware).toBe("Off");
    expect(engine.state.settings.updateDrivers).toBe(false);
  });
});
