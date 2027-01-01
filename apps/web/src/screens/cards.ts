import { ApiError, type CardState, type StampApi } from '../api';
import { cardBar, cardLink, isSpent, poster } from '../ui/card';
import { header, identityNote, notice, rewardTicket, signInBanner, toast } from '../ui/components';
import { el } from '../ui/dom';
import { emptyState } from '../ui/placeholders';
import { howItWorks } from '../ui/sections';
import { navigate } from '../router';
import { startRedeem } from './redeem';
import { cardPage, footer, loading, messagePage, mount, plural, welcomeBack } from './shared';

function offline(retry: () => void) {
  messagePage({
    drawing: 'signal',
    headline: 'No connection',
    message: 'Your cards are safe. Check your signal and try again.',
    action: { label: 'Try again', onClick: retry },
  });
}

/** Every card as a bar. "Edit order" adds up and down buttons, and saves each move. */
function allCards(api: StampApi, cards: CardState[]) {
  const order = [...cards];
  const list = el('ul', { class: 'card-bars' });
  const edit = el('button', { class: 'link-button', type: 'button', 'aria-pressed': 'false' }, 'Edit order');
  let editing = false;
  // One save at a time, so the last move is the one the server keeps.
  let saving = Promise.resolve();

  const move = (from: number, by: number) => {
    const [state] = order.splice(from, 1);
    order.splice(from + by, 0, state);
    draw();
    // Keep the finger's place: the same button on the card that moved, or its other one at an end.
    const row = list.children[from + by];
    const same = row.querySelector<HTMLButtonElement>(by < 0 ? '.is-up' : '.is-down');
    (same?.disabled ? row.querySelector<HTMLButtonElement>('button:not(:disabled)') : same)?.focus();
    const ids = order.map(({ business }) => business.id);
    saving = saving.then(() => api.reorderCards(ids)).catch(() => toast('Couldn’t save the new order. Try again.'));
  };
  const mover = (index: number, by: number, name: string) =>
    el('button', {
      class: `move ${by < 0 ? 'is-up' : 'is-down'}`, type: 'button', disabled: !order[index + by],
      'aria-label': `Move ${name} ${by < 0 ? 'up' : 'down'}`, onclick: () => move(index, by),
    });
  const draw = () => list.replaceChildren(...order.map((state, index) =>
    el('li', { class: 'card-bar-row' }, cardBar(state),
      ...(editing ? [mover(index, -1, state.business.name), mover(index, 1, state.business.name)] : []))));
  edit.addEventListener('click', () => {
    editing = !editing;
    edit.textContent = editing ? 'Done' : 'Edit order';
    edit.setAttribute('aria-pressed', String(editing));
    draw();
  });
  draw();
  return el('section', { class: 'block', 'aria-labelledby': 'all-title' },
    el('div', { class: 'section-head' }, el('h2', { class: 'section-title', id: 'all-title' }, 'All cards'), order.length > 1 ? edit : null),
    list);
}

/** How close a card is to its reward: the closest leads the posters, and a spent card is back at the start. */
const progress = (state: CardState) =>
  (state.rewardsAvailable.length ? 2 : isSpent(state) ? 0 : state.card.punches / state.card.requiredPunches);

export async function cardsScreen(api: StampApi, open?: string) {
  let data;
  try {
    data = await loading(api.myCards(), 'Loading your cards…');
  } catch {
    offline(() => void cardsScreen(api, open));
    return;
  }

  const opened = data.cards.find(({ business }) => business.id === open);
  if (opened) {
    cardPage(api, opened, { identity: data.identity });
    return;
  }

  if (!data.cards.length) {
    mount(
      el(
        'main',
        { class: 'page page-empty' },
        header(),
        el('section', { class: 'hero' }, el('h1', { class: 'headline' }, 'Your cards')),
        emptyState({
          title: 'No cards yet',
          text: 'Hold your phone near a JOEYY stand at the counter to start your first card. Then add it to your digital wallet to keep it with you.',
          action: { label: 'Find a place', href: '/discover' },
        }),
        el('section', { class: 'block' }, signInBanner(api, () => void cardsScreen(api), 'Cards on another phone?')),
        el('section', { class: 'block' }, howItWorks(true)),
        footer(),
      ),
    );
    return;
  }

  const ready = data.cards.reduce((sum, state) => sum + state.rewardsAvailable.length, 0);
  const closest = [...data.cards].sort((a, b) => progress(b) - progress(a)).slice(0, 5);
  mount(
    el(
      'main',
      { class: 'page page-list' },
      header(),
      el('section', { class: 'hero' },
        el('h1', { class: 'headline' }, 'Your cards'),
        ready
          ? el('p', { class: 'subline' }, el('a', { class: 'ready-link', href: '/rewards' }, plural(ready, 'reward is ready', 'rewards are ready')))
          : el('p', { class: 'subline' }, plural(data.cards.length, 'place', 'places'))),
      el('ul', { class: 'posters', 'aria-label': 'Closest to a reward' }, ...closest.map((state) =>
        el('li', {}, el('a', { class: 'poster-link', href: cardLink(state) }, poster(state))))),
      allCards(api, data.cards),
      el('section', { class: 'save' }, identityNote(api, data.identity, () => void cardsScreen(api))),
      footer(),
    ),
  );
}

