import type { CardState, StampApi } from '../api';
import { stampCard } from '../ui/card';
import { header, signInBanner } from '../ui/components';
import { el } from '../ui/dom';
import { icon, panelTitle } from '../ui/icons';
import { howItWorks } from '../ui/sections';
import { navigate } from '../router';
import { footer, loading, mount } from './shared';

// `/` for someone with no cards yet: not at a counter, maybe never heard of JOEYY. One thing
// moves, and only when they ask: "Try a stamp" stamps a sample card with the same punch a real tap
// gets. Then the two ways on: find a place, or sign in to cards from another phone.

/** A sample card. It never touches the server and says it's a sample. */
function sampleCard(): CardState {
  return {
    business: { id: 'sample', name: 'Your first card', location: 'Any place with a JOEYY stand' },
    program: {
      versionId: 'sample',
      version: 1,
      requiredPunches: 6,
      rewardDescription: 'A treat on the house',
      theme: { lightPaper: '#FF8A4C', lightInk: '#26170F', darkPaper: '#5C2C20', darkInk: '#FFE6D5', typeface: 'rounded', artwork: 'cloud', punch: 'cup', allowsMotion: true },
    },
    card: { cardId: 'sample', punches: 3, requiredPunches: 6, status: 'active' },
    rewardsAvailable: [],
    recentVisits: [],
  };
}

/** The sample card and its one button. Each press adds a stamp; a full card starts again. */
function tryATap() {
  const slot = el('div', { class: 'try-card' });
  const note = el('p', { class: 'try-note', 'aria-live': 'polite' }, 'A sample card. Real stamps come from the stand at the counter.');
  const button = el('button', { class: 'button button-secondary try-button', type: 'button' }, icon('stamp', 20), 'Try a stamp');
  let stamps = 3;
  let page = stampCard(sampleCard(), { shown: stamps });
  slot.append(page.root);

  button.addEventListener('click', async () => {
    if (stamps === 6) {
      stamps = 0;
      page = stampCard(sampleCard(), { shown: 0 });
      slot.replaceChildren(page.root);
    }
    button.disabled = true;
    await page.stampIn(stamps);
    stamps += 1;
    if (stamps === 6) await page.celebrate();
    button.disabled = false;
    button.lastChild!.textContent = stamps === 6 ? 'Start again' : 'Stamp again';
    note.textContent = stamps === 6 ? 'A full card. Your reward is ready to use at the counter.' : 'At a real stand, your card opens and the stamp lands just like that.';
  });

  return el('section', { class: 'try', 'aria-label': 'Try a sample stamp' }, slot, el('div', { class: 'try-row' }, button, note));
}

/** For someone standing at a counter right now, who scrolled here instead of tapping. */
function atAStand() {
  return el(
    'section',
    { class: 'block panel', 'aria-labelledby': 'stand-title' },
    panelTitle('pin', 'At a JOEYY stand now?', 'stand-title'),
    el('p', { class: 'panel-note' }, 'Hold the top of your phone against the stand after you pay. Your card opens right here, with your first stamp on it.'),
  );
}

/** The way in for owners. Last, so it never gets between a customer and their card. */
function forOwners() {
  return el(
    'section',
    { class: 'block panel', 'aria-labelledby': 'owner-title' },
    panelTitle('stamp', 'Run a café?', 'owner-title'),
    el('p', { class: 'panel-note' }, 'Give your regulars a stamp card that lives on your counter. Make yours in a few minutes.'),
    el('a', { class: 'button button-secondary', href: '/business' }, 'Make your stamp card'),
  );
}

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
  mount(
    el(
      'main',
      { class: 'page page-home' },
      header(),
      el(
        'section',
        { class: 'hero' },
        el('h1', { class: 'headline' }, 'Coffee cards that fill themselves.'),
        el('p', { class: 'subline' }, 'Hold your phone near the stand at the counter and your stamp lands. No app and no sign-up.'),
      ),
      tryATap(),
      el('a', { class: 'button button-primary home-find', href: '/discover' }, 'Find a place near you'),
      // Someone with cards on another phone (or who just signed out) needs a way back in from here.
      el('section', { class: 'block' }, signInBanner(api, () => navigate('/c'), 'Already have cards?')),
      el('section', { class: 'block' }, howItWorks(true)),
      atAStand(),
      forOwners(),
      footer(),
    ),
  );
}
