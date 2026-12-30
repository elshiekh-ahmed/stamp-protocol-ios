import '../styles/business.css';

// The business site: /business and below. An owner makes their card, signs in with an email code,
// publishes, gets a stand on the counter, then lands on Today. Loaded on its own (main.ts imports it
// lazily), so customers never download it. Talks to the shared API through ./api.ts.

export { landingScreen } from './landing';
export { cardScreen, makeScreen, signInScreen } from './make';
export { settingsScreen } from './settings';
export { setupScreen, staffCardScreen } from './stand';
export { todayScreen } from './today';
