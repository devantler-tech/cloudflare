#!/usr/bin/env bash
# Read the fixed R2 managed domain in the protected trial's Cloudflare job.
set +x
set -euo pipefail

stage=dispatch
refuse() {
  printf 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=%s\n' "$stage" >&2
  exit 1
}

[[ $# == 1 && ($1 == private || $1 == public) &&
  ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_REF_PROTECTED:-} == true &&
  ${GITHUB_ACTOR:-} == devantler && ${GITHUB_ACTOR_ID:-} == 26203420 &&
  ${GITHUB_RUN_ATTEMPT:-} == 1 && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
  ${CONFIRMATION:-} == RUN_WITNESS_DISCOVERY &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/witness-discovery-trial.yaml@refs/heads/main &&
  ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && -n ${GH_TOKEN:-} ]] || refuse

visibility=$1
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=scripts/witness-discovery-configuration.shlib
source "$root/scripts/witness-discovery-configuration.shlib"
provider_token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN

stage=source
[[ $(git -C "$root" rev-parse HEAD) == "$GITHUB_SHA" ]] || refuse
gh api --hostname github.com repos/devantler-tech/cloudflare/commits/main 2>/dev/null |
  jq -e --arg sha "$GITHUB_SHA" '.sha==$sha and .commit.verification.verified==true' >/dev/null || refuse
unset GH_TOKEN GITHUB_TOKEN

stage=scratch
[[ $(findmnt -n -o FSTYPE --target /dev/shm) == tmpfs ]] || refuse
umask 077
scratch=$(mktemp -d /dev/shm/cloudflare-witness-origin.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' INT TERM

# The token reaches curl through stdin. Only a unique JSON body with HTTP 200 counts.
provider_get() {
  local url=$1 output=$2 status
  status=$(printf 'header = "Authorization: Bearer %s"\n' "$provider_token" |
    curl --disable --config - --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 8 --max-time 25 --max-filesize 32768 --silent --request GET \
      --output "$output" --write-out '%{http_code}' --url "$url" 2>/dev/null) || return 1
  [[ $status == 200 ]] && state_unique_json "$output"
}

# Resolve the account from the owned zone, as the rehearsal issuer does.
stage=account
[[ ${#provider_token} -ge 20 && ${#provider_token} -le 512 && $provider_token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || refuse
provider_get 'https://api.cloudflare.com/client/v4/zones?name=devantler.tech&per_page=50' "$scratch/zone.json" || refuse
zone=$(state_zone_binding "$scratch/zone.json") || refuse
account=$(jq -er .account.id <<<"$zone") || refuse

stage=readback
provider_get "https://api.cloudflare.com/client/v4/accounts/$account/r2/buckets/world-at-ruin-witness-discovery/domains/managed" \
  "$scratch/domain.json" || refuse
unset provider_token
witness_trial_managed_issuer "$visibility" "$scratch/domain.json" || refuse
