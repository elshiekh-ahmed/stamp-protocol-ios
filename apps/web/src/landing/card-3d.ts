import { throwBits } from '../ui/card';
import { announce, el, haptic, prefersReducedMotion, svg } from '../ui/dom';
import { token } from '../ui/spring';
import { art } from './art';
import { CARD, punchCard, punchTool, type CardOptions } from './punch-card';

// A punch card you can pick at: thick paper that tilts towards the pointer, with holes that go all the way
// through. A click punches the nearest visit. The thickness is the card's own outline stacked a few times
// behind the drawing; every layer is cut by the same mask, so a hole is a hole in all of them, and in the
// shadow. Scrolling down punches the first few (see `scrolledTo`). A hole stays a hole, whichever
// way the page goes after that: only a click on a full card starts a new one.

/** Sheets of paper behind the drawing. */
const PLIES = 6;
const HIT = 130;

interface Options extends Omit<CardOptions, 'punched'> {
  /** Holes the scrolling makes. */
  upTo: number;
  /** How it's turned when nobody is touching it, in degrees. */
  turn: number;
  /** Lets a clipping fall out of a hole. */
  drop: (drawing: Node, hole: Element, size: number) => void;
  /** Hears how many holes there are, whenever that may have changed. */
  onCount: (count: number) => void;
}

