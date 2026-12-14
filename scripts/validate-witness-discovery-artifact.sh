#!/usr/bin/env bash
# Admit only the discovery export produced by the isolated witness fixture.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=scripts/state-recovery-common.shlib
source "$root/scripts/state-recovery-common.shlib"

refuse() {
  printf '%s\n' 'Witness discovery export is invalid' >&2
  exit 1
}

issuer=${1:-}
file=${2:-}
[[ $# == 2 && $issuer =~ ^https://pub-[0-9a-f]{32}\.r2\.dev$ ]] || refuse
[[ -f $file && -s $file && ! -L $file && $(wc -c <"$file") -le 32768 ]] || refuse
state_unique_json "$file" || refuse

canonical=$(jq -ce --arg issuer "$issuer" '
  def base64url: type=="string" and test("\\A[A-Za-z0-9_-]+\\z");
  def valid_coordinates($size): all(.x,.y; base64url and length==$size);
  def valid_key:
    (.kid | type=="string" and test("\\A[A-Za-z0-9._-]{1,128}\\z"))
    and (if .kty=="EC" then
      keys==["crv","kid","kty","x","y"]
      and ((.crv=="P-256" and valid_coordinates(43)) or (.crv=="P-384" and valid_coordinates(64)))
    elif .kty=="RSA" then
      keys==["e","kid","kty","n"]
      and .e=="AQAB" and (.n | base64url and length>=342 and length<=1366)
    else false end);
  select(
    keys==["discovery","jwks"]
    and .discovery=={
      issuer:$issuer, jwks_uri:($issuer+"/keys"), authorization_endpoint:"",
      response_types_supported:["id_token"], subject_types_supported:["public"],
      id_token_signing_alg_values_supported:["RS256","ES256","ES384"]}
    and (.jwks|keys)==["keys"]
    and (.jwks.keys|type=="array" and length>0 and length<=100 and all(.[]; valid_key)
      and (map(.kid)|unique|length)==length)
  )' "$file" 2>/dev/null) || refuse
printf '%s\n' "$canonical" |
  GOWORK=off GOTOOLCHAIN=local GOPROXY=off go run "$root/scripts/witness-keys/check-witness-public-keys.go" || refuse
printf '%s\n' "$canonical"
