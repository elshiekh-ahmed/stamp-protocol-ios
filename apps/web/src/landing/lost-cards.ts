import type { Punch } from '../api/types';
import { announce, el, haptic, svg } from '../ui/dom';
import { punchCard, roughBox, roughCircle, scatter, type Scene } from './punch-card';

// The drawer where paper punch cards end up. Every card in it was nearly worth a reward, and something
// happened to it. Drag them about, or pick one up to read what. The drawer and what else is in it are drawn
// in the same hand as the cards (punch-card.ts): wobbly shapes in the print inks, no outlines.

type Card = ReturnType<typeof punchCard>;

interface Lost {
  scene: Scene;
  punch: Punch;
  total: number;
  punched: number;
  title: string;
  story: string;
  /** What it did to the card. */
  damage?: (card: Card) => void;
  className?: string;
}

const line = (d: string, ink: string, width: number, opacity = 1) =>
  svg('path', { d, fill: 'none', stroke: `var(${ink})`, 'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', opacity });
const shape = (d: string, ink: string, opacity = 1) => svg('path', { d, fill: `var(${ink})`, opacity });

/** A ring from the bottom of a cup: two uneven strokes and a drip. */
function coffeeRing({ face }: Card) {
  face.append(svg('g', { class: 'is-stain' },
    line('M392 214C300 176 168 226 150 330C134 436 226 520 330 508C444 494 508 398 476 306C462 262 430 230 392 214', '--print-coffee', 20, 0.8),
    line('M404 206C300 160 152 214 138 334C126 450 230 534 340 520', '--print-coffee', 8, 0.65),
    line('M476 310C500 396 446 482 344 500', '--print-coffee', 30, 0.4),
    shape('M520 560C546 548 560 580 540 592C518 600 502 574 520 560ZM86 520C98 512 110 526 100 536C90 542 78 530 86 520Z', '--print-coffee', 0.6)));
}

/** A corner gone, with tooth marks, and two holes nobody punched. */
function dogBite({ mask }: Card) {
  mask.append(...[[600, 20, 96], [520, -8, 62], [612, 124, 60], [548, 76, 52]].map(([cx, cy, r]) => svg('circle', { cx, cy, r, fill: '#000' })),
    svg('ellipse', { cx: 432, cy: 74, rx: 13, ry: 18, fill: '#000' }), svg('ellipse', { cx: 498, cy: 186, rx: 17, ry: 12, fill: '#000' }));
}

/** Creased all over; landing.css takes the colour out. */
function wash({ face }: Card) {
  const folds = [[-10, 262, 610, 226], [212, -10, 176, 840], [430, -10, 456, 840], [-10, 610, 610, 566], [60, -10, -10, 130], [610, 700, 500, 840], [212, 236, 456, 590]];
  face.append(...folds.flatMap(([x1, y1, x2, y2], fold) => {
    // Never straight, and worn through more in some places than others.
    const steps = Math.max(3, Math.round(Math.hypot(x2 - x1, y2 - y1) / 46));
    const points = Array.from({ length: steps + 1 }, (_, step) => {
      const [bendX, bendY] = [(scatter(fold * 31 + step) - 0.5) * 20, (scatter(fold * 31 + step + 0.5) - 0.5) * 20];
      return `${(x1 + ((x2 - x1) * step) / steps + bendX).toFixed(0)} ${(y1 + ((y2 - y1) * step) / steps + bendY).toFixed(0)}`;
    });
    return [
      svg('g', { transform: 'translate(5 7)' }, line(`M${points.join('L')}`, '--print-navy', 12, 0.07)),
      ...points.slice(1).map((point, step) => line(`M${points[step]}L${point}`, '--print-white', 2 + scatter(fold * 17 + step) * 7, 0.45)),
    ];
  }));
}

/** The corner folded over to keep the page. */
function dogEar({ mask, root }: Card) {
  mask.append(shape('M-20 -20H196L-20 196Z', '--print-navy'));
  mask.lastElementChild?.setAttribute('fill', '#000');
  root.append(svg('g', {}, shape('M190 6C186 70 188 130 178 182C120 184 60 186 6 190Z', '--print-navy', 0.2), shape('M184 2L176 170Q174 178 166 176L2 184Z', '--print-pale')));
}

