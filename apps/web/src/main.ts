import './styles/tokens.css';
import './styles/base.css';
import './styles/card.css';
import './styles/screens.css';
import './styles/frame.css';
import './styles/motion.css';
import { createApi } from './api';
import { interceptLinks, navigate, resolve, route } from './router';
import { cardsScreen, legalScreen, rewardsScreen, signedInScreen, walletRestoreScreen } from './screens/cards';
import { profileScreen } from './screens/profile';
import { redeemScreen } from './screens/redeem';
import { messagePage } from './screens/shared';
import { tapScreen } from './screens/tap';
import { connectHeader } from './ui/components';
import { installSpringEasings } from './ui/spring';

/**
 * Shows a page that's a file of its own. If the file doesn't arrive (no signal, or a newer version of the site has
 * replaced it), says so. Trying again loads the whole site afresh: asking for the same old file wouldn't help.
 */
async function loaded<T>(file: Promise<T>, show: (page: T) => void | Promise<void>) {
  let page: T;
  try {
    page = await file;
  } catch {
    messagePage({
      drawing: 'signal',
      headline: 'No connection',
      message: 'Check your signal and try again.',
      action: { label: 'Try again', onClick: () => window.location.reload() },
    });
    return;
  }
  await show(page);
}

async function start() {
  installSpringEasings();
  // iOS only shows :active (press feedback) once the page listens for touches.
  document.addEventListener('touchstart', () => undefined, { passive: true });
  // The header's hairline shows only once content scrolls under it.
  const edge = () => document.documentElement.toggleAttribute('data-scrolled', window.scrollY > 4);
  window.addEventListener('scroll', edge, { passive: true });
  const api = await createApi();
  connectHeader(api);
  // The landing page and Places have drawings, so they're loaded on their own: a tap at a stand never downloads them.
  route('/', () => loaded(import('./screens/home'), (page) => page.homeScreen(api)));
  route('/t', (_params, query) => tapScreen(api, query));
  // The paths the team's programmed stands use (the app's verifier accepts all three).
  for (const path of ['/tap', '/tag', '/tagtt']) route(path, (_params, query) => tapScreen(api, query));
  route('/c', (_params, query) => cardsScreen(api, query.get('open') ?? undefined));
  // A card's own address opens it in Your cards, so a card looks the same however you get to it.
  route('/c/:businessId', ({ businessId }) => navigate(`/c?open=${encodeURIComponent(businessId)}`, { replace: true }));
  route('/rewards', () => rewardsScreen(api));
  route('/r/:intentId', ({ intentId }) => redeemScreen(api, intentId));
  route('/w/:token', ({ token }) => walletRestoreScreen(api, token));
  route('/signed-in', (_params, query) => signedInScreen(api, query));
  route('/discover', (_params, query) => loaded(import('./screens/discover'), (page) => page.discoverScreen(api, query.get('q') ?? '')));
  route('/me', () => profileScreen(api));
  // The business site, loaded only when an owner opens it.
  const business = () => import('./business');
  route('/business', () => loaded(business(), (page) => page.landingScreen()));
  route('/business/sign-in', () => loaded(business(), (page) => page.signInScreen()));
  route('/business/setup', (_params, query) => loaded(business(), (page) => page.setupScreen(query)));
  route('/business/today', () => loaded(business(), (page) => page.todayScreen()));
  route('/business/card', () => loaded(business(), (page) => page.cardScreen()));
  route('/business/stands', () => loaded(business(), (page) => page.standsScreen()));
  route('/privacy', () => legalScreen('privacy'));
  route('/terms', () => legalScreen('terms'));

  interceptLinks();
  void resolve();
  // The Sample data bar and Preview states: demo build only, so prod never bundles them.
  if (import.meta.env.VITE_MODE === 'demo') void import('./demo/panel').then(({ mountDemoPanel }) => mountDemoPanel());
}

void start();
