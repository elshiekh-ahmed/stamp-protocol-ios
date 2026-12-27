# JOEYY web: rules for this repo

The page a diner sees after tapping a JOEYY stand: their stamp card, rewards, Wallet pass and
sign-in, with no app. Mobile first. Read README.md for the tour and docs/identity-and-api.md for
the backend contract.

## Run and check

- `npm run dev`: demo mode on port 5180, with the demo backend (server/demo) and sample data.
- `npm run typecheck`: both tsconfigs (src/ and server/). Must pass before a commit.
- `npm run build:demo` and `VITE_API_BASE=https://api.example.test npm run build`: both must pass.
  A prod build without VITE_API_BASE must fail, and so must a prod build with a test API or a test
  build (`--mode api`) with the prod API as `VITE_API_BASE` or `API_TARGET`. The prod bundle must contain no demo code.
- Check UI changes in a browser at 390px and 320px wide, with no console errors.

## How the code is laid out

- `src/api/types.ts` is the contract (StampApi). `src/api/http.ts` calls the real backend;
  `src/api/demo.ts` adds demo-only calls. Any route change updates types.ts, http.ts,
  server/demo/routes.ts and docs/identity-and-api.md together.
- `src/screens/` are pages, `src/ui/` are pieces. A card looks the same everywhere because the tap
  page and an opened card both use `cardSections()` in src/screens/shared.ts. Keep it that way.
- `server/demo/` stands in for the real backend and must follow the same rules (replay protection,
  merge rules, single-use redemption). Demo-only routes live under /api/demo and only exist in demo mode.
- `server/apple-pass.ts`, `server/pass-art.ts`, `server/apns.ts`: Wallet passes and their updates.

## Rules

- **Colours only from theme tokens** in src/styles/tokens.css (`--paper`, `--surface`, `--text`, `--muted`,
  `--rule`, `--accent`, `--accent-fill`, `--ok`, `--ok-solid`) and the card's own variables, which `cardStyle()`
  sets from the café's theme (`--solid`, `--tint`, `--panel`, `--panel-ink`, `--stamp`…). No new hex colours in
  components. Orange is for what you press; teal is only for something earned.
- **The iPhone app leads.** Cards, stamp shapes and pictures match `apps/ios/DESIGN.md`; the drawing code is
  src/ui/card.ts, card-art.ts, card-colors.ts and punch.ts. This is a website, not an app in a frame: no bottom
  tab bar, phone width first, and a real layout on a computer.
- **Type:** Nunito (`--font-display`) for headings and figures, the system font for everything else, and the
  café's own lettering (`--m-font`) for its name.
- **Copy:** plain words from the diner's side, sentence case, short. Buttons say what happens.
- **Security:** never trust the browser. Every tap is checked on the server, counters must go up,
  rewards are used once, pass links only open stamp cards. Never log or commit secrets: `.wallet/`
  (signing key, certificates) and `.demo/` stay git-ignored.
- **Wallet:** a pass's webServiceURL must be HTTPS, or iOS refuses the pass. Keep the http check in
  server/demo/service.ts.
- **No dead code:** when you replace something, delete the old code, its CSS and its docs.
- **Design changes** get a DESIGN_LOG.md entry with phone screenshots in docs/iterations/ and a
  `design-vX.Y` tag.
