import { plural } from '../screens/shared';
import { busy, el } from '../ui/dom';
import { notice } from '../ui/components';
import { punchMark, punchOf } from '../ui/punch';
import { cardStyle } from '../ui/card-colors';
import { openAccount, partnerApi, problemText, workingStands, type OpenAccount } from './account';
import type { Activity, Dashboard } from './api';
import { draftFrom, previewState } from './card-form';
import { button, head, linkButton, note, page, panel } from './frame';
import { previewTap } from './stand';

const timeOfDay = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });

function activityLine(item: Activity, required: number) {
  // An earned stamp fills its card, so its number is that card's size (older versions may differ).
  const filled = item.punches ?? required;
  const what = {
    first: 'New card: stamp 1',
    stamp: item.punches ? `Stamp ${item.punches} of ${required}` : 'Stamp',
    earned: `Stamp ${filled} of ${filled}: reward earned`,
    used: 'Reward used',
  }[item.kind];
  return el('li', { class: `till-row is-${item.kind}` },
    el('span', {}, what),
    el('time', { datetime: item.at }, timeOfDay.format(new Date(item.at))));
}

/** Midnight, `days` from today, in this browser's time zone. */
function midnight(days: number) {
  const date = new Date();
  date.setHours(0, 0, 0, 0);
  date.setDate(date.getDate() + days);
  return date;
}

const fact = (count: number, one: string, many: string) =>
  el('div', {}, el('dd', {}, String(count)), el('dt', {}, count === 1 ? one : many));

const MOST_DRAWN = 60;

/** A week's stamps, drawn as stamps in the café's own shape. */
function stampRow(account: OpenAccount, count: number, when: string, before = false) {
  return el('div', { class: `stamp-row${before ? ' is-before' : ''}` },
    el('p', {}, el('b', {}, String(count)), ` ${count === 1 ? 'stamp' : 'stamps'} ${when}`),
    el('div', { class: 'stamp-line', 'aria-hidden': 'true' },
      ...Array.from({ length: Math.min(count, MOST_DRAWN) }, () => punchMark(punchOf(account.program.theme.punch)))));
}

/** The one thing worth doing next, if there is one. */
function nextStep(account: OpenAccount, week: Dashboard) {
  if (!workingStands(account).length) {
    return account.request
      ? panel('Your stand is on order', note('Link it when it arrives, and customers can start collecting.'), linkButton('See your request', '/business/setup?step=stand', 'secondary'))
      : panel('Your card isn’t on a counter yet', note('It needs a stand before customers can collect.'), linkButton('Get your stand', '/business/setup?step=stand'));
  }
  if (account.paused) {
    const resume = button('Turn my card back on', async () => {
      const done = busy(resume, 'Turning on…');
      try {
        await partnerApi().setPaused(false);
        if (resume.isConnected) void todayScreen();
      } catch (problem) {
        done();
        notice('Couldn’t turn it on', problemText(problem, 'Check your connection and try again.'));
      }
    });
    return panel('Your card is paused', note('Customers can’t collect stamps. They can still use rewards they’ve earned.'), resume);
  }
  const close = week.oneStampAway ?? 0;
  if (close) {
    return panel(`${plural(close, 'card is', 'cards are')} one stamp from a reward`, note(`So expect to hand over “${account.program.rewardDescription}” soon.`));
  }
  if (week.enrolledCardholders < 10) {
    return panel('Show your staff', note('So whoever is on shift knows what to say when someone asks.'), linkButton('See the staff card', '/business/staff-card', 'secondary'));
  }
  return null;
}

function heading(week: Dashboard) {
  const people = week.enrolledCardholders;
  const back = week.returningCardholders ?? 0;
  if (!people) return ['Waiting for your first stamp.', 'It shows up here as it lands.'];
  if (!back) return [`${plural(people, 'person has', 'people have')} your card.`, 'We’ll tell you here when someone comes back another day.'];
  return [`${plural(back, 'person has', 'people have')} come back.`, `${plural(people, 'person has', 'people have')} your card so far. Coming back means a stamp on more than one day.`];
}

/** /business/today: are people coming back, what to do next, and today's taps as they land. */
export async function todayScreen() {
  const account = await openAccount('Opening Today…');
  if (!account) return;
  const fetchNow = () => Promise.all([partnerApi().dashboard(midnight(-6), midnight(1)), partnerApi().activity(midnight(0), midnight(1))]);
  const [now, before] = await Promise.all([fetchNow().catch(() => null), partnerApi().dashboard(midnight(-13), midnight(-6)).catch(() => null)]);

  const top = el('div', { class: 'own-news' });
  const side = el('div', { class: 'own-side week-side', style: cardStyle(previewState(draftFrom(account.business, account.program))) });
  const till = el('ol', { class: 'till' });
  let shown = '';
  const draw = (week: Dashboard, activity: Activity[]) => {
    // Only redraw news: a button being pressed or read out shouldn't vanish every five seconds.
    const latest = JSON.stringify([week, activity]);
    if (latest === shown) return;
    shown = latest;
    const [title, sub] = heading(week);
    top.replaceChildren(...[head(title, sub), nextStep(account, week)].filter((node) => node !== null));
    // Before the first card, a page of zeros says nothing.
    side.hidden = !week.enrolledCardholders;
    side.replaceChildren(
      el('section', { class: 'block panel own-panel', 'aria-label': 'Stamps' },
        stampRow(account, week.punches, 'in the last 7 days'),
        before?.punches ? stampRow(account, before.punches, 'in the 7 days before', true) : ''),
      el('dl', { class: 'facts' },
        fact(week.enrolledCardholders, 'person has your card', 'people have your card'),
        fact(week.rewardsRedeemed, 'reward used in the last 7 days', 'rewards used in the last 7 days'),
        fact(week.rewardsWaiting, 'reward waiting to be used', 'rewards waiting to be used')));
    till.replaceChildren(...(activity.length
      ? activity.map((item) => activityLine(item, account.program.requiredPunches))
      : [el('li', { class: 'panel-note' }, workingStands(account).length && !account.paused
        ? 'No stamps yet today. If that seems odd, tap the stand yourself to check it. That gives you a real stamp.'
        : 'Nothing yet today.')]));
  };
  if (now) draw(...now);
  else top.replaceChildren(head(`Today at ${account.business.name}`, 'Couldn’t load your numbers. We’ll keep trying.'));

  page({ tab: 'today' }, top, side, panel('Today at the counter', till, await previewTap(account)));

  // Fresh numbers while the page is open and in view.
  const refresh = window.setInterval(async () => {
    if (!till.isConnected) return window.clearInterval(refresh);
    if (document.visibilityState !== 'visible') return;
    const fresh = await fetchNow().catch(() => null);
    if (fresh) draw(...fresh);
  }, 5000);
}
