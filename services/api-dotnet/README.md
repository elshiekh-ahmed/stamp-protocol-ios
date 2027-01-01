# services/api-dotnet: the ASP.NET version of the JOEYY api

This folder is a C# (ASP.NET Core, .NET 10) rewrite of the **native NFC/Wallet** part of `services/api/`. It answers
the same web addresses with the same responses, so the iPhone app, Apple Wallet, the verifier and the database
don't notice which one is running.

| Part | Node (`services/api/`) | ASP.NET (`services/api-dotnet/Joeyy.Api/`) |
|---|---|---|
| Routes `/api/v1/*`, `/wallet/v1/*` | `src/native/routes.ts` | `Native/NativeEndpoints.cs` |
| Customers, sessions, stamps | `src/native/store.ts` | `Native/NativeStore.cs` |
| Wallet publishing, pushes, worker | `src/native/wallet.ts`, `index.ts` | `Native/NativeWallet.cs`, `NativeServices.cs` |
| Pass drawing and signing | `wallet.mjs` (`renderPass`, still the first plain look) | `Native/PassRenderer.cs`, `Native/WalletCardArt.cs` (the app's card look), `Passes/PassPackage.cs` |
| Apple push (APNs) | `wallet.mjs` (`applePush`) | `Native/ApplePush.cs` |
| Chip check via the verifier | `support.mjs` (`verifyTag`) | `Native/VerifierClient.cs` |
| Settings | `src/native/config.ts` | `Native/NativeConfig.cs` (same variable names) |
| Database, migrations | `src/db.ts`, `src/migrate.ts` | `Infrastructure/Database.cs`, `Migrator.cs` |
| Access tokens, JWKS & Bearer checks (`/.well-known/jwks.json`) | `src/auth.ts` | `Auth/AuthConfig.cs`, `BearerAuth.cs`, `TokenSigner.cs` |
| Apple and Google ID token check | `src/identity.ts` | `Identity/` (see below) |
| Sign-in routes `/v1/auth/*` (Apple, Google, email codes, refresh, sign-out, methods) | `src/signIn.ts` | `Auth/SignInEndpoints.cs`, `SignInStore.cs`, `SignInMethods.cs` |
| One-time email codes (`auth_codes`) | `src/signIn.ts` | `SignIn/SignInCodes.cs`, `CodeSenders.cs`, `SignInOptions.cs` |
| Hourly sign-in cleanup | `src/server.ts` (`pruneAuthRecords`) | `Auth/AuthCleanupService.cs` |
| Real client address behind a proxy (`TRUST_PROXY`) | `src/server.ts` | `Infrastructure/ProxyForwarding.cs` |
| Business owner routes (`/v1/partner/*`: business, logo, images, card versions, dashboard, notifications) | `src/routes/partner.ts`, `src/validation.ts` | `Partner/PartnerEndpoints.cs`, `PartnerValidation.cs` |
| Stands and activity (`/v1/partner/stands`, `/v1/partner/activity`) | `src/routes/stands.ts` | `Partner/StandEndpoints.cs` |
| Places (`/v1/places`) | `src/routes/places.ts` | `Places/PlacesEndpoints.cs` |
| Development stand tools (`/v1/dev/*`, only when `AUTH_MODE=dev`) | `src/routes/dev.ts` | `Dev/DevEndpoints.cs` |
| Image processing, storage, cleanup | `src/images.ts`, `src/imageCleanup.ts` | `Images/` |

**Started:** sign-in with Apple, Google and email codes (`/v1/auth/apple`, `/google`, `/email/start`, `/email/verify`,
`/refresh`, `/sign-out`, `/methods`; see "Sign-in routes" below), built on Apple and Google ID token verification (`Identity/`) and JOEYY access-token issuance,
public JWKS (`GET /.well-known/jwks.json`) and Bearer verification (`Auth/`). In `AUTH_MODE=dev`, running inside this
repo reuses `services/api/.dev/signing-key.json` so dev tokens survive restarts and match tokens from Node's
`npm run token`.

**Not ported (still Node only):** phone codes (`/v1/auth/phone/*` and `/v1/web/phone/*` answer `503 signInUnavailable`; phone is off in Azure today). The website has no Apple/Google sign-in on either backend. The business website still sends email codes to Node until it is pointed here.

**Kept in step with Node** by the "API parity" check (`.github/workflows/api-parity.yml`): `npm run parity` in
`services/api` starts both backends on a throwaway PostgreSQL and compares their answers to the same 110 requests.
Answers that differ on purpose (features only this api has) are listed in `services/api/scripts/parity.mjs`. The plan
for switching Node off is `docs/node-to-dotnet-cutover.md`.

## Business owners and places (`Partner/`, `Places/`)

`/v1/partner/*` (an owner's token) and `/v1/places` (no sign-in) are always on, like in the Node API: same paths,
answers, SQL and locks. They need migration `0007_web` (stands). Input is checked with the Node API's rules and
messages, counted and trimmed the JavaScript way. Time zones are checked against the list both APIs
share, every IANA name and alias (`services/api/src/time-zones.txt`). These and `/v1/auth/*` get the website's CORS
headers (its business pages call them), from `WEB_ORIGINS` when `WEB_ROUTES=1` (none otherwise, since the website then
uses the other backend).

Known differences from Node, all for requests no app sends: paths and query names match regardless of case; text
holding a lone surrogate (`"\ud800"`) is refused where Node saves it as U+FFFD; `from`/`to` instants in year 0000 or
9999 are clamped, so a reversed range there isn't refused; padded or `+`/`/` cursors are refused.

## The website's routes (`Web/`)

`/v1/web` taps, cards, redeem windows, cover photos and Apple Wallet, ported from `services/api/src/routes/web.ts` and
`src/wallet/`. Same answers, rows, cookie and locks as the Node API, on the same database. The website calls one API
address; that backend serves all `/v1/web` traffic and is the one with `WALLET_*` set (marking passes
and reporting Wallet status only happen where Wallet runs). Don't serve live website traffic from the other.
**Off unless `WEB_ROUTES=1`**, which needs migrations `0007_web` and `0008_web_wallet` (and `0009` for Apple or Google sign-in). The other settings are the
Node API's: `AUTH_MODE=dev`, `TAG_MODE`, `SUN_META_READ_KEY`, `SUN_FILE_READ_KEY`, `WEB_ORIGINS`, and the image
settings below.

- A link opened again (a lost answer, a reload) adds nothing: the stand's counter must go up. If this browser's stamp
  came from that link (`punches.event_id` is `tag:<uid>:<counter>`), the answer is `replayed` with `alreadyStamped: true`.
- Cover photos are signed after the tap is saved, so a storage problem sends a card without its photo and never
  loses a stamp.
- Apple Wallet is on when `WALLET_PASS_TYPE_ID` is set, with the Node API's other `WALLET_*` settings and
  `PUBLIC_BASE_URL`. A stamp or sign-in marks the diner's passes (`web_wallet_dirty`) in its own transaction; a worker
  (after each tap and every 15 seconds) works out which passes changed, queues one push per device and sends them
  with no database lock held. A business renaming itself or publishing a card marks its passes the same way (on
  whichever backend made the edit, and only if that backend runs the Wallet). `Passes/` signs both this pass and the iOS one, and `Native/ApplePush.cs`
  sends both kinds of push, each with its own Apple certificate.
- **Only one backend may run the website's Wallet against a database:** set `WALLET_*` on one of them only.
- **Sign-in** (`WebAccountEndpoints.cs`): `email/start` and `email/verify`, `sign-out`, `PUT me/profile` and
  `DELETE me`, with the Node API's answers, limits and messages. `verify` checks the code and calls
  `WebSignIn.Complete` in the same transaction, which puts the browser on the account and merges its guest stamps and
  passes. Phone codes aren't ported yet: `phone/*` answers `503 signInUnavailable`, so keep phone off on the website
  while it is served from here.
- **Sign in with Apple and Google** (`WebProviderEndpoints.cs`, `AppleWebSignIn.cs`, `GoogleWebSignIn.cs`), below.

### Sign in with Google on the website

The same flow as Apple's, next, with three differences: Google sends the browser back with a `GET`, gets the nonce as
it is, and wants a plain client secret. It needs migration `0009_web_provider_sign_in` too.

| Setting | What it does |
|---|---|
| `GOOGLE_WEB_CLIENT_ID` | The OAuth client of type *Web application* (not the iPhone app's). Switches it on; the verifier then also accepts it as a Google audience. |
| `GOOGLE_WEB_CLIENT_SECRET` | **Secret.** That client's secret. In Azure: Key Vault, `google-web-client-secret`. |
| `PUBLIC_BASE_URL` | This API's https address. `<it>/v1/web/auth/google/callback` must be an authorised redirect URI of the client, exactly. |

It also needs `google` in `SIGN_IN_METHODS`, or every tap on the button ends in `error=failed`, and with that,
`GOOGLE_CLIENT_IDS` (the iPhone app's client), or the api refuses to start.

To switch it on for the test site: create the client, put its secret in the test Key Vault, set `googleWebClientId` in
`infra/dev.bicepparam`, deploy the api, then build the website with `VITE_SIGN_IN_PROVIDERS=google` (in
`apps/web/deploy/Dockerfile`). In that order, or the button shows before it works. While Google's consent screen is in
"Testing", only the test users listed there can sign in.

### Sign in with Apple on the website

Only this backend has it (Node never did). The flow, from `apps/web/docs/identity-and-api.md`:

1. `GET /v1/web/auth/apple/start?return_to=/c/…` gives the browser a session if it has none, seals the state, a nonce,
   the session's ID and where to return into a cookie (`joeyy_web_signin`, 10 minutes, `SameSite=None; Secure`, ASP.NET
   Data Protection), and redirects to Apple with `SHA-256(nonce)`.
2. Apple POSTs `code` and `state` to `/v1/web/auth/apple/callback`. That POST comes from Apple's site, so the session
   cookie (`SameSite=Lax`) isn't sent; the sealed cookie is, and the state must match it. **A callback without that
   cookie is refused**, so nobody can finish, in their own browser, a sign-in started in someone else's. The code is
   swapped at Apple's token endpoint (client secret: a 5-minute ES256 JWT signed with the `.p8` key), the ID token goes
   through the same `IIdTokenVerifier` as the app's (`aud` = the Services ID, nonce, age), and `WebSignIn.Complete`
   signs the session in to `apple:<sub>`, the same account the iOS app uses, merging the guest's stamps.
3. The diner lands on `<page>/signed-in?next=…` (`&error=cancelled` or `&error=failed`), and the page reads
   `GET /v1/web/auth/result` once (a second sealed cookie, 2 minutes, only for the same session).

| Setting | What it does |
|---|---|
| `APPLE_WEB_SERVICES_ID` | The website's Services ID (`com.joeyy.web`). Switches it on; the verifier then also accepts it as an Apple audience. |
| `APPLE_TEAM_ID` | The team that owns the Services ID and key (`S23DT2V34P`). |
| `APPLE_SIGN_IN_KEY_ID` | The key's 10-character ID (Apple's Keys page). |
| `APPLE_SIGN_IN_KEY` | **Secret.** The `.p8` file's contents (PEM; `\n` for line breaks is fine). Keep it in Key Vault. |
| `PUBLIC_BASE_URL` | This API's https address. The return URL is `<it>/v1/web/auth/apple/callback` and must be listed on the Services ID exactly. |

Also needs migration `0009_web_provider_sign_in` (the api refuses to start without it once Apple is on), Apple in
`SIGN_IN_METHODS` if that's set, and the website built with `VITE_SIGN_IN_PROVIDERS=apple`. The api checks the settings
at startup. Data Protection keys live in the container: a restart or a second replica fails only sign-ins that were
halfway through at Apple.


### The iPhone app's cards (`Web/CustomerEndpoints.cs`)

`/v1/customer` (a customer's token from `/v1/auth`) gives the app the same cards the website shows. It is not a second
model: the routes run the website's own code on the website's tables, for the `customers` row whose `subject` is the
token's. On with `WEB_ROUTES=1`, off (404) without it. Not in the Node API.

| Route | Answer |
| --- | --- |
| `GET /v1/customer/cards` | `{ cards }`, each card as in `GET /v1/web/me/cards` |
| `POST /v1/customer/taps` with `{ "url" }` | The chip's link, from a scan in the app or a tap that opened it. Reads `picc_data` (or `picc`), `cmac` and `enc` from the link, then answers exactly like `POST /v1/web/taps`. The same link again answers `replayed`, with `alreadyStamped` when the stamp is this account's |
| `POST /v1/customer/cards/{cardId}/pass` | The signed `.pkpass`: the same pass the website gives for that card. `503 walletUnavailable` when `WALLET_*` isn't set |

A token whose account has been deleted answers `401`. The app must sign in on this same backend (same token issuer),
and this backend must be the one running the website's Wallet, as for `/v1/web`.

## Email sign-in codes (`SignIn/`)

`SignInCodes` sends and checks the 6-digit email codes in `auth_codes`, the same table, hashes and limits as
`services/api/src/signIn.ts`, so a code asked for on one backend is accepted by the other. A code lasts 10 minutes and
allows 5 wrong guesses; an address gets one code per 30 seconds and 5 per hour; one IP may ask for 10 codes and make
60 sign-in requests per hour. Both the website's `/v1/web/email/*` and the apps' `/v1/auth/email/*` use it.

| Setting | What it does |
|---|---|
| `SIGN_IN_HASH_PEPPER` | Secret key for the hashes. **Must be the same value as the Node API's**: the hash is also the account's ID (`email:<hash>`), so a different value sends returning people to new, empty accounts. Needed (32+ characters) once email or Google is on outside dev. Dev uses a fixed value. |
| `SIGN_IN_METHODS` | As in Node, for example `google,email`. Unset: email is on in dev, and outside dev when the two settings below are present. |
| `ACS_EMAIL_ENDPOINT` (or `ACS_ENDPOINT`), `EMAIL_FROM` | Azure Communication Services Email, signed in with the app's managed identity (no key). Without them, dev writes codes to the log instead. |

The api refuses to start with email on but not set up. Register your own `ICodeSender` before `AddSignInCodes()` to
replace the sender (the tests keep codes in memory).

## Images (`Images/`, `Partner/`)

`POST /v1/partner/images?kind=logo|cover` takes a business owner's token and the image itself as the body
(`image/png` or `image/jpeg`, at most 5 MB). Same answers as the Node API: `201 { key, kind, url, contentType, width,
height, byteSize }`, or `invalidImageKind`, `invalidImage` (400), `businessNotFound` (404), `imageTooLarge` (413),
`unsupportedImageType` (415) or `imageStorageUnavailable` (503). The bytes are checked to really be a PNG or JPEG,
then SkiaSharp re-encodes them: turned upright (EXIF orientation), converted to sRGB, scaled down to fit 1024 (logo)
or 2048 (cover) pixels, with no metadata kept. Files over 50 million pixels are refused before decoding. The stored
bytes differ from Node's (`sharp`), but the sizes, type and lack of metadata are the same. SkiaSharp decodes the whole
picture at full size (up to about 200 MB), so uploads are re-encoded one at a time to keep parallel uploads from
running the container out of memory.

The store is set by the Node API's settings, and the api **refuses to start** without them:

| Setting | Value |
|---|---|
| `IMAGE_STORE` | `azure` (unset) or `local` (development only: files in `IMAGE_DIRECTORY`, served at `/dev/images/…`) |
| `AZURE_STORAGE_ACCOUNT`, `AZURE_STORAGE_CONTAINER` | The storage account, and its container (`images` unless set). Signed in with Entra, like the database |
| `IMAGE_URL_TTL_SECONDS` | How long an image link works, 60 to 3600; 900 unless set |
| `IMAGE_CLEANUP` | `on` or `off`. Unless set, on for Azure and off for a local folder |
| `IMAGE_UNUSED_HOURS` | How long an upload nothing uses is kept, 1 to 720; 24 unless set |

With cleanup on, a worker deletes images nothing uses a minute after start and then hourly, the same two steps as
Node (`images` rows, then the files queued in `image_deletions`). It takes the same database lock as Node's, so
only one cleanup runs against a database at a time, whichever backend starts it.

## Sign-in settings (`AUTH_MODE`)

The api checks these settings when it starts and **refuses to start** if they are wrong. Unset `AUTH_MODE` counts
as `live`, so a missing setting never quietly turns on development mode.

| `AUTH_MODE` | When to use it | Also needs |
|---|---|---|
| `dev` | Your Mac and tests | Nothing. Not allowed when `NODE_ENV=production` |
| `live` | Deployed environments (including Azure dev) | `AUTH_ISSUER` (an `https://` address) and `AUTH_SIGNING_KEY` (a private RSA key; make one with `npm run auth:key` in `services/api`) |

To run the api on your Mac, add `AUTH_MODE=dev` to your other settings, for example:

```sh
cd services/api-dotnet
PGHOST=… PGDATABASE=… PGUSER=… AUTH_MODE=dev IMAGE_STORE=local IMAGE_DIRECTORY=../api/.dev/images dotnet run --project Joeyy.Api
```

`dotnet test` already sets `AUTH_MODE=dev` for you. The same settings can also go in the `Auth` section of
`appsettings.json` (`Auth:Mode`, `Auth:Issuer`, `Auth:SigningKey`). Never commit a real signing key.

The SQL migrations stay in `services/api/db/migrations/` and are shared. Add new numbered files there; never edit old ones.

## Sign-in routes (`/v1/auth`)

Same paths, bodies, status codes and `{ "error", "message" }` codes as `services/api/src/signIn.ts`, on the same tables
(`customers`, `business_owners`, `auth_refresh_tokens`), so a session started on one backend refreshes on the other.

- `POST /apple` (`{ role, identityToken, nonce }`) and `POST /google` (`{ role, idToken, nonce }`): check the ID token
  (outside any database transaction), create or update the account for that side (`role` is `customer` or `partner`;
  the same person has a separate account on each side), and answer `{ accessToken, tokenType, expiresIn, refreshToken }`:
  a 15-minute access token and a 60-day refresh token.
- **One account for Gmail and email** (`SignInCodes.AccountFor`, and the same rule in Node): a Google sign-in for a `@gmail.com`
  address opens the `email:<hash>` account, whether or not email codes are on. Every other Google account, Google
  Workspace included, keeps its own `google:<id>`, because its address can pass to someone else.
  If someone changes their Gmail address, Google opens a new, empty account. An emailed code to the old address still
  opens the old one, while email codes are on.
- **Gmail accounts from before this rule** (`google:<id>` with an @gmail.com email) aren't opened by new sign-ins any
  more; a phone already signed in to one keeps it until it signs out. The test database had two with anything in them on
  2026-12-30, both ours. Move one by hand if it matters, after its owner has signed in again: the new account then exists.
  `joeyy-api-node` keeps the old rule until it is rebuilt from this code.
- `POST /refresh` (`{ refreshToken }`): a new pair in the same family. Each refresh token works once; sending a used one
  again signs out the whole family, because whoever has the newer token and whoever sent the old one can't both be
  the owner. The warning in the log names the family only.
- `POST /sign-out` (`{ refreshToken }`): ends the family. Always `204`.
- `POST /email/start` (`{ email }`): sends a 6-digit code and answers `202 { expiresIn: 600, resendAfter: 30 }`. The
  address is checked first (`400 invalidEmail`), then the 10-codes-an-hour limit per client address, so a typo doesn't
  use one up. Too soon after the last code: `429` "A code was sent recently…". A send that fails or
  takes over 10 seconds: `503 emailUnavailable`, and it doesn't count toward the address's limits.
- `POST /email/verify` (`{ role, email, code }`): checks the code and signs in to the account `email:<hash>` (the same ID
  Node uses), saving the address on it. A wrong, used or expired code is `400 invalidCode`; the guess is saved anyway,
  and the 5th wrong one voids the code.
- `GET /methods`: which buttons to show, in `SIGN_IN_METHODS` order (Apple and Google need their client IDs; `email`
  when email is on). Phone is never listed.
- `POST /phone/{start,verify}`: answer `503 signInUnavailable` until phone codes are ported.
- Every answer is `Cache-Control: no-store`. POSTs are limited to 60 an hour per client address (`429 tooManyRequests`
  with `Retry-After`). The limit lives in memory, so with more replicas each one counts separately.
- Expired refresh tokens and old code rows are deleted a minute after start, then hourly (`SignInStore.PruneExpiredRecordsAsync`).

| Setting | Value | Unset |
|---|---|---|
| `SIGN_IN_METHODS` | `apple`, `google`, `email`, `phone`, comma-separated (`email` turns on `/v1/auth/email/*` and `/v1/web/email/*`; `phone` is accepted but its routes answer `503 signInUnavailable`) | Apple and Google are on when they have client IDs. Email is on in dev, and in live when its `ACS_…` and `EMAIL_FROM` settings are present. Set but empty: all off |
| `TRUST_PROXY` | `true` or `1` behind Azure's ingress; a number of proxy hops (`0` = off); or proxy IPs and CIDR ranges | Forwarded headers ignored; the connection's address is the client |

A wrong value in either stops the server from starting. With `AUTH_MODE=live`, a listed method without its client IDs does too.

**Where this differs from Node, on purpose:**
- `TRUST_PROXY=true` uses the address Azure's proxy added (the rightmost `X-Forwarded-For` entry); Node's Fastify uses the
  leftmost, which a client can fake. A whole number means proxy hops in both (Node turns it into a hop count for
  Fastify, which would otherwise read `1` as the address `0.0.0.1`), so use `TRUST_PROXY=1` on both.
- In `AUTH_MODE=dev` with nothing set, Node turns on Google without a client ID and assumes Apple's audience is
  `com.joeyy.customer`. Here a method needs its client IDs, and `/methods` hides Apple without them too.
- `/methods` never lists `phone`, even when `SIGN_IN_METHODS` includes it (Node lists it), because its routes aren't
  ported here and would answer 503.
- `Retry-After` comes from ASP.NET's built-in limiter and may be the whole hour rather than the time left. The apps
  don't read it.
- A field holding half of a surrogate pair (`"\uD800"`, valid JSON but not valid text) counts as missing. For the
  token and nonce that's 400 `invalid…` here, where Node gets as far as checking them and answers 401. `role`,
  refresh and sign-out answer as Node does.

## Checking Apple and Google sign-ins (`Identity/`)

`IIdTokenVerifier` answers one question: is this Apple or Google ID token genuine, and whose is it? Microsoft's OpenID
Connect library checks the signature, issuer, audience and expiry, and downloads and refreshes the providers' public
keys. `OidcIdTokenVerifier` adds our rules: at most 10 minutes old, the right nonce, and only a verified email.

It is registered in `JoeyyApp.cs`, so an endpoint asks for it as a parameter (`Auth/SignInEndpoints.cs` does). In short:

```csharp
auth.MapPost("/google", async (GoogleSignIn body, IIdTokenVerifier idTokens, CancellationToken cancellationToken) =>
{
    var result = await idTokens.VerifyAsync(IdentityProvider.Google, body.IdToken, body.Nonce, cancellationToken);
    if (!result.Succeeded)
    {
        // Same answers as the Node API: 503 signInUnavailable when switched off, otherwise 401 signInFailed.
        // Don't tell the client anything more specific.
    }
    // result.Identity.Subject is the account's key ("google:…"). result.Identity.Email is null unless verified.
});
```

| Setting | Value | Unset |
|---|---|---|
| `APPLE_AUDIENCES` | Bundle or Services IDs, comma-separated (`com.joeyy.customer`) | Apple is off |
| `GOOGLE_CLIENT_IDS` | Google client IDs, comma-separated | Google is off |

They are public IDs, not secrets. A mistyped one stops the server from starting. `infra/app.bicep` sets `GOOGLE_CLIENT_IDS` from `infra/dev.bicepparam`.

## Run the tests

They need .NET 10 and run directly against the Azure dev PostgreSQL server, signed in with `az login`:

```sh
cd services/api-dotnet
JOEYY_TEST_REMOTE_DB=1 PGHOST=joeyy-dev-pg.postgres.database.azure.com PGDATABASE=<database> PGUSER=<your Entra login> \
AZURE_TOKEN_CREDENTIALS=dev dotnet test
```

Each test class works in its own new `test_…` schema and drops it at the end, so the real tables are never touched.
Without `JOEYY_TEST_REMOTE_DB=1`, the tests refuse any host other than `localhost`, so nobody reaches Azure by
accident. Your login needs permission to create schemas in that database, and Azure's firewall must allow your address.
CI (`.github/workflows/api-dotnet.yml`) runs against a `localhost` Postgres service container without `JOEYY_TEST_REMOTE_DB=1`.

## Migrations

```sh
cd services/api-dotnet
PGHOST=joeyy-dev-pg.postgres.database.azure.com PGDATABASE=<database> PGUSER=<your Entra login> \
AZURE_TOKEN_CREDENTIALS=dev MIGRATION_ROLE=joeyyadmin dotnet run --project Joeyy.Api -- migrate
```

Add `--check` after `migrate` to only list the ones not applied yet (exit code 3 if there are any). `infra/migrate.sh`
does the same for one environment, and `infra/deploy.sh` runs it before switching versions (see `infra/README.md`).

## Rate limits on taps and redemptions

Each tap or redemption checks a chip and writes in a transaction, so they have their own in-memory limits (per replica):

- `/api/v1/taps` and `/api/v1/redemptions`: 30 a minute per customer (`NativeServices.TapLimit`), checked before the
  verifier is called, on top of the 120 requests a minute per address every native route has.
- `/v1/web/taps`, `POST /v1/web/redeem-intents` and `/v1/customer/taps`: 30 a minute per diner, and 300 a minute per
  address, because a café's Wi-Fi puts every phone at the counter behind one address (`Web/TapLimits.cs`; Node has the
  same in `src/routes/web.ts`). Refused: `429 tooManyRequests` with `Retry-After`.

## Deploying

`infra/deploy.sh` builds this folder (`joeyy-api-dotnet` image) and runs it as the `api` container of `joeyy-api`,
on the same address and database the Node backend used. Installed Wallet passes and the TestFlight app keep working.
Going back to Node is one command; see "Going back to the Node backend" in `infra/README.md`.

Never run two **NFC/Wallet-enabled** backends with different addresses on the same database: each one re-signs Wallet
passes with its own address, so they would overwrite each other's installed passes. (The shared Node API,
`joeyy-api-node`, has the NFC/Wallet part switched off, so it can share the database safely.)
