import '../styles/punch-card.css';
import type { Punch } from '../api/types';
import { svg } from '../ui/dom';
import { punchGroup, punchTilt } from '../ui/punch';
import cafeBoba from './art/cafe-boba.webp';
import cafeCup from './art/cafe-cup.webp';
import cafeLoaf from './art/cafe-loaf.webp';
import cafePot from './art/cafe-pot.webp';
import cafeTeapot from './art/cafe-teapot.webp';
import grain from './art/grain.webp';
import localCup from './art/local-cup.webp';

// A paper punch card: a drawn scene (what the cafe is known for, on its tablecloth) over a strip of visits
// to punch. The scene is artwork; the strip is drawn here in the same hand, with wobbly edges, grain and
// flecks the ink missed, because every cafe has its own punch and number of visits. The holes are real:
// whatever is behind the card shows through. landing.css moves the holes and the paper that falls out.

/** Each scene, the ink its strip is printed in, and its last visit's seal with the star on it. */
const YELLOW_SEAL = ['var(--print-yellow)', 'var(--print-navy)'] as const;
const SCENES = {
  // This one is seen on yellow paper, where a yellow seal would look like a hole.
  local: [localCup, 'var(--print-coral)', ['var(--print-green)', 'var(--print-cream)']],
  boba: [cafeBoba, 'var(--print-magenta)', YELLOW_SEAL],
  cup: [cafeCup, 'var(--print-blue)', YELLOW_SEAL],
  loaf: [cafeLoaf, 'var(--print-coral)', YELLOW_SEAL],
  pot: [cafePot, 'var(--print-green)', YELLOW_SEAL],
  teapot: [cafeTeapot, 'var(--print-magenta)', YELLOW_SEAL],
} as const;

export type Scene = keyof typeof SCENES;

export const CARD = { width: 600, height: 826 };
/** The strip starts under the first row of the tablecloth's checks. The scene's empty top is left off. */
const STRIP = 580;
const SCENE_TOP = -100;
const EDGE = 34;

export interface CardOptions {
  scene: Scene;
  punch: Punch;
  total: number;
  punched: number;
}

/** The same unsteady hand on every visit: 0 to 1. */
export const scatter = (n: number) => {
  const value = Math.sin(n * 127.1 + 11.7) * 43758.5453;
  return value - Math.floor(value);
};

type Point = [number, number];

/** A closed curve through the middles of these points, so corners come out soft. */
function curve(points: Point[]) {
  const middle = ([ax, ay]: Point, [bx, by]: Point) => `${((ax + bx) / 2).toFixed(1)} ${((ay + by) / 2).toFixed(1)}`;
  const last = points[points.length - 1];
  return `M${middle(last, points[0])}${points.map((point, index) =>
    `Q${point[0].toFixed(1)} ${point[1].toFixed(1)} ${middle(point, points[(index + 1) % points.length])}`).join('')}Z`;
}

/** A rounded box cut out by hand. `bends` is how many bends a side has, for one that changes size; otherwise its length decides. */
export function roughBox(x: number, y: number, width: number, height: number, radius: number, seed: number, wobble = 2.2, bends = 0) {
  const points: Point[] = [];
  const add = (px: number, py: number) => {
    const n = seed + points.length;
    points.push([px + (scatter(n) - 0.5) * 2 * wobble, py + (scatter(n + 0.5) - 0.5) * 2 * wobble]);
  };
  const side = (from: Point, to: Point) => {
    const steps = bends || Math.max(1, Math.round(Math.hypot(to[0] - from[0], to[1] - from[1]) / 26));
    for (let step = 0; step <= steps; step += 1) add(from[0] + ((to[0] - from[0]) * step) / steps, from[1] + ((to[1] - from[1]) * step) / steps);
  };
  const [right, bottom, r] = [x + width, y + height, radius];
  const cut = r * 0.3;
  side([x + r, y], [right - r, y]);
  add(right - cut, y + cut);
  side([right, y + r], [right, bottom - r]);
  add(right - cut, bottom - cut);
  side([right - r, bottom], [x + r, bottom]);
  add(x + cut, bottom - cut);
  side([x, bottom - r], [x, y + r]);
  add(x + cut, y + cut);
  return curve(points);
}

/** A round thing cut out by hand. */
export function roughCircle(x: number, y: number, radius: number, seed: number) {
  const count = 16;
  return curve(Array.from({ length: count }, (_, index): Point => {
    const angle = (index / count) * Math.PI * 2;
    const r = radius * (1.02 + (scatter(seed + index) - 0.5) * 0.06);
    return [x + Math.cos(angle) * r, y + Math.sin(angle) * r];
  }));
}

/** The last visit's seal: a scalloped circle around 0 0. */
export function roughSeal(radius: number, seed: number) {
  const count = 28;
  return curve(Array.from({ length: count }, (_, index): Point => {
    const angle = (index / count) * Math.PI * 2;
    const r = radius * (index % 2 ? 0.93 : 1.1) * (1 + (scatter(seed + index) - 0.5) * 0.05);
    return [Math.cos(angle) * r, Math.sin(angle) * r];
  }));
}

