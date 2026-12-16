#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/witness-discovery-configuration.shlib
source "$root/scripts/witness-discovery-configuration.shlib"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
domain=pub-0123456789abcdef0123456789abcdef.r2.dev

if GITHUB_EVENT_NAME=pull_request bash "$root/scripts/read-witness-managed-origin.sh" private \
  >"$scratch/out" 2>"$scratch/error"; then exit 1; fi
[[ ! -s $scratch/out ]]
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=dispatch' "$scratch/error"

printf '{"success":true,"result":{"domain":"%s","enabled":false}}\n' "$domain" >"$scratch/domain.json"
[[ $(witness_trial_managed_issuer private "$scratch/domain.json") == "https://$domain" ]]
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s","enabled":true}}\n' "$domain" >"$scratch/domain.json"
[[ $(witness_trial_managed_issuer public "$scratch/domain.json") == "https://$domain" ]]
if witness_trial_managed_issuer private "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s.example.invalid","enabled":true}}\n' "$domain" >"$scratch/domain.json"
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s","enabled":false,"enabled":true}}\n' "$domain" >"$scratch/domain.json"
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '%s\n' 'PASS: an unconfirmed dispatch stops and the managed origin must have the expected visibility'
