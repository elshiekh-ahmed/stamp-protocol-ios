# AGENTS.md: Project context for AI coding sessions

Read this first. It describes the current state of JOEYY so a new session can continue without the earlier chat history. Keep it up to date when things change.

## What JOEYY is

JOEYY is a cafe loyalty app.
- A customer taps their iPhone on an **NTAG 424 DNA NFC chip** at the counter.
- The backend decrypts and verifies the tap, then awards a stamp.
- An **Apple Wallet** loyalty pass updates automatically.

The owner (Yesake, GitHub `Yesaket`) is not deeply technical. Explain things in plain language, keep answers short, and show steps.

## Repo layout (monorepo: github.com/elshiekh-ahmed/stamp-protocol-ios)

- `apps/ios/`: SwiftUI iOS app. `project.yml` is the XcodeGen source; **`JOEYY.xcodeproj` must equal `xcodegen generate`** (CI checks), and the build number lives in `project.yml` (`CURRENT_PROJECT_VERSION`) for builds made by hand; the TestFlight workflow overrides it.
  - Source folders: `JOEYY/{App,Customer,Business,Shared}`. The **Tap tab** (NFC + Wallet) is in `JOEYY/Customer/Tap/`.
  - **Two apps from one target** (`docs/environments.md`): scheme `JOEYY` (Debug, Release) builds **JOEYY Dev** (`com.joeyy.customer.dev`) with the `JOEYY_DEV` flag and demo tools; scheme `JOEYY Prod` (Production configuration) builds **JOEYY** (`com.joeyy.customer`) without them, with prod addresses set in `project.yml`. Put demo-only code in `#if JOEYY_DEV`; `.github/scripts/ios-prod-check.sh` (last step of ios.yml) fails if demo text reaches the prod app.
  - **Design:** read `apps/ios/DESIGN.md` before changing anything people see (playful, Duolingo-like). Project skills in `.claude/skills/` (game-feel, animation-patterns, ux-writing, milestone-celebration; see its README) help with feel, motion and copy; DESIGN.md wins where they differ. Check changes with `apps/ios/Tools/screenshots.sh <label>`, which saves simulator screenshots of every tab to `apps/ios/.build/screenshots/`. The tag `og-ui` is the design before the playful redesign.
  - The Tap tab has **two modes**; JOEYY Dev can switch between them on the tab (`TapModeSwitch`), `LOYALTY_PROTOTYPE_MODE` picks the starting one, and prod has only `NO`. `NO`: the signed-in JOEYY account's cards, the same ones the website shows (`AccountTapView`, `/v1/customer/*` at `JOEYY_API_BASE_URL`, which is also where sign-in goes; needs the website routes on in that backend: `webOrigin` in its bicepparam, which sets `WEB_ROUTES=1`). `YES`: the anonymous NFC prototype (`TapView`, `/api/v1/*` at `LOYALTY_API_BASE_URL` from `Config/App.xcconfig` or the git-ignored `Config/Local.xcconfig`), with its own test cards in the `native_*` tables. The app no longer calls the Node API.
  - Release tooling: `Tools/archive-live-tap.mjs` (+ `check-native-service.mjs`) and `Config/`. Run them from `apps/ios`.
  - Every UI test must be listed in exactly one shard in `JOEYYUITests/shards.txt` (`node .github/scripts/ui-tests.mjs check`).
