import type { CardState, MerchantTheme, Mood, Typeface } from '../api/types';
import { stampCard } from '../ui/card';
import { cardArt, LOOKS, lookOf, withLook } from '../ui/card-art';
import { cardColors, fontFor, themeStyle } from '../ui/card-colors';
import { el, haptic } from '../ui/dom';
import { PUNCHES, punchMark, punchOf } from '../ui/punch';
import type { LiveProgram } from './api';
import type { PartnerBusiness, ProgramInput } from './types';

// The card an owner is making, and the controls that change it. Setup asks for it one step at a
// time; the Card page shows it all at once. Both draw the preview with the diner's own
// stampCard, so what the owner sees is exactly what a diner gets.

export interface Draft {
  name: string;
  location: string;
  reward: string;
  punches: number;
  theme: MerchantTheme;
  /** The live card's cover, set in the partner app. Publishing from here keeps it. */
  coverKey: string | null;
}

/** The API's limits (backend-spec §3.1). */
export const LIMITS = { name: 40, location: 120, reward: 60, punches: { min: 3, max: 12 } };

/** The card's one colour, with inks that pass 4.5:1 in light and dark, so an owner can't pick an unreadable card. */
const COLORS: { name: string; theme: Pick<MerchantTheme, 'lightPaper' | 'lightInk' | 'darkPaper' | 'darkInk'> }[] = [
  { name: 'Orange', theme: { lightPaper: '#FF8A4C', lightInk: '#26170F', darkPaper: '#5C2C20', darkInk: '#FFE6D5' } },
  { name: 'Latte', theme: { lightPaper: '#DDB094', lightInk: '#26170F', darkPaper: '#4A2E20', darkInk: '#F6E3D6' } },
  { name: 'Pink', theme: { lightPaper: '#FF9FB0', lightInk: '#3A121B', darkPaper: '#5A1F2C', darkInk: '#FFE1E6' } },
  { name: 'Sky', theme: { lightPaper: '#8CCBF7', lightInk: '#10293A', darkPaper: '#17384F', darkInk: '#DDF0FD' } },
  { name: 'Green', theme: { lightPaper: '#9CD69A', lightInk: '#15301A', darkPaper: '#1F4426', darkInk: '#E0F4DF' } },
  { name: 'Violet', theme: { lightPaper: '#BDA2F7', lightInk: '#241542', darkPaper: '#352060', darkInk: '#EBE2FD' } },
];

const TYPEFACES: { value: Typeface; name: string }[] = [
  { value: 'standard', name: 'Plain' },
  { value: 'rounded', name: 'Rounded' },
  { value: 'serif', name: 'Serif' },
  { value: 'monospaced', name: 'Typewriter' },
];

const MOODS: { value: Mood; name: string }[] = [
  { value: 'dark', name: 'Dark' },
  { value: 'light', name: 'Light' },
  { value: 'bright', name: 'Bright' },
];

export const REWARD_IDEAS = ['A free coffee', 'A free pastry', 'Any drink on the menu', 'A free bowl'];

export function draftFrom(business: PartnerBusiness | null, program: LiveProgram | null): Draft {
  return {
    name: business?.name ?? '',
    location: business?.location ?? '',
    reward: program?.rewardDescription ?? '',
    punches: program?.requiredPunches ?? 8,
    theme: program?.theme ?? { ...COLORS[0].theme, typeface: 'rounded', artwork: 'rail', allowsMotion: true },
    coverKey: program?.coverKey ?? null,
  };
}

/** The draft's card as POST /v1/partner/program/versions takes it. */
export function programInput(draft: Draft): ProgramInput {
  const { coverURL: _shownOnly, ...theme } = draft.theme;
  return { requiredPunches: draft.punches, rewardDescription: draft.reward.trim(), theme: { ...theme, coverKey: draft.coverKey } };
}

/** The draft as a diner's card a few visits in, for the preview. */
function previewState(draft: Draft): CardState {
  const shown = Math.min(5, draft.punches - 1);
  const day = 86_400_000;
  return {
    business: { id: draft.name || 'preview', name: draft.name || 'Your place', location: draft.location || 'Your neighbourhood' },
    program: { versionId: 'preview', version: 0, requiredPunches: draft.punches, rewardDescription: draft.reward || 'Your reward', theme: draft.theme },
    card: { cardId: 'preview', punches: shown, requiredPunches: draft.punches, status: 'active' },
    rewardsAvailable: [],
    recentVisits: Array.from({ length: shown }, (_, index) => new Date(Date.now() - index * 4 * day).toISOString()),
  };
}

/** The live card. `update()` redraws it from the draft. */
export function preview(draft: Draft) {
  const root = el('figure', { class: 'preview', 'aria-label': 'Your card as diners see it' });
  const update = () => root.replaceChildren(stampCard(previewState(draft)).root);
  update();
  return { root, update };
}

let fieldCount = 0;

export function textField(label: string, value: string, onInput: (value: string) => void, options: { help?: string; max?: number; autocomplete?: string; placeholder?: string } = {}) {
  const id = `f${(fieldCount += 1)}`;
  const input = el('input', {
    class: 'field-input', id, value, maxlength: options.max ?? 40, autocomplete: options.autocomplete ?? 'off',
    placeholder: options.placeholder ?? '',
    'aria-describedby': options.help ? `${id}-help` : undefined,
  });
  input.addEventListener('input', () => onInput(input.value));
  return el(
    'div',
    { class: 'biz-field' },
    el('label', { class: 'field-label', for: id }, label),
    input,
    options.help ? el('p', { class: 'field-help', id: `${id}-help` }, options.help) : null,
  );
}

