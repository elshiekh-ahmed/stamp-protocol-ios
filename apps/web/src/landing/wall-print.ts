import { svg } from '../ui/dom';
import { punchGroup } from '../ui/punch';
import grain from './art/grain.webp';
import { flecks, roughBox, roughCircle, roughSeal, scatter } from './punch-card';

// The print in the frame on the wall: what you earn in the corners (a punched card, a heart, a seal, a star), and some of
// what you might earn it on between them, around the name. Drawn in the artwork's hand
// (punch-card.ts): wobbly edges, grain, and flecks the ink missed.

const WIDTH = 600;
const TILE = { width: WIDTH / 3, height: 236 };
const HEIGHT = TILE.height * 3;

type Picture = 'card' | 'cup' | 'heart' | 'boba' | 'croissant' | 'seal' | 'sandwich' | 'star';

/** Left to right, top to bottom, leaving out the middle: what's on it, the paper and the ink. */
const TILES: [Picture, string, string][] = [
  ['card', 'coral', 'coffee'],
  ['cup', 'navy-soft', 'sky'],
  ['heart', 'pink', 'magenta'],
  ['boba', 'green', 'sage'],
  ['croissant', 'coffee', 'caramel'],
  ['seal', 'lilac', 'navy'],
  ['sandwich', 'coral-deep', 'yellow'],
  ['star', 'sky', 'navy'],
];
const MIDDLE = 4;

const line = (d: string, stroke: string, width: number) =>
  svg('path', { d, fill: 'none', stroke, 'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });

/** Each picture around 0 0, in one ink. `gap` is the paper, for what shows through it. */
const PICTURES: Record<Picture, (ink: string, gap: string) => SVGElement[]> = {
  card: (ink, gap) => [svg('g', { transform: 'rotate(-10)' },
    svg('path', { d: roughBox(-68, -46, 136, 92, 11, 40, 1.4), fill: ink }),
    ...[[-45, -19], [-15, -19], [15, -19], [45, -19], [-45, 19], [-15, 19]].map(([x, y], index) => svg('path', { d: roughCircle(x, y, 10.5, 60 + index * 20), fill: gap })),
    svg('g', {}, punchGroup('star', gap, '', 'translate(30 19) scale(1.05) translate(-20 -20)')))],
  cup: (ink) => [svg('g', { transform: 'translate(-3 4) scale(1.08)' },
    svg('path', { d: 'M-45 -13Q-12 -10 23 -13Q26 1 23 16Q18 47 -8 48Q-40 48 -44 15Q-46 0 -45 -13Z', fill: ink }),
    line('M22 -2C46 -8 53 8 44 21Q36 31 17 28', ink, 11),
    line('M-22 -27C-32 -35 -13 -43 -22 -53M4 -27C-6 -36 13 -43 5 -54', ink, 9))],
  heart: (ink) => [punchGroup('heart', ink, '', 'rotate(-6) scale(3.3) translate(-20 -20)')],
  boba: (ink, gap) => [
    line('M6 -40L19 -72', ink, 11),
    svg('path', { d: roughBox(-43, -44, 86, 17, 7, 12, 1.2), fill: ink }),
    svg('path', { d: 'M-36 -20Q0 -18 36 -20Q33 20 27 56Q25 65 16 65Q0 67 -16 65Q-25 65 -27 56Q-33 20 -36 -20Z', fill: ink }),
    ...[[-13, 52], [4, 54], [18, 46], [-4, 37], [-18, 34], [13, 30]].map(([x, y], index) => svg('path', { d: roughCircle(x, y, 6.6, 200 + index * 20), fill: gap }))],
  croissant: (ink, gap) => [svg('g', { transform: 'rotate(-7) scale(0.27) translate(-300 -480)' },
    svg('path', { d: 'M70 566C78 452 176 372 300 372C424 372 522 452 530 566C532 606 484 612 464 580C436 540 380 528 300 528C220 528 164 540 136 580C116 612 68 606 70 566Z', fill: ink, stroke: ink, 'stroke-width': 26, 'stroke-linejoin': 'round' }),
    line('M128 462Q150 512 128 584M200 400Q228 460 204 544M400 400Q372 460 396 544M472 462Q450 512 472 584M300 362V536', gap, 19))],
  seal: (ink, gap) => [
    svg('path', { d: roughSeal(58, 30), fill: ink }),
    punchGroup('star', gap, '', 'rotate(8) scale(1.75) translate(-20 -20)')],
  sandwich: (ink) => [svg('g', { transform: 'rotate(-4)' },
    svg('path', { d: 'M-60 -7Q-64 -13 -56 -18L22 -56Q34 -61 40 -49L61 -15Q64 -7 56 -7Z', fill: ink }),
    line('M-55 10Q-44 22 -32 10T-9 10T14 10T37 10T56 10', ink, 10),
    svg('path', { d: roughBox(-62, 27, 124, 25, 9, 80, 1.4), fill: ink }))],
  star: (ink) => [punchGroup('star', ink, '', 'rotate(7) scale(3.2) translate(-20 -20)')],
};

export function wallPrint() {
  const place = (tile: number) => ({ x: TILE.width * ((tile % 3) + 0.5), y: TILE.height * (Math.floor(tile / 3) + 0.5) });
  const spots = TILES.map((_, index) => place(index < MIDDLE ? index : index + 1));
  const paper = ({ x, y }: { x: number; y: number }, ink: string, seed: number) =>
    svg('path', { d: roughBox(x - TILE.width / 2 - 2, y - TILE.height / 2 - 2, TILE.width + 4, TILE.height + 4, 2, seed), fill: `var(--print-${ink})` });
  // In a mask, white is kept and black is cut away.
  const area = { x: -10, y: -10, width: WIDTH + 20, height: HEIGHT + 20 };
  const middle = place(MIDDLE);
  return svg('svg', { class: 'punch-card', viewBox: `0 0 ${WIDTH} ${HEIGHT}`, 'aria-hidden': 'true' },
    svg('mask', { id: 'wall-print', maskUnits: 'userSpaceOnUse', ...area },
      svg('path', { d: roughBox(0, 0, WIDTH, HEIGHT, 10, 12), fill: '#fff' }),
      svg('path', { d: flecks(scatter(3)), fill: '#000' })),
    svg('pattern', { id: 'wall-print-grain', width: 256, height: 256, patternUnits: 'userSpaceOnUse' }, svg('image', { href: grain, width: 256, height: 256 })),
    // It stands a little off its backing.
    svg('g', { transform: 'translate(8 10)' }, svg('rect', { class: 'card-shade', ...area, mask: 'url(#wall-print)' })),
    svg('g', { mask: 'url(#wall-print)' },
      paper(middle, 'navy', 200),
      ...TILES.map(([, tile], index) => paper(spots[index], tile, index * 50)),
      ...TILES.map(([picture, tile, ink], index) =>
        svg('g', { transform: `translate(${spots[index].x} ${spots[index].y})` }, ...PICTURES[picture](`var(--print-${ink})`, `var(--print-${tile})`))),
      svg('text', { class: 'print-name', x: middle.x, y: middle.y + 17, 'font-size': 47 }, 'JOEYY'),
      svg('rect', { ...area, fill: 'url(#wall-print-grain)' })));
}
