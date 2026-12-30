import { svg } from '../ui/dom';
import grain from './art/grain.webp';
import { flecks, roughBox, roughCircle, scatter } from './punch-card';

// The print in the frame on the wall: eight little pictures around the name. Drawn in the artwork's hand
// (punch-card.ts): wobbly edges, grain, and flecks the ink missed.

const WIDTH = 600;
const TILE = { width: WIDTH / 3, height: 236 };
const HEIGHT = TILE.height * 3;
/** Half the size of a picture. */
const RADIUS = 62;

type Picture = 'bean' | 'cup';

/** Left to right, top to bottom, leaving out the middle: what's on it, the paper, the ink and a bean's lean. */
const TILES: [Picture, string, string, number][] = [
  ['bean', 'coral', 'coffee', 20],
  ['cup', 'navy-soft', 'sky', 0],
  ['bean', 'pink', 'magenta', 18],
  ['cup', 'green', 'sage', 0],
  ['bean', 'coffee', 'caramel', 24],
  ['bean', 'lilac', 'navy', -18],
  ['cup', 'coral-deep', 'yellow', 0],
  ['bean', 'sky', 'navy', -22],
];
const MIDDLE = 4;

const line = (d: string, stroke: string, width: number) =>
  svg('path', { d, fill: 'none', stroke, 'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });

/** A picture around 0 0. `gap` is what shows down the middle of a bean. */
function draw(picture: Picture, ink: string, gap: string, lean: number, seed: number) {
  if (picture === 'cup') {
    return svg('g', { transform: 'translate(-3 4) scale(1.08)' },
      svg('path', { d: 'M-45 -13Q-12 -10 23 -13Q26 1 23 16Q18 47 -8 48Q-40 48 -44 15Q-46 0 -45 -13Z', fill: ink }),
      line('M22 -2C46 -8 53 8 44 21Q36 31 17 28', ink, 11),
      line('M-22 -27C-32 -35 -13 -43 -22 -53M4 -27C-6 -36 13 -43 5 -54', ink, 9));
  }
  return svg('g', { transform: `rotate(${lean}) scale(0.74 1)` },
    svg('path', { d: roughCircle(0, 0, RADIUS, seed), fill: ink }),
    line('M3 -66C32 -14 -30 12 -3 66', gap, 11));
}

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
      ...TILES.map(([, ink], index) => paper(spots[index], ink, index * 50)),
      ...TILES.map(([picture, tile, ink, lean], index) =>
        svg('g', { transform: `translate(${spots[index].x} ${spots[index].y})` }, draw(picture, `var(--print-${ink})`, `var(--print-${tile})`, lean, index * 30))),
      svg('text', { class: 'print-name', x: middle.x, y: middle.y + 17, 'font-size': 47 }, 'JOEYY'),
      svg('rect', { ...area, fill: 'url(#wall-print-grain)' })));
}
