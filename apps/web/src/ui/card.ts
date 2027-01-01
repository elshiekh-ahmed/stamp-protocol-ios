import type { Business, CardState, MerchantTheme, ProgramVersion } from '../api';
import { cardArt, fillsTop, lookOf } from './card-art';
import { cardColors, cardStyle, themeStyle } from './card-colors';
import { el, haptic, lowerFirst, prefersReducedMotion } from './dom';
import { punchMark, punchOf, punchTilt, rewardMark } from './punch';
import { token } from './spring';
import { visitDate } from './stamp-style';

// The loyalty card, as in the iOS app: a cut-paper card in the cafe's own colour. Three sizes of the
// same thing: stampCard (the full card with every stamp), poster (the swipeable card in Your
// cards; Places has its own, placeFace in discover.ts) and cardBar (one line in a list).

const shortDay = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' });

/** A finished card whose reward has been used: nothing left on it until the next stamp starts a new one. */
export const isSpent = ({ card, rewardsAvailable }: CardState) => card.status === 'completed' && !rewardsAvailable.length;

/** "3 more to a free espresso", that the reward is ready, or that the card is spent. */
export function cardStatus(state: CardState, punches = state.card.punches) {
  if (isSpent(state)) return 'Your next stamp starts a new card';
  const total = state.card.requiredPunches;
  const reward = state.program.rewardDescription;
  if (punches < total) return `${total - punches} more to ${lowerFirst(reward)}`;
  const free = /^(?:a |an |one )?free (.+)$/i.exec(reward);
  return free ? `Your free ${free[1]} is ready` : 'Your reward is ready';
}

/** The name on its picture: on a paper label where the picture is busy, huge where the name is the picture. */
export function nameplate(business: Pick<Business, 'name' | 'location'>, theme: MerchantTheme) {
  const look = lookOf(theme);
  const photo = Boolean(theme.coverURL);
  const label = photo || ['print', 'stripes', 'checks'].includes(look) || (['cutOut', 'bigStamp'].includes(look) && business.name.length > 12);
  const big = look === 'bigName' && !photo;
  const longest = Math.max(...business.name.split(' ').map((word) => word.length), 1);
  return el(
    'div',
    { class: `nameplate${label ? ' is-label' : ''}${big ? ' is-big' : ''}`, style: big ? `--fit:${Math.min(3.6, 27 / longest).toFixed(2)}rem` : undefined },
    el('p', { class: 'nameplate-name', translate: 'no' }, business.name),
    business.location ? el('p', { class: 'nameplate-where' }, business.location) : null,
  );
}

function cardTop(business: Business, theme: MerchantTheme, stamps: number, total: number) {
  return el('div', { class: `card-top${fillsTop(theme) ? ' is-filled' : ''}` }, cardArt(theme, stamps, total), nameplate(business, theme));
}

/** One place on the card: an empty circle, a stamp, or the reward at the end. */
export function spot(theme: MerchantTheme, index: number, stamps: number, total: number) {
  const punch = punchOf(theme.punch);
  if (index === total - 1) return el('span', { class: `spot is-reward${stamps >= total ? ' is-ready' : ''}` }, rewardMark(punch));
  if (index < stamps) return el('span', { class: 'spot is-stamped', style: `--tilt:${punchTilt(index, punch)}deg` }, punchMark(punch));
  return el('span', { class: 'spot' });
}

export interface CardView {
  root: HTMLElement;
  /** Punches visit `index` into the card. */
  stampIn(index: number): Promise<void>;
  /** The card just filled up: it jumps and throws confetti. */
  celebrate(): Promise<void>;
}

