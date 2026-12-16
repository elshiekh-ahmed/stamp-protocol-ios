#!/usr/bin/env bash
# Loads prod's own secrets into its Key Vault, from Azure Cloud Shell. Nothing secret is printed.
#
#   infra/prod-secrets.sh "<path to the Wallet zip or folder>"
#
# The zip (or folder) must hold the prod Wallet certificate (a .pem with "Pass Type ID") and its private key (.key).
# The script:
#   - checks the certificate is the prod pass type on team S23DT2V34P, isn't expiring, and matches the key;
#   - downloads Apple's WWDR G4 intermediate certificate;
#   - creates the chip master key and the sign-in signing key, ONLY if prod doesn't have them yet. They are never
#     replaced: chips are programmed from the master key, and a new signing key signs everyone out.
# Secrets: signer-cert, signer-key, wwdr-cert, sdm-master-key, auth-signing-key.
set -euo pipefail
cd "$(dirname "$0")/.."

SOURCE=${1:?Usage: infra/prod-secrets.sh "<Wallet zip or folder>"}
RG=${RG:-joeyy-prod-rg}
PASS_TYPE=${PASS_TYPE_ID:-pass.com.joeyy.customer}
TEAM=S23DT2V34P
VAULT=$(az deployment group show -g "$RG" -n joeyy-foundation --query properties.outputs.keyVaultName.value -o tsv)
[[ -n $VAULT ]] || { echo "Prod's Key Vault not found. Run ENV_NAME=prod infra/owner-setup.sh first." >&2; exit 1; }

work=$(mktemp -d); chmod 700 "$work"; trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
if [[ -d $SOURCE ]]; then cp -r "$SOURCE"/. "$work/in"; else mkdir "$work/in"; unzip -q "$SOURCE" -d "$work/in"; fi
cert=$(grep -rl "BEGIN CERTIFICATE" "$work/in" --include='*.pem' | head -1 || true)
key=$(grep -rlE "BEGIN (RSA )?PRIVATE KEY" "$work/in" | head -1 || true)
[[ -n $cert && -n $key ]] || { echo "Found no .pem certificate and unencrypted private key in $SOURCE." >&2; exit 1; }

subject=$(openssl x509 -in "$cert" -noout -subject)
grep -q "UID *= *$PASS_TYPE" <<<"$subject" || { echo "The certificate is not for $PASS_TYPE: $subject" >&2; exit 1; }
grep -q "OU *= *$TEAM" <<<"$subject" || { echo "The certificate is not from team $TEAM: $subject" >&2; exit 1; }
openssl x509 -in "$cert" -noout -checkend $((30*86400)) >/dev/null ||
  { echo "The certificate expires within 30 days. Make a new one." >&2; exit 1; }
[[ $(openssl x509 -in "$cert" -noout -pubkey | openssl sha256) == $(openssl pkey -in "$key" -pubout | openssl sha256) ]] ||
  { echo "The private key doesn't belong to the certificate." >&2; exit 1; }
echo "Wallet certificate OK: $PASS_TYPE, team $TEAM, $(openssl x509 -in "$cert" -noout -enddate)."

curl -fsS https://www.apple.com/certificateauthority/AppleWWDRCAG4.cer -o "$work/wwdr.cer"
openssl x509 -inform DER -in "$work/wwdr.cer" -out "$work/wwdr.pem"
grep -q "Worldwide Developer Relations" <(openssl x509 -in "$work/wwdr.pem" -noout -subject) ||
  { echo "Downloaded WWDR certificate looks wrong." >&2; exit 1; }

upload() { az keyvault secret set --vault-name "$VAULT" -n "$1" --file "$2" --only-show-errors -o none; echo "  uploaded $1"; }
exists() { az keyvault secret show --vault-name "$VAULT" -n "$1" --query id -o tsv >/dev/null 2>&1; }

echo "Uploading to Key Vault $VAULT…"
upload signer-cert "$cert"
upload signer-key "$key"
upload wwdr-cert "$work/wwdr.pem"

if exists sdm-master-key; then
  echo "  kept the existing sdm-master-key (chips are programmed from it)"
else
  openssl rand -hex 16 | tr -d '\n' | tr a-f A-F >"$work/master"
  upload sdm-master-key "$work/master"
fi

if exists auth-signing-key; then
  echo "  kept the existing auth-signing-key (a new one would sign everyone out)"
else
  node -e '
    const c = require("crypto");
    const { privateKey } = c.generateKeyPairSync("rsa", { modulusLength: 2048 });
    const jwk = { ...privateKey.export({ format: "jwk" }), kid: c.randomUUID(), alg: "RS256", use: "sig" };
    require("fs").writeFileSync(process.argv[1], JSON.stringify(jwk), { mode: 0o600 });
  ' "$work/jwk"
  upload auth-signing-key "$work/jwk"
fi
echo "Done. Delete the Wallet zip from Cloud Shell and anywhere else it was saved: Key Vault now holds the only copy prod needs."
