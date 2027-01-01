import '../styles/landing.css';
import type { StampApi } from '../api';
import { art, counterArt, type Art } from '../landing/art';
import { paperCard } from '../landing/card-3d';
import { clippings } from '../landing/clippings';
import { LOST_VISITS, lostCards } from '../landing/lost-cards';
import { followHeld, followScroll, markWhenSeen, playTo } from '../landing/motion';
import { roughBox } from '../landing/punch-card';
import { wallPrint } from '../landing/wall-print';
import { walletScene } from '../landing/wallet';
import { navigate } from '../router';
import { header, signInSheet } from '../ui/components';
import { el, svg } from '../ui/dom';
import { punchGroup } from '../ui/punch';
import { footer, loading, mount } from './shared';

// `/` for someone with no cards yet: not at a counter, maybe never heard of JOEYY. A cafe drawn as a
// printed poster, one sheet per idea: a print on the wall, a paper card to punch
// yourself, and after a drawer of lost ones, the wallet that turns into your phone. Loaded on its own (main.ts), so a
// tap at a stand never downloads it.

/** The card you punch yourself, and then see in the wallet. */
const LOCAL = { scene: 'local', punch: 'bean', total: 8 } as const;
const VISITS = LOCAL.total;
const PLACE = 'Your local';

/** Steam over a cup: three drawings of the same curls, flicked through like a flipbook. */
const steam = () => el('span', { class: 'steam' });

/** One sheet of the page. `is-*` sets its colour; `tear` is its torn top edge, over the sheet above. */
function sheet(name: string, tear: Art | null, attrs: Record<string, string>, ...children: (Node | null)[]) {
  return el('section', { class: `sheet-of is-${name}`, ...attrs }, tear && art(tear, 'tear'), ...children);
}

// ---------- The counter, and the print on the wall ----------

function hero(api: StampApi) {
  return sheet('hero', null, { 'aria-labelledby': 'headline' },
    art('lamp', 'lamp is-wide'),
    header({ corner: true }),
    el('div', { class: 'wrap hero-row' },
      el('div', { class: 'hero-words' },
        el('h1', { class: 'display', id: 'headline' }, 'Support local. ', el('br'), 'Get rewarded.'),
        signs(api)),
      el('div', { class: 'wall-frame' }, el('div', { class: 'wall-window' }, wallPrint()))),
    el('div', { class: 'counter scene' },
      counterArt('counter-art', 'A shop counter with flowers, croissants, an espresso machine, the joeyy tap stand and a plant'),
      markWhenSeen(art('waves', 'counter-waves')),
      art('phone', 'counter-phone')));
}

/** The two ways in, on the first screen: for someone who's a regular, and someone who has them. */
function signs(api: StampApi) {
  const sign = (tone: string, title: string, text: string, action: Node) =>
    el('div', { class: `sign is-${tone}` }, el('h2', { class: 'sign-title' }, title), el('p', { class: 'words' }, text), action);
  return el('div', { class: 'signs' },
    sign('plain', 'Got a regular spot?', 'Sign in to start earning rewards. We’ll make sure you never lose a card again.',
      el('button', { class: 'button button-secondary', type: 'button', onclick: () => signInSheet(api, () => navigate('/c'), 'save') }, 'Sign in')),
    sign('yellow', 'Run a local spot?', 'Give your regulars something to come back for. Make your card in about five minutes.',
      el('a', { class: 'button button-primary', href: '/business' }, 'Make your card')));
}

// ---------- How it works ----------

/** One paper card on a ledge, and the three things that happen to it. Scrolling punches every hole but the
    last, which is for whoever is reading. Each step is marked once the card has got that far. */
function steps() {
  const step = (reachedAt: number, title: string, text: string) => ({
    reachedAt,
    item: el('li', { class: 'step' },
      svg('svg', { class: 'step-mark', viewBox: '0 0 40 40', 'aria-hidden': 'true' }, punchGroup(LOCAL.punch, 'var(--print-navy)', 'var(--print-yellow)', '')),
      el('h3', { class: 'step-title' }, title), el('p', { class: 'words' }, text)),
  });
  const all = [
    step(1, 'Tap after you pay', 'Get your loyalty card in your digital wallet.'),
    step(2, 'Come back', 'Every visit is a hole punch closer to a reward.'),
    step(VISITS, 'Complete it', 'The last hole punch unlocks your reward. Go on, try it.'),
  ];
  const ledge = svg('svg', { class: 'step-ledge', viewBox: '0 0 400 22', preserveAspectRatio: 'none', 'aria-hidden': 'true' },
    svg('path', { d: roughBox(-20, 3, 440, 16, 2, 24, 1.3) }));
  const stage = el('div', { class: 'step-stage' });
  const { root, scrolledTo } = paperCard({
    ...LOCAL, upTo: VISITS - 1, turn: -14, drop: clippings(stage, ledge).drop,
    onCount: (count) => all.forEach(({ item, reachedAt }) => item.classList.toggle('is-reached', count >= reachedAt)),
  });
  stage.append(followScroll(root, scrolledTo), ledge);
  return sheet('steps', 'tearYellow', { 'aria-labelledby': 'steps-title' },
    el('h2', { class: 'visually-hidden', id: 'steps-title' }, 'How it works'),
    el('div', { class: 'wrap step-row' }, stage, el('ol', { class: 'step-list' }, ...all.map(({ item }) => item))));
}

