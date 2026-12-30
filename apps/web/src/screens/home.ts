import '../styles/landing.css';
import type { StampApi } from '../api';
import { art, counterArt, type Art } from '../landing/art';
import { paperCard } from '../landing/card-3d';
import { clippings } from '../landing/clippings';
import { LOST_VISITS, lostCards } from '../landing/lost-cards';
import { followScroll, markWhenSeen, playOnScroll } from '../landing/motion';
import { punchCard, roughBox, type CardOptions } from '../landing/punch-card';
import { wallPrint } from '../landing/wall-print';
import { navigate } from '../router';
import { header, signInSheet } from '../ui/components';
import { el, svg } from '../ui/dom';
import { punchGroup } from '../ui/punch';
import { footer, loading, mount } from './shared';

// `/` for someone with no cards yet: not at a counter, maybe never heard of JOEYY. A cafe drawn as a
// printed poster, one sheet per idea: a print on the wall, a paper card to punch
// yourself, and after a drawer of lost ones it ends in the wallet. Loaded on its own (main.ts), so a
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
      counterArt('counter-art', 'A cafe counter with flowers, croissants, an espresso machine, the joeyy tap stand and a plant'),
      markWhenSeen(art('waves', 'counter-waves')),
      art('phone', 'counter-phone')));
}

/** The two ways in, on the first screen: for someone who drinks the coffee, and someone who makes it. */
function signs(api: StampApi) {
  const sign = (tone: string, title: string, text: string, action: Node) =>
    el('div', { class: `sign is-${tone}` }, el('h2', { class: 'sign-title' }, title), el('p', { class: 'words' }, text), action);
  return el('div', { class: 'signs' },
    sign('plain', 'Want to start collecting?', 'Sign in to start earning rewards. We’ll make sure you never lose a card again.',
      el('button', { class: 'button button-secondary', type: 'button', onclick: () => signInSheet(api, () => navigate('/c'), 'save') }, 'Sign in')),
    sign('yellow', 'Run a cafe?', 'Give your regulars something to come back for. Make your card in about five minutes.',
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
    step(VISITS, 'Fill it', 'The last hole punch is your free coffee. Go on, try it.'),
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

const clockFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit', second: '2-digit' });

/** Cups cross the screen without stopping, so a screenshot can't pass for the real thing. */
const marchingCups = () => el('div', { class: 'march' }, ...Array.from({ length: 6 }, () =>
  svg('svg', { class: 'march-cup', viewBox: '0 0 60 44' },
    svg('path', { d: 'M2 2h42v20a18 18 0 0 1-18 18h-6A18 18 0 0 1 2 22z' }),
    svg('circle', { cx: 45, cy: 16, r: 10 }))));

function reward() {
  // The same signs of life as the real screen (staff.ts): a running clock, something moving, a code.
  const clock = el('p', { class: 'reward-clock' }, clockFormat.format(new Date()));
  const timer = window.setInterval(() => {
    if (clock.isConnected) clock.textContent = clockFormat.format(new Date());
    else window.clearInterval(timer);
  }, 1000);
  return sheet('reward', 'tearSage', { 'aria-labelledby': 'reward-title' },
    el('div', { class: 'wrap reward-row' },
      el('div', { class: 'reward-words' },
        el('h2', { class: 'display', id: 'reward-title' }, 'Show\u00a0this. Get your coffee.'),
        el('p', { class: 'words' }, 'Tap the stand once more and your phone shows a live screen. The clock runs and the colour changes daily, so the staff know it’s real.')),
      el('div', { class: 'reward-scene', 'aria-hidden': 'true' },
        el('div', { class: 'big-cup' }, art('bigCup', 'big-cup-art'), steam()),
        el('div', { class: 'reward-phone' },
          el('p', { class: 'reward-place' }, PLACE),
          el('p', { class: 'reward-name' }, 'A free coffee'),
          el('p', { class: 'reward-used' }, 'Reward used. Please hand it over.'),
          marchingCups(),
          clock,
          el('p', { class: 'reward-code' }, 'Code J7K2. Today is red.')))));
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
        el('p', { class: 'drawer-sum' }, el('strong', {}, `${LOST_VISITS} visits in this drawer.`), ' No free coffees.'))));
}

