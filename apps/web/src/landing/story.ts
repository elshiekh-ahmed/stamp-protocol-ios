import { el } from '../ui/dom';
import { art } from './art';
import { punchCard } from './punch-card';

// How JOEYY works in three pictures, for the top of Places: tap the stand, fill the card, have your coffee.
// No words, so there's nothing to read before looking for a place. discover.css lays it out.

export const story = () => el('div', { class: 'story', role: 'img', 'aria-label': 'Tap your phone on the stand, fill your card, and get a free coffee' },
  el('div', { class: 'story-tile is-tap' }, art('stand', 'story-stand'), art('waves', 'story-waves'), art('phone', 'story-phone')),
  el('div', { class: 'story-tile is-card' }, punchCard({ scene: 'local', punch: 'bean', total: 8, punched: 5 }).root),
  el('div', { class: 'story-tile is-free' }, el('span', { class: 'steam' }), art('regularCup', 'story-cup'), art('seal', 'story-seal')));