export function paperCard({ upTo, turn, drop, onCount, ...design }: Options) {
  const { total } = design;
  const card = punchCard({ ...design, punched: 0 });
  const view = { viewBox: `0 0 ${CARD.width} ${CARD.height}`, 'aria-hidden': 'true' };
  const whole = { x: -10, y: -10, width: CARD.width + 20, height: CARD.height + 20, mask: `url(#${card.id})` };
  const ply = (className: string, style: string, ...drawing: SVGElement[]) => el('div', { class: `ply ${className}`, style }, svg('svg', view, ...drawing));
  const sheet = (className: string, style = '') => ply(className, style, svg('rect', whole));
  const shine = `${card.id}-shine`;
  // Matte paper that isn't quite flat: soft light across it, and its grain over the picture too.
  const light = ply('is-light', '',
    svg('linearGradient', { id: shine, x1: 0, y1: 0, x2: 1, y2: 0.35 },
      ...([[0, '--print-navy', 0.1], [0.3, '--print-navy', 0], [0.42, '--print-white', 0.1], [0.55, '--print-navy', 0], [1, '--print-navy', 0.13]] as const)
        .map(([offset, ink, opacity]) => svg('stop', { offset, 'stop-color': `var(${ink})`, 'stop-opacity': opacity }))),
    svg('rect', { ...whole, fill: `url(#${shine})` }),
    svg('rect', { ...whole, fill: `url(#${card.id}-grain)` }));
  const tool = punchTool();
  const press = ply('is-press', '', tool);
  const tilt = el('div', { class: 'card-tilt' },
    sheet('is-cast'),
    ...Array.from({ length: PLIES }, (_, index) => sheet('is-edge', `--n:${PLIES - index}`)),
    el('div', { class: 'ply' }, card.root), light, art('seal', 'step-seal'), press);
  const hit = el('button', { class: 'card-hit', type: 'button' });
  const root = el('div', { class: 'step-card' }, el('div', { class: 'card-rise' }, tilt), hit);

  /** Set once the visitor starts a new card: scrolling leaves that one alone. */
  let theirs = false;
  let busy = false;

  const isPunched = (index: number) => card.holes[index].classList.contains('is-punched');
  const count = () => card.holes.filter((hole) => hole.classList.contains('is-punched')).length;
  const label = () => {
    const full = count() === total;
    onCount(count());
    root.classList.toggle('is-full', full);
    hit.setAttribute('aria-label', full ? 'Card complete. Start a new card' : `Punch the card. ${count()} of ${total} punched`);
  };

  function open(index: number) {
    card.holes[index].classList.add('is-punched');
    const size = (card.radius * 2 * root.clientWidth) / CARD.width;
    const r = card.radius;
    // A chip of the same thick paper.
    const chip = svg('svg', { viewBox: `${-r} ${-r} ${r * 2} ${r * 2}` },
      svg('g', { class: 'chip-edge', transform: 'translate(3 4)' }, card.print(index)), card.print(index));
    drop(chip, card.marks[index], size);
  }

  /** Stands the card up and makes the scrolling's holes, for being `done` of the way through, 0 to 1. */
  function scrolledTo(done: number) {
    root.style.setProperty('--lie', (1 - Math.min(1, done * 2)).toFixed(3));
    if (theirs) return;
    const reached = Math.floor(done * upTo + 0.001);
    const fresh = card.holes.map((_, index) => index).filter((index) => index < reached && !isPunched(index));
    fresh.forEach(open);
    if (fresh.length) label();
  }

  // ---------- The visitor's hand ----------

  const lean = (x: number, y: number) => {
    tilt.style.setProperty('--ry', `${(turn * 0.3 + x * 17).toFixed(1)}deg`);
    tilt.style.setProperty('--rx', `${(4 - y * 13).toFixed(1)}deg`);
  };
  const rest = () => {
    tilt.style.setProperty('--ry', `${turn}deg`);
    tilt.style.setProperty('--rx', '7deg');
    root.classList.remove('is-held');
  };
  rest();

  /** The visit to punch next: nearest the pointer, or the first one left. */
  function nearest(event?: MouseEvent) {
    const left = card.holes.map((_, index) => index).filter((index) => !isPunched(index));
    if (!event || (!event.detail && event.type === 'click')) return left[0];
    const far = (index: number) => {
      const box = card.marks[index].getBoundingClientRect();
      return Math.hypot(box.left + box.width / 2 - event.clientX, box.top + box.height / 2 - event.clientY);
    };
    return left.sort((a, b) => far(a) - far(b))[0];
  }

  const over = (index: number, lift: number, turned = 0, squash = 1) =>
    `translate(${card.spots[index].x.toFixed(1)}px, ${(card.spots[index].y - lift).toFixed(1)}px) rotate(${turned}deg) scaleY(${squash})`;

  hit.addEventListener('pointermove', (event) => {
    if (event.pointerType !== 'mouse') return;
    const box = hit.getBoundingClientRect();
    lean((event.clientX - box.left) / box.width * 2 - 1, (event.clientY - box.top) / box.height * 2 - 1);
    const next = nearest(event);
    root.classList.toggle('is-held', next !== undefined);
    if (next !== undefined && !busy) tool.style.transform = over(next, 74, 7);
  });
  hit.addEventListener('pointerleave', rest);
  hit.addEventListener('pointercancel', rest);

  hit.addEventListener('click', (event) => {
    if (busy) return;
    const calm = prefersReducedMotion();
    if (count() === total) return startAgain(calm);
    const index = nearest(event)!;
    const { x, y } = card.spots[index];
    haptic(12);
    const land = () => {
      open(index);
      label();
      const full = count() === total;
      announce(full ? 'Card complete — you’ve earned a reward.' : `${count()} of ${total} punched`);
      if (full && !calm) throwBits(root, 32, ['var(--print-coral)', 'var(--print-green)', 'var(--print-cream)', 'var(--print-navy)'], 170, 420, 1500);
    };
    if (calm) return land();
    busy = true;
    const holding = root.classList.contains('is-held');
    tool.animate(
      [
        { transform: over(index, holding ? 74 : 170, holding ? 7 : 18), opacity: holding ? 1 : 0, easing: 'cubic-bezier(0.55, 0, 1, 0.45)' },
        { transform: over(index, 0), opacity: 1, offset: 0.24 },
        { transform: over(index, 0, 0, 0.86), opacity: 1, offset: 0.34, easing: token('--spring-lift') },
        { transform: over(index, 0), opacity: 1, offset: 0.5, easing: token('--ease-out') },
        { transform: over(index, holding ? 74 : 190, holding ? 7 : 12), opacity: holding ? 1 : 0 },
      ],
      { duration: HIT / 0.24 },
    ).finished.catch(() => undefined).then(() => { busy = false; });
    // The card gives where it's pressed.
    const [px, py] = [x / CARD.width - 0.5, y / CARD.height - 0.5];
    tilt.animate(
      [{ transform: getComputedStyle(tilt).transform }, { transform: `translateZ(-26px) rotateX(${(-py * 30).toFixed(1)}deg) rotateY(${(px * 34).toFixed(1)}deg)`, offset: 0.2, easing: token('--spring-lift') }, {}],
      { duration: 620, delay: HIT - 30 },
    );
    window.setTimeout(land, HIT);
  });

  /** A full card goes; a new one comes up from underneath. */
  function startAgain(calm: boolean) {
    theirs = true;
    const clear = () => {
      card.holes.forEach((hole) => hole.classList.remove('is-punched'));
      label();
      announce('A new card');
    };
    if (calm) return clear();
    busy = true;
    tilt.animate([{}, { transform: 'translate(40%, -26%) rotate(24deg) rotateY(60deg)', opacity: 0 }], { duration: 300, easing: 'ease-in' }).finished.catch(() => undefined).then(() => {
      clear();
      tilt.animate([{ transform: 'translateY(16%) translateZ(-160px) rotateX(38deg)', opacity: 0 }, {}], { duration: 420, easing: token('--ease-out') });
      busy = false;
    });
  }

  label();
  return { root, scrolledTo };
}
