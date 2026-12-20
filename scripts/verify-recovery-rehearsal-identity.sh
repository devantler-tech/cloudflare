#!/usr/bin/env bash
set +x
set -euo pipefail

# shellcheck source=scripts/portal-rehearsal-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-rehearsal-session-common.shlib"

fail() {
  printf '::error::Recovery rehearsal identity could not be verified (%s).\n' "$1" >&2
  exit 1
}

[[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch &&
  ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_REF_PROTECTED:-} == true &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/verify-recovery-rehearsal-identity.yaml@refs/heads/main &&
  ${GITHUB_ACTOR_ID:-} == 26203420 && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
  ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{6,15}$ && ${GITHUB_RUN_ATTEMPT:-} =~ ^[1-9][0-9]{0,5}$ ]] || fail dispatch

token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN
[[ ${#token} -ge 20 && ${#token} -le 512 && $token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || fail credential

umask 077
scratch=$(mktemp -d "${RUNNER_TEMP:?}/recovery-identity.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

readonly bucket=platform-recovery-rehearsal
readonly prefix="identity-probe/$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT/"
account=$(rehearsal_provider_account "$token" "$scratch") || fail account
account_api="$rehearsal_provider_api/accounts/$account"
rehearsal_provider_request "$token" GET "$account_api/tokens/verify" "$scratch/parent.json" || fail parent
parent=$(jq -er '.result | select(.status == "active") | .id | select(test("^[a-f0-9]{32}$"))' \
  "$scratch/parent.json") || fail parent

jq -n --arg parent "$parent" --arg bucket "$bucket" --arg prefix "$prefix" '
  {parentAccessKeyId:$parent,bucket:$bucket,prefixes:[$prefix],ttlSeconds:180,permission:"object-read-write"}
' >"$scratch/request.json"
if ! rehearsal_provider_request "$token" POST "$account_api/r2/temp-access-credentials" \
  "$scratch/session.json" "$scratch/request.json" '' "$scratch/http-status"; then
  IFS= read -r status <"$scratch/http-status" || status=
  if [[ $status =~ ^[1-5][0-9]{2}$ ]]; then
    code=$(jq -er '.errors[0].code | select(type == "number") | tostring | select(test("^[1-9][0-9]{2,5}$"))' \
      "$scratch/session.json" 2>/dev/null) || code=
    if [[ -n $code ]]; then
      fail "session request HTTP $status, Cloudflare code $code"
    fi
    fail "session request HTTP $status"
  fi
  fail 'session request unavailable'
fi
backend_session "$scratch/session.json" || fail 'session response format'
# Cloudflare can reuse the parent access key ID. Compare the secret, which
# Cloudflare derives from the API token for the parent's S3 credential.
parent_secret=$(printf '%s' "$token" | shasum -a 256) || fail 'parent secret verification'
unset token
session_secret=$(jq -er '.result.secretAccessKey' "$scratch/session.json")
[[ $session_secret != "${parent_secret%% *}" ]] || fail 'session reused the parent secret'
unset parent_secret

# Exercise the scoped session with a list under its run-owned prefix.
count=$(
  AWS_ACCESS_KEY_ID=$(jq -r '.result.accessKeyId' "$scratch/session.json") \
  AWS_SECRET_ACCESS_KEY=$session_secret \
  AWS_SESSION_TOKEN=$(jq -r '.result.sessionToken' "$scratch/session.json") \
  AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true \
  AWS_MAX_ATTEMPTS=2 aws --no-cli-pager --region auto --cli-connect-timeout 5 --cli-read-timeout 10 \
    --endpoint-url "https://$account.r2.cloudflarestorage.com" s3api list-objects-v2 \
    --bucket "$bucket" --prefix "$prefix" --max-keys 1 --query KeyCount --output text 2>/dev/null
) || fail session-list
[[ "$count" == 0 ]] || fail probe-prefix
printf '%s\n' 'The existing Cloudflare identity issued a scoped session for the recovery rehearsal bucket.'