/** Specks the ink missed. */
export const flecks = (seed: number) => Array.from({ length: 130 }, (_, index) => {
  const [x, y, r] = [scatter(seed + index) * CARD.width, scatter(seed + index + 0.3) * CARD.height, 0.5 + scatter(seed + index + 0.6) * 1.1];
  return `M${x.toFixed(1)} ${y.toFixed(1)}h${r.toFixed(1)}v${r.toFixed(1)}h-${r.toFixed(1)}z`;
}).join('');

/** Fetches a card's picture once the card is about a screen away. An SVG picture has no `loading="lazy"` of its own. */
function whenNear(card: Element, picture: SVGImageElement, src: string) {
  const arrival = new IntersectionObserver(([{ isIntersecting }]) => {
    if (!isIntersecting) return;
    picture.setAttribute('href', src);
    arrival.disconnect();
  }, { rootMargin: '1000px' });
  arrival.observe(card);
}

let made = 0;

export function punchCard({ scene, punch, total, punched }: CardOptions) {
  const [picture, ink, [sealInk, starInk]] = SCENES[scene];
  const id = `punch-card-${(made += 1)}`;
  const seed = made * 40;
  const columns = total <= 3 ? total : Math.ceil(total / 2);
  const rows = Math.ceil(total / columns);
  const cell = { width: (CARD.width - EDGE * 2) / columns, height: (CARD.height - STRIP - 32) / rows };
  const radius = Math.min(cell.width, cell.height) * 0.42;
  const spots = Array.from({ length: total }, (_, index) => ({
    x: EDGE + cell.width * ((index % columns) + 0.5),
    y: STRIP + 18 + cell.height * (Math.floor(index / columns) + 0.5),
    // Punched by hand, so never quite straight.
    turn: punchTilt(index, punch),
  }));
  type Spot = (typeof spots)[number];
  const at = ({ x, y }: Spot) => `translate(${x.toFixed(1)} ${y.toFixed(1)})`;
  const mark = ({ turn }: Spot, fill: string, crease: string, size = 1) =>
    punchGroup(punch, fill, crease, `rotate(${turn}) scale(${((radius * size) / 20).toFixed(3)}) translate(-20 -20)`);
  /** What's printed at a visit, around 0 0: the punch's shape, or the seal at the last. */
  const print = (index: number) => (index < total - 1
    ? mark(spots[index], 'var(--print-navy)', ink)
    : svg('g', {},
        svg('path', { d: roughSeal(radius, seed), fill: sealInk }),
        punchGroup('star', starInk, '', `scale(${(radius / 32).toFixed(3)}) translate(-20 -20)`)));

  // In a mask, white is kept and black is cut away.
  const holes = spots.map((spot, index) =>
    svg('g', { class: `hole${index < punched ? ' is-punched' : ''}` },
      // The last one takes the whole seal with it.
      svg('g', { transform: at(spot) }, index === total - 1 ? svg('path', { d: roughSeal(radius * 1.04, seed), fill: '#000' }) : mark(spot, '#000', '#000', 1.08))));
  const area = { x: -10, y: -10, width: CARD.width + 20, height: CARD.height + 20 };
  const mask = svg('mask', { id, maskUnits: 'userSpaceOnUse', ...area },
    svg('path', { d: roughBox(0, 0, CARD.width, CARD.height, 34, seed), fill: '#fff' }),
    svg('path', { d: flecks(seed), fill: '#000' }),
    ...holes);

  const marks = spots.map((spot, index) => svg('g', { transform: at(spot) }, print(index)));

  const drawn = svg('image', { y: SCENE_TOP, width: 600, height: 800 });
  const face = svg('g', { mask: `url(#${id})` },
    drawn,
    svg('path', { d: roughBox(-20, STRIP, CARD.width + 40, 300, 4, seed + 9, 2.6), fill: ink }),
    svg('rect', { ...area, y: STRIP, fill: `url(#${id}-grain)` }),
    ...marks);
  const root = svg('svg', { class: 'punch-card', viewBox: `0 0 ${CARD.width} ${CARD.height}`, 'aria-hidden': 'true' },
    mask,
    svg('pattern', { id: `${id}-grain`, width: 256, height: 256, patternUnits: 'userSpaceOnUse' }, svg('image', { href: grain, width: 256, height: 256 })),
    // The card stands a little off whatever is behind it, so its shadow shows inside the holes too.
    svg('g', { transform: 'translate(8 10)' }, svg('rect', { class: 'card-shade', ...area, mask: `url(#${id})` })),
    face);
  whenNear(root, drawn, picture);
  // `mask` and `face` are for anything that has happened to the card since: a bite, a coffee ring.
  return { id, root, mask, face, holes, marks, spots, radius, print };
}

/** The hole punch: a handle, a head and the cutter, with the cutter's tip at 0 0. */
export const punchTool = () => svg('g', { class: 'punch-press' },
  svg('path', { d: roughBox(-20, -52, 40, 58, 4, 3), fill: 'var(--print-pale)' }),
  svg('path', { d: roughBox(-19, -238, 38, 110, 17, 60), fill: 'var(--print-navy)' }),
  svg('path', { d: roughBox(-62, -136, 124, 92, 18, 120), fill: 'var(--print-yellow)' }),
  svg('path', { d: roughBox(-62, -72, 124, 28, 8, 190), fill: 'var(--print-yellow-deep)' }));
