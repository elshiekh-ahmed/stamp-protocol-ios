import type { CardState, Look, MerchantTheme, Mood, Punch, Typeface } from '../api/types';
import { stampCard } from '../ui/card';
import { cardArt, LOOKS, lookOf, withLook } from '../ui/card-art';
import { cardColors, fontFor, themeStyle } from '../ui/card-colors';
import { el, haptic } from '../ui/dom';
import { PUNCHES, punchMark, punchOf } from '../ui/punch';
import type { LiveProgram } from './api';
import type { PartnerBusiness, ProgramInput } from './types';

// The card an owner is making, and the controls that change it. Setup and the Card page
// ask the same questions. Both draw the preview with the customer's own
// stampCard, so what the owner sees is exactly what a customer gets.

export interface Draft {
  name: string;
  location: string;
  reward: string;
  punches: number;
  theme: MerchantTheme;
  /** The live card's cover, set in the partner app. Publishing from here keeps it. */
  coverKey: string | null;
  /** Minutes a customer waits between stamps. Null: no wait. Undefined: the owner hasn't been asked yet. */
  wait?: number | null;
  /** The kind of place it started from, by its number in PLACES. */
  place?: number;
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

/** Kinds of place an owner can start from: each is a finished card they can change. */
export const PLACES: { name: string; reward: string; color: string; look: Look; punch: Punch; typeface?: Typeface }[] = [
  { name: 'Coffee shop', reward: 'A free coffee', color: 'Orange', look: 'stripes', punch: 'bean' },
  { name: 'Bakery', reward: 'A free pastry', color: 'Latte', look: 'checks', punch: 'bread' },
  { name: 'Tea room', reward: 'A free pot of tea', color: 'Green', look: 'waves', punch: 'cup' },
  { name: 'Juice or salad bar', reward: 'A free juice', color: 'Green', look: 'cutOut', punch: 'leaf' },
  { name: 'Bookshop', reward: 'Any paperback', color: 'Sky', look: 'print', punch: 'book', typeface: 'serif' },
  { name: 'Flower shop', reward: 'A free bunch', color: 'Pink', look: 'bigStamp', punch: 'flower' },
  { name: 'Barber or salon', reward: 'A free trim', color: 'Violet', look: 'stripes', punch: 'scissors' },
  { name: 'Pet shop', reward: 'A free bag of treats', color: 'Sky', look: 'slopes', punch: 'paw' },
];

export function placeTheme(place: (typeof PLACES)[number]): MerchantTheme {
  const color = COLORS.find((item) => item.name === place.color)!.theme;
  return withLook({ ...color, typeface: place.typeface ?? 'rounded', artwork: 'rail', allowsMotion: true, punch: place.punch }, place.look);
}

/** A new owner's card before they touch anything: a finished coffee shop card with no name on it. */
export const firstDraft = (): Draft => ({ name: '', location: '', reward: PLACES[0].reward, punches: 8, theme: placeTheme(PLACES[0]), coverKey: null, place: 0 });

export const REWARD_IDEAS = ['A free coffee', 'A free pastry', 'Any drink on the menu', 'A free bowl'];

/** The live card, ready to change. */
export function draftFrom(business: PartnerBusiness, program: LiveProgram): Draft {
  return {
    name: business.name,
    location: business.location,
    reward: program.rewardDescription,
    punches: program.requiredPunches,
    theme: program.theme,
    coverKey: program.coverKey,
    wait: program.minMinutesBetweenStamps ?? null,
  };
}

/** The draft's card as POST /v1/partner/program/versions takes it. */
export function programInput(draft: Draft): ProgramInput {
  const { coverURL: _shownOnly, ...theme } = draft.theme;
  return { requiredPunches: draft.punches, rewardDescription: draft.reward.trim(), theme: { ...theme, coverKey: draft.coverKey }, minMinutesBetweenStamps: draft.wait ?? null };
}

/** The draft as a customer's card, a few visits in unless `stamps` says how many. */
export function previewState(draft: Draft, stamps = 5): CardState {
  const shown = Math.min(stamps, draft.punches - 1);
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
  const root = el('figure', { class: 'preview', 'aria-label': 'Your card as customers see it' });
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

/** A number with minus and plus. `help` is the line under it, worked out from the number. */
export function stepper(options: { label: string; value: number; min: number; max: number; unit: string; help?: (value: number) => string; onChange: (value: number) => void }) {
  const { label, min, max, unit } = options;
  let current = Math.min(max, Math.max(min, options.value));
  const out = el('output', { class: 'stepper-value', 'aria-live': 'polite' });
  const help = options.help ? el('p', { class: 'field-help' }) : null;
  const less = el('button', { class: 'stepper-button', type: 'button', 'aria-label': `Fewer ${unit}`, onclick: () => set(current - 1) }, '−');
  const more = el('button', { class: 'stepper-button', type: 'button', 'aria-label': `More ${unit}`, onclick: () => set(current + 1) }, '+');
  const draw = () => {
    out.textContent = String(current);
    if (help) help.textContent = options.help!(current);
    less.disabled = current <= min;
    more.disabled = current >= max;
  };
  const set = (next: number) => {
    current = next;
    draw();
    haptic(6);
    options.onChange(current);
  };
  draw();
  return el('div', { class: 'biz-field' },
    el('span', { class: 'field-label' }, label),
    el('div', { class: 'stepper', role: 'group', 'aria-label': label }, less, out, more),
    help);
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
