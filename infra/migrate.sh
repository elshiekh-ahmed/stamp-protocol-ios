#!/usr/bin/env bash
# Applies new files in services/api/db/migrations to one environment's database with the api's own migrator
# (`dotnet run --project services/api-dotnet/Joeyy.Api -- migrate`): in file name order, each in its own transaction,
# as joeyyadmin, skipping versions already in schema_migrations. infra/deploy.sh runs it before switching to a new
# version, and Actions → Migrate database runs it on its own.
#
#   infra/migrate.sh                   dev
#   ENV_NAME=prod infra/migrate.sh     prod
#   infra/migrate.sh --check           only list what would run; exit code 3 if anything is pending
#
# Needs the .NET 10 SDK and an Azure sign-in (az login, or azure/login in GitHub) whose database login is in the
# joeyyadmin role. PGUSER is that login's name: the deploy identity's in GitHub (joeyy-github-deployer,
# joeyy-prod-github-deployer), your Entra user name by hand.
# OPEN_FIREWALL=1 lets this machine reach the server for the length of the run (prod only accepts Azure services).
#
# Migrations must keep the running version working (add first, remove in a later release): it keeps serving while
# they run, and keeps running if the deploy after them fails.
set -euo pipefail
cd "$(dirname "$0")/.."

ENV_NAME=${ENV_NAME:-dev}
case $ENV_NAME in
  dev)  RG=${RG:-joeyy-dev-rg};  SERVER=joeyy-dev-pg ;;
  prod) RG=${RG:-joeyy-prod-rg}; SERVER=joeyy-prod-pg ;;
  *) echo "ENV_NAME must be dev or prod." >&2; exit 1 ;;
esac
case ${1:-} in
  ''|--check) ;;
  *) echo "Usage: infra/migrate.sh [--check]" >&2; exit 1 ;;
esac
: "${PGUSER:?Set PGUSER to the database login that runs migrations (a member of joeyyadmin), for example your Entra user name.}"
export PGUSER PGHOST=${PGHOST:-$SERVER.postgres.database.azure.com} PGDATABASE=${PGDATABASE:-joeyyRewards}
export MIGRATION_ROLE=joeyyadmin AZURE_TOKEN_CREDENTIALS=dev

if [[ ${OPEN_FIREWALL:-} == 1 ]]; then
  RULE=migrate-${GITHUB_RUN_ID:-$(date +%s)}-$$
  IP=$(curl -fsS https://api.ipify.org)
  az postgres flexible-server firewall-rule create -g "$RG" -n "$SERVER" -r "$RULE" \
    --start-ip-address "$IP" --end-ip-address "$IP" --only-show-errors -o none
  trap 'az postgres flexible-server firewall-rule delete -g "$RG" -n "$SERVER" -r "$RULE" --yes --only-show-errors -o none || true' EXIT
  # A cancelled run still closes the server again.
  trap 'exit 130' INT
  trap 'exit 143' TERM
fi

echo "Migrating $PGHOST as $PGUSER${1:+ ($1)}…"
dotnet run --project services/api-dotnet/Joeyy.Api -c Release -- migrate ${1:+"$1"}