/** /rewards: every reward ready to use, wherever it was earned. */
export async function rewardsScreen(api: StampApi) {
  let cards;
  try {
    ({ cards } = await loading(api.myCards(), 'Loading your rewards…'));
  } catch {
    offline(() => void rewardsScreen(api));
    return;
  }
  const tickets = cards.flatMap((state) => state.rewardsAvailable.map((reward) =>
    rewardTicket(reward, () => startRedeem(api, state, reward), state.business.name)));
  mount(
    el(
      'main',
      { class: 'page page-rewards' },
      header(),
      el('section', { class: 'hero' },
        el('h1', { class: 'headline' }, 'Rewards'),
        tickets.length ? el('p', { class: 'subline' }, 'Press Use now when you’re at the counter.') : null),
      tickets.length
        ? el('section', { class: 'rewards', 'aria-label': 'Ready to use' }, ...tickets)
        : emptyState({
            title: 'No rewards yet',
            text: 'Complete a card and your reward waits here until you’re ready.',
            action: cards.length ? { label: 'Open your cards', href: '/c' } : { label: 'Find a place', href: '/discover' },
          }),
      footer(),
    ),
  );
}

export function legalScreen(kind: 'privacy' | 'terms') {
  messagePage({
    drawing: 'page',
    headline: kind === 'privacy' ? 'Privacy' : 'Terms',
    message: kind === 'privacy'
      ? 'The full policy comes before launch. JOEYY keeps a random ID for your stamps, plus your number or Apple or Google email if you sign in. Businesses see visits, never your name, email or number.'
      : 'The full terms come before launch. Each business sets and honours its own rewards.',
    action: { label: 'Open your cards', href: '/c' },
  });
}

/** /w/:token, the "Open my JOEYY card" link on the back of a Wallet pass. */
export async function walletRestoreScreen(api: StampApi, token: string) {
  // "Use my reward" on the pass is this same link with ?use=reward.
  const useReward = new URLSearchParams(window.location.search).get('use') === 'reward';
  try {
    const result = await loading(api.restoreFromPass(token), 'Opening your card…');
    const businessId = result.businessId;
    if (!businessId) {
      navigate('/c', { replace: true });
      return;
    }
    const state = await api.card(businessId);
    history.replaceState(null, '', `/c?open=${encodeURIComponent(businessId)}`);
    const reward = useReward ? state.rewardsAvailable[0] : undefined;
    cardPage(api, state, {
      identity: result.identity,
      fromPass: true,
      headline: reward ? 'Use your reward' : `Your ${state.business.name} card is back`,
      subline: reward
        ? `${reward.rewardDescription} at ${state.business.name}. Start when you’re at the counter.`
        : 'This browser is signed in now. Your next stamp lands right here.',
    });
    if (reward) startRedeem(api, state, reward);
    else if (useReward) {
      notice('This reward has been used', 'Your card below is up to date. Update your Wallet card to clear the reward from it.', 'See my card');
    }
  } catch (error) {
    const offline = error instanceof ApiError && error.code === 'offline';
    messagePage({
      drawing: offline ? 'signal' : 'stand',
      headline: offline ? 'No connection' : 'This link no longer works',
      message: offline
        ? 'Check your signal, then try the link again.'
        : 'Your card is safe. Hold your phone near the JOEYY stand at the counter to open it, or sign in from Your cards.',
      action: offline
        ? { label: 'Try again', onClick: () => void walletRestoreScreen(api, token) }
        : { label: 'Open your cards', href: '/c' },
    });
  }
}

/**
 * /signed-in?next=/c/norema: where the backend sends the diner back after Apple or Google
 * (docs/identity-and-api.md). Shows what came over, like any other sign-in. `error` is set when
 * the diner cancelled or the provider refused.
 */
export async function signedInScreen(api: StampApi, query: URLSearchParams) {
  const asked = query.get('next') ?? '';
  // Only a card page: never a redirect to anywhere the query names.
  const next = /^\/c(\/[\w-]+)?$/.test(asked) ? asked : '/c';
  const error = query.get('error');
  if (error) {
    navigate(next, { replace: true });
    if (error !== 'cancelled') notice('Couldn’t sign you in', 'Try again, or use your mobile number.');
    return;
  }
  let result;
  try {
    result = await api.providerSignInResult();
  } catch {
    navigate(next, { replace: true });
    return;
  }
  const businessId = /^\/c\/([\w-]+)$/.exec(next)?.[1];
  if (businessId && (result.moved.length || result.restoredCards)) {
    await welcomeBack(api, businessId, result);
    return;
  }
  navigate(next, { replace: true });
  toast('Signed in. Your cards are saved.');
}