// ---------- Why, and the ways on ----------

function inYourWallet() {
  // The card from "How it works", full: the last one in.
  const punchedCard = punchCard({ ...LOCAL, punched: VISITS }).root;
  punchedCard.classList.add('wallet-card', 'is-full');
  return sheet('wallet', 'tearPink', { 'aria-labelledby': 'wallet-title' },
  el('div', { class: 'wrap wallet-row' },
    playOnScroll(el('div', { class: 'wallet', role: 'img', 'aria-label': 'A wallet of punch cards, with a full one going in at the front' },
      art('cardBlue', 'wallet-card is-blue'), art('cardCream', 'wallet-card is-cream'),
      art('cardYellow', 'wallet-card is-yellow'), art('cardGreen', 'wallet-card is-green'),
      punchedCard,
      art('wallet', 'wallet-front'))),
    el('div', { class: 'wallet-words' },
      el('h2', { class: 'display is-lines', id: 'wallet-title' }, el('span', {}, 'Your cards live '), el('span', {}, 'in your digital wallet.')),
      el('p', { class: 'words' }, 'Add a card once and it keeps itself up to date after every visit. One less thing to lose.'))));
}

/** A phone with its digital wallet open: a card for each place, the last one in full. */
function phoneWallet() {
  const pass = (tone: string, place: string, card: CardOptions) =>
    el('div', { class: `pass is-${tone}` },
      el('p', { class: 'pass-name' }, el('strong', {}, place), el('span', {}, `${card.punched} of ${card.total}`)),
      punchCard(card).root);
  return el('div', { class: 'pass-phone', role: 'img', 'aria-label': 'A phone with three cards in its digital wallet: a coffee place, a bakery and a Sunday spot' },
    el('p', { class: 'pass-title' }, 'Wallet'),
    pass('sky', 'Coffee place', { scene: 'cup', punch: 'bean', total: 8, punched: 6 }),
    pass('yellow', 'Bakery', { scene: 'loaf', punch: 'bread', total: 6, punched: 2 }),
    pass('pink', 'Sunday spot', { scene: 'teapot', punch: 'leaf', total: 10, punched: 7 }));
}

const places = () => sheet('places', 'tearNavy', { 'aria-labelledby': 'places-title' },
  el('div', { class: 'wrap places-row' },
    el('div', { class: 'places-words' },
      el('h2', { class: 'display is-lines', id: 'places-title' }, el('span', {}, 'Your coffee place. '), el('span', {}, 'Your bakery. '), el('span', {}, 'Your Sunday spot.')),
      el('p', { class: 'words' }, 'Each one has its own card and its own reward, all right there in your digital wallet.')),
    phoneWallet()),
  // The bright cup is the regular: it comes back to its place on the shelf.
  markWhenSeen(el('div', { class: 'shelf', role: 'img', 'aria-label': 'A shelf of matching dark cups with one bright cup steaming' },
    el('div', { class: 'scene' }, art('shelf', 'shelf-art'), art('regularCup', 'regular-cup'), steam()))));

/** The page ends back at the counter. */
const lastCall = () => sheet('last', 'tearSky', { 'aria-labelledby': 'last-title' },
  art('flowers', 'flowers is-wide'),
  art('plant', 'plant is-wide'),
  el('div', { class: 'wrap last-words' },
    el('h2', { class: 'display', id: 'last-title' }, 'We saved you a seat.'),
    el('a', { class: 'button button-primary', href: '/discover' }, 'Find a cafe')),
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
  mount(el('main', { class: 'landing' }, hero(api), steps(), reward(), lost(), inYourWallet(), places(), lastCall(), el('div', { class: 'wrap' }, footer())));
}
