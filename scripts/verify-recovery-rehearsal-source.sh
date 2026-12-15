#!/usr/bin/env bash
# Verify the existing rehearsal source without an OpenTofu plan or apply.
set +x
set -euo pipefail
umask 077

stage=dispatch
stop() {
  printf 'CLOUDFLARE_REHEARSAL_SOURCE=UNVERIFIED stage=%s\n' "$stage" >&2
  exit 2
}
# shellcheck source=scripts/state-recovery-common.shlib
source "$(dirname -- "${BASH_SOURCE[0]}")/state-recovery-common.shlib"
state_hosted_workflow recovery-rehearsal-source-verify.yaml &&
  [[ $# == 1 && -d $1 && ! -L $1 && ${CONFIRMATION:-} == VERIFY_REHEARSAL_SOURCE &&
    ${CHECKPOINT_SHA256:-} =~ ^[a-f0-9]{64}$ ]] || stop
root=$1
# shellcheck source=scripts/portal-journal-apply-common.shlib
source "$root/scripts/portal-journal-apply-common.shlib"
# shellcheck source=scripts/r2-protected-backend.sh
source "$root/scripts/r2-protected-backend.sh"

stage=configuration
bucket=platform-recovery-rehearsal
token=${CLOUDFLARE_API_TOKEN:-}
configuration=${CLOUDFLARE_BOOTSTRAP_CONFIGURATION:-}
state_clear_provider_environment
[[ ${#token} -ge 20 && ${#token} -le 512 && $token =~ ^[A-Za-z0-9._~+/-]+=*$ &&
  -n $configuration && ${#configuration} -le 8388608 && $(stat -f -c %T /dev/shm) == tmpfs ]] || stop
ulimit -c 0 || stop
scratch=$(mktemp -d /dev/shm/cloudflare-rehearsal-source.XXXXXXXX) || stop
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 2' INT TERM
retained="$root/recovery/backend-source/manifest.json"
[[ $(state_hash "$retained") == "$CHECKPOINT_SHA256" ]] || stop
printf '%s' "$configuration" | backend_configuration_input >"$scratch/configuration.json" || stop
unset configuration
retained_backend_configuration "$root" "$scratch/configuration.json" || stop
jq -e --arg bucket "$bucket" '.r2_buckets[$bucket]=={jurisdiction:"default",storage_class:"Standard"} and
  (.r2_lifecycle_rules|type=="object" and (has($bucket)|not))' "$scratch/configuration.json" >/dev/null 2>&1 || stop
account=$(jq -er .account_id "$scratch/configuration.json") || stop
protected_backend_bind "$root" "$scratch" "$account" "$token"
unset token account

stage=live-protection
portal_journal_read_live_protection "$bucket" "$bucket" "$scratch" || stop
printf '%s\n' 'CLOUDFLARE_REHEARSAL_SOURCE=VERIFIED provider_writes=0'