- `apps/web/`: Vite web page for diners (teammates' work).
  - **Two sites from one commit**, like the two apps (`docs/environments.md` → "The website"): the test site (`--mode api`, marked "Test", `try.thejoeyy.site`) and the prod site (`--mode prod`, not up yet). Each build refuses the other's API, and the .NET api refuses to start with the other environment's settings (`Infrastructure/EnvironmentGuard.cs`; add new addresses there). Deploys: `infra/deploy-web.sh`, `deploy-web.yml` (off until enabled).
- `services/api/`: the shared **Node** API (Fastify, TypeScript): sign-in (Apple, Google, one-time codes), places, partner routes, images.
  - It also holds the **Node reference implementation of NFC/Wallet** in `src/native/` (plus `support.mjs`, `wallet.mjs`). Docs: `native-nfc.md`.
  - `db/migrations/` is the **single source of SQL** for every service. Add new numbered files (next is `0009_…`); never edit or rename an applied one.
- `services/api-dotnet/`: the **ASP.NET Core (.NET 10) NFC/Wallet api**. This is what `infra/deploy.sh` deploys as `joeyy-api` (image `joeyy-api-dotnet`).
  - Same routes, responses, env vars and SQL as the Node `src/native`; 31 xUnit tests; CI (`api-parity.yml`, `npm run parity` in `services/api`) sends both backends the same 110 requests and fails on any answer not listed as a known difference in `scripts/parity.mjs`. New features go into .NET only (add them to that list); Node is to be switched off on 2027-02-01 if the owner agrees (`docs/node-to-dotnet-cutover.md`).
  - Also ported, always on: the business owner's routes (`/v1/partner/*`: business, images with the hourly cleanup, card versions, dashboard, notifications, stands, activity) and `/v1/places`. Not ported (Node only): phone codes. See `services/api-dotnet/README.md`.
  - `Web/` has the website's taps, cards, redeem windows, Wallet passes and sign-in with email codes (`SignIn/` sends and checks them), Apple and Google, off unless `WEB_ROUTES=1` (needs migrations 0007 and 0008, and 0009 for Apple or Google). Phone codes are not ported. `SIGN_IN_HASH_PEPPER` must be the same on both backends, or people land in new, empty accounts. The website still runs on the Node API. Only one backend may run the website's Wallet against a database (`WALLET_*` set on one only), and it must be the one serving all `/v1/web` traffic.
  - Build context is the repo root (`-f services/api-dotnet/Dockerfile .`).
  - Local .NET 10 SDK is in `~/.dotnet` (set `DOTNET_ROOT=$HOME/.dotnet PATH=$HOME/.dotnet:$PATH`). Test Postgres: Docker `joeyy-dotnet-pg` on 127.0.0.1:55432.
- `services/verifier/`: the "verifier" sidecar container.
  - Python `sdm-backend`, pinned commit 37585f0c, MIT licence.
  - Private, at `127.0.0.1:5005`, endpoint `GET /api/tagtt?picc_data=..&cmac=..`.
- `infra/`: Azure Bicep and scripts.
  - `foundation.bicep`: one-time Owner setup.
  - `app.bicep`: Container App (`apiImageName` picks the Node or .NET image; `dev.bicepparam` sets .NET). `foundation.bicep`, `app.bicep` take `envName` (`dev` keeps its original names; `prod` → `joeyy-prod-*` in `joeyy-prod-rg`).
  - `dev.bicepparam`, `prod.bicepparam`, `registry-access.bicep`, `owner-setup.sh`, `deploy.sh` (`ENV_NAME=prod` promotes dev's images, never builds), `README.md` ("Production" section). Rollback to Node: `infra/README.md` → "Going back to the Node backend" (last Node NFC image `joeyy-api:72959913a272`).
- `.github/workflows/`: `ios.yml`, `web.yml`, `api.yml` (pull request gates), `post-merge.yml` (after every merge, the tests for the areas it changed (`.github/scripts/changed-areas.mjs`); **auto-reverts a merge** whose unit, API (Node or .NET) or web tests fail), `api-dotnet.yml`, `release.yml`, `testflight.yml` (manual TestFlight upload of the Dev or Prod app, signed with an App Store Connect API key; environments `testflight-dev`/`testflight-prod`), `deploy-backend.yml` (dev: auto-deploy of the .NET api, inactive until the `AZURE_*` variables exist; prod: on `v*` tags of verified commits, GitHub environment `production` (no required reviewers yet), inactive until `PROD_DEPLOY_ENABLED=true`), `migrate-database.yml` (manual, per environment; both it and `infra/deploy.sh` use `infra/migrate.sh`).
- `docs/`: `README.md` is the index. For the owner: plain-English guides.
  - `azure-architecture.html`: interactive chart with two tabs: "Azure tour" (whole system) and "ASP.NET & containers" (inside the api container, Dockerfile, settings, deploy steps, known limits). Keep both in step with the code; it is the owner's main reference for how the flow works.
  - `azure-architecture-explained.md`: essay. `how-to-update.md`: how to update the app, containers and database.
- `~/Projects/cafe-wallet-prototype` (outside the repo, older first prototype) holds the secrets. **Never print or commit these:**
  - Apple pass signing certs in `certs/`.
  - The chip key in `services/sdm/.env.sdm`.

## Current state (Nov 2026)

- **Branches:** `main` has the monorepo layout, real sign-in and the shared Node API, but **not** the NFC/Wallet work. `feature/merge-main-nfc-dotnet` integrates the Azure NFC/Wallet work and the ASP.NET api onto that layout, with every gate green locally; it supersedes `feature/azure-nfc-wallet` and `feature/dotnet-backend` (PR #8), which should not be merged separately.
- The NFC/Wallet api is **live on Azure (dev, not prod)**: https://joeyy-api.happycoast-32e2d60b.westus.azurecontainerapps.io (`/api/v1/healthz`).
  - Since 2026-11-20 it runs the **ASP.NET** version (image `joeyy-api-dotnet:1811da01447b`). `NODE_ENV=development`, `NATIVE_PROTOTYPE_MODE=1` (anonymous guest cards: **each phone has its own card**), `NATIVE_NFC_KEY_MODE=factory-test` (the chip's default test key).
- **New Wallet card look (2026-12-26):** the .NET api draws passes like the app's cards. One pass holds two looks: `posterGeneric` (iOS 27, full-card picture) and `storeCard` (older iPhones). No QR code. A signed sample was seen on two iPhones (iOS 27 and older) and the spacing corrected from it. Still to check: that cards already in Wallet switch over (a pass is only redrawn at its next stamp).
- **TestFlight build 4** points at that URL. Confirmed on a phone: scans verify (read counter rises), stamps save, and the Wallet pass updates itself.
- **A second app, `joeyy-api-node`**, runs the shared Node API (sign-in etc.), `AUTH_MODE=live`, `TRUST_PROXY=1`, scales to zero. Same environment, registry, identity and **database** as `joeyy-api`. It has the NFC/Wallet part switched off, so it never re-signs Wallet passes.
- **Database `joeyyRewards`** has migrations `0001`–`0003`, `0004_native_nfc`, `0005_native_prototype`, `0004_sign_in`, `0006_account_email` applied. The two `0004`s are harmless: migrations are tracked by full name.
- **Shared cards (dev switched 2026-12-27):** with `LOYALTY_PROTOTYPE_MODE=NO` the Tap tab uses the real sign-in and the website's tables through `/v1/customer/*`, so the app and the website show the same cards for one account. That needs both on one API and one schema:
  - Dev: `joeyy-api` (`https://api-dev.thejoeyy.site`, schema `public`) serves the test website and the app. `webOrigin` in `infra/dev.bicepparam` turns the website routes on. The test site's old API copy in `joeyy-web-test` and schema `web_test` stay for going back (`infra/README.md` → "Moving the test site to joeyy-api"). Don't set `WEB_ROUTES=1` by hand: every merge to `main` redeploys from the bicepparam.
  - Prod: the routes come on with the repository variable `PROD_WEB_ORIGIN` (not set yet) and prod's chip keys. The Production app config is `LOYALTY_PROTOTYPE_MODE=NO`, so until then a prod build's Tap tab says "This server doesn't have account cards switched on yet."
  - TestFlight builds of the dev app use account sign-in (`testflight.yml` runs `archive-live-tap.mjs` without `--prototype`, which stops unless the server has `/v1/customer` on). Builds made before that keep the anonymous test cards.
  - Prototype guest cards (`native_*`) are not carried over. Home, Redeemed and the business side still live only on the phone.
- **Real taps on Home (branch `feature/playful-ui`):** server cards from chip taps (`LiveCard`) become the app's own cards via `LiveCafes` and `LoyaltyStore.syncLive` (only what changed since the last sync is applied), so they show on Home, Redeemed and the cafe page; after a tap the app opens that cafe's page and the stamp lands there. Still not linked to the real sign-in (Apple/Google/code): the Tap guest session is separate.
- **Prod is half built** (`docs/environments.md` lists who does what). Done 2026-12-15/16, from Azure Cloud Shell: `joeyy-prod-rg` (elshiekh-ahmed is Owner and prod's sole admin, since guests can't create the `joeyy-prod-admins` group), `infra/owner-setup.sh`, `infra/prod-database-setup.sh`, `infra/prod-migrate.sh --apply` (migrations 0001–0008), `infra/prod-secrets.sh` (Wallet pass `pass.com.joeyy.customer`, team S23DT2V34P, expires 2028-01-15), and the GitHub `production` environment. Still needed:
  - (done 2026-12-16) prod is live at https://joeyy-prod-api.happycliff-ae4137c0.westus.azurecontainerapps.io (`prototypeMode:false`, `factoryKeyTest:false`, email sign-in); dev auto-deploys on merge to `main`. Deploy prod from the `verified` tag (Actions → Deploy backend → prod).
  - the Apple app IDs and TestFlight setup, DNS for `thejoeyy.site`, a prod Google client,
  - real per-cafe chip keys, and server-backed customer cards and business data (today both live only on the phone).
- Sign-in (Apple, Google, email codes) now runs in the ASP.NET api too (#48, #49). Prod uses `AUTH_MODE=live` with its own issuer and keys; the code refuses prototype mode and dev sign-in when `NODE_ENV=production`.

## Azure (subscription dbaa0ed1-cf1e-4e64-aa37-b20d3d74198c, tenant 939f4731-d4d0-4cc5-b75e-decd2df66d0a)

Resource group `joeyy-dev-rg` (westus). The Entra group `joeyy-devs` is Owner on it.

| Resource | Name |
|---|---|
| Container App: NFC/Wallet api (ASP.NET) + verifier, 1 replica | `joeyy-api` |
| Container App: shared Node API, scales to zero | `joeyy-api-node` |
| Container Apps environment | `joeyy-dev-env` |
| Container Registry | `joeyydevacrq6nfbh` |
| Key Vault (secrets: signer-cert, signer-key, wwdr-cert, sdm-master-key) | `joeyy-dev-kv-q6nfbh` |
| PostgreSQL Flexible Server (Entra auth only; delete lock) | `joeyy-dev-pg`, database `joeyyRewards` |
| Blob storage | `joeyydevimages` |
| Log Analytics | `joeyy-dev-logs` |
| Identity used by the apps (also their Postgres login) | `joeyy-api-identity` |
| Identity used by GitHub OIDC (clientId 7351325d-f164-4335-aa96-d6260128bad9) | `joeyy-github-deployer` |

## How things flow

1. **Scan:** the app calls `POST /api/v1/taps` with the chip URL. The api calls the verifier (local HTTP) to decrypt and check the signature. The api checks that the counter is greater than the last counter (replay → 409; tamper → 422). One database transaction then adds the stamp, and the api replies to the app.
   - **Use a free drink:** with a ticket open, the app sends the scan to `POST /api/v1/redemptions` (`url`, `requestId`, `cardId`) instead. It takes one reward off, adds no stamp, and only works at the cafe that gave it. The same `requestId` always gets the same answer, so the app can resend an unanswered scan. This covers the `native_*` cards only, not the website's cards. **Needs migration `0010_native_redeem`: run it (dev and prod) before deploying, or `/api/v1/healthz` answers 503.** The app side is on `feature/playful-ui`.
   - **Punch shapes:** a published card's shape is `theme.punch` (no migration). A chip cafe's is `native_cafes.punch` (migration `0011_native_punch`, needed before the api that reads it), set with `npm run native:set-punch`; the app and the Wallet pass draw it. The list, like the card looks, moods, typefaces and artworks, comes from `shared/card-options.json`: change it there first, then every copy that `node .github/scripts/shared-lists.mjs check` (CI `shared-lists.yml`) names (Swift, both APIs, the website, and a new migration for the SQL check).
2. **Wallet update:** a 15-second worker rebuilds and signs the `.pkpass` and queues `native_wallet_jobs`. It sends an empty APNs push. Wallet then calls `/wallet/v1/devices/...` and `/wallet/v1/passes/...` to fetch the new pass.
3. **Deploy:** `infra/deploy.sh` (by hand, or via `deploy-backend.yml` once enabled) signs in to Azure, runs `az acr build`, then updates the Container App.

## Common commands

- **Node API tests:** `cd services/api && npm test` (needs Node 22.18+, local PostgreSQL via `PGHOST=127.0.0.1 …`, `openssl`, `unzip`).
- **ASP.NET tests:** `cd services/api-dotnet && dotnet test` (needs the throwaway local Postgres, see its README).
- **Deploy by hand:** `infra/deploy.sh` (needs a clean git tree). Add `--upload-secrets` to push certs and keys to Key Vault.
- **Database migrations:** `infra/deploy.sh` applies pending ones (`infra/migrate.sh`) just before switching versions; in GitHub only once the repository variables `DEPLOY_MIGRATE`/`PROD_DEPLOY_MIGRATE` are `apply` (off until the deploy identities have database logins; `infra/README.md` → "Migrations during deploys"). Until then, run them first: Actions → Migrate database, or `PGUSER=<your Entra login> infra/migrate.sh` (`--check` only lists them). Migrations must keep the running version working.
- **iOS TestFlight:** Actions → **TestFlight** → Run workflow (`dev` from any branch; `prod` from the `verified` tag). Build numbers are automatic (`TESTFLIGHT_BUILD_BASE` + run number). Needs the secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (App Store Connect Team API key, Admin); see `docs/how-to-update.md`. By hand on a Mac (from `apps/ios`):
  1. Bump `CURRENT_PROJECT_VERSION` in `project.yml`, then `xcodegen generate`.
  2. Archive: `node Tools/archive-live-tap.mjs https://api-dev.thejoeyy.site`.
  3. Upload: `xcodebuild -exportArchive -archivePath .build/native-release/JOEYY.xcarchive -exportOptionsPlist .build/testflight/UploadOptions.plist -exportPath .build/testflight/out -allowProvisioningUpdates`.
- **Apple identifiers:** pass type `pass.com.cafewallet.prototype`; team `S23DT2V34P`.

## Gotchas

- **A merge to `main` that breaks unit, API or web tests is reverted automatically** (`post-merge.yml`). Run the gates locally first. A UI test that fails twice only notifies.
- The GitHub OIDC subject uses immutable IDs: `repo:elshiekh-ahmed@103141888/stamp-protocol-ios@1437938662:ref:refs/heads/main`. Do not add `environment:` to the deploy job, because it changes the subject.
- `.bicepparam` cannot be combined with `-f`. Deploy with `-p infra/dev.bicepparam` only.
- Never run two **NFC/Wallet-enabled** backends with different addresses on one database: each re-signs Wallet passes to its own address.
- In bash, use `${VAR}…`, not `$VAR…`. A Unicode character right after a variable name causes unbound-variable errors.
- `native_events` has no `created_at`; order by `seq`. `native_cards` uses the columns `stamps` and `rewards`.
- Azure Container Registry's Dockerfile scanner rejects `FROM --platform=$BUILDPLATFORM`. On an Apple Silicon Mac, build the .NET image without `--platform` (.NET crashes under amd64 emulation).
- Never print `.env` files, keys or certificates.

## Open to-dos

1. The repo admin (Jaren) must add these GitHub Actions variables to switch on auto-deploy of the .NET api (after the merge to `main`):
   - `AZURE_CLIENT_ID=7351325d-f164-4335-aa96-d6260128bad9`
   - `AZURE_TENANT_ID=939f4731-...`
   - `AZURE_SUBSCRIPTION_ID=dbaa0ed1-...`
2. Finish linking NFC taps to the real sign-in: the code is in (`/v1/customer/*`, `AccountTapView`) and dev is switched over; once testers are off the older builds, delete the prototype mode, the `native_*` tables and the verifier. Guests in the app (a card before sign-in, merged on sign-in like the website's) are not built.
3. Rate limits behind Azure's front door: both backends read `TRUST_PROXY`; `infra/app.bicep` sets `TRUST_PROXY=1` for `joeyy-api`. Node now turns a number into a hop count for Fastify (`trustProxyFromEnv` in `src/app.ts`), so `TRUST_PROXY=1` on `joeyy-api-node` takes effect on its next deploy (before, Fastify read `1` as the IP `0.0.0.1`). Taps and redemptions also have their own limits: 30 a minute per customer/diner, and 300 a minute per address on the website's routes (a café's Wi-Fi shares one address). Still open: the limits live in memory, so more replicas each count separately.
4. Optional: the owner removes the temporary Postgres Entra admin `Yesaket2@gmail.com`. This needs the delete lock lifted briefly.
5. Optional: stop the old Mac-local tunnel, the local api and the local verifier containers. They are no longer needed.
6. **Tap opens the app (built, not live yet; branch `feature/tap-opens-app`):** the app claims `try.thejoeyy.site` links and adds the stamp by itself (`TapLink.swift`). Still needed: (a) deploy the website image, which publishes the test site's app-link file (`apps/web/deploy/app-links.test.json`: JOEYY Dev only; the prod site's lists JOEYY only); check with `node apps/ios/Tools/check-tap-link.mjs https://try.thejoeyy.site`; (b) a new TestFlight build (6) that contains the Associated Domains entitlement; (c) test on a phone. Runbook: `docs/setup/tap-opens-app.md`.
7. Future work: creating prod (see above and `docs/environments.md`), and the Google Wallet equivalent for Android. Also align the website's own tap page (`/t?picc=`) with the chip address (`/tagtt?picc_data=`).
