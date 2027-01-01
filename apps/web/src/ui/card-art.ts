import type { Look, MerchantTheme } from '../api/types';
import { cardColors, layerColor, mix } from './card-colors';
import { svg } from './dom';
import { punchGroup, punchOf } from './punch';

// The picture on a card, the same as the iOS app's CafeArt (PaperCard.swift, CardLook.swift). Slopes,
// waves and stones are cut paper that gains one piece per stamp; the other looks are drawn from the
// business's colour and stamp shape. A photo the business uploaded replaces all of them.

export const LOOKS: { value: Look; name: string }[] = [
  { value: 'slopes', name: 'Slopes' },
  { value: 'waves', name: 'Waves' },
  { value: 'cutOut', name: 'Cut-out' },
  { value: 'bigStamp', name: 'Big stamp' },
  { value: 'print', name: 'Print' },
  { value: 'stripes', name: 'Awning' },
  { value: 'checks', name: 'Checks' },
  { value: 'bigName', name: 'Big name' },
];

const W = 360;
const PAPER_H = 140;
const FULL_H = 240;
const WHITE = '#FFFAF6';
const SHADE = '#321206';

/** Slopes and waves are saved as the card's artwork; the rest as its look. An unknown look is slopes. */
export function lookOf(theme: MerchantTheme): Look | 'stones' {
  if (theme.look && theme.look !== 'slopes' && theme.look !== 'waves') {
    return LOOKS.some(({ value }) => value === theme.look) ? theme.look : 'slopes';
  }
  return theme.look === 'waves' ? 'waves' : theme.look === 'slopes' ? 'slopes' : ({ rail: 'slopes', cloud: 'waves', stone: 'stones' } as const)[theme.artwork] ?? 'slopes';
}

/** The theme fields for a look the owner picked. It replaces the products too, which the iPhone app draws instead of a look. */
export function withLook(theme: MerchantTheme, look: Look): MerchantTheme {
  const { look: _was, products: _replaced, ...rest } = theme;
  if (look === 'slopes') return { ...rest, artwork: 'rail' };
  if (look === 'waves') return { ...rest, artwork: 'cloud' };
  return { ...rest, look };
}

const isPaper = (look: Look | 'stones') => look === 'slopes' || look === 'waves' || look === 'stones';

/** The picture fills the whole top of the card, rather than rising under the name. */
export const fillsTop = (theme: MerchantTheme) => Boolean(theme.coverURL) || !isPaper(lookOf(theme));

function piece(look: Look | 'stones', index: number, count: number) {
  const h = PAPER_H;
  const step = (index + 1) / Math.max(1, count);
  if (look === 'waves') {
    const puff = W / 5;
    const rise = puff * 0.42;
    const y = h - step * (h - rise - 4);
    const start = index % 2 ? -puff / 2 : 0;
    return `M${start} ${h + 60}V${y}${Array.from({ length: 6 }, () => `a${puff / 2} ${rise} 0 0 1 ${puff} 0`).join('')}V${h + 60}Z`;
  }
  if (look === 'stones') {
    const piles = Math.ceil(count / 5);
    const row = index % 5;
    const height = (h - 6) / 5;
    const slot = W / piles;
    const width = slot * [0.88, 0.74, 0.8, 0.56, 0.4][row];
    const nudge = [0, 0.03, -0.025, 0.025, -0.01][row] * slot * (index < 5 ? 1 : -1);
    const x = slot * (Math.floor(index / 5) + 0.5) - width / 2 + nudge;
    const r = Math.min((height - 3) / 2, width / 2);
    return `M${x + r} ${h - (row + 1) * height - 3}h${width - 2 * r}a${r} ${r} 0 0 1 0 ${2 * r}h${-(width - 2 * r)}a${r} ${r} 0 0 1 0 ${-2 * r}Z`;
  }
  const slope = 26;
  const y = h - step * (h - slope - 4);
  return `M0 ${y + slope}L${W} ${y - slope}V${h + 60}H0Z`;
}

