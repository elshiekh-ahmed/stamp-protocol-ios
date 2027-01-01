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
  `--rule`, `--accent`, `--accent-fill`, `--ok`, `--ok-solid`), the print inks (`--print-*`) for drawings and whole sections, and the card's own variables, which `cardStyle()`
  sets from the café's theme (`--solid`, `--tint`, `--panel`, `--panel-ink`, `--stamp`…). No new hex colours in
  components. Navy is for what you press; green is only for something earned.
- **The iPhone app leads on cards.** The site around them is a printed cafe poster (see DESIGN_LOG.md v6.0), but cards, stamp shapes and pictures match the app's; the drawing code is
  src/ui/card.ts, card-art.ts, card-colors.ts and punch.ts. This is a website, not an app in a frame: no bottom
  tab bar, phone width first, and a real layout on a computer.
- **Type:** Instrument Sans everywhere, bold and tight for headings. A café's card keeps the iPhone app's type
  (`--font-app`, `--font-app-display`) and the café's own lettering (`--m-font`) for its name.
- **Landing page:** its look comes from drawn, grainy artwork in `src/landing/art/` (listed in `src/landing/art.ts`, laid
  out in `src/styles/landing.css`). Don't redraw it as flat shapes: the rough edges and grain are the point. It loads on
  its own, so a tap never downloads it. Anything that moves is its own file. `counter-phone.webp` is the right end of
  `counter.webp`, for phones: when the counter changes, cut it again. The page is about punch cards, not
  pictures that fill in: `src/landing/punch-card.ts` puts a drawn scene over a strip of real holes. A card without
  a scene looks empty.
  The print in the frame is `wall-print.ts`: reward marks in the corners, food between them.
  How a card works (`card-3d.ts`, `clippings.ts`) and the wallet run on scrolling (`motion.ts`); the rest just plays.
  The wallet (`wallet.ts`) is one shape that turns into the phone, held on screen meanwhile, with the same three cards in both.
  There is one 3D card, and it stays matte paper: grain, a cut edge, no gloss. The drawer of lost cards is `lost-cards.ts`.
- **Places** (`src/screens/discover.ts`, `src/styles/discover.css`): plain cream with softer grain, so the cards bring
  the colour. Pictures tell it, not sentences: three tiles for how JOEYY works (`src/landing/story.ts`), and on each
  card what you go there for (`src/ui/treat.ts`) standing on the panel like a counter, over the visits to the reward.
  A new treat is drawn in the same hand as the others (`src/landing/art/treat-*.webp`) with nothing behind it.
- **Page styles** (`landing.css`, `discover.css`) load with their page and stay loaded after it. Keep every rule inside the
  file's `:where(.landing)` or `:where(.discover)` block, so none of them reaches another page.
- **Copy:** plain words from the diner's side, sentence case, short. Buttons say what happens. JOEYY is a rewards app for
  local spots, not just cafes or food: talk about being a regular, completing stamp cards and earning rewards. Any single spot is an example, never the point.
- **Security:** never trust the browser. Every tap is checked on the server, counters must go up,
  rewards are used once, pass links only open stamp cards. Never log or commit secrets: `.wallet/`
  (signing key, certificates) and `.demo/` stay git-ignored.
- **Wallet:** a pass's webServiceURL must be HTTPS, or iOS refuses the pass. Keep the http check in
  server/demo/service.ts.
- **No dead code:** when you replace something, delete the old code, its CSS and its docs.
- **Design changes** get a DESIGN_LOG.md entry with phone screenshots in docs/iterations/ and a
  `design-vX.Y` tag.
