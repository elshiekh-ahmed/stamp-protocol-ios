#!/usr/bin/env bash
# Build and deploy the JOEYY backend to Azure Container Apps.
#
#   infra/deploy.sh                       dev: build the current commit in Azure and deploy it to joeyy-dev-rg
#   ENV_NAME=prod infra/deploy.sh         prod: deploy to joeyy-prod-rg the images dev already built (no rebuild)
#   infra/deploy.sh --upload-secrets      also (re)upload the Wallet signing files, verifier key and, if given,
#                                         the sign-in signing key to that environment's Key Vault
#
# Before switching to the new version it applies pending database migrations (infra/migrate.sh, which needs the
# .NET 10 SDK and PGUSER). MIGRATE=check only stops if any are pending; MIGRATE=skip doesn't look.
#
# Dev: any joeyy-devs member, or GitHub Actions after the "API (.NET)" tests pass on main.
# Prod: GitHub Actions in the "production" environment (needs an approval), or a prod admin by hand.
#
# --upload-secrets reads file paths from SIGNER_CERT_PATH, SIGNER_KEY_PATH, WWDR_CERT_PATH and SDM_ENV_FILE
# (a file containing MASTER_KEY=...), and optionally AUTH_SIGNING_KEY_FILE (a private RSA JWK; make one with
# `npm run auth:key` in services/api). Prod needs its own files: never upload dev's. Nothing secret is printed.
set -euo pipefail
cd "$(dirname "$0")/.."

ENV_NAME=${ENV_NAME:-dev}
case $ENV_NAME in
  dev)  RG=${RG:-joeyy-dev-rg};  APP=joeyy-api ;;
  prod) RG=${RG:-joeyy-prod-rg}; APP=joeyy-prod-api ;;
  *) echo "ENV_NAME must be dev or prod." >&2; exit 1 ;;
esac
# The registry is shared and lives in joeyy-dev-rg; each environment has its own Key Vault.
REGISTRY_RG=${REGISTRY_RG:-joeyy-dev-rg}
foundation() { az deployment group show -g "$1" -n joeyy-foundation --query "properties.outputs.$2.value" -o tsv; }
export REGISTRY_NAME=${REGISTRY_NAME:-$(foundation "$REGISTRY_RG" registryName)}
export KEY_VAULT_NAME=${KEY_VAULT_NAME:-$(foundation "$RG" keyVaultName)}

if [[ ${1:-} == --upload-secrets ]]; then
  for key in SIGNER_CERT_PATH SIGNER_KEY_PATH WWDR_CERT_PATH SDM_ENV_FILE; do
    [[ -r ${!key:-} ]] || { echo "Set $key to a readable file." >&2; exit 1; }
  done
  upload() { az keyvault secret set --vault-name "$KEY_VAULT_NAME" -n "$1" --file "$2" --only-show-errors -o none; }
  upload signer-cert "$SIGNER_CERT_PATH"
  upload signer-key "$SIGNER_KEY_PATH"
  upload wwdr-cert "$WWDR_CERT_PATH"
  master=$(mktemp); trap 'rm -f "$master"' EXIT; chmod 600 "$master"
  sed -n 's/^MASTER_KEY=//p' "$SDM_ENV_FILE" | tr -d '"\r\n' >"$master"
  grep -Eq '^[0-9A-Fa-f]{32}$' "$master" || { echo "SDM_ENV_FILE must contain MASTER_KEY=<32 hex characters>." >&2; exit 1; }
  upload sdm-master-key "$master"
  if [[ -n ${AUTH_SIGNING_KEY_FILE:-} ]]; then
    [[ -r $AUTH_SIGNING_KEY_FILE ]] || { echo "AUTH_SIGNING_KEY_FILE is not readable." >&2; exit 1; }
    upload auth-signing-key "$AUTH_SIGNING_KEY_FILE"
  fi
  echo "Secrets uploaded to Key Vault $KEY_VAULT_NAME."
fi

if [[ -n $(git status --porcelain -- services/api services/api-dotnet services/verifier infra .dockerignore) ]]; then
  echo "Commit your services/ and infra/ changes first, so the deployed version matches a commit." >&2
  exit 1
fi

if [[ $ENV_NAME == dev ]]; then
  export IMAGE_TAG=${IMAGE_TAG:-$(git rev-parse --short=12 HEAD)}
  echo "Building images ${IMAGE_TAG} in Azure Container Registry ${REGISTRY_NAME}…"
  # The api is the ASP.NET backend. Its build context is the repository root, because the SQL migrations
  # it ships with live in services/api/db/migrations.
  az acr build -r "$REGISTRY_NAME" -t "joeyy-api-dotnet:$IMAGE_TAG" --platform linux/amd64 --no-logs --only-show-errors -o none \
    -f services/api-dotnet/Dockerfile .
  az acr build -r "$REGISTRY_NAME" -t "joeyy-verifier:$IMAGE_TAG" --platform linux/amd64 --no-logs --only-show-errors -o none services/verifier
