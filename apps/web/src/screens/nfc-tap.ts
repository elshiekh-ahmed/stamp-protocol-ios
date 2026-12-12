import type { CardState } from '../api';
import { myCards, NfcError, tap, walletPassPath, type NfcCard } from '../nfc/client';
import { header, notice, platform } from '../ui/components';
import { announce, el, prefersReducedMotion } from '../ui/dom';
import { panelTitle } from '../ui/icons';
import { passportPage, type PassportView } from '../ui/passport';
import { applyMerchantTheme, clearMerchantTheme } from '../ui/theme';
import { footer, messagePage, mount, plural, skeletonPassport } from './shared';
import { navigate } from '../router';

// A stand programmed for the JOEYY app writes /tagtt?picc_data=…&cmac=… into its link. People who tap
// it without the app land here: the NFC backend checks the tap, adds the stamp to a guest card kept in
// this browser, and the card can be added to Apple Wallet, where it then updates itself after each tap.

const SAVED_CARD_PATH = '/card';

/** The card's page in this site's own look. The NFC backend has no colours or reward text yet, so these are fixed. */
function stateOf(card: NfcCard): CardState {
  return {
    business: { id: card.cafeId, name: card.cafeName, location: '' },
    program: {
      versionId: card.cafeId,
      version: 1,
      requiredPunches: card.target,
      rewardDescription: 'Your reward',
      theme: { lightPaper: '#F7EFD9', lightInk: '#2F241E', darkPaper: '#2F241E', darkInk: '#F7EFD9', typeface: 'serif', artwork: 'rail', allowsMotion: true },
    },
    card: { cardId: card.id, punches: card.stamps, requiredPunches: card.target, status: 'active' },
    rewardsAvailable: [],
  };
}

const cardArrived = () => new Promise((done) => window.setTimeout(done, prefersReducedMotion() ? 0 : 420));

function verifying() {
  clearMerchantTheme();
  mount(
    el(
      'main',
      { class: 'page page-verifying', 'aria-busy': 'true' },
      header(),
      el('section', { class: 'hero' }, el('h1', { class: 'headline' }, 'Adding your stamp…'), el('p', { class: 'subline' }, 'Keep this page open for a second.')),
      skeletonPassport(),
      footer(),
    ),
  );
}

async function addToWallet(card: NfcCard, button: HTMLButtonElement) {
  const label = button.textContent ?? 'Add to Apple Wallet';
  button.disabled = true;
  button.setAttribute('aria-busy', 'true');
  button.textContent = 'Adding…';
  try {
    // Opening the link makes Safari show Wallet's own Add screen.
    window.location.href = await walletPassPath(card.id);
  } catch (error) {
    notice(
      'Couldn’t create your Wallet card',
      error instanceof NfcError && error.status === 0 ? 'Check your connection and try again.' : 'Try again in a moment.',
    );
  } finally {
    // Safari stays on this page while Wallet's sheet opens, so the button must work again.
    window.setTimeout(() => {
      button.disabled = false;
      button.removeAttribute('aria-busy');
      button.textContent = label;
    }, 1500);
  }
}

function walletPanel(card: NfcCard) {
  const onIPhone = platform() === 'ios';
  const button = el('button', { class: 'button button-primary', type: 'button' }, 'Add to Apple Wallet');
  button.addEventListener('click', () => void addToWallet(card, button));
  return el(
    'section',
    { class: 'block panel save', 'aria-labelledby': 'wallet-title' },
    panelTitle('bookmark', 'Keep this card', 'wallet-title'),
    el('p', {}, onIPhone
      ? 'Add it to Apple Wallet. After that your card updates by itself every time you tap, with nothing to open.'
      : 'Apple Wallet cards work on iPhone. Tap the stand again on an iPhone to add this card to Wallet.'),
    onIPhone ? button : null,
  );
}

