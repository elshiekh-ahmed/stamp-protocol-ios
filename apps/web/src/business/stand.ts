import { navigate } from '../router';
import { stampCard } from '../ui/card';
import { announce, busy, countdown, el, haptic } from '../ui/dom';
import { openAccount, partnerApi, problemText, workingStands, type OpenAccount } from './account';
import { draftFrom, previewState, textField } from './card-form';
import { actions, button, contact, head, linkButton, note, page, panel, stages, standArt, TROUBLE } from './frame';
import { publishStep } from './make';
import { decided } from './undecided';

/** The development API (AUTH_MODE=dev) and the demo both answer /v1/dev/stands/touch; prod has no such route. */
const canTouchStand = import.meta.env.VITE_MODE === 'demo' || import.meta.env.DEV;

/** /business/setup?step=: publish, stand, link, then the first stamp. Without a step, wherever the owner left off. */
export async function setupScreen(query: URLSearchParams) {
  const step = query.get('step');
  if (!step || step === 'publish') return publishStep();
  const account = await openAccount('Opening setup…');
  if (!account) return;
  if (step === 'link') return linkStep(account);
  if (step === 'first' && workingStands(account).length) return firstStep(account);
  return standStep(account);
}

// ---------- Asking for one ----------

const shortDate = new Intl.DateTimeFormat(undefined, { weekday: 'long', month: 'long', day: 'numeric' });

function standStep(account: OpenAccount, changing = false) {
  const { request } = account;
  const setup = !account.stands.length;
  const frame = setup ? { name: 'stand' } : { tab: 'settings' as const, name: 'stand' };
  if (request && !changing) {
    page(frame,
      setup ? stages(2) : null,
      head('We have your request.', `Your stand goes to ${request.address}.`),
      standArt(),
      el('ol', { class: 'track' },
        el('li', { class: 'is-done' }, el('b', {}, 'You asked for it'), el('span', {}, shortDate.format(new Date(request.requestedAt)))),
        el('li', { class: 'is-now' }, el('b', {}, 'It comes to you'), decided(['delivery'], (how) => el('span', {}, how))),
        el('li', {}, el('b', {}, 'You link it with your phone'))),
      panel('One useful thing while you wait', note('Print the staff card, so whoever is on shift knows what to do.'), linkButton('See the staff card', '/business/staff-card', 'secondary')),
      actions(linkButton('My stand is here', '/business/setup?step=link'), button('Change the address', () => standStep(account, true), 'quiet')));
    return;
  }
  let address = request?.address ?? '';
  const error = el('p', { class: 'field-error', role: 'alert' });
  const send = button(changing ? 'Save the address' : 'Ask for my stand', async () => {
    error.textContent = '';
    const done = busy(send, 'Sending…');
    try {
      Object.assign(account, await partnerApi().requestStand(address));
      if (send.isConnected) standStep(account);
    } catch (problem) {
      done();
      error.textContent = problemText(problem, 'Couldn’t send that. Check your connection and try again.');
    }
  });
  page(frame,
    setup ? stages(2) : null,
    setup ? head('Your card is ready. Now let’s get it on your counter.') : head('Ask for another stand'),
    standArt(),
    panel('Where should your stand go?',
      textField('Café address', address, (value) => { address = value; error.textContent = ''; }, { max: 200, placeholder: 'Street and number, city', autocomplete: 'street-address' }),
      decided(['delivery'], (how) => el('p', { class: 'field-help' }, how, '.')),
      decided(['standCost'], (cost) => el('p', { class: 'field-help' }, 'What it costs: ', cost, '.')),
      error),
    actions(send, linkButton('I already have a stand', '/business/setup?step=link', 'quiet')));
}

// ---------- Linking one ----------

/**
 * Opens a two-minute window and waits for the owner's phone to touch the stand. The server links the
 * first unlinked stand of theirs that's tapped while it's open.
 */
