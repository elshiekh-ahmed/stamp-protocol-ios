import { prefersReducedMotion } from '../ui/dom';

// Two scenes on the landing page run on scrolling, not on a clock: how a card works, and the wallet. They
// move on as you scroll down and back as you scroll up (holes in the card stay), so nobody can arrive after they have played. With
// Reduce Motion on, everything is simply in place.

/** Where a scene's bottom edge is when it starts and when it's done, as a share of the screen's height. */
const STARTS = 1.1;
const DONE = 0.6;
/** A tall scene is done sooner: while its top is still this far down the screen. */
const CLEAR = 0.14;

/** Puts a scene `done` of the way through, 0 to 1. */
type Show = (done: number) => void;

/** Weak, so a page that's been left can be cleared away with its scenes. */
const scenes = new WeakMap<Element, Show>();
const near = new Set<Element>();
let frame = 0;

function show(scene: Element) {
  if (prefersReducedMotion()) return scenes.get(scene)?.(1);
  const { bottom, height } = scene.getBoundingClientRect();
  const end = Math.min(0.95, Math.max(DONE, CLEAR + height / window.innerHeight));
  scenes.get(scene)?.(Math.min(1, Math.max(0, (STARTS - bottom / window.innerHeight) / (STARTS - end))));
}

function update() {
  if (!frame && near.size) frame = requestAnimationFrame(() => { frame = 0; near.forEach(show); });
}

window.addEventListener('scroll', update, { passive: true });
window.addEventListener('resize', update, { passive: true });

// Only scenes on or near the screen are worked out. One that leaves is set to its start or its end.
const nearby = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) {
    if (isIntersecting) near.add(target);
    else near.delete(target);
    show(target);
  }
}, { rootMargin: '25%' });

/** Calls `follow` with how far through `scene` the scrolling is. */
export function followScroll<T extends HTMLElement>(scene: T, follow: Show) {
  scenes.set(scene, follow);
  nearby.observe(scene);
  return scene;
}

/** Ties the CSS animations inside `scene` to scrolling. landing.css holds them (`paused`); this moves them on. */
export const playOnScroll = <T extends HTMLElement>(scene: T) => followScroll(scene, (done) => {
  const animations = scene.getAnimations({ subtree: true });
  const length = Math.max(0, ...animations.map((animation) => Number(animation.effect?.getComputedTiming().endTime)));
  for (const animation of animations) animation.currentTime = done * length;
});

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