/** Suggested rewards under the reward field: a tap fills it in. */
export function ideas(input: () => HTMLInputElement | null, onPick: (value: string) => void) {
  return el('div', { class: 'idea-row', role: 'group', 'aria-label': 'Ideas' },
    ...REWARD_IDEAS.map((idea) => el('button', {
      class: 'idea', type: 'button',
      onclick: () => {
        const field = input();
        if (field) field.value = idea;
        onPick(idea);
      },
    }, idea)));
}

export function stepper(label: string, value: number, onChange: (value: number) => void) {
  const out = el('output', { class: 'stepper-value', 'aria-live': 'polite' }, String(value));
  const { min, max } = LIMITS.punches;
  let current = value;
  const set = (next: number) => {
    current = Math.min(max, Math.max(min, next));
    out.textContent = String(current);
    less.disabled = current <= min;
    more.disabled = current >= max;
    haptic(6);
    onChange(current);
  };
  const less = el('button', { class: 'stepper-button', type: 'button', 'aria-label': 'Fewer stamps', onclick: () => set(current - 1) }, '−');
  const more = el('button', { class: 'stepper-button', type: 'button', 'aria-label': 'More stamps', onclick: () => set(current + 1) }, '+');
  less.disabled = current <= min;
  more.disabled = current >= max;
  return el('div', { class: 'biz-field' },
    el('span', { class: 'field-label' }, label),
    el('div', { class: 'stepper', role: 'group', 'aria-label': label }, less, out, more),
    el('p', { class: 'field-help' }, 'Most places pick 6 to 10. Fewer stamps bring people back sooner.'));
}

/** A row of radio buttons drawn as swatches or chips. */
function choices<T>(label: string, items: { value: T; name: string; face: Node }[], selected: (value: T) => boolean, onPick: (value: T) => void, kind: string) {
  const name = `c${(fieldCount += 1)}`;
  return el('fieldset', { class: `biz-field choice-set is-${kind}` },
    el('legend', { class: 'field-label' }, label),
    el('div', { class: 'choice-row' }, ...items.map((item) => {
      const input = el('input', { type: 'radio', name, class: 'choice-input', checked: selected(item.value) });
      input.addEventListener('change', () => {
        haptic(6);
        onPick(item.value);
      });
      return el('label', { class: 'choice' }, input, item.face, el('span', { class: 'choice-name' }, item.name));
    })));
}

export function lookFields(draft: Draft, onChange: () => void) {
  const set = (theme: MerchantTheme) => { draft.theme = theme; onChange(); };
  // The faces are drawn in the card's own colours, so they redraw when the colour or stamp changes.
  const root = el('div', { class: 'look-fields' });
  const draw = () => {
    const { theme } = draft;
    const redraw = (next: MerchantTheme) => {
      set(next);
      const open = [...root.querySelectorAll<HTMLInputElement>('input')].indexOf(document.activeElement as HTMLInputElement);
      draw();
      root.querySelectorAll<HTMLInputElement>('input')[open]?.focus({ preventScroll: true });
    };
    root.setAttribute('style', themeStyle(theme));
    root.replaceChildren(
      // A cover photo set in the partner app takes the picture's place.
      ...(theme.coverURL ? [] : [choices('Picture',
        LOOKS.map((item) => ({ ...item, face: el('span', { class: 'look-face' }, item.value === 'bigName' ? el('b', {}, (draft.name || 'Name').split(' ')[0]) : null, cardArt(withLook(theme, item.value), 5, 8, true)) })),
        (value) => value === lookOf(theme), (value) => redraw(withLook(draft.theme, value)), 'look')]),
      choices('Colour',
        COLORS.map((item) => ({ value: item.theme, name: item.name, face: el('span', { class: 'swatch', style: `--swatch:${item.theme.lightPaper}` }) })),
        (value) => value.lightPaper === theme.lightPaper, (value) => redraw({ ...draft.theme, ...value }), 'color'),
      choices('Stamp',
        PUNCHES.map((value) => ({ value, name: value[0].toUpperCase() + value.slice(1), face: el('span', { class: 'punch-face' }, punchMark(value)) })),
        (value) => value === punchOf(theme.punch), (value) => redraw({ ...draft.theme, punch: value }), 'punch'),
      choices('Stamp area',
        MOODS.map((item) => { const c = cardColors({ ...theme, mood: item.value }); return { ...item, face: el('span', { class: 'mood-face', style: `background:${c.panel};color:${c.panelInk}` }, el('i', { style: `background:${c.stamp}` }), 'Aa') }; }),
        (value) => value === (theme.mood ?? 'dark'), (value) => redraw({ ...draft.theme, mood: value }), 'mood'),
      choices('Lettering',
        TYPEFACES.map((item) => ({ ...item, face: el('span', { class: 'type-face', style: `font-family:${fontFor(item.value)}` }, 'Aa') })),
        (value) => value === theme.typeface, (value) => redraw({ ...draft.theme, typeface: value }), 'type'),
    );
  };
  draw();
  return [root];
}
