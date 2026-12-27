import { describe, expect, it } from "vitest";
import { flyoutWindowHeight, measureFlyoutHeight } from "./flyout";

describe("flyout height", () => {
  it("ceils fractional pixels so WebView2 does not undersize the window", () => {
    const node = {
      scrollHeight: 48,
      getBoundingClientRect: () => ({ height: 47.2 }) as DOMRect,
    };
    expect(measureFlyoutHeight(node)).toBe(48);
    expect(flyoutWindowHeight(47.2)).toBe(48);
  });

  it("caps only genuinely tall flyouts", () => {
    expect(flyoutWindowHeight(48)).toBe(48);
    expect(flyoutWindowHeight(520)).toBe(520);
    expect(flyoutWindowHeight(640)).toBe(520);
  });
});
