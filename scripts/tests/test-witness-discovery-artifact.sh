#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
issuer=https://pub-0123456789abcdef0123456789abcdef.r2.dev

jq -cn --arg issuer "$issuer" --slurpfile keys "$root/scripts/tests/fixtures/witness-public-keys.json" '
  {discovery:{issuer:$issuer,jwks_uri:($issuer+"/keys"),authorization_endpoint:"",
    response_types_supported:["id_token"],subject_types_supported:["public"],
    id_token_signing_alg_values_supported:["RS256","ES256","ES384"]},
   jwks:{keys:$keys[0]}}' > "$scratch/valid.json"

validate() {
  bash "$root/scripts/validate-witness-discovery-artifact.sh" "$issuer" "$1" > "$scratch/out" 2> "$scratch/error"
}

reject() {
  if validate "$scratch/invalid.json"; then
    printf 'Unexpected acceptance of %s\n' "$1" >&2
    exit 1
  fi
  [[ ! -s $scratch/out ]]
}

validate "$scratch/valid.json"
cmp -s "$scratch/valid.json" "$scratch/out"
for change in '.discovery.jwks_uri="https://elsewhere.invalid/keys"' \
  '.discovery.extra="fixture"' '.discovery.authorization_endpoint="/authorize"' \
  '.jwks.keys[0].d="fixture"' '.jwks.keys[0].k="fixture"' \
  '.jwks.keys[0].x="short"' '.jwks.keys[0].crv="P-128"' \
  '.jwks.keys[0].x=(.jwks.keys[0].x[0:-1]+"Z")' \
  '.jwks.keys[0] |= (.x=("A"*43) | .y=("A"*43))' \
  '.jwks.keys[2].n=("A"*342)' \
  '.jwks.keys[2].p="fixture"' '.jwks.keys[2].n="not_base64url!"' \
  '.jwks.keys[1].kid=.jwks.keys[0].kid' '.jwks.keys=[]' '.extra="fixture"'; do
  jq -c "$change" "$scratch/valid.json" > "$scratch/invalid.json"
  reject "$change"
done
cp "$scratch/valid.json" "$scratch/invalid.json"
cat "$scratch/valid.json" >> "$scratch/invalid.json"
reject "multiple JSON documents"
sed 's/"kid":"one"/"kid":"one","kid":"other"/' "$scratch/valid.json" > "$scratch/invalid.json"
reject "duplicate JSON member"
printf '%s\n' 'PASS: bind public discovery and allow only unique public verification keys'
