import { navigate } from '../router';
import { stampCard } from '../ui/card';
import { el } from '../ui/dom';
import { homeFor, loadAccount } from './account';
import { firstDraft, previewState } from './card-form';
import { actions, ask, helpSheet, button, linkButton, page, panel, standArt } from './frame';
import { decided } from './undecided';

/** /business: what JOEYY is for someone who runs a café. A signed-in owner goes straight to their own pages. */
export async function landingScreen() {
  const account = await loadAccount().catch(() => null);
  if (account) {
    navigate(homeFor(account), { replace: true });
    return;
  }
  const sample = previewState(firstDraft(), 5);
  const card = stampCard(sample);
  let stamps = sample.card.punches;
  const tryIt = button('Try a stamp', async () => {
    tryIt.disabled = true;
    await card.stampIn(stamps);
    stamps += 1;
    if (stamps < sample.card.requiredPunches) {
      tryIt.disabled = false;
      return;
    }
    await card.celebrate();
    tryIt.textContent = 'Card full. That’s a reward!';
  }, 'secondary');

  const costs = [
    decided(['price'], (price) => el('div', {}, el('dt', {}, 'Every month'), el('dd', {}, price))),
    decided(['standCost'], (cost) => el('div', {}, el('dt', {}, 'The stand'), el('dd', {}, cost))),
    decided(['trial'], (trial) => el('div', {}, el('dt', {}, 'Free trial'), el('dd', {}, trial))),
    decided(['leaving'], (leaving) => el('div', {}, el('dt', {}, 'Leaving'), el('dd', {}, leaving))),
  ].filter((row) => row !== null);

  page({ name: 'landing', signIn: true },
    el('section', { class: 'own-hero' },
      el('h1', { class: 'headline' }, 'A stamp card that lives on your counter.'),
      el('p', { class: 'subline' }, 'Customers hold their phone near the stand and get a stamp. No app to download.'),
      linkButton('Make your card', '/business/make'),
      decided(['price', 'standCost'], (price, cost) => el('p', { class: 'own-price' }, price, ' a month. Stand ', cost, '.'))),
    standArt(true),
    el('section', { class: 'own-try', 'aria-labelledby': 'try-title' }, el('h2', { class: 'section-title', id: 'try-title' }, 'This is what they see'), card.root, tryIt),
    costs.length ? panel('What it costs', el('dl', { class: 'price-list' }, ...costs)) : null,
    panel('How it works', el('ol', { class: 'biz-steps' },
      el('li', {}, el('strong', {}, 'Make your card. '), 'It takes a few minutes, and you don’t need an account to try.'),
      el('li', {}, el('strong', {}, 'Get your stand. '), decided(['delivery'], (how) => el('span', {}, how, '. ')), 'Hold your phone on it once to link it.'),
      el('li', {}, el('strong', {}, 'Customers collect their own stamps. '), 'Your staff don’t have to stamp or scan anything.'))),
    panel('Fair questions',
      ask('Can people cheat?', 'Every stamp comes from your stand, so a screenshot or a shared link can’t add one. A tap doesn’t check that someone paid, so you can also make customers wait between stamps. That stops quick repeats, not everything.'),
      ask('Will it bring people back?', 'It gives regulars a reason to return, and shows you how many do. We can’t promise a number.'),
      decided(['offline'], (answer) => ask('What if our internet drops?', answer)),
      ask('Do you show me who my customers are?', 'No. You see counts, never names.')),
    actions(linkButton('Make your card', '/business/make'), button('Get help', helpSheet, 'quiet')));
}
