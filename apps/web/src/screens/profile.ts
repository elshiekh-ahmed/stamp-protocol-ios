import { ApiError, type CardState, type Identity, type StampApi } from '../api';
import { header, identityNote, openSheet, signedInAs, signInBanner, signOutSheet, toast } from '../ui/components';
import { announce, busy, el } from '../ui/dom';
import { panelTitle } from '../ui/icons';
import { recentActivity } from '../ui/progress';
import { footer, loading, messagePage, mount } from './shared';

// /me: the diner's name (theirs to set, never shown to a cafe), their totals and latest stamps, and
// the account: how they're signed in, saving their cards, signing out and deleting the account.

const visitsAt = (state: CardState) => Math.max(state.recentVisits?.length ?? 0, state.card.punches);

function holderName(identity: Identity) {
  if (identity.displayName) return identity.displayName;
  if (identity.kind === 'pass') return 'Wallet pass';
  if (identity.kind === 'anonymous') return 'This phone';
  if (identity.method === 'apple') return identity.maskedEmail ?? 'Apple ID';
  if (identity.method === 'google') return identity.maskedEmail ?? 'Google';
  return identity.maskedEmail ?? identity.maskedPhone ?? 'Account';
}

/**
 * The holder line, with the name editable in place on the page (signed-in diners only: a name
 * needs an account to live on). Saving shows straight away and reverts if the server says no.
 */
function holderField(api: StampApi, identity: Identity) {
  const value = el('dd', { class: 'bio-holder' }, holderName(identity));
  const field = el('div', { class: 'bio-field is-wide' }, el('dt', {}, 'Name'), value);
  if (identity.kind === 'anonymous') return field;

  const edit = el('button', { class: 'bio-edit', type: 'button' }, identity.displayName ? 'Edit name' : 'Add your name');
  field.append(edit);
  edit.addEventListener('click', () => {
    const error = el('p', { class: 'field-error', id: 'name-error', role: 'alert' });
    const input = el('input', {
      class: 'field-input', id: 'display-name', name: 'displayName', type: 'text', maxlength: 40,
      autocomplete: 'nickname', autocapitalize: 'words', spellcheck: 'false', enterkeyhint: 'done',
      placeholder: 'Sam…', value: identity.displayName ?? '', 'aria-describedby': 'name-help name-error',
    });
    const save = el('button', { class: 'button button-primary', type: 'submit' }, 'Save name');
    const cancel = el('button', { class: 'button button-quiet', type: 'button' }, 'Cancel');
    const form = el(
      'form',
      { class: 'bio-form', novalidate: true },
      el('label', { class: 'field-label', for: 'display-name' }, 'What should we call you?'),
      input,
      el('p', { class: 'field-help', id: 'name-help' }, 'Only you see this. Restaurants see visits, never names.'),
      error,
      el('div', { class: 'bio-form-actions' }, save, cancel),
    );
    // A <dl> may only hold field groups, so the form sits in one.
    const editor = el('div', { class: 'bio-field is-editing' }, form);
    const close = () => {
      editor.replaceWith(field);
      edit.focus();
    };
    cancel.addEventListener('click', close);
    form.addEventListener('keydown', (event) => event.key === 'Escape' && close());
    form.addEventListener('submit', async (event) => {
      event.preventDefault();
      error.textContent = '';
      input.removeAttribute('aria-invalid');
      const name = input.value.replace(/\s+/g, ' ').trim();
      if ([...name].length > 40) {
        error.textContent = 'Use 40 letters or fewer.';
        input.setAttribute('aria-invalid', 'true');
        input.focus();
        return;
      }
      const done = busy(save, 'Saving…');
      try {
        const saved = await api.saveProfile({ displayName: name });
        identity.displayName = saved.displayName;
        value.textContent = holderName(identity);
        edit.textContent = saved.displayName ? 'Edit name' : 'Add your name';
        document.querySelector('.profile-greeting')?.replaceChildren(greeting(identity));
        close();
        announce(saved.displayName ? `Saved. Hi, ${saved.displayName}.` : 'Name removed.');
      } catch (failure) {
        done();
        error.textContent = failure instanceof ApiError && failure.code === 'invalidName'
          ? 'Use letters, spaces, apostrophes or hyphens, up to 40.'
          : 'Couldn’t save your name. Check your signal and try again.';
        input.setAttribute('aria-invalid', 'true');
        input.focus();
      }
    });
    field.replaceWith(editor);
    input.focus();
  });
  return field;
}

