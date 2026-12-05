#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/witness-discovery-configuration.sh
source "$root/scripts/witness-discovery-configuration.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
domain=pub-0123456789abcdef0123456789abcdef.r2.dev

if GITHUB_EVENT_NAME=pull_request bash "$root/scripts/read-witness-managed-origin.sh" private \
  > "$scratch/out" 2> "$scratch/error"; then exit 1; fi
[[ ! -s $scratch/out ]]
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=dispatch' "$scratch/error"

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

account=11111111111111111111111111111111
jq -n --arg account "$account" --arg domain "$domain" '
  {version:4,terraform_version:"1.12.6",serial:12,lineage:"11111111-2222-3333-4444-555555555555",outputs:{},
    check_results:[{object_kind:"var",config_addr:"var.r2_buckets",status:"pass"},
      {object_kind:"resource",config_addr:"cloudflare_r2_managed_domain.witness_discovery",status:"pass"}],
    resources:[
      {mode:"managed",type:"cloudflare_zone",name:"primary",instances:[{attributes:{name:"example.invalid"}}]},
      {mode:"managed",type:"cloudflare_r2_managed_domain",name:"witness_discovery",
       provider:"provider[\"registry.opentofu.org/cloudflare/cloudflare\"]",
       instances:[{index_key:"world-at-ruin-witness-discovery",schema_version:0,attributes:{
         account_id:$account,bucket_name:"world-at-ruin-witness-discovery",enabled:false,
         jurisdiction:"default",id:"fixture",bucket_id:"fixture",domain:$domain}}]}]}' > "$scratch/before.json"
jq '.serial+=1 | .check_results |= reverse | .resources[1].instances[0].attributes.enabled=true' \
  "$scratch/before.json" > "$scratch/exposed.json"
jq '.serial+=1 | .resources[1].instances[0].attributes.enabled=false' \
  "$scratch/exposed.json" > "$scratch/retired.json"
witness_trial_state_transition publish "$account" "https://$domain" "$scratch/before.json" "$scratch/exposed.json"
witness_trial_state_transition retire "$account" "https://$domain" "$scratch/exposed.json" "$scratch/retired.json"

for change in '.serial-=1' '.resources[0].instances[0].attributes.name="unrelated.invalid"' \
  '.lineage="aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"' '.resources[1].instances[0].attributes.account_id=("2"*32)' \
  '.resources[1].instances[0].attributes.domain="pub-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.r2.dev"' \
  '.resources[1].instances[0].attributes.id="different-resource"' '.check_results[0].status="fail"' \
  '.resources[1].instances += .resources[1].instances' '.outputs.unrelated={value:true}'; do
  jq "$change" "$scratch/exposed.json" > "$scratch/other.json"
  if witness_trial_state_transition publish "$account" "https://$domain" "$scratch/before.json" "$scratch/other.json"; then
    printf 'Accepted an unrelated state change: %s\n' "$change" >&2
    exit 1
  fi
done
if witness_trial_state_transition publish "$account" "https://$domain" "$scratch/exposed.json" "$scratch/retired.json"; then exit 1; fi
printf '%s\n' 'PASS: preserve the private configuration and verify only the same managed domain changes state'
