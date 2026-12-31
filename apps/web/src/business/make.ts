import { navigate } from '../router';
import { openSheet, toast } from '../ui/components';
import { announce, busy, el, haptic } from '../ui/dom';
import { punchMark, punchOf } from '../ui/punch';
import { currentDraft, forgetDraft, homeFor, keepDraft, loadAccount, openAccount, partnerApi, problemText, restoreDraft, saveBusiness, signedIn } from './account';
import { PartnerError } from './api';
import { draftFrom, ideas, LIMITS, lookFields, PLACES, placeTheme, preview, programInput, stepper, textField, type Draft } from './card-form';
import { actions, button, head, linkButton, page, stages } from './frame';

const isDemo = import.meta.env.VITE_MODE === 'demo';

// ---------- The questions, with the card filling in beside them ----------

/** Name, place, reward, stamps and look. `changed` runs after every change. */
function cardFields(draft: Draft, changed: () => void) {
  const reward = textField('What do regulars get?', draft.reward, (value) => { draft.reward = value; changed(); }, { max: LIMITS.reward });
  const rewardInput = reward.querySelector('input')!;
  const looks = el('div', { class: 'look-slot' });
  const drawLooks = () => looks.replaceChildren(...lookFields(draft, changed));
  drawLooks();
  const root = el('div', { class: 'own-fields' },
    textField('Name of your place', draft.name, (value) => { draft.name = value; changed(); }, { max: LIMITS.name, placeholder: 'Juniper Coffee', autocomplete: 'organization' }),
    textField('Neighbourhood and city', draft.location, (value) => { draft.location = value; changed(); }, { max: LIMITS.location, placeholder: 'Capitol Hill, Seattle' }),
    reward,
    ideas(() => rewardInput, (value) => { draft.reward = value; changed(); }),
    stepper({
      label: 'Stamps to fill a card', value: draft.punches, ...LIMITS.punches, unit: 'stamps',
      help: (count) => `One free after ${count} paid is about ${Math.round(100 / (count + 1))}% of those items at menu price. What it costs you to make is lower.`,
      onChange: (value) => { draft.punches = value; changed(); },
    }),
    el('details', { class: 'ask' }, el('summary', {}, 'Change the look'), looks));
  return { root, rewardInput, drawLooks };
}

/** What still has to be filled in, or nothing. */
const missing = (draft: Draft) => (!draft.name.trim() ? 'Add the name of your place.' : !draft.reward.trim() ? 'Add the reward customers earn.' : '');

const cardBeside = (draft: Draft, tag?: string) => {
  const card = preview(draft);
  return { ...card, side: el('div', { class: 'own-pinned own-side' }, card.root, tag ? el('span', { class: 'example-tag' }, tag) : null) };
};

/** /business/make: a finished card to change, before any account. */
export async function makeScreen() {
  const account = await loadAccount().catch(() => null);
  if (account?.program) {
    navigate('/business/card', { replace: true });
    return;
  }
  const draft = currentDraft(account?.business ?? null);
  const card = cardBeside(draft, 'Example card');
  const error = el('p', { class: 'field-error', role: 'alert' });
  const fields = cardFields(draft, () => { error.textContent = ''; card.update(); keepDraft(); });
  const chips = el('div', { class: 'place-row', role: 'group', 'aria-label': 'Kind of place' }, ...PLACES.map((place, index) => {
    const { lightPaper, lightInk } = placeTheme(place);
    return el('button', {
      class: 'place-chip', type: 'button', 'aria-pressed': String(index === draft.place), style: `--chip:${lightPaper};--stamp:${lightInk};--panel:${lightPaper}`,
      onclick: () => {
        // A reward they typed themselves stays; one that came with a kind of place changes with it.
        if (!draft.reward.trim() || PLACES.some((item) => item.reward === draft.reward)) fields.rewardInput.value = draft.reward = place.reward;
        draft.place = index;
        draft.theme = placeTheme(place);
        chips.querySelectorAll('button').forEach((chip, at) => chip.setAttribute('aria-pressed', String(at === index)));
        haptic(6);
        card.update();
        fields.drawLooks();
        keepDraft();
      },
    }, el('span', { class: 'place-mark' }, punchMark(punchOf(place.punch))), place.name);
  }));
  page({ name: 'make' },
    stages(0),
    head('What kind of place are you?', 'Pick one and you get a finished card. Change anything you like.'),
    chips,
    card.side,
    fields.root,
    el('div', { class: 'own-dock' }, error, button('Use this card', () => {
      error.textContent = missing(draft);
      if (error.textContent) {
        if (!draft.name.trim()) fields.root.querySelector('input')!.focus();
        else fields.rewardInput.focus();
        return;
      }
      keepDraft();
      navigate(account ? '/business/setup?step=publish' : '/business/sign-in');
    })));
}

