import type { CardState, PlaceSummary } from '../api';
import { placeFacts } from './business';
import { cardLink, poster } from './card';
import { openSheet } from './components';
import { el, haptic } from './dom';

// Places using JOEYY, as their own cards, for Find a place (src/screens/discover.ts).

function placeSheet({ business, program }: PlaceSummary) {
  openSheet(
    (close) =>
      el(
        'div',
        { class: 'sheet-body' },
        el('h2', { class: 'sheet-title' }, business.name),
        poster(business, program),
        placeFacts(business),
        el('p', { class: 'sheet-text' }, 'Your card starts the first time you hold your phone near their JOEYY stand.'),
        el('button', { class: 'button button-quiet', type: 'button', onclick: close }, 'Close'),
      ),
    business.name,
  );
}

/** One place as its card. A place the diner has a card at opens that card; a new one opens its details. */
export function placeCard(place: PlaceSummary, mine?: CardState) {
  const face = poster(place.business, mine?.program ?? place.program, mine);
  return el('li', {}, mine
    ? el('a', { class: 'poster-link', href: cardLink(mine) }, face)
    : el('button', { class: 'poster-link', type: 'button', onclick: () => { haptic(8); placeSheet(place); } }, face));
}
