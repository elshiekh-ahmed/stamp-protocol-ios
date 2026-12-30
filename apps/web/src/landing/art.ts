import { el } from '../ui/dom';
import bigCup from './art/big-cup.webp';
import cardBlue from './art/card-blue.webp';
import cardCream from './art/card-cream.webp';
import cardGreen from './art/card-green.webp';
import cardYellow from './art/card-yellow.webp';
import counter from './art/counter.webp';
import counterPhone from './art/counter-phone.webp';
import flowers from './art/flowers.webp';
import lamp from './art/lamp.webp';
import phone from './art/phone.webp';
import plant from './art/plant.webp';
import regularCup from './art/regular-cup.webp';
import seal from './art/seal.webp';
import shelf from './art/shelf.webp';
import stand from './art/stand.webp';
import stools from './art/stools.webp';
import tearCream from './art/tear-cream.webp';
import tearNavy from './art/tear-navy.webp';
import tearPink from './art/tear-pink.webp';
import tearSage from './art/tear-sage.webp';
import tearSky from './art/tear-sky.webp';
import tearYellow from './art/tear-yellow.webp';
import treatBowl from './art/treat-bowl.webp';
import treatCone from './art/treat-cone.webp';
import treatCroissant from './art/treat-croissant.webp';
import treatCup from './art/treat-cup.webp';
import treatLoaf from './art/treat-loaf.webp';
import treatPot from './art/treat-pot.webp';
import treatTeapot from './art/treat-teapot.webp';
import wallet from './art/wallet.webp';
import waves from './art/waves.webp';

// The artwork of the landing page and Places: drawn, grainy prints from the design, on transparent paper. Anything that
// moves is a file of its own (a card, the regular's cup, the waves on the stand); landing.css puts it
// back in its place. The steam (three drawings in a strip) and the grain are in landing.css too, and the
// punch cards that change are drawn in punch-card.ts. Sizes are the files' own, so nothing jumps on load.

const ART = {
  bigCup: [bigCup, 940, 530],
  cardBlue: [cardBlue, 556, 477],
  cardCream: [cardCream, 521, 389],
  cardGreen: [cardGreen, 518, 384],
  cardYellow: [cardYellow, 556, 471],
  flowers: [flowers, 520, 620],
  lamp: [lamp, 380, 600],
  phone: [phone, 152, 280],
  plant: [plant, 540, 600],
  regularCup: [regularCup, 280, 172],
  seal: [seal, 360, 360],
  shelf: [shelf, 3600, 600],
  stand: [stand, 302, 418],
  stools: [stools, 3600, 600],
  tearCream: [tearCream, 3600, 88],
  tearNavy: [tearNavy, 3600, 88],
  tearPink: [tearPink, 3600, 88],
  tearSage: [tearSage, 3600, 88],
  tearSky: [tearSky, 3600, 88],
  tearYellow: [tearYellow, 3600, 88],
  treatBowl: [treatBowl, 460, 374],
  treatCone: [treatCone, 311, 409],
  treatCroissant: [treatCroissant, 460, 232],
  treatCup: [treatCup, 459, 267],
  treatLoaf: [treatLoaf, 460, 420],
  treatPot: [treatPot, 375, 460],
  treatTeapot: [treatTeapot, 456, 286],
  wallet: [wallet, 1000, 500],
  waves: [waves, 80, 140],
} as const;

export type Art = keyof typeof ART;

/** One piece of artwork. `alt` is empty when the words beside it already say it. */
export function art(name: Art, className: string, alt = '') {
  const [src, width, height] = ART[name];
  // What's on the counter is the first thing on the page, and so are the cards in Places; the rest waits until
  // it's near. So does the lamp: a narrow window has no room for it, and then it's never downloaded.
  const first = ['stand', 'waves', 'phone'].includes(name) || name.startsWith('treat');
  // `loading` before `src`: set after it, the browser has already started the download.
  return el('img', { class: className, alt, width, height, loading: first ? 'eager' : 'lazy', decoding: 'async', draggable: 'false', src });
}

/**
 * The counter. A phone shows only the end with the stand, so it gets a picture of that end alone: counter.webp from 1400px
 * across to its right edge. Change both together. landing.css puts it where that end would be.
 */
export function counterArt(className: string, alt: string) {
  const image = el('img', { class: className, alt, width: 3600, height: 1120, loading: 'eager', decoding: 'async', draggable: 'false' });
  const picture = el('picture', {}, el('source', { media: '(max-width: 700px)', srcset: counterPhone, width: 2200, height: 1120 }), image);
  // Last, so a browser that starts on it at once already knows about the phone's picture.
  image.src = counter;
  return picture;
}
