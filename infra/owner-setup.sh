#!/usr/bin/env bash
# ONE-TIME Azure setup for hosting one JOEYY environment. Must be run by an Owner of its resource group.
#   az login --tenant 939f4731-d4d0-4cc5-b75e-decd2df66d0a
#   infra/owner-setup.sh                      dev  (joeyy-dev-rg)
#   ENV_NAME=prod infra/owner-setup.sh        prod (joeyy-prod-rg; a subscription Owner creates the group first)
# Safe to re-run. Creates: Key Vault, Container Apps environment, log workspace, the backend's managed identity,
# and a GitHub Actions deploy identity (OIDC, no stored password). Dev also creates the shared container registry.
# Prod also creates its own PostgreSQL server, image storage, email sender and a monthly budget alert.
# Dev also adds the backend identity to joeyy-devs so it can use the database and image storage like a team
# member does. Prod's identity gets its own database login instead (printed at the end).
#
# Prod settings (environment variables): BUDGET_EMAILS (comma-separated, for cost alerts) and EMAIL_DOMAIN
# (e.g. thejoeyy.site; empty uses an Azure-managed sender limited to about 10 emails an hour).
set -euo pipefail
cd "$(dirname "$0")"

ENV_NAME=${ENV_NAME:-dev}
case $ENV_NAME in
  dev) RG=${RG:-joeyy-dev-rg} ;;
  prod) RG=${RG:-joeyy-prod-rg} ;;
  *) echo "ENV_NAME must be dev or prod." >&2; exit 1 ;;
esac
# The Entra group that administers this environment. Prod has its own small group: joeyy-devs also contains dev's
# running app (so it can reach the dev database), and that must never get rights on prod.
if [[ $ENV_NAME == prod ]]; then
  TEAM_GROUP=${TEAM_GROUP:-joeyy-prod-admins}
  [[ $TEAM_GROUP != joeyy-devs ]] ||
    { echo "Prod can't be administered by joeyy-devs: dev's app is a member of it. Use joeyy-prod-admins." >&2; exit 1; }
else
  TEAM_GROUP=${TEAM_GROUP:-joeyy-devs}
fi
REPO=${GITHUB_REPOSITORY:-elshiekh-ahmed/stamp-protocol-ios}
# A working Python (on Windows, "python3" can be the Microsoft Store placeholder).
for PY in python3 python py; do "$PY" -c '' 2>/dev/null && break; PY=; done
[[ -n $PY ]] || { echo "Install Python 3 first." >&2; exit 1; }

echo "Registering Azure services (first time can take a few minutes)…"
namespaces=(Microsoft.App Microsoft.ContainerRegistry Microsoft.KeyVault Microsoft.OperationalInsights Microsoft.ManagedIdentity)
[[ $ENV_NAME == prod ]] && namespaces+=(Microsoft.DBforPostgreSQL Microsoft.Storage Microsoft.Communication Microsoft.Consumption)
for ns in "${namespaces[@]}"; do
  if [[ $(az provider show -n "$ns" --query registrationState -o tsv) != Registered ]]; then
    az provider register --namespace "$ns" --wait --only-show-errors ||
      { echo "Could not register $ns. A subscription Owner must run: az provider register --namespace $ns" >&2; exit 1; }
  fi
done

az group show -n "$RG" -o none 2>/dev/null ||
  { echo "Resource group $RG doesn't exist. A subscription Owner creates it: az group create -n $RG -l westus" >&2; exit 1; }

principal_type=Group
if ! group_id=$(az ad group show --group "$TEAM_GROUP" --query id -o tsv 2>/dev/null) || [[ -z $group_id ]]; then
  [[ $ENV_NAME == prod ]] || { echo "Entra group $TEAM_GROUP not found." >&2; exit 1; }
  echo "Creating the Entra group $TEAM_GROUP, with you as its first member…"
  if group_id=$(az ad group create --display-name "$TEAM_GROUP" --mail-nickname "$TEAM_GROUP" \
      --description "Admins of the JOEYY production environment (joeyy-prod-rg)" --query id -o tsv 2>/dev/null); then
    az ad group member add --group "$group_id" --member-id "$(az ad signed-in-user show --query id -o tsv)" --only-show-errors
  else
    # Guests usually can't create groups. Then you alone administer prod; a group can replace you later
    # (a directory admin creates joeyy-prod-admins, then run this again).
    echo "Could not create $TEAM_GROUP (guests usually can't). Making you prod's admin instead."
    group_id=$(az ad signed-in-user show --query id -o tsv)
    TEAM_GROUP=$(az ad signed-in-user show --query userPrincipalName -o tsv)
    principal_type=User
    [[ -n $group_id && -n $TEAM_GROUP ]] || { echo "Could not read your own account." >&2; exit 1; }
  fi
fi
# Prod's group must never contain an app identity (only people), so nothing running can administer prod.
if [[ $ENV_NAME == prod && $principal_type == Group ]] &&
   [[ -n $(az ad group member list --group "$group_id" --query "[?\"@odata.type\" != '#microsoft.graph.user'].id" -o tsv) ]]; then
  echo "$TEAM_GROUP contains something other than people (an app identity?). Remove it, then run this again." >&2
  exit 1