// ---------- Using a reward ----------

/** Stars cross the phone without stopping. */
const marchingStars = () => el('div', { class: 'march' }, ...Array.from({ length: 6 }, () =>
  svg('svg', { class: 'march-star', viewBox: '0 0 40 40' }, punchGroup('star', 'var(--print-navy)', ''))));

/** A completed card, and the tap that claims its reward (the real screens are redeem.ts and staff.ts). */
function reward() {
  return sheet('reward', 'tearSage', { 'aria-labelledby': 'reward-title' },
    el('div', { class: 'wrap reward-row' },
      el('div', { class: 'reward-words' },
        el('h2', { class: 'display is-lines', id: 'reward-title' }, el('span', {}, 'You earned it. '), el('span', {}, 'Tap to claim it.')),
        el('p', { class: 'words' }, 'Completed your card? Press Use now, then tap.')),
      markWhenSeen(el('div', { class: 'reward-scene', 'aria-hidden': 'true' },
        el('div', { class: 'reward-phone' },
          el('p', { class: 'reward-place' }, PLACE),
          el('p', { class: 'reward-name' }, 'Reward unlocked'),
          el('p', { class: 'reward-how' }, 'Tap your phone on the stand to claim it.'),
          marchingStars(),
          el('p', { class: 'reward-count' }, `${VISITS} of ${VISITS}`),
          el('p', { class: 'reward-full' }, 'Card complete — this one’s yours.')),
        art('starSeal', 'reward-seal')), 0.5)));
}

// ---------- Where paper cards end up ----------

function lost() {
  const { drawer, note } = lostCards();
  return sheet('lost', 'tearCream', { 'aria-labelledby': 'lost-title' },
    el('div', { class: 'punched-edge' }),
    el('div', { class: 'wrap' },
      el('div', { class: 'lost-words' },
        el('h2', { class: 'display is-lines', id: 'lost-title' }, el('span', {}, 'Nine stamps in. '), el('span', {}, 'Then you lost it.')),
        el('p', { class: 'words' }, 'Paper punch cards go through the wash, to the dog, or into the drawer with the dead batteries.')),
      markWhenSeen(drawer, 0.35), // It can be taller than the screen.
      el('div', { class: 'drawer-foot' }, note,
        el('p', { class: 'drawer-sum' }, el('strong', {}, `${LOST_VISITS} visits in this drawer.`), ' Zero rewards.'))));
}

// ---------- Why, and the ways on ----------

/** The wallet you carry turns into the one on your phone, with the same three cards: one for each line of the headline. */
function inYourWallet() {
  const { scene, draw } = walletScene([
    // The one you punched above, full.
    { name: 'Morning stop', card: { ...LOCAL, punched: VISITS } },
    { name: 'Bakery', card: { scene: 'loaf', punch: 'bread', total: 6, punched: 2 } },
    { name: 'Weekend spot', card: { scene: 'boba', punch: 'heart', total: 10, punched: 7 } },
  ]);
  const held = el('div', { class: 'wallet-held' },
    el('div', { class: 'wrap wallet-row' },
      el('div', { class: 'wallet-words' },
        el('h2', { class: 'display is-lines', id: 'wallet-title' },
          el('span', {}, 'Your morning stop. '), el('span', {}, 'Your bakery. '), el('span', {}, 'Your weekend spot. '), el('span', { class: 'wallet-last' }, 'In your digital wallet.')),
        el('p', { class: 'words' }, 'Add a card once and it keeps itself up to date after every visit.')),
      scene));
  return followHeld(sheet('wallet', 'tearPink', { 'aria-labelledby': 'wallet-title' }, held), held, (done) => { playTo(held, done); draw(done); });
}

/** The page ends back at the counter, with something hot already on it. */
const lastCall = () => sheet('last', 'tearSky', { 'aria-labelledby': 'last-title' },
  art('flowers', 'flowers is-wide'),
  art('plant', 'plant is-wide'),
  markWhenSeen(el('div', { class: 'last-cup', 'aria-hidden': 'true' }, art('regularCup', 'regular-cup'), steam())),
  el('div', { class: 'wrap last-words' },
    el('h2', { class: 'display', id: 'last-title' }, 'We saved you a seat.'),
    el('a', { class: 'button button-primary', href: '/discover' }, 'Find a spot')),
  el('div', { class: 'stools' }, art('stools', 'scene')));

export async function homeScreen(api: StampApi) {
  try {
    const mine = await loading(api.myCards(), 'Loading…');
    if (mine.cards.length) {
      navigate('/c', { replace: true });
      return;
    }
  } catch {
    /* Offline: the introduction still makes sense. */
  }
  mount(el('main', { class: 'landing' }, hero(api), steps(), reward(), lost(), inYourWallet(), lastCall(), el('div', { class: 'wrap' }, footer())));
}
