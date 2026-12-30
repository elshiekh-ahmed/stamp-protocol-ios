import type { CardState, PlaceSummary } from '../api';
import { placeFacts } from './business';
import { cardLink, cardOffer, nameplate, spot } from './card';
import { cardArt, fillsTop, lookOf } from './card-art';
import { themeStyle } from './card-colors';
import { openSheet } from './components';
import { el, haptic } from './dom';
import { punchMark, punchOf } from './punch';
import { treat } from './treat';

// Places using JOEYY, as their own cards, for the Places page (src/screens/discover.ts).

/**
 * A place's card, told in pictures: the cafe's own picture on the wall, what you go there for standing on
 * the counter, and the visits between you and it. Screen readers get the visits in words.
 */
function placeFace(place: PlaceSummary, mine?: CardState) {
  const { business } = place;
  const program = mine?.program ?? place.program;
  const { theme } = program;
  const total = mine?.card.requiredPunches ?? program.requiredPunches;
  const stamps = mine?.card.punches ?? 0;
  // A photo the business uploaded already shows what they make.
  const made = theme.coverURL ? null : treat({ business, program });
  // These two are one big shape: centred behind the treat, it does what the sun does on the others.
  const backdrop = made && ['cutOut', 'bigStamp'].includes(lookOf(theme));
  const visit = (index: number) => {
    const node = spot(theme, index, stamps, total);
    // Pointing at a place that's new to you lands the stamps, to show what the empty places are for.
    if (!mine && index < total - 1) node.append(el('span', { class: 'spot-try', style: `--n:${index}` }, punchMark(punchOf(theme.punch))));
    return node;
  };
  return el('span', { class: 'card is-poster is-place', style: themeStyle(theme) },
    el('span', { class: `card-top${fillsTop(theme) ? ' is-filled' : ''}` },
      cardArt(theme, total, total, Boolean(backdrop)),
      made && !backdrop ? el('span', { class: 'treat-sun' }) : null,
      nameplate(business, theme),
      made),
    el('span', { class: 'card-panel' },
      mine?.rewardsAvailable.length ? el('span', { class: 'card-full' }, 'Ready') : null,
      el('span', { class: 'spot-row', 'aria-hidden': 'true', style: `--columns:${Math.ceil(total / 2)}` }, ...Array.from({ length: total }, (_, index) => visit(index))),
      el('span', { class: 'place-reward', 'aria-hidden': 'true' }, program.rewardDescription),
      el('span', { class: 'visually-hidden' }, cardOffer(program, mine))));
}

/** A new place's details: its card, where it is and how to start. */
function placeSheet(place: PlaceSummary) {
  const { business } = place;
  openSheet(
    (close) =>
      el(
        'div',
        { class: 'sheet-body' },
        el('h2', { class: 'sheet-title' }, business.name),
        placeFace(place),
        placeFacts(business),
        el('p', { class: 'sheet-text' }, 'Your card starts the first time you hold your phone near their JOEYY stand.'),
        el('button', { class: 'button button-quiet', type: 'button', onclick: close }, 'Close'),
      ),
    business.name,
  );
}

// The stamps land once per visit to the screen: a card has to leave it before pointing at it plays them again.
const onScreen = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) {
    if (isIntersecting) continue;
    target.classList.remove('is-stamping');
    if (!target.isConnected) onScreen.unobserve(target);
  }
});

/** One place as its card. A place the diner has a card at opens that card; a new one opens its details. */
export function placeCard(place: PlaceSummary, mine?: CardState) {
  const face = placeFace(place, mine);
  const item = el('li', {}, mine
    ? el('a', { class: 'poster-link', href: cardLink(mine) }, face)
    : el('button', { class: 'poster-link', type: 'button', onclick: () => { haptic(8); placeSheet(place); } }, face));
  const stamp = () => item.classList.add('is-stamping');
  item.addEventListener('pointerenter', (event) => { if (event.pointerType === 'mouse') stamp(); });
  item.addEventListener('focusin', stamp);
  onScreen.observe(item);
  return item;
}
