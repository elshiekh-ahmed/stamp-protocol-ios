# Moving fully from Node to .NET

**Status:** proposal, waiting for the owner's decisions (at the end). Written 2026-12-30.

**Proposed date to switch Node off: Monday 1 February 2027.** Node's code and its Azure app are then deleted four weeks
later, on **Monday 1 March 2027**, if nothing went wrong.

## In one paragraph

JOEYY has two backends that do almost the same job: the original one in Node (`services/api`) and its rewrite in
ASP.NET (`services/api-dotnet`). Every customer-facing address already goes to the .NET one: the iPhone app, the test
website and all of prod. The Node one still runs in dev as `joeyy-api-node`, but as far as the code shows, nothing calls
it any more. Keeping two copies means every change has to be made twice, and they slowly drift apart: the .NET one
already has things Node doesn't (using a free drink, punch shapes on chip cards, the app's account cards, and the
owner's stand request, paused stamps and two extra dashboard numbers).
This plan finishes the move: a few small things are ported, Node is switched off, and after four quiet weeks it is
deleted.

## Where things stand today

| Part | Node (`services/api`) | .NET (`services/api-dotnet`) |
|---|---|---|
| What the iPhone app talks to | No | **Yes** (dev and prod) |
| What the website talks to (test site, and prod when it's up) | No | **Yes** |
| Runs in prod | No | **Yes** (`joeyy-prod-api`) |
| Runs in dev | `joeyy-api-node` (sign-in, business routes; its NFC/Wallet part is off) | `joeyy-api` |
| Sign-in: Apple, Google, email codes | Yes | Yes |
| Sign-in: phone codes | Yes (switched off in Azure) | **No**, answers "unavailable" |
| Website Sign in with Apple | No | Yes |
| Business owner routes, places, stands, images | Yes | Yes |
| Business owner: stand request, paused stamps, `oneStampAway` and `returningCardholders` on the dashboard | **No** | Yes |
| Website taps, cards, Wallet | Yes | Yes |
| Chip cards (`/api/v1`): use a free drink, punch shapes | **No** | Yes |
| The app's account cards (`/v1/customer`) | **No** | Yes |
| Database migrations (`npm run migrate` / `dotnet … migrate`) | Yes | Yes (what CI and prod use) |
| Helper commands (see below) | Yes | Mostly no |

Both use the same database tables and the same migration files in `services/api/db/migrations/`.

## Keeping them the same until then

Two checks now run in GitHub on every pull request that touches them:

- **API parity** (`.github/workflows/api-parity.yml`). Starts both backends on a throwaway database, sends both the
  same 110 requests (sign-in, business owner, website taps and cards, chip taps, Wallet) and fails if any answer
  differs. Run it yourself with `npm run parity` in `services/api` (see the top of `services/api/scripts/parity.mjs`).
  The answers that differ on purpose are listed in that script with the reason; today there are five: the five
  .NET-only features above. This replaces the 47-request comparison from November, which was never saved in the repo.
- **Shared lists** (`.github/workflows/shared-lists.yml`). The card options (punch shapes, looks, moods, lettering,
  original artwork) are each written in four to six places: the app, the website, both backends and the database. They now
  have one source, `shared/card-options.json`, and the check fails when a copy doesn't match it. To add a shape, add
  it there first; the check then names every file to change.

**Rule until the switch-off:** new features go into .NET only. Don't port them back to Node; add a line to the list of
known differences in `parity.mjs` instead. Bug fixes that affect both should be made in both.

## What's left to do before Node is switched off

In this order:

1. **Watch `joeyy-api-node` for two weeks (until about 15 January).** Look at its request count in the Azure portal
   (Container App → Metrics → Requests). It scales to zero, so it should show next to nothing. If something still
   calls it (for example an old TestFlight build), find out what before going on. One thing to confirm here:
   `services/api-dotnet/README.md` says the business website still sends email codes to Node, but the website is built
   with only one API address (`api-dev.thejoeyy.site`, the .NET one), so that line looks out of date.
2. **Decide about phone-code sign-in.** It's the one feature only Node has. It's switched off in Azure, and no app
   offers it. Recommendation: don't port it now; build it in .NET later if it's ever wanted.
3. **Port the helper commands that are still needed.** These are small scripts in `services/api/scripts/` that people
   run by hand:

   | Command | What it does | Plan |
   |---|---|---|
   | `npm run auth:key` | Makes a sign-in signing key | Port to .NET (`dotnet Joeyy.Api.dll auth-key`), or keep as a short standalone script |
   | `npm run token` | Makes a test sign-in token on your own computer | Port, same way |
   | `npm run seed:places` | Adds sample places to a test database | Port, or replace with a SQL file |
   | `npm run images:cleanup` | Deletes unused images | Not needed: .NET does this by itself every hour |
   | `npm run migrate` | Applies database changes | Not needed: `dotnet Joeyy.Api.dll migrate` already does it, and CI uses that |
   | `npm run native:import`, `native:link-tag`, `native:set-punch` | Set up chip cafes for the anonymous test cards | Keep until the test cards are removed (below); they only touch the database |

4. **Finish the "how to run it on your computer" guides.** `docs/setup/dev-database.md` already starts the .NET api;
   it still uses `npm run token` for test tokens (step 3). `services/api/README.md` still describes running Node.
5. **Point the after-merge safety net at .NET.** `post-merge.yml` reverts a merge that breaks the Node tests. It should
   run the .NET tests instead (they already run on every pull request in `api-dotnet.yml`). Another session is
   editing `post-merge.yml` now, so do this after that work lands.

## Switch-off day (Monday 1 February 2027)

1. Stop `joeyy-api-node` in Azure (Container App → Stop). Don't delete it yet: starting it again is the way back.
2. Check the app and the test website: sign in, tap a stand, open the cards, add a card to Wallet.
3. Keep the last Node image in the registry, so Node can come back within minutes if needed.

## Four weeks later (Monday 1 March 2027): delete

If nothing needed Node in those four weeks:

- **In Azure (the owner):** delete the `joeyy-api-node` Container App. First check that dev's Key Vault still holds
  the sign-in secrets (`auth-signing-key`, `sign-in-pepper`); they are copies of Node's, and dev's .NET api needs them.
- **In the repo:** delete `services/api` except what .NET still reads: the migrations (`db/migrations/`) and the time
  zone list (`src/time-zones.txt`). Move those two to a neutral place (for example `db/migrations/` at the top of the
  repo) in the same pull request, and update the paths in `deploy.sh`, the .NET `Dockerfile`, `Joeyy.Api.csproj` and
  the workflows. Also delete: `api.yml`, the Node part of `post-merge.yml`, the parity check (it has nothing left to
  compare), Node's own `Dockerfile`, and the "Going back to the Node backend" section of `infra/README.md`.
- **Docs:** update `AGENTS.md`, `docs/azure-architecture.html` and `docs/azure-architecture-explained.md`, which still
  describe two backends.

### Not tied to this date: the anonymous test cards

The chip prototype (`NATIVE_PROTOTYPE_MODE`, the `native_*` tables, the verifier container and the `native:*`
commands) is a separate clean-up, already on the to-do list in `AGENTS.md`. It can go once testers have moved to
builds that use account cards. It doesn't need Node either way, so it doesn't hold up this plan. When it goes, Node's
`src/native`, `support.mjs` and `wallet.mjs` would have gone anyway.

## Risks, and what keeps them small

| Risk | What keeps it small |
|---|---|
| Something still calls Node and breaks when it stops | Two weeks of watching its request count first; stopping (not deleting) for four weeks, so it can be started again |
| People get signed out | Tokens name `joeyy-api-node`'s address as their issuer. That's only a name: **keep it as it is** in `infra/dev.bicepparam`, even after the app is deleted. Changing it would sign everyone out |
| Email sign-in sends returning people to new, empty accounts | Both backends must use the same `SIGN_IN_HASH_PEPPER`. Dev's .NET api already uses a copy of Node's; check it's in Key Vault before deleting Node |
| Node and .NET drift apart before the date | The parity check on every pull request; the shared-lists check |
| Things the parity check can't see | It compares answers, not Wallet pass pictures, image files, background workers or rate limits. The .NET tests cover those, and they already run on every pull request |
| Losing the safety net that reverts bad merges | Point `post-merge.yml` at the .NET tests before deleting the Node tests (step 5) |
| Two backends both running Wallet on one database | Already handled: Node's NFC/Wallet part is off in dev. Stopping Node removes the risk for good |

## Decisions for the owner

1. **The dates.** Switch Node off on Monday 1 February 2027 and delete it on Monday 1 March 2027?
2. **Phone-code sign-in.** Drop it for now (recommended), or port it to .NET before the switch-off?
3. **Azure.** Stopping and later deleting `joeyy-api-node` are changes in Azure that someone with access to
   `joeyy-dev-rg` has to make. Who does it?
4. **Required checks.** Should "API parity" and "Shared lists" be required before a pull request can merge? That's a
   setting the repo admin (Jaren) changes in GitHub.
