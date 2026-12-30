import { mount } from '../screens/shared';
import { openSheet, wordmark } from '../ui/components';
import { el, svg } from '../ui/dom';
import { icon } from '../ui/icons';
import { logoMark } from '../ui/sections';
import { decided } from './undecided';

// What every business page shares: the header, Help, the setup steps, panels and the stand drawing.

type Kid = Node | string | null | undefined;
type Section = 'today' | 'card' | 'settings';

const SECTIONS: [Section, string][] = [['today', 'Today'], ['card', 'Card'], ['settings', 'Settings']];

/** A business page. `tab` shows the owner's tabs with that one picked; `name` is for its layout. */
export function page(options: { tab?: Section; name?: string; signIn?: boolean }, ...children: (Node | null)[]) {
  const { tab, name = tab, signIn } = options;
  mount(el('main', { class: `page page-business own${name ? ` is-${name}` : ''}` },
    el('header', { class: 'topbar biz-topbar' },
      wordmark('/business', ' for cafés', 'Joeyy for cafés, home'),
      tab ? el('nav', { class: 'biz-nav', 'aria-label': 'Your café' }, ...SECTIONS.map(([id, label]) =>
        el('a', { class: 'biz-tab', href: `/business/${id}`, 'aria-current': id === tab ? 'page' : undefined }, label))) : null,
      el('div', { class: 'topbar-end' },
        signIn ? el('a', { class: 'help-button', href: '/business/sign-in' }, 'Sign in') : null,
        el('button', { class: 'help-button', type: 'button', onclick: helpSheet }, icon('question', 20), 'Help'))),
    ...children,
    el('footer', { class: 'footer biz-footer' },
      el('p', { class: 'footer-brand', translate: 'no' }, logoMark(20), 'Joeyy for cafés'),
      el('p', {}, 'Customers stay anonymous. You see visits and rewards, never names, numbers or emails.'),
      el('nav', { class: 'footer-links', 'aria-label': 'More' },
        el('a', { href: '/' }, 'Collecting stamps? See your cards'),
        el('a', { href: '/privacy' }, 'Privacy'),
        el('a', { href: '/terms' }, 'Terms')))));
}

export const head = (title: string, sub?: string) =>
  el('section', { class: 'own-head' }, el('h1', { class: 'headline' }, title), sub ? el('p', { class: 'subline' }, sub) : null);

export const panel = (title: string, ...kids: Kid[]) =>
  el('section', { class: 'block panel own-panel', 'aria-label': title }, el('h2', { class: 'section-title' }, title), ...kids);

export const actions = (...kids: Kid[]) => el('div', { class: 'own-actions' }, ...kids);

export const note = (...kids: Kid[]) => el('p', { class: 'panel-note' }, ...kids);

export const ask = (question: string, ...answer: Kid[]) =>
  el('details', { class: 'ask' }, el('summary', {}, question), el('p', { class: 'ask-text' }, ...answer));

export const button = (label: string, onclick: () => void, kind: 'primary' | 'secondary' | 'quiet' | 'danger' = 'primary') =>
  el('button', { class: `button button-${kind}`, type: 'button', onclick }, label);

export const linkButton = (label: string, href: string, kind: 'primary' | 'secondary' | 'quiet' = 'primary') =>
  el('a', { class: `button button-${kind}`, href }, label);

const STAGES = ['Card', 'Publish', 'Stand', 'First stamp'];

/** Setup as four stamp slots: a finished step gets its stamp. */
export const stages = (at: number) => el('ol', { class: 'setup-progress', 'aria-label': 'Setup' }, ...STAGES.map((label, index) =>
  el('li', { class: `${index < at ? 'is-done' : ''}${index === at ? ' is-current' : ''}`, 'aria-current': index === at ? 'step' : undefined },
    el('span', { class: 'setup-dot', 'aria-hidden': 'true' }, index < at ? icon('stamp', 14) : String(index + 1)),
    el('span', { class: 'setup-label' }, label))));

/** The stand on a counter, with a phone coming close to it when `phone` is set. */
export function standArt(phone = false, only = '') {
  const arcs = [9, 17, 25].map((r) => svg('path', { class: 'stand-arc', d: `M${150 - r} ${86 - r * 0.55}a${r * 1.15} ${r * 1.15} 0 0 1 ${r * 2} 0` }));
  return svg('svg', { class: `stand-art own-side ${only}`, viewBox: '0 0 300 190', role: 'img', 'aria-label': phone ? 'A phone held near the JOEYY stand' : 'The JOEYY stand on a counter' },
    svg('path', { class: 'stand-counter', d: 'M0 160H300V190H0Z' }),
    svg('ellipse', { class: 'stand-shadow', cx: 154, cy: 164, rx: 76, ry: 6 }),
    svg('path', { class: 'stand-back', d: 'M196 38L222 160H206Z' }),
    svg('path', { class: 'stand-front', d: 'M104 38Q104 28 114 28H186Q196 28 197 38L210 160H90Z' }),
    ...arcs,
    svg('circle', { class: 'stand-label', cx: 150, cy: 92, r: 5 }),
    svg('rect', { class: 'stand-label', x: 108, y: 112, width: 84, height: 30, rx: 5, transform: 'rotate(-2 150 127)' }),
    svg('text', { x: 150, y: 133, 'text-anchor': 'middle', class: 'stand-word', transform: 'rotate(-2 150 127)' }, 'JOEYY'),
    phone ? svg('g', { class: 'stand-phone' },
      svg('rect', { class: 'stand-case', x: 196, y: 6, width: 58, height: 112, rx: 11 }),
      svg('rect', { class: 'stand-screen', x: 201, y: 12, width: 48, height: 100, rx: 7 }),
      svg('rect', { class: 'stand-card', x: 207, y: 22, width: 36, height: 26, rx: 4 }),
      svg('rect', { class: 'stand-line', x: 207, y: 54, width: 36, height: 5, rx: 2.5 }),
      svg('rect', { class: 'stand-line', x: 207, y: 63, width: 24, height: 5, rx: 2.5 })) : null);
}

export const TROUBLE = 'Unlock the phone and close the camera and Wallet. Hold the top of the phone near the stand and move it slowly, then tap the message that pops up. Still nothing? Take off a thick case, or try another phone.';

/** How to reach a person. Null on the prod site until there's an address. */
export const contact = (before: string) =>
  decided(['helpEmail', 'helpReply'], (email, reply) => el('p', { class: 'sheet-text' }, before, ' ', email, '. We usually reply within ', reply, '.'));

export function helpSheet() {
  openSheet((close) => el('div', { class: 'sheet-body' },
    el('h2', { class: 'sheet-title' }, 'How can we help?'),
    ask('My stand isn’t working', TROUBLE),
    decided(['missedStamp'], (answer) => ask('A customer missed a stamp', answer)),
    ask('I want to change my reward', 'Open Card, change it and publish. Cards with no stamps yet use it straight away. Customers part-way through a card finish it with the old reward.'),
    ask('A stand is lost or stolen', 'Turn it off in Settings, so its taps stop giving stamps. Customers keep every stamp they have.'),
    contact('Talk to a person: write to'),
    button('Close', close, 'secondary')), 'Help');
}