/** /business/card: the live card, changed and published again. */
export async function cardScreen() {
  const account = await openAccount('Opening your card…');
  if (!account) return;
  const draft = draftFrom(account.business, account.program);
  const card = cardBeside(draft);
  const error = el('p', { class: 'field-error', role: 'alert' });
  const fields = cardFields(draft, () => { error.textContent = ''; card.update(); });
  const publish = async (close: () => void, confirm: HTMLButtonElement) => {
    const done = busy(confirm, 'Publishing…');
    try {
      const { name, location } = account.business;
      const moved = draft.name.trim() !== name || draft.location.trim() !== location;
      if (moved) account.business = await saveBusiness(account.business, draft);
      const published = await partnerApi().publish(programInput(draft));
      toast(published ? 'Card published' : moved ? 'Name and place saved' : 'Nothing changed');
    } catch (problem) {
      error.textContent = problemText(problem, 'Couldn’t publish. Check your connection and try again.');
    }
    done();
    close();
  };
  page({ tab: 'card' },
    head('Your card'),
    card.side,
    fields.root,
    el('div', { class: 'own-dock' }, error, button('Publish changes', () => {
      error.textContent = missing(draft);
      if (error.textContent) return;
      openSheet((close) => {
        const confirm = button('Publish', () => void publish(close, confirm));
        return el('div', { class: 'sheet-body' },
          el('h2', { class: 'sheet-title' }, 'Publish these changes?'),
          el('p', { class: 'sheet-text' }, 'Cards with no stamps yet use this straight away. Customers part-way through a card finish it with the old reward and look.'),
          confirm,
          button('Not yet', close, 'quiet'));
      }, 'Publish');
    })));
}

// ---------- Sign in ----------

/** /business/sign-in: an email and a code. New owners arrive with the card they just made. */
export async function signInScreen() {
  const existing = await loadAccount().catch(() => null);
  if (existing) {
    navigate(homeFor(existing), { replace: true });
    return;
  }
  const draft = restoreDraft();
  const error = el('p', { class: 'field-error', role: 'alert' });
  const email = el('input', { class: 'field-input', id: 'biz-email', type: 'email', autocomplete: 'email', inputmode: 'email', required: true, maxlength: 120 });
  const send = el('button', { class: 'button button-primary', type: 'submit' }, 'Email me a code');
  const form = el('form', { class: 'biz-form', novalidate: true },
    el('label', { class: 'field-label', for: 'biz-email' }, 'Your email'),
    email,
    el('p', { class: 'field-help' }, 'We’ll email you a 6-digit code, so there’s no password.'),
    error,
    send,
    draft ? linkButton('Keep editing', '/business/make', 'quiet') : linkButton('New here? Make a card first', '/business/make', 'quiet'));
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    error.textContent = '';
    const done = busy(send, 'Sending…');
    const address = email.value.trim();
    try {
      await partnerApi().startEmail(address);
      codeStep(form, address);
    } catch (problem) {
      done();
      error.textContent = problem instanceof PartnerError && problem.code === 'invalidEmail'
        ? 'That doesn’t look like an email. Check it and try again.'
        : problemText(problem, 'Couldn’t send the code. Check your connection.');
      email.focus();
    }
  });
  page({ name: 'sign-in' },
    draft ? stages(1) : null,
    draft ? head('Like it? Make it yours.', 'Your email keeps the card safe and lets you change it later.') : head('Sign in to your café'),
    draft ? el('div', { class: 'own-side own-small-card' }, preview(draft).root) : null,
    form);
  email.focus();
}

