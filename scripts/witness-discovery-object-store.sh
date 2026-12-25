#!/usr/bin/env bash
# Every request uses a new 15-minute session, minted from the repository's API
# token the way the Stage recovery issuer does it, and limited to the witness
# bucket. Sessions that write or read objects reach only the two trial files.
set +x
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=scripts/portal-rehearsal-session-common.shlib
source "$root/scripts/portal-rehearsal-session-common.shlib"

stop() {
  printf 'WITNESS_DISCOVERY_OBJECTS=UNVERIFIED stage=%s\n' "$1" >&2
  exit 1
}

mode=${1:-}
stamp=${WITNESS_RUN_STAMP:-}
readonly bucket=world-at-ruin-witness-discovery
readonly discovery_key=.well-known/openid-configuration jwks_key=keys
[[ $stamp =~ ^[1-9][0-9]{0,18}\.[1-9][0-9]{0,4}$ ]] || stop input
case $mode in
  upload)
    [[ $# == 3 ]] || stop input
    permission=object-read-write
    ;;
  cleanup)
    [[ $# == 1 ]] || stop input
    permission=object-read-write
    ;;
  verify-staged)
    [[ $# == 3 ]] || stop input
    permission=object-read-only
    ;;
  census | census-staged)
    [[ $# == 1 ]] || stop input
    permission=object-read-only
    ;;
  *) stop input ;;
esac

token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN
[[ ${#token} -ge 20 && ${#token} -le 512 && $token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop parent

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' INT TERM
if [[ $mode == upload || $mode == verify-staged ]]; then
  bash "$root/scripts/validate-witness-discovery-artifact.sh" "$2" "$3" >"$scratch/validated.json" || stop artifact
  jq -c .discovery "$scratch/validated.json" >"$scratch/discovery.json"
  jq -c .jwks "$scratch/validated.json" >"$scratch/jwks.json"
elif [[ $mode == census || $mode == census-staged ]]; then
  GOWORK=off GOFLAGS='' GOTOOLCHAIN=local go build -trimpath \
    -o "$scratch/check-listing" "$root/scripts/check-native-workspace-list.go" >/dev/null 2>&1 || stop census-build
fi

# The parent credential is the API token itself: its token ID is its R2 access key.
account=$(rehearsal_provider_account "$token" "$scratch") || stop account
account_api="$rehearsal_provider_api/accounts/$account"
rehearsal_provider_request "$token" GET "$account_api/tokens/verify" "$scratch/parent.json" || stop parent
parent=$(jq -er '.result | select(.status == "active") | .id | select(test("^[a-f0-9]{32}$"))' \
  "$scratch/parent.json") || stop parent
# The API takes a permission; per-operation "actions" work only for sessions signed locally.
jq -n --arg parent "$parent" --arg bucket "$bucket" --arg discovery "$discovery_key" --arg jwks "$jwks_key" \
  --arg mode "$mode" --arg permission "$permission" '
    {parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:900,permission:$permission}
    | if ($mode == "census" or $mode == "census-staged") then . else .+{objects:[$discovery,$jwks]} end' \
  >"$scratch/grant.json"
rehearsal_provider_request "$token" POST "$account_api/r2/temp-access-credentials" \
  "$scratch/session.json" "$scratch/grant.json" || stop session
unset token
curl_limits=(--proto '=https' --noproxy '*' --max-redirs 0 --connect-timeout 8 --max-time 25 --max-filesize 32768 --silent)
backend_session "$scratch/session.json" || stop session

access=$(jq -er .result.accessKeyId "$scratch/session.json")
secret=$(jq -er .result.secretAccessKey "$scratch/session.json")
session_token=$(jq -er .result.sessionToken "$scratch/session.json")
s3() {
  local method=$1 key=$2 url="https://$account.r2.cloudflarestorage.com/$bucket"
  shift 2
  if [[ -n $key ]]; then url="$url/$key"; fi
  local operation=(--request "$method")
  if [[ $method == HEAD ]]; then
    operation=(--head --dump-header "$scratch/headers")
  elif [[ $method == GET ]]; then
    operation=(--get --dump-header "$scratch/headers")
  fi
  printf 'user = "%s:%s"\nheader = "x-amz-security-token: %s"\n' "$access" "$secret" "$session_token" |
    curl --disable --config - "${curl_limits[@]}" --aws-sigv4 'aws:amz:auto:s3' "${operation[@]}" \
      --output "$scratch/response" --write-out '%{http_code}' \
      --url "$url" "$@" 2>/dev/null
}

upload() {
  [[ $(s3 PUT "$1" --header 'Content-Type: application/json' --header 'Cache-Control: no-store, max-age=0' \
    --header 'If-None-Match: *' --header "x-amz-meta-witness-run: $stamp" --data-binary "@$2") == 200 ]]
}

object_header() {
  awk -v name="$1" 'tolower($1)==name {
    sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); print
  }' "$scratch/headers"
}

verify_staged() {
  local key=$1 expected=$2 status
  rm -f -- "$scratch/headers" "$scratch/response"
  status=$(s3 GET "$key") || return 1
  [[ $status == 200 && $(object_header x-amz-meta-witness-run:) == "$stamp" &&
  $(object_header content-type:) == application/json && $(object_header cache-control:) == 'no-store, max-age=0' ]] &&
    cmp -s -- "$expected" "$scratch/response"
}

cleanup() {
  local key=$1 status
  rm -f -- "$scratch/headers"
  status=$(s3 HEAD "$key") || return 1
  [[ $status == 404 ]] && return 0
  [[ $status == 200 ]] || return 1
  [[ $(object_header x-amz-meta-witness-run:) == "$stamp" ]] || return 1
  [[ $(s3 DELETE "$key") == 204 ]]
}

case $mode in
  upload)
    upload "$discovery_key" "$scratch/discovery.json" || stop discovery-upload
    upload "$jwks_key" "$scratch/jwks.json" || stop keys-upload
    ;;
  verify-staged)
    verify_staged "$discovery_key" "$scratch/discovery.json" || stop staged-discovery
    verify_staged "$jwks_key" "$scratch/jwks.json" || stop staged-keys
    ;;
  cleanup)
    cleanup_ok=true
    cleanup "$discovery_key" || cleanup_ok=false
    cleanup "$jwks_key" || cleanup_ok=false
    [[ $cleanup_ok == true ]] || stop cleanup
    ;;
  census | census-staged)
    max_keys=1
    census_args=("$bucket" '')
    if [[ $mode == census-staged ]]; then
      max_keys=3
      census_args+=(--witness-staged)
    fi
    result=$(s3 GET '' --data-urlencode list-type=2 --data-urlencode prefix= --data-urlencode "max-keys=$max_keys") || stop census-request
    [[ $result == 200 ]] || stop census-request
    "$scratch/check-listing" "${census_args[@]}" <"$scratch/response" >/dev/null 2>&1 || stop census-mismatch
    ;;
esac
printf 'WITNESS_DISCOVERY_OBJECTS=%s\n' "$mode"