function linkStep(account: OpenAccount) {
  const known = account.stands.length;
  const time = el('span', { role: 'timer' });
  const status = el('p', { class: 'own-foot' }, 'Getting ready…');
  const slot = el('div', { class: 'own-actions' });
  let timer = 0;

  const linked = () => {
    window.clearInterval(timer);
    haptic([12, 50, 18]);
    announce('Stand linked.');
    navigate(known ? '/business/settings' : '/business/setup?step=first', { replace: true });
  };
  /** Moves on if a stand has linked, and says whether it did. */
  const check = async () => {
    const fresh = await partnerApi().stands().catch(() => null);
    const found = Boolean(fresh && status.isConnected && fresh.stands.length > known);
    if (found) linked();
    return found;
  };
  const stopped = (message: string) => {
    window.clearInterval(timer);
    status.replaceChildren(message);
    slot.replaceChildren(button('Try again', () => void open()), linkButton('Not now', known ? '/business/settings' : '/business/today', 'quiet'));
  };
  const open = async () => {
    slot.replaceChildren();
    status.replaceChildren('Getting ready…');
    let expires: number;
    try {
      const { pairing } = await partnerApi().startPairing();
      if (!pairing) throw new Error('Linking didn’t open.');
      expires = Date.parse(pairing.expiresAt);
    } catch (problem) {
      stopped(problemText(problem, 'Couldn’t start. Check your connection and try again.'));
      return;
    }
    if (!status.isConnected) return;
    const draw = () => { time.textContent = countdown(expires - Date.now()); };
    draw();
    status.replaceChildren('Listening for your stand: ', time, ' left. This page moves on by itself.');
    slot.replaceChildren(
      ...(canTouchStand ? [button('Preview: touch the stand', async () => {
        // Stands in for the owner's phone touching a new stand.
        await partnerApi().request('POST', '/v1/dev/stands/touch').catch(() => undefined);
        void check();
      }, 'secondary')] : []),
      button('Not now', () => {
        window.clearInterval(timer);
        void partnerApi().cancelPairing().catch(() => undefined);
        navigate(known ? '/business/settings' : '/business/today');
      }, 'quiet'));
    let ticks = 0;
    timer = window.setInterval(async () => {
      if (!status.isConnected) return window.clearInterval(timer);
      if (expires <= Date.now()) {
        window.clearInterval(timer);
        // A phone pauses this page while the stand's own page is open, so look once more before giving up.
        if (!(await check()) && status.isConnected) stopped('We didn’t see a stand in 2 minutes.');
        return;
      }
      draw();
      if ((ticks += 1) % 2 === 0) void check();
    }, 1000);
  };

  page(known ? { tab: 'settings', name: 'link' } : { name: 'link' },
    known ? null : stages(2),
    head('Hold your phone near the stand.'),
    el('p', { class: 'subline laptop-only' }, 'You need your phone for this step.'),
    standArt(true),
    el('ol', { class: 'big-steps' },
      el('li', {}, 'Unlock your phone and close the camera.'),
      el('li', {}, 'Hold the top of it near the stand.'),
      el('li', {}, el('strong', {}, 'Tap the message that pops up.'))),
    status,
    slot,
    el('details', { class: 'ask' }, el('summary', {}, 'Nothing happened?'), el('p', { class: 'ask-text' }, TROUBLE), contact('If it still won’t work, write to')));
  void open();
}

// ---------- The first stamp ----------

/** Linked and waiting for the first stamp, which lands on this page as it happens. */
async function firstStep(account: OpenAccount) {
  const from = new Date(account.stands[0].linkedAt);
  // Newest first, so the first stamp is the last one listed. The end is a day ahead, in case this device's clock is slow.
  const firstStamp = async () => (await partnerApi().activity(from, new Date(Date.now() + 86_400_000)).catch(() => [])).filter((item) => item.kind !== 'used').at(-1);
  const arrived = async (at: string) => {
    const state = previewState(draftFrom(account.business, account.program), 1);
    const card = stampCard(state, { shown: 0 });
    page({ tab: 'today', name: 'first' },
      head('Your first stamp.', `It landed at ${new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(new Date(at))}.`),
      el('div', { class: 'own-side' }, card.root),
      decided(['trial'], (trial) => el('p', { class: 'own-foot' }, 'Your free trial (', trial, ') starts now.')),
      actions(linkButton('Go to Today', '/business/today')));
    await card.stampIn(0);
    await card.celebrate();
  };
  // Already collecting: Today has the news.
  if (await firstStamp()) return navigate('/business/today', { replace: true });

  const say = panel('One line your staff can say', el('p', { class: 'say' }, '“Tap here for your stamp.”'), linkButton('See the staff card', '/business/staff-card', 'secondary'));
  page({ tab: 'today', name: 'first' },
    stages(3),
    head('It works. Now put it on the counter.', 'Near your card reader, with a little space between them. Your first stamp shows up here as it lands.'),
    standArt(),
    say,
    note('Want to try it? Tap the stand yourself. It’s a real stamp, on a card of your own.'),
    actions(await previewTap(account), linkButton('Go to Today', '/business/today', 'quiet')));
  const timer = window.setInterval(async () => {
    if (!say.isConnected) return window.clearInterval(timer);
    if (document.visibilityState !== 'visible') return;
    const stamp = await firstStamp();
    if (!stamp || !say.isConnected) return;
    window.clearInterval(timer);
    haptic([12, 50, 18]);
    void arrived(stamp.at);
  }, 3000);
}

/** Demo only: a customer's tap, opened in its own tab as it would be on their phone. */
export async function previewTap(account: OpenAccount) {
  if (import.meta.env.VITE_MODE !== 'demo' || !workingStands(account).length) return null;
  const { demo } = await import('../api/demo');
  return button('Preview: a customer taps', async () => {
    const { next } = await demo.stamp(account.business.id);
    window.open(next, '_blank', 'noopener');
  }, 'secondary');
}

// ---------- Staff card ----------

/** /business/staff-card: one page to print for whoever is on shift. */
export async function staffCardScreen() {
  const account = await openAccount('Opening the staff card…');
  if (!account) return;
  const row = (title: string, text: string) => el('div', {}, el('dt', {}, title), el('dd', {}, text));
  page({ name: 'staff' },
    head('Staff card', 'Print it and keep it by the till.'),
    el('article', { class: 'staff-card own-side' },
      el('p', { class: 'staff-name' }, account.business.name),
      el('dl', {},
        row('Stamps', 'The customer unlocks their phone, holds it near the stand, then taps the message. You don’t need to do anything.'),
        row('Not working?', 'Close the camera. Move the phone slowly. Try without a thick case.'),
        row('Rewards', 'Look for “Reward used” and a clock that is moving. A still picture isn’t a reward.'),
        row('Still stuck?', 'Be kind, give them the benefit of the doubt, and tell the owner.'))),
    actions(button('Print it', () => window.print()), button('Back', () => window.history.back(), 'quiet')));
}
