#!/usr/bin/env bash
# One-time setup of the prod database's logins and roles, after ENV_NAME=prod infra/owner-setup.sh.
# Run by the database's Entra admin (whoever owner-setup.sh made admin), from Azure Cloud Shell or any machine the
# database accepts. Safe to re-run: each step checks before it creates.
#
#   infra/prod-database-setup.sh
#
# It creates:
#   - joeyyadmin: a role (no login) that owns every table. Migrations run as it (MIGRATION_ROLE=joeyyadmin).
#   - joeyy-prod-api-identity: the running app's login. It can read and write rows, never change tables.
#   - joeyy-prod-github-deployer: GitHub's login, in joeyyadmin, so the approved migration workflow can run.
#   - you, in joeyyadmin.
set -euo pipefail

RG=${RG:-joeyy-prod-rg}
DB=joeyyRewards
out() { az deployment group show -g "$RG" -n joeyy-foundation --query "properties.outputs.$1.value" -o tsv; }
HOST=$(out databaseHost)
APP=$(out apiIdentityName)
APP_ID=$(out apiIdentityPrincipalId)
DEPLOYER=joeyy-prod-github-deployer
DEPLOYER_ID=$(out deployerPrincipalId)
ME=$(az ad signed-in-user show --query userPrincipalName -o tsv)
[[ -n $HOST && -n $APP_ID && -n $DEPLOYER_ID && -n $ME ]] || { echo "Could not read the prod setup. Run ENV_NAME=prod infra/owner-setup.sh first." >&2; exit 1; }

export PGHOST=$HOST PGUSER=$ME PGSSLMODE=require
PGPASSWORD=$(az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv)
export PGPASSWORD
echo "Connecting to $HOST as $ME…"

psql -v ON_ERROR_STOP=1 -q -d postgres <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$APP') THEN
    PERFORM pgaadauth_create_principal_with_oid('$APP', '$APP_ID', 'service', false, false);
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$DEPLOYER') THEN
    PERFORM pgaadauth_create_principal_with_oid('$DEPLOYER', '$DEPLOYER_ID', 'service', false, false);
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'joeyyadmin') THEN
    CREATE ROLE joeyyadmin NOLOGIN;
  END IF;
END
\$\$;
GRANT joeyyadmin TO "$ME";
GRANT joeyyadmin TO "$DEPLOYER";
SQL
echo "Logins ready: $APP (the app), $DEPLOYER (GitHub migrations), joeyyadmin (owns the tables)."

psql -v ON_ERROR_STOP=1 -q -d "$DB" <<SQL
GRANT USAGE, CREATE ON SCHEMA public TO joeyyadmin;
GRANT USAGE ON SCHEMA public TO "$APP";
ALTER DEFAULT PRIVILEGES FOR ROLE joeyyadmin IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$APP";
ALTER DEFAULT PRIVILEGES FOR ROLE joeyyadmin IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO "$APP";
SQL
echo "Done. $DB: tables made by migrations (as joeyyadmin) are readable and writable by $APP."
