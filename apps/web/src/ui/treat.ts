import type { PlaceSummary } from '../api';
import { art, type Art } from '../landing/art';
import { el } from './dom';

// What you go to a place for, drawn: it stands on the place's card in Places. Picked from the place's own
// words, the reward first: that's what a full card gets you.

/** A drawing, how wide it is on a card (%, up to a point: discover.css), where its steam is (up, across and wide), and the words that
    call for it. The first match wins. */
const TREATS: { name: Art; width: number; steam?: string; words: RegExp }[] = [
  { name: 'treatCroissant', width: 78, words: /croissant|pastr|danish|cookie|\bbuns?\b/i },
  { name: 'treatCone', width: 50, words: /ice cream|creamery|gelato|sorbet|scoop/i },
  { name: 'treatBowl', width: 78, steam: '58% 4% 36%', words: /ramen|noodle|\bpho\b|udon|soup|\bbowls?\b/i },
  { name: 'treatTeapot', width: 76, words: /\bteas?\b|matcha|chai/i },
  { name: 'treatPot', width: 51, words: /espresso|roast/i },
  { name: 'treatLoaf', width: 60, words: /\bloa(f|ves)\b|bread|bake|bagel|toast|sandwich/i },
  { name: 'treatCup', width: 74, steam: '96% 16% 42%', words: /coffee|caf[eé]|latte|cappuccino|drink/i },
];

/** The place's treat, or nothing for a place that serves something we haven't drawn. */
export function treat({ business, program }: PlaceSummary) {
  const found = [program.rewardDescription, business.category, business.name]
    .map((words) => TREATS.find((each) => words && each.words.test(words)))
    .find(Boolean);
  if (!found) return null;
  const [up, across, wide] = found.steam?.split(' ') ?? [];
  return el('span', { class: 'treat', style: `--wide:${found.width / 100}` },
    up ? el('span', { class: 'steam', style: `bottom:${up};left:${across};width:${wide}` }) : null, art(found.name, 'treat-art'));
}
