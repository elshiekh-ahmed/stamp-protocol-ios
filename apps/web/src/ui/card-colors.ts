import type { CardState, MerchantTheme, Typeface } from '../api/types';
import { contrast, isHex } from './contrast';

// A card's colours, all worked out from the one colour the business picked (`lightPaper`), with the
// same sums as CardLook.swift and PaperCard.swift in the iOS app. Paper doesn't invert: a card keeps
// its colours at night. Everything a card draws reads these through the CSS variables in cardStyle().

// Same typeface choices as MerchantTheme.Typeface in the iOS app. The ui-* generic families
// resolve to SF Pro Rounded, New York and SF Mono on Apple devices, matching the app exactly.
const FONT_STACKS: Record<Typeface, string> = {
  standard: 'system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", sans-serif',
  rounded: 'ui-rounded, "SF Pro Rounded", "Nunito", system-ui, -apple-system, sans-serif',
  serif: 'ui-serif, "New York", "Iowan Old Style", Georgia, "Times New Roman", serif',
  monospaced: 'ui-monospace, "SF Mono", Menlo, "Roboto Mono", Consolas, monospace',
};
export const fontFor = (typeface: Typeface) => FONT_STACKS[typeface] ?? FONT_STACKS.rounded;

const WHITE = '#FFFFFF';
const BLACK = '#000000';
/** Text on a cafe's own colour. */
const CARD_INK = '#26170F';
/** Teal always means something earned: light on a dark card, deep on a light one. */
const TEAL_LIGHT = '#8FE8D6';
const TEAL_DEEP = '#0B5F56';
const FALLBACK = '#DDB094';

const channels = (hex: string) => [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16));
const toHex = (values: number[]) => `#${values.map((value) => Math.round(value).toString(16).padStart(2, '0')).join('')}`;

/** `by` 0 is all `a`, 1 is all `b`. */
export function mix(a: string, b: string, by: number) {
  const other = channels(b);
  return toHex(channels(a).map((value, index) => value + (other[index] - value) * by));
}

/** The same hue, dark enough for white text and for the cafe's own colour on top of it. */
function deepen(hex: string) {
  const [r, g, b] = channels(hex).map((value) => value / 255);
  const max = Math.max(r, g, b);
  const range = max - Math.min(r, g, b);
  const saturation = max ? range / max : 0;
  const hue = !range ? 0 : max === r ? ((g - b) / range + 6) % 6 : max === g ? (b - r) / range + 2 : (r - g) / range + 4;
  // Greys and creams stay quiet; anything with a colour of its own gets a rich one.
  const quiet = saturation < 0.08;
  const rich = quiet ? saturation : Math.min(0.88, 0.55 + saturation * 0.5);
  const value = quiet ? 0.17 : 0.36;
  return toHex([5, 3, 1].map((offset) => {
    const k = (offset + hue) % 6;
    return (value - value * rich * Math.max(0, Math.min(k, 4 - k, 1))) * 255;
  }));
}

export function cardColors(theme: MerchantTheme) {
  const solid = isHex(theme.lightPaper) ? theme.lightPaper : FALLBACK;
  const tint = mix(solid, WHITE, 0.55);
  const deep = deepen(solid);
  const dark = mix(deep, BLACK, 0.5);
  const onSolid = contrast(solid, CARD_INK) >= 4.5 || !isHex(theme.lightInk) ? CARD_INK : theme.lightInk;
  const base = { solid, tint, deep, onSolid };
  switch (theme.mood) {
    case 'light':
      return { ...base, panel: mix(tint, WHITE, 0.62), panelInk: dark, stamp: mix(solid, deep, 0.3), rim: mix(deep, tint, 0.4), reward: TEAL_DEEP, ready: TEAL_DEEP, onReady: WHITE };
    case 'bright':
      return { ...base, panel: solid, panelInk: onSolid === CARD_INK ? dark : onSolid, stamp: onSolid === CARD_INK ? dark : onSolid, rim: mix(dark, solid, 0.3), reward: onSolid === CARD_INK ? dark : onSolid, ready: TEAL_DEEP, onReady: WHITE };
    default:
      return { ...base, panel: deep, panelInk: WHITE, stamp: solid, rim: mix(deep, WHITE, 0.42), reward: TEAL_LIGHT, ready: TEAL_LIGHT, onReady: deep };
  }
}

/** One layer of cut paper: the first stamps are the deepest, the last the lightest. */
export function layerColor(theme: MerchantTheme, index: number, count: number) {
  const { solid, deep } = cardColors(theme);
  const step = index / Math.max(1, count - 1);
  return step < 0.5 ? mix(mix(deep, solid, 0.45), solid, 0.5 + step) : mix(solid, WHITE, (step - 0.5) * 0.6);
}

export function themeStyle(theme: MerchantTheme) {
  const c = cardColors(theme);
  return `--solid:${c.solid};--tint:${c.tint};--deep:${c.deep};--on-solid:${c.onSolid};--panel:${c.panel};--panel-ink:${c.panelInk};--stamp:${c.stamp};--rim:${c.rim};--reward-ink:${c.reward};--ready:${c.ready};--on-ready:${c.onReady};--m-font:${fontFor(theme.typeface)}`;
}

/** The CSS variables for anything drawn in a card's colours. */
export const cardStyle = (state: CardState) => themeStyle(state.program.theme);