/** The name, then places, visits and rewards. */
function totals(api: StampApi, identity: Identity, cards: CardState[]) {
  const visits = cards.reduce((sum, state) => sum + visitsAt(state), 0);
  const rewards = cards.reduce((sum, state) => sum + state.rewardsAvailable.length, 0);
  const field = (label: string, value: number) => el('div', { class: 'bio-field' }, el('dt', {}, label), el('dd', {}, String(value)));
  return el(
    'dl',
    { class: 'bio-fields', 'aria-label': 'About you' },
    holderField(api, identity),
    field('Places', cards.length),
    field('Visits', visits),
    field('Rewards', rewards),
  );
}

/** Deleting is for good, so the sheet says exactly what goes, and Cancel is the easy way out. */
function deleteSheet(api: StampApi, cards: CardState[]) {
  const unused = cards.reduce((sum, state) => sum + state.rewardsAvailable.length, 0);
  openSheet((close) => {
    const remove = el('button', { class: 'button button-danger', type: 'button' }, 'Delete my account and data');
    const error = el('p', { class: 'field-error', role: 'alert' });
    remove.addEventListener('click', async () => {
      const done = busy(remove, 'Deleting…');
      try {
        await api.deleteAccount();
        close();
        toast('Your account is deleted');
        window.location.assign('/');
      } catch {
        done();
        error.textContent = 'Couldn’t delete your account. Check your signal and try again.';
      }
    });
    const keep = el('button', { class: 'button button-quiet', type: 'button', onclick: close, autofocus: true }, 'Keep my account');
    return el(
      'div',
      { class: 'sheet-body' },
      el('h2', { class: 'sheet-title' }, 'Delete your account?'),
      el('ul', { class: 'sheet-list' },
        cards.length ? el('li', {}, `Your ${cards.length === 1 ? 'card' : `${cards.length} cards`} and every stamp on them`) : null,
        unused ? el('li', {}, `${unused === 1 ? 'Your unused reward' : `${unused} unused rewards`}, for good`) : null,
        el('li', {}, 'Your name and the ways you sign in'),
        el('li', {}, 'Your Wallet passes stop updating')),
      el('p', { class: 'sheet-text' }, 'You’ll be signed out everywhere. This can’t be undone.'),
      error,
      remove,
      keep,
    );
  }, 'Delete account');
}

function accountSection(api: StampApi, identity: Identity, cards: CardState[]) {
  const refresh = () => void profileScreen(api);
  const signedIn = identity.kind !== 'anonymous';
  return el(
    'section',
    { class: 'block panel', 'aria-labelledby': 'account-title' },
    panelTitle('person', 'Account', 'account-title'),
    !cards.length && !signedIn
      ? signInBanner(api, refresh, 'Cards on another phone?')
      : identityNote(api, identity, refresh),
    signedIn
      ? el('button', { class: 'button button-secondary', type: 'button', onclick: () => signOutSheet(api, identity) }, 'Sign out of this browser')
      : el('p', { class: 'field-help' }, 'Sign in to add your name and keep your cards on any phone.'),
    signedIn
      ? el('button', { class: 'link-button account-delete', type: 'button', onclick: () => deleteSheet(api, cards) }, 'Delete my account')
      : null,
  );
}

/** "Hi, Sam" once the diner has a name; otherwise how this browser is signed in. */
function greeting(identity: Identity) {
  if (identity.displayName) return `Hi, ${identity.displayName}. ${signedInAs(identity)}.`;
  return identity.kind === 'anonymous' ? 'Kept on this phone only' : signedInAs(identity);
}

export async function profileScreen(api: StampApi) {
  let data;
  try {
    data = await loading(api.myCards(), 'Loading your profile…');
  } catch {
    messagePage({
      drawing: 'signal',
      headline: 'No connection',
      message: 'Your cards are safe. Check your signal and try again.',
      action: { label: 'Try again', onClick: () => void profileScreen(api) },
    });
    return;
  }
  const { identity, cards } = data;
  mount(
    el(
      'main',
      { class: 'page page-profile' },
      header(),
      el('section', { class: 'hero' },
        el('h1', { class: 'headline' }, 'Your profile'),
        el('p', { class: 'subline profile-greeting' }, greeting(identity))),
      totals(api, identity, cards),
      recentActivity(cards),
      accountSection(api, identity, cards),
      footer(),
    ),
  );
}