/** The full card: its picture, how far there is to go, and every stamp with its date. */
export function stampCard(state: CardState, options: { shown?: number } = {}): CardView {
  const { business, program, card } = state;
  const { theme } = program;
  const total = card.requiredPunches;
  const visits = state.recentVisits ?? [];
  const shown = options.shown ?? card.punches;
  const moves = () => theme.allowsMotion && !prefersReducedMotion();

  const caption = (index: number, stamps: number) => {
    if (index === total - 1) return 'Reward';
    // Newest first in the data; the first stamp on the card is the oldest of this card's visits.
    const iso = index < stamps ? visits[card.punches - 1 - index] : undefined;
    const date = iso ? visitDate(iso) : undefined;
    return date ? shortDay.format(date) : String(index + 1);
  };
  const slot = (index: number, stamps: number) =>
    el('span', { class: 'slot', 'data-index': index }, spot(theme, index, stamps, total), el('span', { class: 'slot-label' }, caption(index, stamps)));

  const status = el('p', { class: 'card-status' });
  const count = el('span', { class: 'card-number' });
  const tag = el('span', { class: 'card-full' }, 'Card complete!');
  const showCount = (stamps: number) => {
    status.textContent = cardStatus(state, stamps);
    count.textContent = String(stamps);
    tag.hidden = stamps < total || isSpent(state);
  };
  showCount(shown);

  const top = cardTop(business, theme, shown, total);
  const grid = el(
    'div',
    { class: 'slots', role: 'img', 'aria-label': `${card.punches} of ${total} stamps`, style: `--columns:${total <= 6 ? 3 : Math.ceil(total / 2)}` },
    ...Array.from({ length: total }, (_, index) => slot(index, shown)),
  );
  const root = el(
    'article',
    { class: 'card', style: cardStyle(state), 'aria-label': `${business.name} card` },
    top,
    el('div', { class: 'card-panel' }, tag, el('div', { class: 'card-line' }, status, el('p', { class: 'card-count' }, count, ` of ${total}`)), grid),
  );

  async function stampIn(index: number) {
    const target = grid.querySelector<HTMLElement>(`.slot[data-index="${index}"]`);
    if (!target) return;
    const land = () => {
      const fresh = slot(index, index + 1);
      target.replaceChildren(...fresh.childNodes);
      top.querySelector('.art')?.replaceWith(cardArt(theme, index + 1, total));
      showCount(index + 1);
      haptic(12);
    };
    if (!moves()) {
      land();
      return;
    }
    // The hole punch from the app (PunchMotion.swift): it swoops down and hits at 220ms, and everything
    // else answers that moment. The card dips, the stamp pops, paper bits fly and the picture gains a piece.
    const HIT = 220;
    const tool = el('span', { class: 'punch-tool', 'aria-hidden': 'true' });
    target.append(tool);
    const swing = tool.animate(
      [
        { transform: 'translateY(-95px) rotate(-30deg)', opacity: 1, easing: 'cubic-bezier(0.55, 0, 1, 0.45)' },
        { transform: 'translateY(-24px) rotate(-6deg)', opacity: 1, offset: HIT / 640 },
        { transform: 'translateY(-24px) rotate(-6deg) scaleY(0.72)', opacity: 1, offset: 270 / 640, easing: token('--spring-lift') },
        { transform: 'translateY(-24px) rotate(-6deg)', opacity: 1, offset: 340 / 640, easing: token('--ease-out') },
        { transform: 'translateY(-110px) rotate(-22deg)', opacity: 0 },
      ],
      { duration: 640, fill: 'forwards' },
    );
    window.setTimeout(() => {
      land();
      target.append(tool);
      target.querySelector('.spot')?.animate([{ transform: 'scale(0.4)' }, { transform: 'scale(1)' }], { duration: 420, easing: token('--spring-lift') });
      top.querySelector(`[data-piece="${index}"]`)?.animate([{ transform: 'translateY(100%)' }, { transform: 'none' }], { duration: 620, easing: token('--spring-lift') });
      throwBits(target, 10, [cardColors(theme).solid], 60, 110);
      root.animate(
        [{ transform: 'none' }, { transform: 'translateY(5px) scale(1.015, 0.965)', offset: 0.12, easing: token('--spring-lift') }, { transform: 'none' }],
        { duration: 480 },
      );
    }, HIT);
    // A hidden tab gets no frames, so the animation may never finish: don't hold the page on it.
    await Promise.race([swing.finished, wait(820)]).catch(() => undefined);
    tool.remove();
  }

  async function celebrate() {
    haptic([14, 90, 20]);
    if (!moves()) return;
    root.animate(
      [{ transform: 'none' }, { transform: 'translateY(-14px) scale(1.03)', offset: 0.35 }, { transform: 'none' }],
      { duration: 700, easing: token('--spring-lift') },
    );
    const { solid, tint, ready } = cardColors(theme);
    throwBits(root, 44, [solid, ready, tint, 'var(--print-coral)'], 230, 420, 1500);
    await wait(900);
  }

  return { root, stampIn, celebrate };
}