function cardPage(card: NfcCard, options: { headline: string; subline: string; justStamped?: boolean }): PassportView {
  const state = stateOf(card);
  applyMerchantTheme(state.program.theme);
  const newest = card.stamps - 1;
  const animate = Boolean(options.justStamped);
  const passport = passportPage(state, { justStamped: options.justStamped, shown: animate ? newest : card.stamps });
  mount(
    el(
      'main',
      { class: 'page' },
      header(),
      el('section', { class: 'hero' }, el('h1', { class: 'headline' }, options.headline), el('p', { class: 'subline' }, options.subline)),
      passport.root,
      walletPanel(card),
      footer(),
    ),
  );
  return passport;
}

function nextLine(card: NfcCard) {
  // A full card keeps its stamps until the next tap starts a new one.
  if (card.stamps >= card.target) return `Your card is full. Ask for your reward at the counter (${plural(card.rewardsAvailable, 'reward', 'rewards')} earned).`;
  return `${plural(card.target - card.stamps, 'more stamp', 'more stamps')} to your reward.`;
}

function problem(error: unknown, retry: () => void) {
  clearMerchantTheme();
  const status = error instanceof NfcError ? error.status : 0;
  const open = { label: 'Your saved card', href: SAVED_CARD_PATH };
  if (status === 409 && error instanceof NfcError && /not been linked/i.test(error.message)) {
    messagePage({ drawing: 'signal', headline: 'This stand isn’t set up yet', message: 'The cafe still needs to finish setting it up. Your stamp wasn’t added.', action: { label: 'Back to JOEYY', href: '/' } });
  } else if (status === 409) {
    messagePage({ drawing: 'signal', headline: 'This tap was already used', message: 'Each tap works once. Hold your phone to the stand again for a new stamp.', action: open, secondary: { label: 'Back to JOEYY', href: '/' } });
  } else if (status === 400 || status === 422) {
    messagePage({ drawing: 'signal', headline: 'We couldn’t read this stand', message: 'Hold your phone to the stand again. If it keeps happening, tell the cafe.', action: { label: 'Back to JOEYY', href: '/' } });
  } else if (status === 429) {
    messagePage({ drawing: 'signal', headline: 'Lots of taps right now', message: 'Wait a minute, then hold your phone to the stand again.', action: { label: 'Try again', onClick: retry } });
  } else {
    messagePage({
      drawing: 'signal',
      headline: status === 0 ? 'No connection' : 'Something went wrong',
      message: 'Your stamp wasn’t added yet. Check your signal, then try again.',
      action: { label: 'Try again', onClick: retry },
      secondary: open,
    });
  }
}

/** Called for a stand link that carries picc_data. */
export async function nfcTapScreen() {
  // The address the stand wrote. It is used once; the server checks it, never this page.
  const url = window.location.href;
  // Sent again on "Try again": if the first request got through, the server returns the same stamp.
  const requestId = crypto.randomUUID();
  const run = async () => {
    verifying();
    let result: { card: NfcCard; duplicate: boolean };
    try {
      result = await tap(url, requestId);
    } catch (error) {
      problem(error, () => void run());
      return;
    }
    // Drop the one-use link from the address bar, so a reload shows the saved card instead.
    history.replaceState(history.state, '', SAVED_CARD_PATH);
    const { card, duplicate } = result;
    const passport = cardPage(card, {
      justStamped: !duplicate,
      headline: duplicate ? 'Your stamp is already added' : `Stamp ${card.stamps} added at ${card.cafeName}`,
      subline: nextLine(card),
    });
    if (!duplicate) {
      await cardArrived();
      await passport.stampIn(card.stamps - 1);
    }
    announce(`Stamp added. ${card.stamps} of ${card.target}.`);
  };
  await run();
}

/** The card this browser already has, for a reload or a return visit. */
export async function nfcSavedCardScreen() {
  verifying();
  let cards: NfcCard[];
  try {
    cards = await myCards();
  } catch (error) {
    problem(error, () => void nfcSavedCardScreen());
    return;
  }
  const card = cards[0];
  if (!card) {
    clearMerchantTheme();
    messagePage({
      drawing: 'signal',
      headline: 'No card yet',
      message: 'Hold your phone to a JOEYY stand to add your first stamp.',
      action: { label: 'Back to JOEYY', onClick: () => navigate('/') },
    });
    return;
  }
  cardPage(card, { headline: `Your card at ${card.cafeName}`, subline: nextLine(card) });
}
