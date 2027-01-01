import type { CardState } from '../api';
import { placeFacts } from './business';
import { cardBar } from './card';
import { el } from './dom';
import { panelTitle } from './icons';

// The details under a card: the place itself, the card's rules, and the diner's other cards.

/** Type of place, address, today's hours and directions. */
export function placeSection(state: CardState) {
  return el(
    'section',
    { class: 'block panel place-block', 'aria-labelledby': 'place-title' },
    panelTitle('pin', 'About this place', 'place-title'),
    placeFacts(state.business),
  );
}

/** The card's rules, in plain words. */
export function cardRules(state: CardState) {
  const { card, business } = state;
  return el(
    'section',
    { class: 'block panel', 'aria-labelledby': 'rules-title' },
    panelTitle('stamp', 'How this card works', 'rules-title'),
    // Three facts, each a big figure and a few words, instead of a paragraph of rules.
    el(
      'ul',
      { class: 'rule-chips' },
      ...([
        ['1', 'stamp each visit'],
        [String(card.requiredPunches), 'stamps complete the card'],
        ['No', 'expiry date on rewards'],
      ] as const).map(([figure, words]) =>
        el('li', { class: 'rule-chip' }, el('span', { class: 'rule-figure' }, figure), el('span', { class: 'rule-words' }, words))),
    ),
    el('p', { class: 'rules-issuer' }, `Rewards are set and honoured by ${business.name}.`),
  );
}

/** The rest of the diner's cards, so another card is one press away. */
export function otherCards(others: CardState[]) {
  if (!others.length) return null;
  return el(
    'nav',
    { class: 'block other-cards', 'aria-labelledby': 'other-cards-title' },
    el('h2', { class: 'section-title', id: 'other-cards-title' }, 'Your other cards'),
    el('div', { class: 'card-bars' }, ...others.map(cardBar)),
  );
}
