# services/api-dotnet: the ASP.NET version of the JOEYY api

This folder is a C# (ASP.NET Core, .NET 10) rewrite of the **native NFC/Wallet** part of `services/api/`. It answers
the same web addresses with the same responses, so the iPhone app, Apple Wallet, the verifier and the database
don't notice which one is running.

| Part | Node (`services/api/`) | ASP.NET (`services/api-dotnet/Joeyy.Api/`) |
|---|---|---|
| Routes `/api/v1/*`, `/wallet/v1/*` | `src/native/routes.ts` | `Native/NativeEndpoints.cs` |
| Customers, sessions, stamps | `src/native/store.ts` | `Native/NativeStore.cs` |
| Wallet publishing, pushes, worker | `src/native/wallet.ts`, `index.ts` | `Native/NativeWallet.cs`, `NativeServices.cs` |
| Pass drawing and signing | `wallet.mjs` (`renderPass`) | `Native/PassRenderer.cs`, `Passes/PassPackage.cs` |
| Apple push (APNs) | `wallet.mjs` (`applePush`) | `Native/ApplePush.cs` |
| Chip check via the verifier | `support.mjs` (`verifyTag`) | `Native/VerifierClient.cs` |
| Settings | `src/native/config.ts` | `Native/NativeConfig.cs` (same variable names) |
| Database, migrations | `src/db.ts`, `src/migrate.ts` | `Infrastructure/Database.cs`, `Migrator.cs` |

**Not ported (still Node only):** the partner/business routes (`/v1/partner/*`), image uploads and OIDC sign-in.
The iPhone app does not use them yet.

## The website's routes (`Web/`)

`/v1/web` taps, cards, redeem windows and Apple Wallet, ported from `services/api/src/routes/web.ts`, `cards.ts`,
`tags.ts` and `wallet/`.
**Off unless `WEB_ROUTES=1`**, which needs migrations `0007_web` to `0009_web_reliability`. The other settings are the
Node API's: `AUTH_MODE=dev`, `TAG_MODE`, `SUN_META_READ_KEY`, `SUN_FILE_READ_KEY`, `WEB_ORIGINS`, `IMAGE_STORE`, `AZURE_STORAGE_ACCOUNT`, `AZURE_STORAGE_CONTAINER`,
`IMAGE_URL_TTL_SECONDS`. `IMAGE_STORE=local` also needs `IMAGE_DIRECTORY` (for example `services/api/.dev/images`).

Cover photos are links signed after the tap is saved, so a storage problem sends a card without its photo and never
loses a stamp. Saved tap answers hold the photo's key, not a link.

Both APIs use the same rows, cookie and locks, so a diner can move between them on one database.

Apple Wallet is on when `WALLET_PASS_TYPE_ID` is set, with the Node API's other `WALLET_*` settings and
`PUBLIC_BASE_URL`. `Passes/` signs both this pass and the iOS one, and `Native/ApplePush.cs` sends both passes' pushes,
each with its own Apple certificate. The two kinds of pass can have different Apple teams.

`WebSignIn.Complete` puts a browser on an account and merges its guest stamps. No route calls it yet. The email
`verify` route should check the code, call it in the same transaction with the account's subject, then call
`WebWallet.Flush`. The subject must come from the Node API's `SIGN_IN_HASH_PEPPER`, or people get new, empty accounts.

Still to port before the website can switch: sending and checking email codes, profile and account, image uploads,
stands and places.

The SQL migrations stay in `services/api/db/migrations/` and are shared. Add new numbered files there; never edit old ones.

## Run the tests

They need .NET 10 and a throwaway local PostgreSQL 17:

```sh
docker run -d --name joeyy-dotnet-pg -e POSTGRES_USER=joeyy -e POSTGRES_PASSWORD=joeyy -e POSTGRES_DB=joeyy \
  -p 127.0.0.1:55432:5432 postgres:17
cd services/api-dotnet && dotnet test
```

The tests refuse to run against anything except `localhost`, so they can never touch the Azure database.
GitHub Actions runs them on every change (`.github/workflows/api-dotnet.yml`).

## Migrations

```sh
cd services/api-dotnet
PGHOST=joeyy-dev-pg.postgres.database.azure.com PGDATABASE=<database> PGUSER=<your Entra login> \
AZURE_TOKEN_CREDENTIALS=dev MIGRATION_ROLE=joeyyadmin dotnet run --project Joeyy.Api -- migrate
```

## Deploying

`infra/deploy.sh` builds this folder (`joeyy-api-dotnet` image) and runs it as the `api` container of `joeyy-api`,
on the same address and database the Node backend used. Installed Wallet passes and the TestFlight app keep working.
Going back to Node is one command; see "Going back to the Node backend" in `infra/README.md`.

Never run two **NFC/Wallet-enabled** backends with different addresses on the same database: each one re-signs Wallet
passes with its own address, so they would overwrite each other's installed passes. (The shared Node API,
`joeyy-api-node`, has the NFC/Wallet part switched off, so it can share the database safely.)