fi
# GitHub's OIDC token subject for this repo (new repos use immutable owner/repo IDs).
subject_prefix=$(curl -fsS "https://api.github.com/repos/$REPO/actions/oidc/customization/sub" |
  "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(d.get("sub_claim_prefix") or "")')
[[ -n $subject_prefix ]] || subject_prefix="repo:$REPO"

params=(envName="$ENV_NAME" teamGroupObjectId="$group_id" teamGroupName="$TEAM_GROUP" teamPrincipalType="$principal_type" githubSubjectPrefix="$subject_prefix")
if [[ $ENV_NAME == prod ]]; then
  registry=$(az deployment group show -g joeyy-dev-rg -n joeyy-foundation --query properties.outputs.registryName.value -o tsv)
  emails=$("$PY" -c 'import json,os; print(json.dumps([e.strip() for e in os.environ.get("BUDGET_EMAILS","").split(",") if e.strip()]))')
  params+=(sharedRegistryName="$registry" emailDomain="${EMAIL_DOMAIN:-}" budgetEmails="$emails")
fi

echo "Creating shared resources in ${RG}…"
az deployment group create -g "$RG" -n joeyy-foundation -f foundation.bicep -p "${params[@]}" --only-show-errors -o none
out() { az deployment group show -g "$RG" -n joeyy-foundation --query "properties.outputs.$1.value" -o tsv; }

principal=$(out apiIdentityPrincipalId)
if [[ $ENV_NAME == dev ]] &&
   [[ $(az ad group member check --group "$group_id" --member-id "$principal" --query value -o tsv) != true ]]; then
  az ad group member add --group "$group_id" --member-id "$principal" ||
    echo "Could not add the app identity to $TEAM_GROUP (needs Entra group owner). Use the database-login step in infra/README.md instead." >&2
fi

if [[ $ENV_NAME == dev ]]; then
  cat <<EOF

Done. Shared setup is ready.
  Registry:        $(out registryServer)
  Key Vault:       $(out keyVaultName)
  Environment:     $(out environmentName)

Add these to GitHub → $REPO → Settings → Secrets and variables → Actions → Variables:
  AZURE_CLIENT_ID        $(out deployerClientId)
  AZURE_TENANT_ID        $(az account show --query tenantId -o tsv)
  AZURE_SUBSCRIPTION_ID  $(az account show --query id -o tsv)

Wait ~10 minutes for Azure to apply the new access rights, then a $TEAM_GROUP member can run
infra/deploy.sh --upload-secrets (see infra/README.md).
EOF
else
  cat <<EOF

Done. Prod setup is ready.
  Key Vault:       $(out keyVaultName)
  Environment:     $(out environmentName)
  Database:        $(out databaseHost) (database joeyyRewards)
  Image storage:   $(out imageStorageAccountName)
  Email endpoint:  $(out emailEndpoint)
  Email sender:    $(out emailFrom)

1. Set up the database's roles once. As a member of $TEAM_GROUP (the database's Entra admin), connect to the
   postgres database on $(out databaseHost) and run:
     SELECT * FROM pgaadauth_create_principal_with_oid('$(out apiIdentityName)', '$principal', 'service', false, false);
     CREATE ROLE joeyyadmin NOLOGIN;
     GRANT joeyyadmin TO "$TEAM_GROUP";
   Then connect to the joeyyRewards database and run:
     GRANT USAGE, CREATE ON SCHEMA public TO joeyyadmin;
     GRANT USAGE ON SCHEMA public TO "$(out apiIdentityName)";
     ALTER DEFAULT PRIVILEGES FOR ROLE joeyyadmin IN SCHEMA public
       GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$(out apiIdentityName)";
     ALTER DEFAULT PRIVILEGES FOR ROLE joeyyadmin IN SCHEMA public
       GRANT USAGE, SELECT ON SEQUENCES TO "$(out apiIdentityName)";
   Migrations run as joeyyadmin (MIGRATION_ROLE=joeyyadmin), so every table they create, now or later, is
   readable and writable by the app but only changeable in shape by the team.

2. In GitHub → $REPO → Settings → Environments → production (required reviewers on), add these variables:
  PROD_AZURE_CLIENT_ID      $(out deployerClientId)
  PROD_ACS_EMAIL_ENDPOINT   $(out emailEndpoint)
  PROD_EMAIL_FROM           $(out emailFrom)
  PROD_PASS_TYPE_ID         the prod Wallet pass type ID
   Let the deploy identity run migrations too (in the postgres database, as in step 1):
     SELECT * FROM pgaadauth_create_principal_with_oid('joeyy-prod-github-deployer', '$(out deployerPrincipalId)', 'service', false, false);
     GRANT joeyyadmin TO "joeyy-prod-github-deployer";
   Then set the repository variable PROD_DEPLOY_ENABLED to true.

3. Upload prod's own secrets: ENV_NAME=prod infra/deploy.sh --upload-secrets (see infra/README.md).
EOF
fi
