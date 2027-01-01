# How to Update JOEYY

## Where the code lives

There is **one GitHub repo** for everything: `github.com/elshiekh-ahmed/stamp-protocol-ios`.
On your Mac it's at `~/Projects/stamp-protocol-ios`.

| Folder | What it is |
|---|---|
| `apps/ios/` | The Swift iPhone app (`JOEYY/`, `project.yml`, `JOEYY.xcodeproj`); the NFC "Tap" tab is in `JOEYY/Customer/Tap/` |
| `apps/web/` | The web page a diner sees (the team's web work) |
| `services/api-dotnet/` | The NFC and Wallet api container (ASP.NET, C#): what runs as `joeyy-api` |
| `services/api/` | The shared Node api (sign-in, places, partner); also the Node version of the NFC code |
| `services/verifier/` | The verifier container (Python) |
| `services/api/db/migrations/` | Database changes (SQL files), shared by every service |
| `infra/` | Azure setup and deploy scripts |
| `.github/workflows/` | GitHub's robot (tests, auto-deploy, and the automatic undo of broken merges) |
| `docs/` | These guides and the architecture chart |

`~/Projects/cafe-wallet-prototype` is the **old first prototype**. It still holds the signing certificates (`certs/`) and the chip key file. Keep it safe, but no new code goes there.

---

## 1. Updating the Swift app

There are two apps from the same code (see [environments.md](environments.md)): **JOEYY Dev** (scheme `JOEYY`)
for testers, with sample data and demo tools, and **JOEYY** (scheme `JOEYY Prod`) for real customers, without them.
Put anything demo-only inside `#if JOEYY_DEV … #endif`.

1. Change the code in `apps/ios/JOEYY/`, open a pull request, and merge it to `main`.
2. Send it to TestFlight with one button (anyone with write access to the repo, no Mac needed):
   GitHub → **Actions** → **TestFlight** → **Run workflow**.
   - **Use workflow from:** the branch to build. For the dev app, any branch (usually `main`). For the prod app,
     choose **Tags → `verified`** (prod only ships commits that passed all the tests after merge).
   - **Which app:** `dev` (JOEYY Dev) or `prod` (JOEYY; waits for an approval if the admin set one up).
   - Leave **Dry run** off. (On, it only checks that the app builds, and uploads nothing.)
3. About 15-25 minutes later the run is green and its summary shows the app, version, **build number** and commit.
   Apple then takes 5-30 more minutes to process it, and it appears in the TestFlight app on the phone.

You never edit the build number: the workflow picks a new, higher one every run (`TESTFLIGHT_BUILD_BASE`, default
100, plus the run number).

**Optional, automatic:** if the repository variable `TESTFLIGHT_AUTO_DEV` is `true`, every merge to `main` that passes
the post-merge tests uploads a new JOEYY Dev build by itself.

**If it fails**, open the failed run: the red step says why, and the `testflight-logs-…` download has the full logs.
"TestFlight uploads aren't set up yet" means the one-time setup below isn't done.

### TestFlight from GitHub: one-time setup

GitHub signs and uploads with an **App Store Connect API key** instead of someone's Apple login.

1. **Yesake (Admin of Apple team S23DT2V34P)** makes the key: [App Store Connect](https://appstoreconnect.apple.com)
   → **Users and Access** → **Integrations** → **App Store Connect API** → **Team Keys** → **+**. Name it
   `GitHub TestFlight`, access **Admin** (needed so GitHub can manage the signing certificate and profiles), then
   **Download API Key**. The `.p8` file can be downloaded **only once**. Send these privately (not in chat or email in
   plain text; a password manager share is best): the **Key ID**, the **Issuer ID** (shown above the keys list), and
   the `.p8` file.
2. Both apps need an app record in App Store Connect (Apps → **+** → New App): **JOEYY Dev** with bundle ID
   `com.joeyy.customer.dev`, and **JOEYY** with `com.joeyy.customer`. Skip any that already exist.
3. **The repo admin** adds them in GitHub → **Settings** → **Secrets and variables** → **Actions**:
   - Secrets: `ASC_KEY_ID` (the Key ID), `ASC_ISSUER_ID` (the Issuer ID), `ASC_KEY_P8` (open the `.p8` file in a text
     editor and paste **all** of it, including the `BEGIN` and `END` lines).
   - Variables (optional): `APPLE_TEAM_ID` (default `S23DT2V34P`), `TESTFLIGHT_BUILD_BASE` (default `100`; must be
     higher than any build number already uploaded by hand), `TESTFLIGHT_AUTO_DEV` (`true` for automatic dev uploads).
4. **The repo admin** sets up the two environments (Settings → **Environments**; GitHub creates them on the first
   run if they don't exist): `testflight-dev` with no rules, and `testflight-prod` with **Required reviewers** if
   prod uploads should need an approval.
5. Run the workflow once with `dev` to check. Then delete the `.p8` file from wherever it was sent.

To stop GitHub uploading, delete the key in App Store Connect (Team Keys → Revoke) or remove the secrets.

### By hand, on a Mac (the old way)

1. Run the next steps from the `apps/ios` folder.
2. Raise the **build number** (`CURRENT_PROJECT_VERSION`) in `project.yml`, then run `xcodegen generate` so `JOEYY.xcodeproj` matches. TestFlight refuses a build number it has seen before (GitHub's builds are numbered above `TESTFLIGHT_BUILD_BASE`, 100 by default, so go above the last one).
3. Build and archive the dev app:
   `node Tools/archive-live-tap.mjs https://api-dev.thejoeyy.site`
   For the prod app: `xcodebuild -project JOEYY.xcodeproj -scheme "JOEYY Prod" -configuration Production -destination generic/platform=iOS -archivePath .build/prod/JOEYY.xcarchive -allowProvisioningUpdates archive`
4. Upload to TestFlight:
   `xcodebuild -exportArchive -archivePath .build/native-release/JOEYY.xcarchive -exportOptionsPlist .build/testflight/UploadOptions.plist -exportPath .build/testflight/out -allowProvisioningUpdates`
   (use the prod archive's path for the prod app)
5. Wait for Apple to process it, then install it from the TestFlight app on the phone.
6. Commit and push.

For the App Store, the prod app's build goes through App Store Connect review.

## 2. Updating the containers (backend)

**Dev, automatic (once switched on):**
1. Change code in `services/api-dotnet/` or `services/verifier/`.
2. Open a pull request and merge it to `main`.
3. GitHub runs the tests, logs into Azure (no password), builds new images, and tells the dev Container App to switch over. The new version only receives traffic once it is healthy.

This needs three GitHub repo variables to be added first by the repo admin: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_SUBSCRIPTION_ID`.

**Prod, after approval:** tag a verified commit (`git tag v1.2.3 verified && git push origin v1.2.3`). A reviewer
approves the "production" deploy in GitHub, and prod gets the same version dev already ran. See
[environments.md](environments.md).

**By hand:**
1. Commit your changes. The script refuses to deploy uncommitted code.
2. Run `infra/deploy.sh` (dev) or `ENV_NAME=prod infra/deploy.sh` (prod).
3. If certificates or the chip key changed, add `--upload-secrets`.

Both containers are always deployed together as one unit. (The shared Node api, `joeyy-api-node`, is a separate app that the team deploys on its own.)

## 3. Updating the database

Database changes run when the backend is deployed, just before the new version goes live (once `DEPLOY_MIGRATE` is
switched on; see `infra/README.md` → "Migrations during deploys"). They are still reviewed like any other change, and a
bad one can damage real data, so test them well.

1. Add a new numbered SQL file, for example `services/api/db/migrations/0009_add_rewards.sql` (the next free number). Never edit an old file.
2. Test it locally with `npm test` in `services/api/` and `dotnet test` in `services/api-dotnet/`.
3. Merge it. The dev deploy applies it, then starts the new version. Prod gets it with the next approved release.
   Until `DEPLOY_MIGRATE` is on, apply it by hand first: Actions → **Migrate database** → `dev`, check dev, then `prod`
   (a reviewer approves). (Or from the repository root: `PGUSER=<your Entra login> infra/migrate.sh`.)
4. A change must keep the version that's running now working (add first; remove in a later release), because that
   version keeps serving while it runs.

The database remembers which files it has already run, in a table called `schema_migrations`, so each file runs only once.

**Order matters:** database first, then containers. The app checks on start-up that the migrations it needs are there. If they aren't, it refuses to start, and the old version keeps running.
