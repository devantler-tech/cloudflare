#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/witness-discovery-configuration.sh
source "$root/scripts/witness-discovery-configuration.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
domain=pub-0123456789abcdef0123456789abcdef.r2.dev

jq -n '{
  account_id:("1"*32),zone_name:"example.invalid",account_tokens:{},dns_records:{},r2_lifecycle_rules:{},
  r2_buckets:{"cloudflare-bootstrap-state":{jurisdiction:"default"},
    "world-at-ruin-witness-discovery":{jurisdiction:"default",storage_class:"Standard"}}
}' > "$scratch/retained.json"
witness_trial_configuration publish "$scratch/retained.json" > "$scratch/public.json"
jq -e --slurpfile original "$scratch/retained.json" '
  . == ($original[0] | .r2_buckets["world-at-ruin-witness-discovery"].witness_discovery_public=true)
' "$scratch/public.json" > /dev/null
witness_trial_configuration retire "$scratch/retained.json" | cmp -s - "$scratch/retained.json"

if witness_trial_configuration retire "$scratch/public.json"; then exit 1; fi
jq 'del(.r2_buckets["world-at-ruin-witness-discovery"])' "$scratch/retained.json" > "$scratch/wrong.json"
if witness_trial_configuration publish "$scratch/wrong.json"; then exit 1; fi
cp "$scratch/retained.json" "$scratch/wrong.json"
cat "$scratch/public.json" >> "$scratch/wrong.json"
if witness_trial_configuration publish "$scratch/wrong.json"; then exit 1; fi

printf '{"success":true,"result":{"domain":"%s","enabled":false}}\n' "$domain" > "$scratch/domain.json"
[[ $(witness_trial_managed_issuer private "$scratch/domain.json") == "https://$domain" ]]
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s","enabled":true}}\n' "$domain" > "$scratch/domain.json"
[[ $(witness_trial_managed_issuer public "$scratch/domain.json") == "https://$domain" ]]
if witness_trial_managed_issuer private "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s.example.invalid","enabled":true}}\n' "$domain" > "$scratch/domain.json"
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '{"success":true,"result":{"domain":"%s","enabled":false,"enabled":true}}\n' "$domain" > "$scratch/domain.json"
if witness_trial_managed_issuer public "$scratch/domain.json"; then exit 1; fi
printf '%s\n' 'PASS: preserve the retained private configuration and bind the managed origin before and after the toggle'
