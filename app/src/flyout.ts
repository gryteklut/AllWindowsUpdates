export const FLYOUT_MIN_HEIGHT = 46;
export const FLYOUT_MAX_HEIGHT = 520;

export function measureFlyoutHeight(node: Pick<HTMLElement, "getBoundingClientRect" | "scrollHeight">): number {
  const rectHeight = node.getBoundingClientRect().height;
  return Math.ceil(Math.max(rectHeight, node.scrollHeight));
}

export function flyoutWindowHeight(measured: number): number {
  return Math.min(Math.max(Math.ceil(measured), FLYOUT_MIN_HEIGHT), FLYOUT_MAX_HEIGHT);
}
