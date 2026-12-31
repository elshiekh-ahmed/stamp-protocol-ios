import { navigate } from '../router';
import { notice, openSheet, toast } from '../ui/components';
import { busy, el } from '../ui/dom';
import { forgetDraft, openAccount, partnerApi, problemText, workingStands, type OpenAccount } from './account';
import type { Stand } from './api';
import { draftFrom, programInput } from './card-form';
import { actions, button, contact, head, linkButton, note, page, panel } from './frame';
import { waitChoice } from './make';
import { decided } from './undecided';

const relative = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto' });

function ago(iso: string) {
  const minutes = Math.round((Date.parse(iso) - Date.now()) / 60_000);
  if (minutes > -60) return relative.format(minutes, 'minute');
  const hours = Math.round(minutes / 60);
  if (hours > -24) return relative.format(hours, 'hour');
  return relative.format(Math.round(hours / 24), 'day');
}

function waitText(minutes: number | undefined) {
  if (!minutes) return 'Customers can collect again any time.';
  const [count, unit] = minutes % 60 ? [minutes, 'minute'] : [minutes / 60, 'hour'];
  return `Customers wait ${count} ${unit}${count === 1 ? '' : 's'} between stamps.`;
}

/** Asks first, then does it. The sheet closes either way, and a failure says why. */
function confirmSheet(options: { title: string; text: string; yes: string; busy: string; no: string; danger?: boolean; run: () => Promise<void> }) {
  openSheet((close) => {
    const yes = button(options.yes, async () => {
      busy(yes, options.busy);
      try {
        await options.run();
        close();
      } catch (problem) {
        close();
        notice('That didn’t work', problemText(problem, 'Check your connection and try again.'));
      }
    }, options.danger ? 'danger' : 'primary');
    return el('div', { class: 'sheet-body' },
      el('h2', { class: 'sheet-title' }, options.title),
      el('p', { class: 'sheet-text' }, options.text),
      yes,
      button(options.no, close, 'quiet'));
  }, options.title);
}

function standRow(account: OpenAccount, stand: Stand) {
  const on = stand.status === 'active';
  return el('li', { class: `stand-row${on ? '' : ' is-off'}` },
    el('div', { class: 'stand-text' },
      el('span', { class: 'stand-name' }, stand.label),
      el('span', { class: 'stand-meta' },
        el('span', { class: 'stand-dot', 'aria-hidden': 'true' }),
        !on ? 'Turned off' : stand.lastTapAt ? `Last tap ${ago(stand.lastTapAt)}` : 'No taps yet')),
    on ? el('button', {
      class: 'button button-quiet stand-off', type: 'button', 'aria-label': `Turn off ${stand.label}`,
      onclick: () => confirmSheet({
        title: `Turn off ${stand.label.toLowerCase()}?`,
        text: 'Taps on it stop giving stamps. Do this if a stand is lost, stolen or broken. Customers keep every stamp they have. A turned-off stand can’t be turned back on: ask us for a new one.',
        yes: 'Turn off stand', busy: 'Turning off…', no: 'Keep it on', danger: true,
        run: async () => {
          Object.assign(account, await partnerApi().turnOffStand(stand.standId));
          draw(account);
          toast(`${stand.label} turned off`);
        },
      }),
    }, 'Turn off') : null);
}

/** /business/settings */
export async function settingsScreen() {
  const account = await openAccount('Opening settings…');
  if (account) draw(account);
}

function draw(account: OpenAccount) {
  const setPaused = async (paused: boolean) => {
    Object.assign(account, await partnerApi().setPaused(paused));
    if (signOut.isConnected) draw(account);
    toast(paused ? 'Your card is paused' : 'Your card is back on');
  };
  const signOut = button('Sign out', async () => {
    busy(signOut, 'Signing out…');
    forgetDraft();
    await partnerApi().signOut().catch(() => undefined);
    navigate('/business', { replace: true });
  }, 'quiet');

  page({ tab: 'settings' },
    head('Settings'),
    panel('Your stands',
      account.stands.length ? el('ul', { class: 'stand-list' }, ...account.stands.map((stand) => standRow(account, stand))) : note('No stands linked yet.'),
      linkButton('Link a stand', '/business/setup?step=link', 'secondary'),
      linkButton(account.request ? 'See your stand request' : 'Ask for a stand', '/business/setup?step=stand', 'quiet')),
    panel('Time between stamps', note(waitText(account.program.minMinutesBetweenStamps)), button('Change it', () => waitPage(account), 'secondary')),
    panel('Staff card', note('One page that tells whoever is on shift what to do.'), linkButton('Open it to print', '/business/staff-card', 'secondary')),
    decided(['price', 'trial'], (price, trial) => panel('Your plan', note(price, ' a month after your free trial (', trial, ').'))),
    account.paused
      ? panel('Your card is paused', note('Customers can’t collect stamps. They can still use rewards they’ve earned.'), button('Turn my card back on', () => void setPaused(false).catch((problem) =>
          notice('Couldn’t turn it on', problemText(problem, 'Check your connection and try again.')))))
      : !workingStands(account).length ? null : panel('Take a break', note('Customers can’t collect stamps while you’re paused. Their cards are kept.'), button('Pause my card', () => confirmSheet({
          title: 'Pause your card?', text: 'Every stand stops giving stamps until you turn your card back on. Customers keep their stamps, and can still use rewards they’ve earned.',
          yes: 'Pause my card', busy: 'Pausing…', no: 'Not now', run: () => setPaused(true),
        }), 'secondary')),
    decided(['helpEmail', 'leaving'], (_email, leaving) => panel('Leave JOEYY', note(leaving, '.'), contact('To close your account, write to'))),
    actions(signOut));
}

/** Changing the wait publishes the live card again with only that changed. It's read again first: it may have changed since this page opened. */
function waitPage(account: OpenAccount) {
  const live = account.program.minMinutesBetweenStamps ?? null;
  const wait = waitChoice(live, () => undefined);
  const error = el('p', { class: 'field-error', role: 'alert' });
  const save = button('Save', async () => {
    const done = busy(save, 'Saving…');
    try {
      account.program = (await partnerApi().program()) ?? account.program;
      const published = await partnerApi().publish(programInput({ ...draftFrom(account.business, account.program), wait: wait.value() }));
      if (published) account.program = published;
      if (save.isConnected) draw(account);
      toast(published ? 'Saved' : 'Nothing changed');
    } catch (problem) {
      done();
      error.textContent = problemText(problem, 'Couldn’t save. Check your connection and try again.');
    }
  });
  page({ tab: 'settings', name: 'wait' },
    head('Can someone collect again straight away?', 'It applies to every card as soon as you save.'),
    wait.root,
    error,
    actions(save, button('Cancel', () => draw(account), 'quiet')));
}