const wait = (ms: number) => new Promise<void>((done) => window.setTimeout(done, ms));

/** Bits of paper fanned upward from the middle of `from`, then pulled down. The same piece always flies the same way. */
export function throwBits(from: HTMLElement, bits: number, colours: string[], reach: number, fall: number, duration = 800) {
  const burst = el('span', { class: 'burst', 'aria-hidden': 'true' });
  from.append(burst);
  const scatter = (index: number, salt: number) => {
    const value = Math.sin(index * 12.9898 + salt * 78.233) * 43758.5453;
    return value - Math.floor(value);
  };
  for (let index = 0; index < bits; index += 1) {
    const angle = -Math.PI / 2 + ((index + 0.5) / bits - 0.5) * 2.9 + (scatter(index, 1) - 0.5) * 0.3;
    const distance = reach * (1 + scatter(index, 2) * 0.8);
    const spin = (scatter(index, 3) - 0.5) * 900;
    const bit = el('span', { class: `bit${index % 3 ? '' : ' is-round'}`, style: `background:${colours[index % colours.length]}` });
    burst.append(bit);
    const at = (t: number) => `translate(${(Math.cos(angle) * distance * t).toFixed(1)}px, ${(Math.sin(angle) * distance * t + fall * t * t).toFixed(1)}px) rotate(${(spin * t).toFixed(0)}deg)`;
    bit.animate(
      [0, 0.25, 0.5, 0.75, 1].map((t) => ({ transform: at(t), opacity: t < 0.7 ? 1 : (1 - t) / 0.3 })),
      { duration, easing: 'cubic-bezier(0.2, 0.6, 0.5, 1)', fill: 'forwards' },
    );
  }
  window.setTimeout(() => burst.remove(), duration + 100);
}

/** What a place gives you, or how close you are once you have its card. */
export function cardOffer(program: ProgramVersion, mine?: CardState) {
  if (!mine) return `${program.requiredPunches} stamps for ${lowerFirst(program.rewardDescription)}`;
  return mine.rewardsAvailable.length ? `Reward ready: ${lowerFirst(mine.rewardsAvailable[0].rewardDescription)}` : cardStatus(mine);
}

/** The tall card at the top of Your cards. */
export function poster(state: CardState) {
  const { business, program, card } = state;
  const { requiredPunches: total, punches: stamps } = card;
  const { theme } = program;
  return el(
    'span',
    { class: 'card is-poster', style: themeStyle(theme) },
    cardTop(business, theme, stamps, total),
    el('span', { class: 'card-panel' },
      el('span', { class: 'spot-row', 'aria-hidden': 'true' }, ...Array.from({ length: total }, (_, index) => spot(theme, index, stamps, total))),
      el('span', { class: 'card-status' }, cardOffer(program, state))),
  );
}

export const cardLink = (state: CardState) => `/c?open=${encodeURIComponent(state.business.id)}`;

/** One card as a plain bar of the cafe's colour with a big count. */
export function cardBar(state: CardState) {
  const { business, card, rewardsAvailable } = state;
  return el(
    'a',
    { class: 'card-bar', href: cardLink(state), style: cardStyle(state) },
    el('span', { class: 'card-bar-text' },
      el('span', { class: 'card-bar-name', translate: 'no' }, business.name),
      el('span', { class: 'card-bar-status' }, rewardsAvailable.length ? 'Reward ready' : cardStatus(state))),
    el('span', { class: 'card-bar-count', 'aria-label': `${card.punches} of ${card.requiredPunches} stamps` },
      String(card.punches), el('span', {}, `/${card.requiredPunches}`)),
  );
}
