import { el, svg } from '../ui/dom';
import grain from './art/grain.webp';
import { punchCard, roughBox, type CardOptions } from './punch-card';

// The wallet in your pocket turns into the one on your phone, moved on by scrolling (motion.ts). It's one shape all the
// way: the leather stretches into the phone, its lighter band opens into the screen and the clasp becomes the side
// button. The same three cards lift out and land in it, so you can follow each one. The shape is drawn here, because
// its edges have to stay rough at every size in between; landing.css moves the cards, the clasp and the words.

/** The scene is laid out on this many units (`--u` in landing.css). */
const SCENE = { width: 360, height: 600 };

/** A box: x, y, width, height and how round its corners are. */
type Box = [number, number, number, number, number];
const LEATHER: [Box, Box] = [[10, 290, 340, 186, 20], [35, 4, 290, 592, 44]];
const BAND: [Box, Box] = [[11, 308, 338, 34, 5], [46, 15, 268, 570, 34]];

/** When, out of 1, the cards are clear of the wallet, and when it starts and stops changing shape. */
const CLEAR = 0.3;
const CHANGES = [0.27, 0.58];

const between = ([from, to]: [Box, Box], share: number) => from.map((value, index) => value + (to[index] - value) * share) as Box;
/** Always the same number of points, or the edge would shimmer as the box grows. */
const outline = (box: Box, seed: number, wobble: number) => roughBox(...box, seed, wobble, 14);

interface Place {
  name: string;
  card: CardOptions;
}

export function walletScene(places: Place[]) {
  const shape = (fill: string) => svg('path', { fill });
  const leather = [shape('var(--print-navy)'), shape('url(#wallet-grain)')];
  const screen = [shape('var(--print-navy-soft)'), shape('url(#wallet-grain)')];
  const body = svg('svg', { class: 'wallet-body', viewBox: `0 0 ${SCENE.width} ${SCENE.height}`, 'aria-hidden': 'true' },
    svg('pattern', { id: 'wallet-grain', width: 256, height: 256, patternUnits: 'userSpaceOnUse' }, svg('image', { href: grain, width: 256, height: 256 })),
    ...leather, ...screen,
    svg('path', { class: 'wallet-stitches', pathLength: 100, d: 'M24 352Q180 374 336 352V452Q336 462 326 462H34Q24 462 24 452Z' }));
  const clasp = svg('svg', { class: 'wallet-clasp', viewBox: '0 0 80 36', 'aria-hidden': 'true' },
    svg('path', { d: roughBox(1, 1, 78, 34, 8, 7, 1), fill: 'var(--print-coral)' }),
    svg('circle', { cx: 23, cy: 18, r: 7.5, fill: 'var(--print-yellow)' }));

  const scene = el('div', { class: 'wallet', role: 'img', 'aria-label': `A wallet of paper punch cards turns into a phone with the same cards in its digital wallet: ${places.map(({ name }) => name.toLowerCase()).join(', ')}` },
    body, clasp,
    el('p', { class: 'wallet-title' }, 'Wallet'),
    ...places.map(({ name, card }, index) => el('div', { class: `pass is-${card.scene}`, style: `--n:${index}` },
      el('p', { class: 'pass-name' }, el('strong', {}, name), el('span', {}, `${card.punched} of ${card.total}`)),
      punchCard(card).root)));

  /** Draws the shape for being `done` of the way through, 0 to 1. */
  const draw = (done: number) => {
    const through = Math.min(1, Math.max(0, (done - CHANGES[0]) / (CHANGES[1] - CHANGES[0])));
    const share = through * through * (3 - 2 * through);
    const [outer, inner] = [outline(between(LEATHER, share), 5, 1.5), outline(between(BAND, share), 90, 1.1)];
    leather.forEach((path) => path.setAttribute('d', outer));
    screen.forEach((path) => path.setAttribute('d', inner));
    // Out of the wallet, then in front of the phone.
    scene.classList.toggle('is-clear', done >= CLEAR);
  };
  return { scene, draw };
}