else
  # Prod never builds. It runs the images dev built from the newest commit (at or before this one) that changed
  # what goes into them, so what customers get is exactly what was tested in dev. --first-parent, because dev
  # deploys (and tags images with) the merge commit on main, not the pull request's own commits.
  if [[ -z ${IMAGE_TAG:-} ]]; then
    IMAGE_TAG=$(git log -1 --first-parent --format=%H -- services/api-dotnet services/api/db/migrations services/verifier .dockerignore | cut -c1-12)
  fi
  export IMAGE_TAG
  # Asks the registry itself (pull rights only), because `az acr` would also look the registry up in joeyy-dev-rg,
  # which prod's deploy identity can't read.
  server="$REGISTRY_NAME.azurecr.io"
  aad=$(az account get-access-token --query accessToken -o tsv)
  refresh=$(curl -fsS -X POST "https://$server/oauth2/exchange" \
    --data-urlencode grant_type=access_token --data-urlencode "service=$server" --data-urlencode "access_token=$aad" |
    sed -n 's/.*"refresh_token":"\([^"]*\)".*/\1/p')
  [[ -n $refresh ]] || { echo "Could not sign in to the registry $server." >&2; exit 1; }
  for image in joeyy-api-dotnet joeyy-verifier; do
    token=$(curl -fsS -X POST "https://$server/oauth2/token" --data-urlencode grant_type=refresh_token \
      --data-urlencode "service=$server" --data-urlencode "scope=repository:$image:pull" --data-urlencode "refresh_token=$refresh" |
      sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
    if ! curl -fsS -o /dev/null -I -H "Authorization: Bearer $token" \
        -H "Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json" \
        "https://$server/v2/$image/manifests/$IMAGE_TAG"; then
      echo "$image:$IMAGE_TAG is not in $REGISTRY_NAME, so dev never ran it. Deploy that commit to dev first" >&2
      echo "(Actions → Deploy backend → Run workflow on main), then try again." >&2
      exit 1
    fi
  done
  : "${PASS_TYPE_ID:?Set PASS_TYPE_ID to the prod Wallet pass type (repository variable PROD_PASS_TYPE_ID).}"
  echo "Promoting images ${IMAGE_TAG} to prod…"
fi

# The database goes first: the new version refuses to start without the migrations it needs. MIGRATE says how:
#   apply  run pending migrations (infra/migrate.sh; needs PGUSER, see there)
#   check  stop here if any are pending, without changing the database
#   skip   don't look (you applied them another way, for example infra/prod-migrate.sh in Cloud Shell)
case ${MIGRATE:-apply} in
  apply) infra/migrate.sh ;;
  check)
    if ! infra/migrate.sh --check; then
      echo "Not deploying: apply the pending migrations first (infra/migrate.sh, or Actions → Migrate database)." >&2
      exit 1
    fi ;;
  skip) echo "Not checking database migrations (MIGRATE=skip)." ;;
  *) echo "MIGRATE must be apply, check or skip." >&2; exit 1 ;;
esac

echo "Deploying to ${RG}…"
# Retries cover Azure's delay in applying new access rights on the very first deploy.
for attempt in 1 2 3; do
  if origin=$(az deployment group create -g "$RG" -n "$APP-$IMAGE_TAG" -p "infra/$ENV_NAME.bicepparam" \
      --query properties.outputs.publicBaseURL.value -o tsv --only-show-errors); then break; fi
  [[ $attempt -lt 3 ]] || exit 1
  echo "Deployment failed (attempt $attempt); retrying in 2 minutes…" >&2; sleep 120
done

echo "Waiting for $origin to report healthy…"
for _ in $(seq 1 30); do
  if body=$(curl -fsS --max-time 10 "$origin/api/v1/healthz" 2>/dev/null); then
    # Prod must never come up as the prototype (anonymous guest cards) or with factory chip keys.
    if [[ $ENV_NAME == prod ]] && ! { grep -q '"prototypeMode":false' <<<"$body" && grep -q '"factoryKeyTest":false' <<<"$body"; }; then
      echo "Prod answered but is not in production mode: $body" >&2
      exit 1
    fi
    echo "Live: $origin  $body"
    exit 0
  fi
  sleep 10
done
echo "Deployed, but $origin/api/v1/healthz is not healthy yet. Check logs:" >&2
echo "  az containerapp logs show -g $RG -n $APP --container api --tail 50" >&2
exit 1
