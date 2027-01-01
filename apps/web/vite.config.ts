import { defineConfig, loadEnv, type Plugin } from 'vite';

// Three modes, picked with --mode (see package.json):
//   demo  Sample data on the demo backend (server/demo), mounted in the dev and preview servers, with
//         the Preview states bar. For pitches on the team's phones. VITE_API_BASE is ignored.
//   api   Test data, marked "Test" on every page. The test site (try.thejoeyy.site) is built with
//         VITE_API_BASE=https://api-dev.thejoeyy.site, the test iPhone app's API. Without it, the page
//         runs against an API on this Mac: the dev and preview servers pass /v1 through to API_TARGET
//         (default http://localhost:8080), so the page and the API share one origin.
//   prod  The prod site: the prod API at VITE_API_BASE, which is required. No demo backend, no Wallet
//         signing here (the backend signs passes), and no demo code in the bundle.
// Each mode refuses the other environment's API (checkApi), so test and prod never mix.
// `vite` with no --mode is demo; `vite build` with no --mode is prod, so a forgotten flag can only
// fail a build, never ship sample data.
type AppMode = 'demo' | 'api' | 'prod';

function appModeFor(mode: string, command: 'serve' | 'build'): AppMode {
  if (mode === 'demo' || mode === 'api' || mode === 'prod') return mode;
  if (mode === 'production') return 'prod';
  if (mode === 'development' && command === 'serve') return 'demo';
  throw new Error(`Unknown mode "${mode}". Use --mode demo, --mode api or --mode prod.`);
}

const PROD_API = 'https://api.thejoeyy.site';
/** The only JOEYY names test may use. Every other thejoeyy.site name, and joeyy-prod-* in Azure, is prod. */
const TEST_HOSTS = ['try.thejoeyy.site', 'api-dev.thejoeyy.site'];

/**
 * Stops a build or dev server that would join a page to the other environment's data. Prod takes the
 * prod API and nothing else, apart from a `.test` placeholder for checks: those names never exist, so
 * such a build can't reach any data. Test takes anything that isn't prod.
 */
function checkApi(mode: 'api' | 'prod', address: string, setting: string) {
  const { protocol, hostname, origin } = new URL(address);
  if (mode === 'prod') {
    if (origin === PROD_API || (protocol === 'https:' && hostname.endsWith('.test'))) return;
    throw new Error(`${setting}=${address} is not the prod API. The prod site only talks to ${PROD_API}. For the test site use --mode api.`);
  }
  const prod = (/(^|\.)thejoeyy\.site$/.test(hostname) && !TEST_HOSTS.includes(hostname)) || hostname.startsWith('joeyy-prod');
  if (prod) throw new Error(`${setting}=${address} is prod. The test site only talks to test data.`);
}

// The demo backend serves /v1/web/*, /api/demo/* and /api/wallet/apple/*. Loaded only in demo mode,
// so a prod server never answers with sample data.
function demoServer(): Plugin {
  const load = async () => (await import('./server/demo/routes')).demoBackend;
  return {
    name: 'joeyy-demo-backend',
    configureServer: async (server) => void server.middlewares.use(await load()),
    configurePreviewServer: async (server) => void server.middlewares.use(await load()),
  };
}

// Which site this is, readable without running the page: the tab says "JOEYY Test" on the test site, as the
// test iPhone app says "JOEYY Dev", and infra/deploy-web.sh checks the meta tag on the live address.
function siteName(mode: AppMode): Plugin {
  return {
    name: 'joeyy-site-name',
    transformIndexHtml: (html) => ({
      html: mode === 'api' ? html.replace('<title>JOEYY</title>', '<title>JOEYY Test</title>') : html,
      tags: [{ tag: 'meta', attrs: { name: 'joeyy-site', content: mode === 'api' ? 'test' : mode } }],
    }),
  };
}

// Single-page app: /t (tag tap), /c (your cards), /r (redeem), /w (Wallet link) all serve index.html.
export default defineConfig(({ mode, command }) => {
  const appMode = appModeFor(mode, command);
  const apiBase = loadEnv(mode, process.cwd(), 'VITE_').VITE_API_BASE || process.env.VITE_API_BASE;
  if (appMode === 'prod' && !apiBase) {
    throw new Error(
      'Prod mode needs VITE_API_BASE (the real backend), e.g. VITE_API_BASE=' + PROD_API + ' npm run build. ' +
        'For sample data use npm run dev or npm run build:demo.',
    );
  }
  if (appMode === 'demo' && apiBase) {
    console.warn(`\n  Demo mode: ignoring VITE_API_BASE (${apiBase}). The page uses the demo backend.\n`);
  }
  const apiTarget = process.env.API_TARGET || 'http://localhost:8080';
  if (appMode !== 'demo' && apiBase) checkApi(appMode, apiBase, 'VITE_API_BASE');
  if (appMode === 'api') checkApi(appMode, apiTarget, 'API_TARGET');
  return {
    appType: 'spa',
    plugins: [siteName(appMode), ...(appMode === 'demo' ? [demoServer()] : [])],
    define: {
      'import.meta.env.VITE_MODE': JSON.stringify(appMode),
      // Empty means "this origin": demo answers itself, and a local api mode has /v1 passed through to the API.
      'import.meta.env.VITE_API_BASE': JSON.stringify(appMode === 'demo' ? '' : apiBase ?? ''),
    },
    // changeOrigin stays off: the API only accepts a write whose Origin matches the Host it sees.
    ...(appMode === 'api'
      ? {
          server: { proxy: { '/v1': { target: apiTarget, changeOrigin: false } } },
          preview: { proxy: { '/v1': { target: apiTarget, changeOrigin: false } }, allowedHosts: ['.trycloudflare.com', '.thejoeyy.site'] },
        }
      : {}),
    // cssTarget: nested styles are written out flat, for iPhones from before Safari 16.5.
    build: { target: 'es2020', cssTarget: ['chrome111', 'safari16.4'], cssMinify: true },
    // A Cloudflare quick tunnel (cloudflared tunnel --url http://localhost:5180) gives the demo an
    // https:// address, which Wallet needs before passes can update themselves. Vite otherwise
    // refuses requests for host names it doesn't know.
    ...(appMode === 'demo'
      ? { server: { allowedHosts: ['.trycloudflare.com'] }, preview: { allowedHosts: ['.trycloudflare.com'] } }
      : {}),
  };
});
