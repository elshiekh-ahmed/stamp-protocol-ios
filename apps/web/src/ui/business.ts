import type { Business } from '../api';
import { platform } from './components';
import { el } from './dom';

// Facts about a place: what it is, where, today's hours and directions.

function clock(hhmm: string) {
  const [h, m] = hhmm.split(':').map(Number);
  const date = new Date();
  date.setHours(h, m, 0, 0);
  return new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: m ? '2-digit' : undefined }).format(date);
}

/** "Open until 6 PM", "Opens at 7 AM", or "Closed for today". Uses the phone's clock. */
export function hoursLine(business: Business) {
  if (!business.hoursToday) return null;
  const now = new Date();
  const minutes = now.getHours() * 60 + now.getMinutes();
  const toMinutes = (hhmm: string) => {
    const [h, m] = hhmm.split(':').map(Number);
    return h * 60 + m;
  };
  const { opens, closes } = business.hoursToday;
  if (minutes < toMinutes(opens)) return { open: false, text: `Opens at ${clock(opens)}` };
  if (minutes < toMinutes(closes)) return { open: true, text: `Open until ${clock(closes)}` };
  return { open: false, text: 'Closed for today' };
}

export function directionsUrl(business: Business) {
  const query = encodeURIComponent(business.address ?? `${business.name}, ${business.location}`);
  return platform() === 'ios'
    ? `https://maps.apple.com/?q=${query}`
    : `https://www.google.com/maps/search/?api=1&query=${query}`;
}

export function placeFacts(business: Business) {
  const hours = hoursLine(business);
  return el(
    'div',
    { class: 'place-facts' },
    el('p', { class: 'place-kind' }, [business.category, business.location].filter(Boolean).join(' in ')),
    business.address ? el('p', { class: 'place-line' }, business.address) : null,
    hours ? el('p', { class: `place-line place-hours${hours.open ? ' is-open' : ''}` }, hours.text) : null,
    el('a', {
      class: 'button button-secondary', href: directionsUrl(business), target: '_blank', rel: 'noopener',
      'aria-label': `Directions to ${business.name}, opens Maps`,
    }, 'Get directions'),
  );
}