const LOST: Lost[] = [
  { scene: 'boba', punch: 'heart', total: 10, punched: 9, title: 'One hole punch short.', story: 'It turned up the week after you started a new one.' },
  { scene: 'loaf', punch: 'bread', total: 8, punched: 7, title: 'Went through the wash.', story: 'Back pocket. Warm cycle.', damage: wash, className: 'is-washed' },
  { scene: 'pot', punch: 'cup', total: 8, punched: 5, title: 'Had coffee spilled on it.', story: 'A coffee you paid for.', damage: coffeeRing },
  { scene: 'teapot', punch: 'leaf', total: 6, punched: 4, title: 'The dog got it.', story: 'The dog didn’t get a free tea either.', damage: dogBite },
  { scene: 'local', punch: 'bean', total: 8, punched: 6, title: 'Became a bookmark.', story: 'You didn’t finish the book either.', damage: dogEar },
];

/** Every visit in the drawer. */
export const LOST_VISITS = LOST.reduce((sum, { punched }) => sum + punched, 0);

// ---------- What else is in there ----------

const thing = (name: string, width: number, height: number, ...drawing: SVGElement[]) =>
  svg('svg', { class: `clutter is-${name}`, viewBox: `0 0 ${width} ${height}`, 'aria-hidden': 'true' },
    svg('g', { class: 'clutter-shade', transform: 'translate(5 6)' }, ...drawing.map((part) => part.cloneNode(true) as SVGElement)), ...drawing);

const clutter = () => [
  thing('keys', 200, 220,
    svg('path', { d: 'M70 62m-46 0a46 46 0 1 0 92 0a46 46 0 1 0 -92 0', fill: 'none', stroke: 'var(--print-pale)', 'stroke-width': 9 }),
    shape(`${roughBox(84, 84, 24, 118, 6, 5, 1.4)}M104 150h22v14h-22zM104 176h16v14h-16z`, '--print-yellow'), shape(roughCircle(96, 86, 30, 9), '--print-yellow'), shape(roughCircle(96, 78, 9, 30), '--print-caramel-deep'),
    svg('g', { transform: 'rotate(-34 60 90)' }, shape(roughBox(36, 90, 22, 110, 6, 45, 1.4), '--print-sky'), shape(roughCircle(47, 92, 27, 52), '--print-sky'), shape(roughCircle(47, 84, 8, 70), '--print-caramel-deep'))),
  thing('pencil', 330, 46,
    shape(roughBox(54, 8, 232, 28, 3, 12, 1.4), '--print-coral'), shape('M56 8L8 22L56 36Z', '--print-pale'), shape('M24 17L8 22L24 27Z', '--print-navy'),
    shape(roughBox(280, 7, 20, 30, 2, 31, 1), '--print-sky'), shape(roughBox(298, 8, 26, 28, 9, 44, 1.2), '--print-pink'), line('M60 18H282', '--print-coral-deep', 4)),
  thing('battery', 170, 62,
    shape(roughBox(8, 8, 140, 46, 6, 71, 1.6), '--print-navy'), shape(roughBox(98, 8, 50, 46, 6, 83, 1.6), '--print-yellow'), shape(roughBox(146, 21, 14, 20, 3, 96, 1), '--print-pale')),
  thing('receipt', 170, 330,
    shape('M10 6L160 10L164 306L148 296L132 310L116 297L100 311L84 298L68 312L52 299L36 313L20 300L6 312Z', '--print-white'),
    ...[[40, 90], [74, 64], [98, 104], [122, 50], [146, 82], [206, 96], [232, 60]].map(([y, width]) => line(`M28 ${y}h${width}`, '--print-navy', 7, 0.55))),
  thing('coin', 74, 74, shape(roughCircle(36, 36, 30, 101), '--print-yellow-deep'), shape(roughCircle(36, 35, 21, 120), '--print-yellow')),
  thing('coin is-second', 74, 74, shape(roughCircle(36, 36, 28, 141), '--print-pale'), svg('path', { d: roughCircle(36, 35, 19, 160), fill: 'none', stroke: 'var(--print-navy)', 'stroke-width': 3, opacity: 0.4 })),
  thing('band', 150, 120, line('M22 70C6 20 84 6 118 34C150 62 118 112 74 100C44 92 34 84 22 70Z', '--print-green', 9)),
  thing('button', 70, 70, shape(roughCircle(34, 34, 28, 181), '--print-magenta'), ...[[26, 26], [43, 26], [26, 43], [43, 43]].map(([x, y]) => shape(roughCircle(x, y, 4, x + y), '--print-navy'))),
];

// ---------- The drawer ----------

