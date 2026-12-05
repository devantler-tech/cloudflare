#!/usr/bin/env bash
# The protected trial job supplies a dedicated bucket-only parent credential.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=scripts/r2-backend-common.sh
source "$root/scripts/r2-backend-common.sh"

stop() {
  printf 'WITNESS_DISCOVERY_OBJECTS=UNVERIFIED stage=%s\n' "$1" >&2
  exit 1
}

mode=${1:-}
account=${CLOUDFLARE_WITNESS_ACCOUNT_ID:-}
parent=${CLOUDFLARE_WITNESS_ACCESS_KEY_ID:-}
stamp=${WITNESS_RUN_STAMP:-}
readonly bucket=world-at-ruin-witness-discovery
readonly discovery_key=.well-known/openid-configuration jwks_key=keys
[[ $account =~ ^[a-f0-9]{32}$ && $parent =~ ^[a-f0-9]{32}$ && $stamp =~ ^[1-9][0-9]{0,18}\.[1-9][0-9]{0,4}$ ]] || stop input
case $mode in
  upload) [[ $# == 3 ]] || stop input; actions='["PutObject"]' ;;
  cleanup) [[ $# == 1 ]] || stop input; actions='["HeadObject","DeleteObject"]' ;;
  *) stop input ;;
esac

parent_secret=${CLOUDFLARE_WITNESS_DISCOVERY_TOKEN:-}
unset CLOUDFLARE_WITNESS_DISCOVERY_TOKEN
[[ ${#parent_secret} -ge 20 && ${#parent_secret} -le 512 && $parent_secret =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop parent

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
if [[ $mode == upload ]]; then
  bash "$root/scripts/validate-witness-discovery-artifact.sh" "$2" "$3" > "$scratch/validated.json" || stop artifact
  jq -c .discovery "$scratch/validated.json" > "$scratch/discovery.json"
  jq -c .jwks "$scratch/validated.json" > "$scratch/jwks.json"
fi

jq -n --arg parent "$parent" --arg bucket "$bucket" --arg discovery "$discovery_key" --arg jwks "$jwks_key" \
  --argjson actions "$actions" '{parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:900,actions:$actions,objects:[$discovery,$jwks]}' \
  > "$scratch/grant.json"
curl_limits=(--proto '=https' --noproxy '*' --max-redirs 0 --connect-timeout 8 --max-time 25 --max-filesize 32768 --silent)
result=$(printf 'header = "Authorization: Bearer %s"\n' "$parent_secret" |
  curl --disable --config - "${curl_limits[@]}" --request POST \
    --header 'Content-Type: application/json' --data-binary "@$scratch/grant.json" \
    --output "$scratch/session.json" --write-out '%{http_code}' \
    --url "https://api.cloudflare.com/client/v4/accounts/$account/r2/temp-access-credentials" 2>/dev/null) || stop session
unset parent_secret
[[ $result == 200 ]] || stop session
backend_session "$scratch/session.json" || stop session

access=$(jq -er .result.accessKeyId "$scratch/session.json")
secret=$(jq -er .result.secretAccessKey "$scratch/session.json")
session_token=$(jq -er .result.sessionToken "$scratch/session.json")
s3() {
  local method=$1 key=$2
  shift 2
  local operation=(--request "$method")
  if [[ $method == HEAD ]]; then
    operation=(--head --dump-header "$scratch/headers")
  fi
  printf 'user = "%s:%s"\nheader = "x-amz-security-token: %s"\n' "$access" "$secret" "$session_token" |
    curl --disable --config - "${curl_limits[@]}" --aws-sigv4 'aws:amz:auto:s3' "${operation[@]}" \
      --output "$scratch/response" --write-out '%{http_code}' \
      --url "https://$account.r2.cloudflarestorage.com/$bucket/$key" "$@" 2>/dev/null
}

upload() {
  [[ $(s3 PUT "$1" --header 'Content-Type: application/json' --header 'Cache-Control: no-store, max-age=0' \
    --header 'If-None-Match: *' --header "x-amz-meta-witness-run: $stamp" --data-binary "@$2") == 200 ]]
}

cleanup() {
  local key=$1 status owner
  rm -f -- "$scratch/headers"
  status=$(s3 HEAD "$key") || return 1
  [[ $status == 404 ]] && return 0
  [[ $status == 200 ]] || return 1
  owner=$(awk 'tolower($1)=="x-amz-meta-witness-run:" { sub(/\r$/, "", $2); print $2 }' "$scratch/headers") || return 1
  [[ $owner == "$stamp" ]] || return 1
  [[ $(s3 DELETE "$key") == 204 ]]
}

if [[ $mode == upload ]]; then
  upload "$discovery_key" "$scratch/discovery.json" || stop discovery-upload
  upload "$jwks_key" "$scratch/jwks.json" || stop keys-upload
else
  cleanup_ok=true
  cleanup "$discovery_key" || cleanup_ok=false
  cleanup "$jwks_key" || cleanup_ok=false
  [[ $cleanup_ok == true ]] || stop cleanup
fi
printf 'WITNESS_DISCOVERY_OBJECTS=%s\n' "$mode"
