import { el, prefersReducedMotion } from '../ui/dom';
import { scatter } from './punch-card';

// The paper that falls out of the step card: it drops, flutters, piles up on the ledge underneath, and can
// be knocked left and right with the mouse or a sideways swipe, off the ends too. A small simulation of
// circles, which sleeps as soon as everything lies still.

const GRAVITY = 2100;
/** How near the pointer has to pass, and the fastest it can knock. */
const REACH = 20;
const FASTEST = 1500;
/** Older clippings make room for new ones. */
const MOST = 36;

interface Clipping {
  node: HTMLElement;
  x: number;
  y: number;
  vx: number;
  vy: number;
  /** Half its height, lying down. */
  r: number;
  angle: number;
  /** Turning over as it falls; 0 lies flat. */
  tumble: number;
  spin: number;
  resting: boolean;
}

/** `stage` holds the card and, under it, the `shelf` its clippings land on. */
export function clippings(stage: HTMLElement, shelf: Element) {
  const pieces: Clipping[] = [];
  let ledge = { left: 0, right: 0, y: 0 };
  let running = 0;
  let last = 0;
  let still = 0;
  let made = 0;

  /** Finds the ledge. If the page has changed size, each clipping keeps its place along it. */
  function fit() {
    // Nothing to go by while the page isn't laid out.
    if (!stage.clientWidth) return;
    const box = stage.getBoundingClientRect();
    const { left, right, top } = shelf.getBoundingClientRect();
    const was = ledge;
    ledge = { left: left - box.left, right: right - box.left, y: top - box.top + 3 };
    for (const piece of pieces) {
      piece.x = ledge.left + ((piece.x - was.left) / (was.right - was.left)) * (ledge.right - ledge.left);
      piece.y += ledge.y - was.y;
      place(piece);
    }
  }

  const place = ({ node, x, y, angle, tumble }: Clipping, opacity = 1) => {
    node.style.transform = `translate(${x.toFixed(1)}px, ${y.toFixed(1)}px) translate(-50%, -50%) rotate(${angle.toFixed(1)}deg) rotateX(${tumble.toFixed(0)}deg)`;
    node.style.opacity = String(opacity);
  };

  function remove(piece: Clipping) {
    const index = pieces.indexOf(piece);
    if (index >= 0) pieces.splice(index, 1);
    piece.node.remove();
    wake();
  }

  function move(piece: Clipping, dt: number) {
    const before = piece.y + piece.r;
    piece.vy += GRAVITY * dt;
    piece.vy *= Math.exp(-1.6 * dt);
    piece.x += piece.vx * dt;
    piece.y += piece.vy * dt;
    piece.resting = false;
    const lands = piece.x > ledge.left && piece.x < ledge.right && before <= ledge.y + 8 && piece.y + piece.r >= ledge.y;
    if (!lands) {
      piece.angle += piece.spin * dt;
      piece.tumble += 520 * dt;
      return;
    }
    piece.y = ledge.y - piece.r;
    piece.vy = piece.vy > 160 ? -piece.vy * 0.3 : 0;
    piece.vx *= Math.exp(-3.4 * dt);
    piece.resting = true;
    // It rolls while it's quick, then settles on its long side, face up.
    piece.spin = (piece.vx / piece.r) * 57;
    const flat = Math.round((piece.angle - 90) / 180) * 180 + 90;
    if (Math.abs(piece.vx) > 60) piece.angle += piece.spin * dt;
    else piece.angle += (flat - piece.angle) * Math.min(1, 10 * dt);
    piece.tumble += (Math.round(piece.tumble / 360) * 360 - piece.tumble) * Math.min(1, 14 * dt);
  }

  function bump() {
    for (let i = 0; i < pieces.length; i += 1) {
      for (let j = i + 1; j < pieces.length; j += 1) {
        const [a, b] = [pieces[i], pieces[j]];
        const [dx, dy] = [b.x - a.x || 0.1, b.y - a.y];
        const apart = Math.hypot(dx, dy);
        const overlap = a.r + b.r - apart;
        if (overlap <= 0) continue;
        const [nx, ny] = [dx / apart, dy / apart];
        a.x -= nx * overlap * 0.5; b.x += nx * overlap * 0.5;
        if (!a.resting) a.y -= ny * overlap * 0.5;
        if (!b.resting) b.y += ny * overlap * 0.5;
        const closing = (a.vx - b.vx) * nx + (a.vy - b.vy) * ny;
        if (closing <= 0) continue;
        const push = closing * 0.62;
        a.vx -= push * nx; a.vy -= push * ny;
        b.vx += push * nx; b.vy += push * ny;
      }
    }
  }

  function tick(now: number) {
    const dt = Math.min(0.032, (now - last) / 1000 || 0.016);
    last = now;
    for (let half = 0; half < 2; half += 1) {
      pieces.forEach((piece) => move(piece, dt / 2));
      bump();
    }
    for (const piece of [...pieces]) {
      // Off the end of the ledge: gone by the time it reaches the next thing.
      const below = piece.y - ledge.y;
      if (below > 170) remove(piece);
      else place(piece, below > 10 ? 1 - below / 170 : 1);
    }
    still = pieces.every(({ vx, vy }) => Math.abs(vx) < 9 && Math.abs(vy) < 60) ? still + 1 : 0;
    running = still < 30 ? requestAnimationFrame(tick) : 0;
  }

  function wake() {
    still = 0;
    if (running || prefersReducedMotion()) return;
    last = performance.now();
    running = requestAnimationFrame(tick);
  }

  /** Lets `drawing` fall from the middle of `from`. */
  function drop(drawing: Node, from: Element, size: number) {
    fit();
    const box = stage.getBoundingClientRect();
    const hole = from.getBoundingClientRect();
    const n = (made += 1);
    const node = el('span', { class: 'clipping', 'aria-hidden': 'true', style: `width:${size.toFixed(1)}px` }, drawing);
    const piece: Clipping = {
      node, r: size * 0.37, x: hole.left + hole.width / 2 - box.left, y: hole.top + hole.height / 2 - box.top,
      vx: (scatter(n) - 0.5) * 170, vy: 30, angle: scatter(n + 0.5) * 60, tumble: 0, spin: (scatter(n + 0.7) - 0.5) * 420, resting: false,
    };
    stage.append(node);
    pieces.push(piece);
    if (pieces.length > MOST) remove(pieces[0]);
    if (prefersReducedMotion()) {
      piece.y = ledge.y - piece.r;
      piece.angle = 90;
      piece.resting = true;
    }
    place(piece);
    wake();
  }

  // ---------- Knocking them about ----------

  let hand: { x: number; y: number; at: number } | undefined;
  const reach = (event: PointerEvent) => {
    const box = stage.getBoundingClientRect();
    return { x: event.clientX - box.left, y: event.clientY - box.top, at: event.timeStamp };
  };
  const limit = (speed: number) => Math.max(-FASTEST, Math.min(FASTEST, speed));

  stage.addEventListener('pointermove', (event) => {
    const now = reach(event);
    const was = hand;
    hand = now;
    if (!was || !pieces.length || prefersReducedMotion()) return;
    const dt = Math.max(0.004, (now.at - was.at) / 1000);
    if (dt > 0.12) return;
    const speed = limit((now.x - was.x) / dt);
    if (Math.abs(speed) < 50) return;
    let hit = false;
    for (const piece of pieces) {
      // Anywhere along the way the pointer came: a quick swipe skips over whole clippings.
      const along = Math.max(0, Math.min(1, ((piece.x - was.x) * (now.x - was.x) + (piece.y - was.y) * (now.y - was.y)) / ((now.x - was.x) ** 2 + (now.y - was.y) ** 2 || 1)));
      const gap = Math.hypot(piece.x - (was.x + (now.x - was.x) * along), piece.y - (was.y + (now.y - was.y) * along));
      if (gap > piece.r + REACH) continue;
      hit = true;
      if (Math.abs(piece.vx) < Math.abs(speed) * 0.4 || piece.vx * speed < 0) piece.vx = speed * 0.4;
      if (piece.resting) piece.vy = -Math.min(420, 90 + Math.abs(speed) * 0.3);
      piece.spin = speed * 0.8;
    }
    if (hit) wake();
  });
  stage.addEventListener('pointerleave', () => { hand = undefined; });
  stage.addEventListener('pointercancel', () => { hand = undefined; });
  // A tap beside one flicks it away.
  stage.addEventListener('pointerdown', (event) => {
    const now = reach(event);
    hand = now;
    if (prefersReducedMotion()) return;
    for (const piece of pieces) {
      if (Math.hypot(piece.x - now.x, piece.y - now.y) > piece.r + REACH) continue;
      piece.vx = (piece.x < now.x ? -1 : 1) * 330;
      piece.vy = -380;
      wake();
    }
  });

  new ResizeObserver(() => {
    fit();
    if (pieces.length) wake();
  }).observe(stage);

  return { drop };
}
