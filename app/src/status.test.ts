import { describe, expect, it } from "vitest";
import { copy, t } from "./i18n";
import { scenarioState, MockUnifiedEngine } from "./mock/engine";
import {
  containsBannedUiCopy,
  isResting,
  publicAsset,
  shortName,
  todayLabel,
  trayIconFor,
  updatedTodayCount,
  userFacingStatus,
  visibleHistory,
  visibleQueue,
  windowsPhrase,
} from "./status";

describe("i18n", () => {
  it("uses everyday English with no jargon", () => {
    expect(t("upToDate")).toBe("Up to date");
    expect(copy.restartTonight).toBe("Restart tonight");
    expect(copy.deferredOneDay).toBe("Deferred 1 day");
    expect(containsBannedUiCopy(Object.values(copy).join(" "))).toBe(false);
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
    expect(isResting(state)).toBe(true);
  });

  it("counts only today's successful app updates", () => {
    const state = scenarioState("uptodate");
    expect(updatedTodayCount(state)).toBe(2);
    expect(todayLabel(2)).toBe("2 today");
    expect(visibleHistory(state.history).map((item) => shortName(item.name))).toEqual(["7-Zip", "Notepad++"]);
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
});
