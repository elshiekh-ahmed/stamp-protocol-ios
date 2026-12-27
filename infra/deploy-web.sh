#!/usr/bin/env bash
# Deploys the website, the way infra/deploy.sh deploys the backend. Changes only the page's container, so the custom
# domain stays as it is.
#
#   infra/deploy-web.sh                  test: build this commit's test AND prod images, put the test one on try.thejoeyy.site
#   ENV_NAME=prod infra/deploy-web.sh    prod: put the prod image already built from this commit live. Never builds.
#
# The two images differ on purpose (apps/web/deploy/Dockerfile): each has its own API address built in, so there is
# no setting here that could point one site at the other's data.
# Prod needs SITE_URL (repository variable PROD_WEB_ORIGIN).
# IMAGE_TAG=<12-character commit> puts an image that already exists back, in either environment (nothing is built).
set -euo pipefail
cd "$(dirname "$0")/.."

ENV_NAME=${ENV_NAME:-dev}
case $ENV_NAME in
  dev)  RG=joeyy-dev-rg;  APP=joeyy-web-test; SITE=test; SITE_URL=https://try.thejoeyy.site; API=https://api-dev.thejoeyy.site ;;
  prod) RG=joeyy-prod-rg; APP=joeyy-prod-web; SITE=prod; API=https://api.thejoeyy.site; : "${SITE_URL:?Set SITE_URL to the prod website address.}" ;;
  *) echo "ENV_NAME must be dev or prod." >&2; exit 1 ;;
esac
: "${REGISTRY_NAME:?Set REGISTRY_NAME to the shared registry (repository variable REGISTRY_NAME).}"

if [[ -n $(git status --porcelain -- apps/web) ]]; then
  echo "Commit your apps/web changes first, so the deployed version matches a commit." >&2
  exit 1
fi
BUILD=no
if [[ -z ${IMAGE_TAG:-} ]]; then
  # The page is useless until its API has its address, the website routes on and this site allowed. Putting an older
  # image back (IMAGE_TAG) is never held up by this. The business routes, because they were the last to allow it.
  answer=$(curl -sS --max-time 30 -o /dev/null -D - -X OPTIONS -H "Origin: $SITE_URL" "$API/v1/partner/business") || true
  if ! grep -qi "^access-control-allow-origin: $SITE_URL"$'\r*$' <<<"$answer"; then
    echo "Nothing was built or deployed: $API doesn't accept calls from $SITE_URL yet." >&2
    echo "Set up the API's address and website routes first: infra/README.md, \"The website\"." >&2
    exit 1
  fi
  # The newest commit that changed the website, so a release without website changes finds its image.
  # --first-parent: test deploys merge commits on main.
  IMAGE_TAG=$(git log -1 --first-parent --format=%H -- apps/web | cut -c1-12)
  [[ $ENV_NAME == dev ]] && BUILD=yes
fi
image="$REGISTRY_NAME.azurecr.io/joeyy-web-$SITE:$IMAGE_TAG"
if [[ $(az containerapp show -g "$RG" -n "$APP" --query "properties.template.containers[?name=='web'].image" -o tsv) == "$image" ]]; then
  # Still checked below: an earlier deploy may have set this image without it ever coming up.
  echo "$APP is already set to $image."
else
  if [[ $BUILD == yes ]]; then
    for site in test prod; do
      echo "Building joeyy-web-$site:${IMAGE_TAG}…"
      (cd apps/web && az acr build -r "$REGISTRY_NAME" -t "joeyy-web-$site:$IMAGE_TAG" --build-arg "SITE=$site" \
        --platform linux/amd64 --no-logs --only-show-errors -o none -f deploy/Dockerfile .)
    done
  fi

  # Azure refuses an image that doesn't exist and leaves the running one alone.
  echo "Deploying joeyy-web-$SITE:$IMAGE_TAG to ${APP}…"
  az containerapp update -g "$RG" -n "$APP" --container-name web --image "$image" --only-show-errors -o none
fi

echo "Waiting for the new version at ${SITE_URL}…"
for _ in $(seq 1 30); do
  read -r latest ready < <(az containerapp show -g "$RG" -n "$APP" \
    --query '[properties.latestRevisionName, properties.latestReadyRevisionName]' -o tsv --only-show-errors | paste -sd' ' -) || true
  # Empty means the question to Azure failed: ask again.
  if [[ -n $latest && $latest == "$ready" ]] && page=$(curl -fsS --max-time 20 "$SITE_URL/"); then
    if ! grep -q "name=\"joeyy-site\" content=\"$SITE\"" <<<"$page"; then
      echo "$SITE_URL is not serving the $SITE website." >&2
      exit 1
    fi
    echo "Live: $SITE_URL ($SITE, $IMAGE_TAG)"
    exit 0
  fi
  sleep 10
done
echo "Deployed, but $SITE_URL isn't answering with the new version yet. Check: az containerapp logs show -g $RG -n $APP --container web" >&2
exit 1
