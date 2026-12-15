#!/usr/bin/env bash
# Applies new files in services/api/db/migrations to the prod database, the way the api's migrator does
# (`dotnet Joeyy.Api.dll migrate` with MIGRATION_ROLE=joeyyadmin): in file name order, each in its own transaction, as
# joeyyadmin, skipping versions already in schema_migrations. For when the approved "Migrate database" workflow
# can't be used (for example before the GitHub production environment exists). Needs only az and psql, so it runs
# in Azure Cloud Shell. Run by a member of joeyyadmin (see infra/prod-database-setup.sh).
#
#   infra/prod-migrate.sh            show what would run
#   infra/prod-migrate.sh --apply    run it
set -euo pipefail
cd "$(dirname "$0")/.."

RG=${RG:-joeyy-prod-rg}
HOST=$(az deployment group show -g "$RG" -n joeyy-foundation --query properties.outputs.databaseHost.value -o tsv)
export PGHOST=$HOST PGDATABASE=joeyyRewards PGSSLMODE=require
PGUSER=$(az ad signed-in-user show --query userPrincipalName -o tsv)
PGPASSWORD=$(az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv)
export PGUSER PGPASSWORD

applied=$(psql -XAtq -c "SELECT version FROM schema_migrations" 2>/dev/null || true)
pending=()
for file in $(LC_ALL=C ls services/api/db/migrations/*.sql); do
  version=$(basename "$file" .sql)
  grep -qxF "$version" <<<"$applied" || pending+=("$file")
done

if [[ ${#pending[@]} -eq 0 ]]; then echo "$HOST: database is up to date."; exit 0; fi
echo "$HOST: ${#pending[@]} migration(s) to apply:"; printf '  %s\n' "${pending[@]##*/}"
[[ ${1:-} == --apply ]] || { echo "Run again with --apply to apply them."; exit 0; }

for file in "${pending[@]}"; do
  version=$(basename "$file" .sql)
  { echo 'SET LOCAL ROLE joeyyadmin;'; cat "$file"
    echo "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM schema_migrations WHERE version = '$version') THEN"
    echo "  RAISE EXCEPTION '$version must insert itself into schema_migrations'; END IF; END \$\$;"
  } | psql -Xq -1 -v ON_ERROR_STOP=1 >/dev/null ||
    { echo "Migration $version failed and was rolled back. Nothing after it ran." >&2; exit 1; }
  echo "applied $version"
done
echo "Done."
