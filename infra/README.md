# Hosting the JOEYY backend on Azure

The backend runs in **Azure Container Apps**. Your Mac doesn't need to be on, and there's no temporary tunnel.

```text
GitHub (main) ──merge──► GitHub Actions ──► Azure Container Registry (packaged versions)
                                                    │
iPhone app / Apple Wallet ──HTTPS──►  Container App "joeyy-api"
                                      ├─ api       ASP.NET backend (public)
                                      └─ verifier  NFC decryption (private, 127.0.0.1 only)
                                           │            │               │
                                      Key Vault     PostgreSQL     Image storage
                                      (secrets)     (existing)     (existing)
```

| File | What it is | Who runs it |
|---|---|---|
| `services/api-dotnet/Dockerfile` | Packages the ASP.NET NFC/Wallet api (what runs as `joeyy-api`) | Azure (during deploy) |
| `services/api/Dockerfile` | Packages the shared Node API (also deployed separately as `joeyy-api-node`; its NFC/Wallet part is the rollback option) | Only when going back to Node |
| `services/verifier/` | Packages the pinned SDM verifier (`nfc-developer/sdm-backend`, MIT) | Azure (during deploy) |
| `infra/foundation.bicep` + `owner-setup.sh` | One-time setup of an environment (`envName` dev or prod), including access rights | Resource group **Owner**, once per environment |
| `infra/registry-access.bicep` | Lets each environment's identities use the shared registry in `joeyy-dev-rg` | Part of the foundation |
| `infra/app.bicep` + `dev.bicepparam` / `prod.bicepparam` | The running app and each environment's settings | Anyone in `joeyy-devs`, or GitHub Actions |
| `infra/deploy.sh` | Dev: builds the current commit in Azure and deploys it. Prod (`ENV_NAME=prod`): deploys the images dev built. Waits until healthy | Anyone in `joeyy-devs`, or GitHub Actions |
| `.github/workflows/deploy-backend.yml` | Dev: deploys after the "API (.NET)" tests pass on `main`. Prod: on a `v*` tag, after approval | GitHub |
| `infra/deploy-web.sh` + `.github/workflows/deploy-web.yml` | The website, test and prod (see [The website](#the-website)) | Anyone in `joeyy-devs`, or GitHub Actions |
| `.github/workflows/infra.yml` | Compiles the templates on pull requests. Deploys nothing | GitHub |
| `.github/workflows/migrate-database.yml` | Applies new migrations to dev or (after approval) prod | GitHub, run by hand |

There are two environments: **dev** (`joeyy-dev-rg`, this page's examples) and **prod** (`joeyy-prod-rg`, see
[Production](#production) below). The plain-English overview is [docs/environments.md](../docs/environments.md).

## 1. One-time setup (subscription Owner)

```sh
az login --tenant 939f4731-d4d0-4cc5-b75e-decd2df66d0a
infra/owner-setup.sh
```

This does the following:
- Registers the Azure services the backend needs.
- Creates the registry, Key Vault, Container Apps environment and log workspace.
- Gives `joeyy-devs` deploy rights.
- Adds the backend's managed identity to `joeyy-devs`, so it can reach the database and image storage the same way a team member does.

Finally, the script prints three values to add to GitHub. Go to the repo → **Settings → Secrets and variables → Actions → Variables** and add them.

### Database login for the app

The app signs in to PostgreSQL as its own login, `joeyy-api-identity`, which is a member of the `joeyy-devs` role. A PostgreSQL Microsoft Entra admin creates this login once, connected to the `postgres` database:

```sql
SELECT * FROM pgaadauth_create_principal_with_oid('joeyy-api-identity', '<apiIdentityPrincipalId>', 'service', false, false);
GRANT "joeyy-devs" TO "joeyy-api-identity";
```

(Done for `joeyy-dev-pg` on 2026-11-19.)

## 2. First deploy (any `joeyy-devs` member)

The first deploy also uploads the Wallet signing files and the verifier key to Key Vault:

```sh
SIGNER_CERT_PATH=…/signerCert.pem SIGNER_KEY_PATH=…/signerKey.pem WWDR_CERT_PATH=…/wwdr.pem \
SDM_ENV_FILE=…/.env.sdm infra/deploy.sh --upload-secrets
```

The deploy prints the permanent address, for example `https://joeyy-api.<random>.westus.azurecontainerapps.io`. Archive the iPhone app against that address:

```sh
node Tools/archive-live-tap.mjs https://joeyy-api.….azurecontainerapps.io --prototype
```

## 3. Every change after that

Merge to `main`. GitHub Actions tests the change and then runs `infra/deploy.sh`. You can also run `infra/deploy.sh` yourself.

### Migrations during deploys

`infra/deploy.sh` applies pending database migrations (`infra/migrate.sh`) just before it switches to the new version,
so a new version never starts without the tables it needs. Migrations must keep the running version working (add
first; remove in a later release), because it keeps serving while they run and keeps running if the deploy fails.
`MIGRATE` picks what it does: `apply` (the default by hand), `check` (stop if any are pending), or `skip`.

By hand it needs the .NET 10 SDK and `PGUSER` set to your Entra login. In GitHub it is off (`skip`) until:

1. The deploy identity has a database login in `joeyyadmin`. Dev doesn't yet (the "Migrate database" run on
   2026-12-27 failed with `password authentication failed for user "joeyy-github-deployer"`). As a database admin,
   in the `postgres` database of `joeyy-dev-pg`:
   ```sql
   SELECT * FROM pgaadauth_create_principal_with_oid('joeyy-github-deployer', '<its principal (object) ID>', 'service', false, false);
   GRANT joeyyadmin TO "joeyy-github-deployer";
   ```
   Prod's identity is
   `joeyy-prod-github-deployer` (the steps `ENV_NAME=prod infra/owner-setup.sh` prints); it also needs to be able to
   add firewall rules to `joeyy-prod-pg`, as the "Migrate database" workflow already does.
2. Check it works: Actions → Migrate database → `dev` with "Only list" ticked.
3. Set the repository variable `DEPLOY_MIGRATE=apply` (dev) and, for prod, `PROD_DEPLOY_MIGRATE=apply`. Prod's
   migrations then run after the approval and the verified-commit check, before the new version.

Actions → Migrate database still runs them on their own, for example ahead of a release.

## Going back to the Node backend

The api switched from Node to ASP.NET on 2026-11-20, on the same address and database. The last Node image is
`joeyy-api:72959913a272`. To put it back within a few minutes (no rebuild):

```sh
az containerapp update -g joeyy-dev-rg -n joeyy-api --container-name api \
  --image joeyydevacrq6nfbh.azurecr.io/joeyy-api:72959913a272
```

That image is older than the rule that a Gmail address opens its email account (`SignInCodes.AccountFor`), so Gmail
users who sign in with Google on it land in a separate `google:<id>` account. A new build of `services/api` has the rule.

To make that permanent, set `apiImageName = 'joeyy-api'` in `dev.bicepparam` and build `services/api` again in `deploy.sh`.

## Notes

- **Prototype settings (dev only)**: anonymous scanning is on, and the chips use factory test keys. Prod
  (`prod.bicepparam`) has both off and runs `NODE_ENV=production`, and `infra/deploy.sh` refuses a prod that reports
  otherwise. Both environments run `AUTH_MODE=live` with the Key Vault secret `auth-signing-key`; dev's `AUTH_ISSUER`
  matches `joeyy-api-node`, prod's is its own address. See "Sign-in settings" in `services/api-dotnet/README.md`.
- **Dev's sign-in secrets are copies of Node's.** Dev shares its database with `joeyy-api-node`, so its Key Vault
  secrets `auth-signing-key` and `sign-in-pepper` must be exactly Node's `auth-signing-key` and `sign-in-hash-pepper`.
  A different signing key makes each backend refuse the other's sign-ins; a different pepper sends everyone who signs
  in by email to a new, empty account. Copy them; never generate dev ones (`prod-secrets.sh` is for prod only). The
  deploy fails while either is missing. To copy one without printing it (needs **Key Vault Secrets Officer**):
  ```sh
  value=$(az containerapp secret show -g joeyy-dev-rg -n joeyy-api-node --secret-name sign-in-hash-pepper --query value -o tsv)
  [ -n "$value" ] && az keyvault secret set --vault-name joeyy-dev-kv-q6nfbh -n sign-in-pepper --value="$value" -o none
  unset value
  ```
- **Wallet passes remember the server address they were created with.** If the address changes later, follow "Permanent addresses" below and re-add the passes.
- **Logs**: `az containerapp logs show -g joeyy-dev-rg -n joeyy-api --container api --tail 50`
- **Cost**: one always-on, small app (0.75 vCPU) plus a Basic registry. The app stays on because the Wallet update worker must keep running. Key Vault and logs cost only a few cents at this scale. Prod adds about $35-80 a month (its own app, a B1ms PostgreSQL server, logs and storage).
- **Rate limits** count the phone's address: `TRUST_PROXY=1` makes the api read the address Azure's front door adds
  to `X-Forwarded-For`.

## The website

`apps/web` runs as its own Container App: `joeyy-web-test` (try.thejoeyy.site) and, once created, `joeyy-prod-web`.
`infra/deploy-web.sh` builds two images from one commit, `joeyy-web-test` and `joeyy-web-prod`, each with its own API
address built in. Test deploys the first; prod only ever runs the second, and never builds. The workflow is
`deploy-web.yml`, off until `WEB_DEPLOY_ENABLED` / `PROD_WEB_DEPLOY_ENABLED` are `true`. The overview is
[docs/environments.md](../docs/environments.md#the-website).

**Roll back** a website: `IMAGE_TAG=<older commit> REGISTRY_NAME=… infra/deploy-web.sh` for test, or
Actions → Deploy website → `prod` with `imageTag`.
The next website deploy puts the newest version back, so revert the bad commit too.

A normal website deploy refuses to start until that site's API answers at its own address and accepts the site.

### Moving the test site to joeyy-api

The test build calls `https://api-dev.thejoeyy.site` (`joeyy-api`), so the test site and the JOEYY Dev app share cards.
Until these are done, in this order, the live site keeps running its older image and the API copy next to it:

1. Put `sun-meta-read-key` and `sun-file-read-key` in dev's Key Vault: the chips' factory key, 32 zeros each. Without
   them every dev deploy fails after step 3.
2. Bind `api-dev.thejoeyy.site` to `joeyy-api` ("Permanent addresses" below, steps 1 and 2).
3. Merge a pull request that adds these lines to `dev.bicepparam`, then Actions → Deploy backend → `dev`. A backend
   deploy between steps 2 and 3 removes the binding; if one happens, bind it again.
   ```bicep
   param publicBaseURL = 'https://api-dev.thejoeyy.site'
   param customDomainName = 'api-dev.thejoeyy.site'
   param customDomainCertificateName = '<name from az containerapp env certificate list>'
   param webOrigin = 'https://try.thejoeyy.site'
   ```
   `webOrigin` turns on the website's routes and the app's `/v1/customer` routes.
4. Set the repository variable `TESTFLIGHT_DEV_SERVICE_URL` to `https://api-dev.thejoeyy.site`. It must always equal
   `publicBaseURL`: dev TestFlight builds stop when the api reports a different address.
5. `REGISTRY_NAME=joeyydevacrq6nfbh infra/deploy-web.sh`.

To go back, put the image from before the move back (`IMAGE_TAG=084becc6845c REGISTRY_NAME=joeyydevacrq6nfbh
infra/deploy-web.sh`), then remove only the `webOrigin` line and deploy the backend again. Leave the address lines and
`TESTFLIGHT_DEV_SERVICE_URL`: Wallet passes and app builds made since the move use that address. Keep the `api`
container in `joeyy-web-test` until you no longer need this: the older image uses it.

Once going back is no longer needed, remove that `api` container and drop schema `web_test`. Until then it still holds
testers' old emails and visits, which deleting an account on the site no longer reaches.

Unlike the old copy, `joeyy-api` runs live sign-in and only real chips (`TAG_MODE=sun`): made-up `?picc=<tag>.<number>`
links don't stamp, and a new chip must be allocated to a cafe in the database before its owner can link it.

### Turning the website on for the prod api

The website's routes are off in `joeyy-prod-api` until the repository variable `PROD_WEB_ORIGIN` holds the prod website's
address. Before setting it:

1. Migrate the prod database (0007 to 0009).
2. First settle whether all stands share one chip-key pair or each cafe gets its own: it isn't decided, and changing it
   later means reprogramming every chip. The api reads one pair today. Then put the keys in prod's Key Vault as
   `sun-meta-read-key` and `sun-file-read-key` (32 hex characters each). The deploy fails while they're missing. Never
   copy test's keys to prod: they are the factory keys (all zeros), which anyone can forge stamps with, and the api
   refuses to start with them.

Website passes then use the same pass type and certificate as the prod app.

### Creating the prod website (once)

Needs an Owner of `joeyy-prod-rg`, and someone who can grant access to the registry in `joeyy-dev-rg`. The page gets an
identity of its own that can only pull images, so it can't reach the database.

```sh
REGISTRY=joeyydevacrq6nfbh TAG=<12-character commit that is on the test site>
az identity create -g joeyy-prod-rg -n joeyy-prod-web-identity
ID=$(az identity show -g joeyy-prod-rg -n joeyy-prod-web-identity --query id -o tsv)
az role assignment create --role AcrPull --assignee-principal-type ServicePrincipal \
  --assignee-object-id "$(az identity show --ids "$ID" --query principalId -o tsv)" \
  --scope "$(az acr show -n "$REGISTRY" --query id -o tsv)"
az containerapp create -g joeyy-prod-rg -n joeyy-prod-web --environment joeyy-prod-env --container-name web \
  --image "$REGISTRY.azurecr.io/joeyy-web-prod:$TAG" --user-assigned "$ID" \
  --registry-server "$REGISTRY.azurecr.io" --registry-identity "$ID" \
  --ingress external --target-port 80 --min-replicas 0 --max-replicas 1 --cpu 0.25 --memory 0.5Gi
```

Then bind its address as in "Permanent addresses" below. Website deploys only change the image, so they keep the domain.

## Production

Prod is a second, separate copy in **`joeyy-prod-rg`**: its own Container App (`joeyy-prod-api`), PostgreSQL server
(`joeyy-prod-pg`), Key Vault, identities, image storage (`joeyyprodimages`), email sender and logs. It pulls images
from the dev registry, so it runs exactly what dev ran. It never builds its own.

### One-time setup

1. **A subscription Owner** creates the group and makes a prod admin Owner of it (done 2026-12-15):
   `az group create -n joeyy-prod-rg -l westus`.
2. **An Owner of `joeyy-prod-rg`** runs the foundation:
   ```sh
   ENV_NAME=prod BUDGET_EMAILS=you@example.com EMAIL_DOMAIN=thejoeyy.site infra/owner-setup.sh
   ```
   Prod is administered by the Entra group **`joeyy-prod-admins`** (people only), which the script creates with you
   in it if it doesn't exist. It never uses `joeyy-devs`, because dev's running app is a member of that group. The
   group gets Contributor on the resource group, Key Vault secrets access, and is the database's Entra admin.
   The script prints the database steps (an app login with read/write rights only, the `joeyyadmin` role that owns the
   tables, and a login for the deploy identity so GitHub can run migrations) and the GitHub variables to add.
   With `EMAIL_DOMAIN`, add the DNS records Azure shows for the domain, then verify it in the portal. Without it,
   prod starts on Azure's free sender (about 10 emails an hour); the domain can be added later by running again.
3. **Prod's own secrets** (done 2026-12-16). Never upload dev's files: prod has its own Wallet pass certificate, chip
   key, sign-in signing key and sign-in pepper. From Cloud Shell, with the Wallet zip uploaded:
   ```sh
   infra/prod-secrets.sh ~/"JOEYY Apple Wallet Details.zip"   # or --keys-only to add only missing generated keys
   ```
   It checks the certificate, fetches Apple's WWDR certificate, and creates `sdm-master-key`, `auth-signing-key` and
   `sign-in-pepper` only if they're missing (replacing them would break chips, sessions or email accounts).
4. **GitHub.** Settings → Environments → `production` (created 2026-12-16, no required reviewers yet), and the variables
   `PROD_AZURE_CLIENT_ID`, `PROD_PASS_TYPE_ID`, `PROD_ACS_EMAIL_ENDPOINT`, `PROD_EMAIL_FROM`, `PROD_SIGN_IN_METHODS`
   (`email` for now), and, once they exist, `PROD_GOOGLE_CLIENT_IDS`, `PROD_GOOGLE_WEB_CLIENT_ID` (the website's; its secret goes in Key Vault as
   `google-web-client-secret`, and it also needs `google` in `PROD_SIGN_IN_METHODS` and `PROD_GOOGLE_CLIENT_IDS` set), `PROD_APPLE_AUDIENCES` (`com.joeyy.customer`).
   Prod variables all start with `PROD_`, so a missing one never falls back to a dev value. Then set the repository
   variable `PROD_DEPLOY_ENABLED` to `true`.
5. **Migrate**, then **deploy**: Actions → Migrate database → `prod`; Actions → Deploy backend → `prod`.

### Every release

Tag a commit that passed post-merge validation (`git tag v1.2.3 verified && git push origin v1.2.3`). The prod job
waits for approval, then deploys the images built for the newest backend change at or before that commit. Run
**Migrate database** for dev, then prod, *before* the release when it has new migrations. Migrations must keep the
running version working (add first; remove in a later release).

**Roll back**: Actions → Deploy backend → `prod`, with `imageTag` set to an earlier 12-character commit.

### Permanent addresses

Wallet passes and sign-in tokens remember the address they were made with, so set the final one before real use.
For each app (`joeyy-api` in dev, `joeyy-prod-api` in prod):

1. Add the DNS records Azure asks for (a CNAME to the app's Azure address, and a `asuid.` TXT record).
2. Bind it once with a free managed certificate:
   `az containerapp hostname add` then `az containerapp hostname bind --validation-method CNAME` (both with `-g`, `-n`,
   `--hostname`, and `--environment` for the bind).
3. Tell the deploys about it, or the next Bicep deploy removes it. The certificate's name comes from
   `az containerapp env certificate list`. Prod: the repository variables `PROD_CUSTOM_DOMAIN`,
   `PROD_CUSTOM_DOMAIN_CERTIFICATE` and `PROD_PUBLIC_BASE_URL`. Dev: `customDomainName`, `customDomainCertificateName`
   and `publicBaseURL` in `dev.bicepparam`. Existing dev Wallet passes must be added again once after dev moves.