export function lostCards() {
  const title = el('strong', {}, 'Have a rummage.');
  const story = el('span', {}, ' Pick up a card to see what happened to it.');
  const note = el('p', { class: 'drawer-note' }, title, story);
  let top = 1;

  const cards = LOST.map(({ damage, className = '', title: what, story: how, ...design }, index) => {
    const card = punchCard(design);
    damage?.(card);
    const node = el('button', { class: `lost-card is-${index + 1} ${className}`, type: 'button', 'aria-label': `A lost card, ${design.punched} of ${design.total} punched`, 'aria-pressed': 'false' }, card.root);
    let [x, y] = [0, 0];
    let from: { x: number; y: number; id: number } | undefined;
    let dragged = false;

    const lift = () => { node.style.zIndex = String((top += 1)); };
    const pick = () => {
      const down = node.classList.contains('is-picked');
      cards.forEach((other) => { other.classList.remove('is-picked'); other.setAttribute('aria-pressed', 'false'); });
      if (down) return;
      haptic(8);
      lift();
      node.classList.add('is-picked');
      node.setAttribute('aria-pressed', 'true');
      title.textContent = what;
      story.textContent = ` ${how}`;
      announce(`${what} ${how}`);
    };

    node.addEventListener('pointerdown', (event) => {
      from = { x: event.clientX - x, y: event.clientY - y, id: event.pointerId };
      dragged = false;
    });
    node.addEventListener('pointermove', (event) => {
      if (!from || event.pointerId !== from.id) return;
      const [nextX, nextY] = [event.clientX - from.x, event.clientY - from.y];
      if (!dragged && Math.hypot(nextX - x, nextY - y) < 6) return;
      if (!dragged) {
        dragged = true;
        node.setPointerCapture(event.pointerId);
        node.classList.add('is-dragged');
        lift();
      }
      // Kept in the drawer, give or take a corner.
      const [drawer, room] = [inside.getBoundingClientRect(), { x: node.offsetWidth * 0.35, y: node.offsetHeight * 0.45 }];
      x = Math.max(-node.offsetLeft - room.x, Math.min(drawer.width - node.offsetLeft - node.offsetWidth + room.x, nextX));
      y = Math.max(-node.offsetTop - room.y, Math.min(drawer.height - node.offsetTop - node.offsetHeight + room.y, nextY));
      node.style.translate = `${x}px ${y}px`;
    });
    const letGo = () => { from = undefined; node.classList.remove('is-dragged'); };
    node.addEventListener('pointerup', letGo);
    node.addEventListener('pointercancel', letGo);
    // The click after a drag is only the end of the drag.
    node.addEventListener('click', () => { if (dragged) dragged = false; else pick(); });
    return node;
  });

  const box = svg('svg', { class: 'drawer-wood', 'aria-hidden': 'true' });
  const inside = el('div', { class: 'drawer-inside' }, ...clutter(), ...cards);
  const drawer = el('div', { class: 'drawer' }, box, inside);

  // Drawn to size, so the wobble in the wood is the same on a phone.
  new ResizeObserver(() => {
    const [w, h] = [drawer.clientWidth, drawer.clientHeight];
    const wall = 16;
    const front = 58;
    box.setAttribute('viewBox', `0 0 ${w} ${h}`);
    box.replaceChildren(
      shape(roughBox(10, 12, w - 8, h - 10, 12, 3), '--print-navy', 0.16),
      shape(roughBox(8, 2, w - 16, h - 24, 10, 210), '--print-caramel'),
      shape(roughBox(8 + wall, 2 + wall, w - 16 - wall * 2, h - front - wall, 6, 420), '--print-caramel-deep'),
      ...[0.2, 0.42, 0.63, 0.86].map((down, board) => {
        const y = 2 + wall + (h - front - wall) * down;
        return line(`M${12 + wall} ${y}C${w * 0.3} ${y - 9 + board * 6} ${w * 0.6} ${y + 12 - board * 5} ${w - 12 - wall} ${y - 2}`, '--print-coffee', 3, 0.28);
      }),
      shape(roughBox(8 + wall, 2 + wall, w - 16 - wall * 2, 15, 5, 640, 1.4), '--print-navy', 0.28),
      shape(roughBox(8 + wall, 2 + wall, 11, h - front - wall, 5, 720, 1.4), '--print-navy', 0.2),
      shape(roughBox(1, h - front, w - 2, front - 4, 10, 860), '--print-coral'),
      shape(roughBox(1, h - 15, w - 2, 11, 5, 990, 1.4), '--print-coral-deep'),
      shape(roughBox(w / 2 - 46, h - front + 17, 92, 20, 10, 1200, 1.2), '--print-navy', 0.22),
      shape(roughBox(w / 2 - 48, h - front + 13, 92, 19, 9, 1300, 1.2), '--print-cream'),
    );
  }).observe(drawer);

  return { drawer, note };
}