function codeStep(form: HTMLFormElement, address: string) {
  const error = el('p', { class: 'field-error', role: 'alert' });
  const code = el('input', { class: 'field-input is-code', id: 'biz-code', inputmode: 'numeric', autocomplete: 'one-time-code', maxlength: 6, pattern: '[0-9]*' });
  const verify = el('button', { class: 'button button-primary', type: 'submit' }, 'Sign in');
  const next = el('form', { class: 'biz-form', novalidate: true },
    el('label', { class: 'field-label', for: 'biz-code' }, `Code sent to ${address}`),
    code,
    isDemo ? el('p', { class: 'field-help' }, 'Demo: the code is 123456.') : null,
    error,
    verify,
    button('Use a different email', () => void signInScreen(), 'quiet'));
  next.addEventListener('submit', async (event) => {
    event.preventDefault();
    error.textContent = '';
    const done = busy(verify, 'Checking…');
    try {
      await partnerApi().verifyEmail(address, code.value.replace(/\D/g, ''));
      announce('Signed in.');
      const account = await loadAccount().catch(() => null);
      // They already have a card: the one they just tried out must never replace it.
      if (account?.program && restoreDraft()) toast('You already have a card, so we kept that one.');
      if (account?.program) forgetDraft();
      navigate(account ? homeFor(account) : '/business/setup', { replace: true });
    } catch (problem) {
      done();
      error.textContent = problem instanceof PartnerError && problem.code === 'invalidCode'
        ? 'That code doesn’t match. Check the email and try again.'
        : problemText(problem, 'Couldn’t sign in. Try again.');
      code.select();
    }
  });
  form.replaceWith(next);
  code.focus();
}

// ---------- The wait between stamps ----------

/** Any time, or a wait in hours. `value()` is minutes, null for no wait, undefined until they pick. */
export function waitChoice(start: number | null | undefined, onPick: () => void) {
  let picked = start === undefined ? undefined : Boolean(start);
  // Kept as it is until the hours change: the app or the API can set a wait that isn't whole hours.
  let minutes = start || 120;
  const hours = stepper({
    label: 'Hours to wait', value: Math.max(1, Math.round(minutes / 60)), min: 1, max: 24, unit: 'hours',
    onChange: (value) => { minutes = value * 60; },
  });
  hours.hidden = !start;
  const option = (wait: boolean, title: string, text: string) => {
    const input = el('input', { type: 'radio', name: 'wait', checked: picked === wait });
    input.addEventListener('change', () => {
      picked = wait;
      hours.hidden = !wait;
      onPick();
    });
    return el('label', { class: 'big-choice' }, input, el('span', {}, el('b', {}, title), text));
  };
  const root = el('div', { class: 'wait-choice' },
    el('fieldset', { class: 'big-choices' }, el('legend', { class: 'visually-hidden' }, 'Time between stamps'),
      option(false, 'Yes, any time', 'Good if one person often buys for two. Someone could also tap again without paying.'),
      option(true, 'Wait between stamps', 'Stops quick repeat taps. Also stops a second stamp for a second coffee.')),
    hours,
    el('p', { class: 'own-foot' }, 'Either way, a tap doesn’t check that someone paid.'));
  return { root, value: () => (picked === undefined ? undefined : picked ? minutes : null) };
}

/** Setup's publish step: the one rule only the owner can choose, then the card goes live. */
export async function publishStep() {
  const account = await signedIn('Opening setup…');
  if (!account) return;
  const draft = restoreDraft();
  if (account.program || !draft) {
    navigate(account.program ? '/business/setup?step=stand' : '/business/make', { replace: true });
    return;
  }
  const error = el('p', { class: 'field-error', role: 'alert' });
  const wait = waitChoice(draft.wait, () => { error.textContent = ''; });
  const publish = button('Publish my card', async () => {
    draft.wait = wait.value();
    if (draft.wait === undefined) {
      error.textContent = 'Pick one to carry on.';
      return;
    }
    const done = busy(publish, 'Publishing…');
    try {
      await saveBusiness(account.business, draft);
      await partnerApi().publish(programInput(draft));
      // Published: the server's copy is the card now.
      forgetDraft();
      haptic([10, 40, 14]);
      navigate('/business/setup?step=stand');
    } catch (problem) {
      done();
      error.textContent = problemText(problem, 'Couldn’t publish. Check your connection and try again.');
    }
  });
  page({ name: 'publish' },
    stages(1),
    head('Can someone collect again straight away?', 'There’s no right answer. You can change it later.'),
    el('div', { class: 'own-side own-small-card laptop-only' }, preview(draft).root),
    wait.root,
    error,
    actions(publish, linkButton('Back to my card', '/business/make', 'quiet')));
}
