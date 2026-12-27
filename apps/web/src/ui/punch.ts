import type { Punch } from '../api/types';
import { svg } from './dom';

// The ten stamp shapes a business can pick, on a 40 by 40 square. The same shapes as PunchShape.swift
// in the iOS app and WalletCardArt.cs in the API's Wallet cards: change them together.

interface Shape {
  /** Filled with the stamp's colour. */
  ink: string[];
  /** Drawn as lines in the stamp's colour. */
  lines?: { d: string; width: number };
  /** The lines left without ink: a bean's crease, a book's spine. */
  crease?: { d: string; width: number };
}

const circle = (x: number, y: number, rx: number, ry = rx) => `M${x - rx} ${y}a${rx} ${ry} 0 1 0 ${rx * 2} 0a${rx} ${ry} 0 1 0 ${-rx * 2} 0Z`;

const petals = Array.from({ length: 5 }, (_, index) => {
  const angle = (index * 2 * Math.PI) / 5;
  return circle(+(20 + 9.5 * Math.sin(angle)).toFixed(2), +(20 - 9.5 * Math.cos(angle)).toFixed(2), 7.6);
});

const star = `M${Array.from({ length: 10 }, (_, corner) => {
  const angle = (corner * Math.PI) / 5;
  const radius = corner % 2 ? 7.6 : 16;
  return `${(20 + radius * Math.sin(angle)).toFixed(2)} ${(21 - radius * Math.cos(angle)).toFixed(2)}`;
}).join('L')}Z`;

const SHAPES: Record<Punch, Shape> = {
  bean: { ink: [circle(20, 20, 14.4, 20)], crease: { d: 'M20 4.8C28 16 12 24 20 35.2', width: 2.8 } },
  book: {
    ink: ['M20 11C15 7 8 6.5 3 8.5V30.5C8 28.5 15 29 20 33C25 29 32 28.5 37 30.5V8.5C32 6.5 25 7 20 11Z'],
    crease: { d: 'M20 12V31', width: 2.6 },
  },
  bread: {
    ink: ['M8 20C1 15 5 7 12 7H28C35 7 39 15 32 20V31Q32 34 29 34H11Q8 34 8 31Z'],
    crease: { d: 'M15 14L13 20M22 14L20 20M29 14L27 20', width: 2.8 },
  },
  cup: {
    ink: ['M5 9H28V19C28 26 23 31 16.5 31C10 31 5 26 5 19Z', 'M6.7 33H26.3a1.7 1.7 0 0 1 0 3.4H6.7a1.7 1.7 0 0 1 0-3.4Z'],
    lines: { d: 'M27 12.5C38 11 37 24 26 23.5', width: 3.4 },
  },
  flower: { ink: [...petals, circle(20, 20, 6)], crease: { d: 'M20 20h.01', width: 9.2 } },
  paw: { ink: [circle(20, 27, 10, 8.5), circle(7, 18, 4, 5), circle(15, 10, 4, 5.5), circle(25, 10, 4, 5.5), circle(33, 18, 4, 5)] },
  scissors: { ink: [], lines: { d: `M14 26L27 5M26 26L13 5${circle(11, 31, 5)}${circle(29, 31, 5)}`, width: 4 } },
  star: { ink: [star], lines: { d: star, width: 3 } },
  heart: { ink: ['M20 35C6 26 3 20 4 14C5 4 16 3 20 12C24 3 35 4 36 14C37 20 34 26 20 35Z'] },
  leaf: { ink: ['M34 5C14 5 4 14 7 32C25 35 35 25 34 5Z'], crease: { d: 'M7 32L24 16', width: 2.8 } },
};

export const PUNCHES = Object.keys(SHAPES) as Punch[];

/** A shape this version doesn't know yet shows as a bean, like the app. */
export const punchOf = (value?: string): Punch => (value && value in SHAPES ? (value as Punch) : 'bean');

/** The shape as an SVG group on its 40 by 40 square. */
export function punchGroup(punch: Punch, ink: string, crease: string, transform = '') {
  const shape = SHAPES[punch];
  const stroke = (line: { d: string; width: number }, colour: string) =>
    svg('path', { d: line.d, fill: 'none', stroke: colour, 'stroke-width': line.width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
  return svg(
    'g',
    transform ? { transform } : {},
    ...shape.ink.map((d) => svg('path', { d, fill: ink })),
    shape.lines ? stroke(shape.lines, ink) : null,
    shape.crease ? stroke(shape.crease, crease) : null,
  );
}

/** Hand-stamped, so never quite straight. Only a bean still looks right turned a long way. */
export const punchTilt = (index: number, punch: Punch) => [24, -18, 14, -26, 20][index % 5] * (punch === 'bean' ? 1 : 0.3);

/** One stamp, in the card's own stamp colour. */
export const punchMark = (punch: Punch) =>
  svg('svg', { class: 'punch', viewBox: '0 0 40 40', 'aria-hidden': 'true' }, punchGroup(punch, 'var(--stamp)', 'var(--panel)'));

/** The reward at the end of a card: a cup where the stamp is a drink, otherwise a gift. */
export function rewardMark(punch: Punch) {
  const drink = punch === 'bean' || punch === 'cup';
  return svg(
    'svg',
    { class: 'reward-mark', viewBox: '0 0 24 24', 'aria-hidden': 'true' },
    ...(drink
      ? [svg('path', { d: 'M4 7h13v5.5A5.5 5.5 0 0 1 11.5 18h-2A5.5 5.5 0 0 1 4 12.5zM4 19.5h13v1.8H4z', fill: 'currentColor' }),
          svg('path', { d: 'M17 8.7h1.2a2.6 2.6 0 0 1 0 5.2H16.5', fill: 'none', stroke: 'currentColor', 'stroke-width': 1.9 })]
      : [svg('path', { d: 'M3.5 8h7.6v4H3.5zM12.9 8h7.6v4h-7.6zM5 13.5h6.1V21H5zM12.9 13.5H19V21h-6.1z', fill: 'currentColor' }),
          svg('path', { d: 'M12 7.5C8 7.5 6.5 3.2 9.2 3.2 11.2 3.2 12 7.5 12 7.5s.8-4.3 2.8-4.3c2.7 0 1.2 4.3-2.8 4.3Z', fill: 'none', stroke: 'currentColor', 'stroke-width': 1.7 })]),
  );
}
