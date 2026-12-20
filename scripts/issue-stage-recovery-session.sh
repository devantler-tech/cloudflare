#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

# shellcheck source=scripts/stage-recovery-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/stage-recovery-session-common.shlib"

fail() {
  printf '::error::Stage recovery session could not be issued (%s).\n' "$1" >&2
  exit 1
}

stage_issuer_dispatch_valid || fail dispatch
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" && ${PLATFORM_HEAD:-} =~ ^[a-f0-9]{40}$ &&
${RUNNER_TEMP:-} == /* && -d $RUNNER_TEMP && ! -L $RUNNER_TEMP ]] || fail source
authorization="$RUNNER_TEMP/stage-recovery-authorization/authorization.json"
readonly stage_recovery_bucket=platform-recovery-rehearsal
stage_authorization_valid "$authorization" "$PLATFORM_RUN" "$PLATFORM_HEAD" "$GITHUB_RUN_ID" || fail authorization
authorization_sha=$(state_hash "$authorization") || fail authorization

if [[ ${1:-} == validate && $# == 1 ]]; then
  [[ -f ${GITHUB_OUTPUT:-} && -z ${CLOUDFLARE_API_TOKEN:-} ]] || fail admission-output
  printf 'sha256=%s\n' "$authorization_sha" >>"$GITHUB_OUTPUT"
  exit 0
fi

[[ ${1:-} == issue && $# == 1 && ${AUTHORIZATION_SHA256:-} == "$authorization_sha" ]] || fail authorization
token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
[[ ${#token} -ge 20 && ${#token} -le 512 && $token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || fail provider-credential
recipient=$(jq -er .recipient "$authorization")
age -r "$recipient" </dev/null >/dev/null 2>&1 || fail recipient
output="$RUNNER_TEMP/stage-recovery-session.age"
[[ ! -e $output && ! -L $output ]] || fail output
scratch=$(mktemp -d "$RUNNER_TEMP/stage-session.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

account=$(rehearsal_provider_account "$token" "$scratch") || fail account
account_api="$rehearsal_provider_api/accounts/$account"
rehearsal_provider_request "$token" GET "$account_api/tokens/verify" "$scratch/parent.json" || fail parent
parent=$(jq -er '.result | select(.status == "active") | .id | select(test("^[a-f0-9]{32}$"))' \
  "$scratch/parent.json") || fail parent
parent_secret=$(printf '%s' "$token" | shasum -a 256) || fail parent

mint() {
  local request=$1 response=$2 secret
  rehearsal_provider_request "$token" POST "$account_api/r2/temp-access-credentials" "$response" "$request" &&
    backend_session "$response" || return 1
  secret=$(jq -er '.result.secretAccessKey' "$response") &&
    [[ $secret != "${parent_secret%% *}" ]]
}

endpoint="https://$account.r2.cloudflarestorage.com"
phase=$(jq -er .phase "$authorization")
if [[ $phase == seed ]]; then
  jq -n --arg parent "$parent" --arg bucket "$stage_recovery_bucket" '
    {parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:180,permission:"object-read-only"}
  ' >"$scratch/inventory-request.json"
  inventory="$scratch/inventory-session.json"
  mint "$scratch/inventory-request.json" "$inventory" || fail inventory-session
  count=$(
    AWS_ACCESS_KEY_ID=$(jq -er '.result.accessKeyId' "$inventory") \
    AWS_SECRET_ACCESS_KEY=$(jq -er '.result.secretAccessKey' "$inventory") \
    AWS_SESSION_TOKEN=$(jq -er '.result.sessionToken' "$inventory") \
    AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true \
    AWS_MAX_ATTEMPTS=2 aws --no-cli-pager --region auto --cli-connect-timeout 5 --cli-read-timeout 10 \
      --endpoint-url "$endpoint" s3api list-objects-v2 \
      --bucket "$stage_recovery_bucket" --max-keys 1 --query KeyCount --output text 2>/dev/null
  ) || fail inventory-read
  [[ $count == 0 ]] || fail inventory-not-empty
fi

ttl=1800
if [[ $phase == probe ]]; then
  ttl=180
  jq -n --arg parent "$parent" --arg bucket "$stage_recovery_bucket" --arg run "$PLATFORM_RUN" --argjson ttl "$ttl" '
    {parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:$ttl,permission:"object-read-only",
     prefixes:[("identity-preflight/"+$run+"/")]}
  ' >"$scratch/request.json"
else
  jq -n --arg parent "$parent" --arg bucket "$stage_recovery_bucket" --arg run "$PLATFORM_RUN" --argjson ttl "$ttl" '
    {parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:$ttl,permission:"object-read-write",
     prefixes:["cnpg/umami-db/",("velero/stage-"+$run+"/")]}
  ' >"$scratch/request.json"
fi
expires=$(jq -nr --argjson ttl "$ttl" '(now|floor)+$ttl | todateiso8601') || fail expiry
mint "$scratch/request.json" "$scratch/session.json" || fail fixture-session
unset token parent_secret
jq -nec --slurpfile issued "$scratch/session.json" --slurpfile auth "$authorization" \
  --arg sha "$authorization_sha" --arg issuer_head "$GITHUB_SHA" --arg expires "$expires" \
  --arg bucket "$stage_recovery_bucket" --arg endpoint "$endpoint" '
  $auth[0] as $a |
  {schemaVersion:1,kind:"stage-recovery-session",authorizationSha256:$sha,
   platformRun:$a.platformRun,platformHead:$a.platformHead,issuerRun:$a.issuerRun,issuerHead:$issuer_head,
   phase:$a.phase,expiresAt:$expires,bucket:$bucket,endpoint:$endpoint,credentials:$issued[0].result}
' | age -r "$recipient" -o "$scratch/session.age" 2>/dev/null || fail encryption
mv "$scratch/session.age" "$output"
printf 'Verified the private Stage fixture session for the authorized %s phase.\n' "$phase"
