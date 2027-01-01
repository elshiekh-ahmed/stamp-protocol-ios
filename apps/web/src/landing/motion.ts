import { prefersReducedMotion } from '../ui/dom';

// Two scenes on the landing page run on scrolling, not on a clock: how a card works, and the wallet. They
// move on as you scroll down and back as you scroll up (holes in the card stay), so nobody can arrive after they have played. The
// wallet has more to tell, so it's held on screen while the page scrolls by, and it follows the scrolling at its own pace: a flick doesn't rush it, and it
// never holds the page back. With Reduce Motion on, everything is simply in place.

/** Where a scene's bottom edge is when it starts and when it's done, as a share of the screen's height. */
const STARTS = 1.1;
const DONE = 0.6;
/** A tall scene is done sooner: while its top is still this far down the screen. */
const CLEAR = 0.14;
/** A held scene is done with this much of its scrolling, so the end stays a moment. */
const HOLD = 0.88;
/** A held scene takes at least this long from start to end, however fast the page goes, and trails a slow scroll by about
    this much, which takes the jerks out. In milliseconds. */
const FASTEST = 2200;
const TRAIL = 110;

/** Puts a scene `done` of the way through, 0 to 1. */
type Show = (done: number) => void;

/** Weak, so a page that's been left can be cleared away with its scenes. */
const scenes = new WeakMap<Element, { follow: Show; held?: HTMLElement; shown?: number }>();
const near = new Set<Element>();
let frame = 0;
let lastFrame = 0;

function progress(scene: Element, held?: HTMLElement) {
  const { top, bottom, height } = scene.getBoundingClientRect();
  if (held) {
    // On a screen too short to hold it, it runs while it scrolls past instead.
    const travel = height - Math.min(held.offsetHeight, window.innerHeight);
    return travel > 0 ? -top / (travel * HOLD) : 1;
  }
  const end = Math.min(0.95, Math.max(DONE, CLEAR + height / window.innerHeight));
  return (STARTS - bottom / window.innerHeight) / (STARTS - end);
}

/** Moves a scene to where the scrolling is, or `passed` milliseconds closer to it. Says if it still has some way to go. */
function show(scene: Element, passed = 0) {
  const found = scenes.get(scene);
  if (!found) return false;
  const goal = prefersReducedMotion() ? 1 : Math.min(1, Math.max(0, progress(scene, found.held)));
  const { held, shown = goal } = found;
  const gap = goal - shown;
  // Off screen, there's nobody to play it for: it's put in its place.
  const arrived = !held || !near.has(scene) || prefersReducedMotion() || Math.abs(gap) < 0.001;
  const step = Math.min(Math.abs(gap) * (1 - Math.exp(-passed / TRAIL)), passed / FASTEST);
  found.shown = arrived ? goal : shown + Math.sign(gap) * step;
  found.follow(found.shown);
  return !arrived;
}

function update() {
  if (frame || !near.size) return;
  frame = requestAnimationFrame((now) => {
    frame = 0;
    // After a rest, or a stall, one ordinary frame has passed.
    const passed = now - lastFrame < 100 ? now - lastFrame : 16;
    lastFrame = now;
    const moving = [...near].map((scene) => show(scene, passed));
    if (moving.includes(true)) update();
  });
}

window.addEventListener('scroll', update, { passive: true });
window.addEventListener('resize', update, { passive: true });

// Only scenes on or near the screen are worked out. One that leaves is set to its start or its end.
const nearby = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) {
    if (isIntersecting) near.add(target);
    else near.delete(target);
    if (show(target)) update();
  }
}, { rootMargin: '25%' });

/** Calls `follow` with how far through `scene` the scrolling is. */
export function followScroll<T extends HTMLElement>(scene: T, follow: Show) {
  scenes.set(scene, { follow });
  nearby.observe(scene);
  return scene;
}

/** The same for `held`, which stays on screen while `track`, the taller thing around it, scrolls by. */
export function followHeld<T extends HTMLElement>(track: T, held: HTMLElement, follow: Show) {
  scenes.set(track, { follow, held });
  nearby.observe(track);
  return track;
}

/** Puts the CSS animations inside `scene` `done` of the way through. landing.css holds them (`paused`), each a second long. */
export function playTo(scene: HTMLElement, done: number) {
  for (const animation of scene.getAnimations({ subtree: true })) animation.currentTime = done * 1000;
}

/** Marks `node` with `is-seen` once `share` of it is on screen: for something that plays without scrolling. */
export function markWhenSeen<T extends HTMLElement>(node: T, share = 0.9) { // Not 1: rounding can leave a sliver outside for good.
  const arrival = new IntersectionObserver(([{ isIntersecting }]) => {
    if (!isIntersecting) return;
    node.classList.add('is-seen');
    arrival.disconnect();
  }, { threshold: share });
  arrival.observe(node);
  return node;
}