/** Cut paper: later pieces sit further back, so they're drawn first, each with a thin shadow behind it. */
function paper(theme: MerchantTheme, look: Look | 'stones', stamps: number, count: number) {
  const tone = (index: number) => (look === 'stones' ? Math.floor(([1, 4, 0, 3, 6][index % 5] * count) / 10) : index);
  return Array.from({ length: Math.min(stamps, count) }, (_, index) => {
    const d = piece(look, index, count);
    return svg(
      'g',
      { class: 'art-piece', 'data-piece': index },
      svg('path', { d, fill: SHADE, opacity: 0.24, transform: 'translate(0 -1.6)' }),
      svg('path', { d, fill: layerColor(theme, tone(index), count) }),
    );
  }).reverse();
}

function drawn(theme: MerchantTheme, look: Look | 'stones', small: boolean): SVGElement[] {
  const { solid, tint, deep } = cardColors(theme);
  const punch = punchOf(theme.punch);
  const ground = (fill: string) => svg('rect', { width: W, height: FULL_H, fill });
  const stamp = (x: number, y: number, size: number, turn: number, ink: string, crease: string) =>
    punchGroup(punch, ink, crease, `translate(${x} ${y}) rotate(${turn}) scale(${size / 40}) translate(-20 -20)`);

  switch (look) {
    case 'cutOut': {
      const side = 212;
      const [x, y] = small ? [W / 2, 130] : [W - side * 0.62, 148];
      const layers = [solid, mix(solid, deep, 0.3), mix(solid, deep, 0.65), tint];
      return [ground(tint), ...[1.36, 1, 0.64, 0.3].flatMap((scale, index) => [
        svg('g', { opacity: 0.22 }, stamp(x, y - 2.4, side * scale, -8, SHADE, SHADE)),
        stamp(x, y, side * scale, -8, layers[index], layers[index]),
      ])];
    }
    case 'bigStamp':
      return [ground(solid), small ? stamp(210, 150, 250, -14, deep, solid) : stamp(262, 172, 288, -14, deep, solid)];
    case 'print': {
      const gap = small ? 84 : 52;
      const marks: SVGElement[] = [ground(solid)];
      for (let row = 0; row * gap * 0.8 < FULL_H + gap; row += 1) {
        for (let column = 0; column * gap < W + gap; column += 1) {
          marks.push(stamp(column * gap + (row % 2 ? gap / 2 : 0), row * gap * 0.8 + 8, gap * 0.6, ((column * 47 + row * 31) % 50) - 25, (column + row) % 3 ? tint : deep, solid));
        }
      }
      return marks;
    }
    case 'stripes': {
      const count = small ? 5 : 9;
      const width = W / count;
      return [ground(tint), ...Array.from({ length: count }, (_, index) => {
        const box = { x: index * width, width, height: FULL_H - 12 + width, rx: width / 2 };
        return svg('g', {},
          svg('rect', { ...box, y: -width + 3, fill: SHADE, opacity: 0.18 }),
          svg('rect', { ...box, y: -width, fill: index % 2 ? WHITE : solid }));
      })];
    }
    case 'checks': {
      const side = small ? 40 : 25;
      const lines: SVGElement[] = [ground(WHITE)];
      for (let x = 0; x < W; x += side * 2) lines.push(svg('rect', { x, width: side, height: FULL_H, fill: solid, opacity: 0.5 }));
      for (let y = 0; y < FULL_H; y += side * 2) lines.push(svg('rect', { y, width: W, height: side, fill: solid, opacity: 0.5 }));
      return lines;
    }
    default:
      return [ground(solid)];
  }
}

/** The card's picture with `stamps` of `count` pieces. `small` is the designer's thumbnail. */
export function cardArt(theme: MerchantTheme, stamps: number, count: number, small = false) {
  if (theme.coverURL && !small) return el(theme.coverURL);
  const look = lookOf(theme);
  const cut = isPaper(look);
  const height = cut ? PAPER_H : FULL_H;
  return svg(
    'svg',
    { class: `art${cut ? ' is-paper' : ''}`, viewBox: `0 0 ${W} ${height}`, preserveAspectRatio: cut ? 'none' : 'xMidYMid slice', 'aria-hidden': 'true' },
    ...(cut ? paper(theme, look, stamps, count) : drawn(theme, look, small)),
  );
}

function el(src: string) {
  const image = document.createElement('img');
  image.className = 'art';
  image.alt = '';
  image.decoding = 'async';
  image.src = src;
  return image;
}
