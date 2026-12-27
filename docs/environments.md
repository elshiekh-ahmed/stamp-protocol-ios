# Dev and prod: the two JOEYY environments

JOEYY now has two separate copies of everything: **dev** for the team to test in, and **prod** for real customers.
Nothing a tester does in dev can touch a customer's card in prod.

| | **Dev** (staging) | **Prod** (real customers) |
|---|---|---|
| Who uses it | The team and testers | Real customers and cafes |
| iPhone app | **JOEYY Dev** (`com.joeyy.customer.dev`) | **JOEYY** (`com.joeyy.customer`) |
| Website | **JOEYY Test** at `try.thejoeyy.site`, marked "Test" on every page | Its own address, no marker (not up yet; see [The website](#the-website)) |
| How the app reaches phones | TestFlight, internal testers (or the sideload IPA) | TestFlight external testers, then the App Store |
| Sample cafes, sample cards, Norema Cafe | Yes | **No.** The app starts empty |
| "Add demo stamp" / "Queue demo stamp" | Yes | **No.** A stamp only comes from tapping the cafe's stand |
| DEV bar that switches between Customer and Business | Yes | **No.** The side is chosen on the welcome screen and in You |
| Test businesses: made from just a name, card found by any tester | Yes, on the dev server | **No.** Not in the app, and the prod server has no such route |
| Hidden "API server" field, test launch arguments | Yes | **No.** Prod always talks to prod |
| Anonymous guest cards (prototype mode) | On | **Off.** The server refuses to start in prod with it on |
| NFC chips | Factory test keys; the chip's link opens the test website | Real, per-cafe keys (not settled yet; see [The website](#the-website)); the chip's link opens the prod website |
| Sign-in | Dev settings; Google in "Testing" mode | Live sign-in; published Google consent screen |
| Azure resource group | `joeyy-dev-rg` | `joeyy-prod-rg` |
| Backend address | `api-dev.thejoeyy.site` (today the Azure address) | `api.thejoeyy.site` |
| Database | `joeyy-dev-pg` | `joeyy-prod-pg` (own server, backups, delete lock, Azure-only access) |
| Secrets (signing keys, chip key, Wallet certificate) | `joeyy-dev-kv-…` | `joeyy-prod-kv-…`, its own copies, never dev's |
| Sign-in email sender | Azure's free sender (about 10 emails an hour) | `no-reply@thejoeyy.site` |
| Deploys | Automatic after every merge to `main` | Only when someone tags a release (an approval step is planned) |
| Cost | Unchanged | About $35-80 a month (budget alert at $80 of $100) |

The only thing the two share is the container registry. That is on purpose: prod runs the **exact same packaged
version** that already ran in dev, rather than a fresh build that nobody tested.

## The website

The website is split the way the iPhone app is: **two builds from the same commit**, each with its own API address
built in. There is no setting that switches one to the other, and mixing them stops the build or the server:

| If someone tries to… | What stops it |
|---|---|
| build the prod site with a test API, or no API | the build fails (`apps/web/vite.config.ts`) |
| build or run the test site with the prod API | the build or dev server fails (same place) |
| start the prod API with a test database, address, website, sign-in client or Wallet pass, or the test API with one of prod's | the API refuses to start and names the setting (`EnvironmentGuard.cs`), so Azure keeps the running version |
| call the prod API from the test site | the API only answers the website in its `WEB_ORIGINS` |
| put the wrong build on a site | `infra/deploy-web.sh` picks the image by environment, and fails if the live page isn't that site's |
| deploy a site before its API is ready for it | `infra/deploy-web.sh` refuses, before building anything |

Where each piece stands (checked 2026-12-25):

| | **Test** | **Prod** |
|---|---|---|
| Web address | `try.thejoeyy.site` | **Missing.** The team picks it; chips store it, so it can't change later |
| API the site calls | Its own copy, next to the page in `joeyy-web-test` | `https://api.thejoeyy.site` is live (`joeyy-prod-api`); its website routes are off |
| Database | `joeyy-dev-pg`, schema `web_test` | `joeyy-prod-pg`, one schema |
| Sign-in | Email. The Apple Services ID exists but isn't switched on | Email. Apple and Google need prod's own IDs |
| Wallet pass | `pass.com.joeyy.card`, on another Apple team than the app's | `pass.com.joeyy.customer`, the same as the prod app |
| Chip keys | Factory test keys | **Missing** (`sun-meta-read-key`, `sun-file-read-key` in prod's Key Vault) |
| App that opens from a chip | JOEYY Dev. The live file still lists both apps until the next website deploy | JOEYY. The prod app still claims `try.thejoeyy.site` until prod has an address (`LOYALTY_TAP_LINK_HOST`) |
| Who deploys | By hand today. `deploy-web.yml` after every merge, once `WEB_DEPLOY_ENABLED` is `true` | `deploy-web.yml` on a `v*` tag or by hand, once `PROD_WEB_DEPLOY_ENABLED` is `true` |

**The test site is moving** to the test app's API and cards (`https://api-dev.thejoeyy.site`, schema `public`). The code
is in; the live site keeps its own API copy, as in the table, until the steps in
[infra/README.md](../infra/README.md#moving-the-test-site-to-joeyy-api) are done. Testers then sign in again, start new
cards and re-add their Wallet card. Also decided 2026-12-26, not done yet: each prod cafe gets its own
chip-key pair (its own change; the code reads one pair today).

The app's Tap tab reads the signed-in account's cards from these same website routes (`/v1/customer`), so it depends
on both gaps above:

- **Test:** the JOEYY Dev app talks to `joeyy-api` (schema `public`, website routes off), not to the test site's API
  copy. Until the test site has moved, a stamp earned in the app does not show on `try.thejoeyy.site`, or the other
  way round.
- **Prod:** the JOEYY app's Tap tab only works once prod's website routes are on (`PROD_WEB_ORIGIN` and the chip
  keys). Before that it tells the customer the server doesn't have account cards switched on yet, so set those up
  before a prod build reaches customers.

How to set up each step: "The website" in [infra/README.md](../infra/README.md).

## How a change gets to customers

The iPhone apps reach testers through Actions → **TestFlight** → Run workflow: `dev` from any branch, `prod` only
from the `verified` tag (and after the `testflight-prod` environment's approval, if set). See
[how-to-update.md](how-to-update.md#1-updating-the-swift-app).

```text
 pull request ──► tests ──► merge to main ──► post-merge tests ──► dev updates itself
                                                     │
                                            "verified" tag moves
                                                     │
            tag v1.2.3 on a verified commit ──► reviewer approves ──► prod gets the same version
```

1. **Merge to `main`.** The tests run. If they pass, dev updates itself ("Deploy backend", dev job).
2. **Try it in dev** with the JOEYY Dev app.
3. **Database changes first.** If the release has a new migration: Actions → **Migrate database** → `dev`, check dev,
   then run it again with `prod` (a reviewer approves).
4. **Release.** Tag the verified commit, for example `git tag v1.2.3 verified && git push origin v1.2.3`. The prod
   deploy waits for a reviewer's approval, then puts the same version live and checks that prod is really in
   production mode (no prototype, no factory chip keys).
5. **Undo.** Actions → **Deploy backend** → `prod`, with an older image tag. Prod switches back in a few minutes.

Prod deploy approvers: **none for now** (set 2026-12-16). Anyone on the team with write access can deploy to prod
without an approval. Planned: require a review from a "JOEYY Developer" team (Settings → Environments → production
→ Required reviewers).

## Test businesses in JOEYY Dev

The quickest way to try both sides of the app. Nobody signs in.

1. Open **JOEYY Dev** and pick **Business** (first launch, or the DEV bar at the top any time).
2. Tap **New business**, type a name, then design the card and tap **Publish**.
3. On any phone with JOEYY Dev, switch to **Customer**, search the name, and tap **Add card**.

Good to know:
- A business has one card. Publishing again makes a new version of it. A customer with stamps keeps the old rules
  until that card is finished, as in the real product.
- One phone can hold several businesses. The menu at the right of the DEV bar switches between them.
- A business belongs to the phone that made it. Delete the app and its card can still be found, but not edited.
  **You → Start over** deletes the open one from the server too.
- Demo stamps stay on the customer's phone, so the business's Overview doesn't count them.
- Anyone who knows the dev server's address can make one, up to the sign-in limit per hour. Don't put real people's
  details in them.

**Why they can't reach prod:** prod has its own server and database; the prod app is built without this code (CI
checks); and the server only has the route in guest mode or `AUTH_MODE=dev`, which it refuses to start with in
production. The test website shares the dev database, so its search leaves them out.

## What is done and what is left

Done in the code:
- Prod described in `infra/` (`prod.bicepparam`, `foundation.bicep` with `envName = 'prod'`).
- Approved prod deploys and migrations in GitHub Actions.
- The JOEYY and JOEYY Dev apps from one Xcode project. The prod app is built without any demo tools, and a CI
  job checks that.
- The backend counts rate limits per phone, not per Azure proxy (`TRUST_PROXY`).

Needs other people, in this order:

| Step | Who | What |
|---|---|---|
| 1 | Omaru (subscription Owner) | `az group create -n joeyy-prod-rg -l westus`, and make elshiekh-ahmed Owner of it (done 2026-12-15). Prod is administered by elshiekh-ahmed (a `joeyy-prod-admins` group later), never `joeyy-devs` (dev's app is in that group) |
| 2 | An Admin of Apple team S23DT2V34P | ~~Prod Wallet pass type and certificate~~ done 2026-12-16 by Yesake (`pass.com.joeyy.customer`, expires 2028-01-15: renew before then). Still: register app IDs `com.joeyy.customer` and `com.joeyy.customer.dev` (Sign in with Apple, NFC, Associated Domains, Wallet). Make an App Store Connect API key for CI (the TestFlight workflow; steps in [how-to-update.md](how-to-update.md#testflight-from-github-one-time-setup)). Set up the TestFlight groups |
| 3 | Whoever controls DNS for `thejoeyy.site` | Add the records for `api`, `api-dev` and the email domain (Azure shows them) |
| 4 | ~~The team member porting sign-in to ASP.NET~~ | Done (#48, #49): prod runs one backend app |
| 5 | Team, then Google | Create a prod Google iOS client for `com.joeyy.customer` and submit the consent screen for review |
| 6 | Team | ~~`ENV_NAME=prod infra/owner-setup.sh` and the database setup (`infra/prod-database-setup.sh`, `infra/prod-migrate.sh --apply`)~~ done 2026-12-15 from Azure Cloud Shell. Prod secrets (`infra/prod-secrets.sh`) and the GitHub `production` environment done 2026-12-16. First prod deploy done 2026-12-16: `https://joeyy-prod-api.happycliff-ae4137c0.westus.azurecontainerapps.io` (production mode, email sign-in, empty database) |

Before the first real customer (the next phase):
- **Cards and stamps live on the server.** Today the customer's cards and the business side are stored only on the
  phone. In prod they start empty, and only the Tap tab (which uses the server) adds real stamps. The next step
  moves cards, rewards and the business side onto the server, tied to the signed-in account.
- Program real chips with prod keys and register them to real cafes.
- Replace the welcome screen's decorative sample cafe artwork.
- Test a database restore from backup.

## For developers

- **Schemes:** `JOEYY` builds the dev app (Debug, Release). `JOEYY Prod` builds the prod app (Production). Prod
  addresses are set in `project.yml`, so a local `Config/Local.xcconfig` never leaks into the prod app.
- **Demo-only code** goes inside `#if JOEYY_DEV … #endif`. The dev app's configurations set that flag; Production
  doesn't. `AppConfiguration.isDevBuild` is the same thing for ordinary `if`s.
- **Check the prod app:** `bash .github/scripts/ios-prod-check.sh` from `apps/ios` (CI runs it on every iOS pull
  request).
- **Website:** `npm run build` is the prod site, `npx vite build --mode api` the test site (`apps/web/README.md`). A new
  JOEYY address or Azure name goes in `EnvironmentGuard.cs`, and test ones in `TEST_HOSTS` in `vite.config.ts`.
- **Prod infra:** see "Production" in [infra/README.md](../infra/README.md).
