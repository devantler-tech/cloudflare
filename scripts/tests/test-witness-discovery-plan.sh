#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
account=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
bucket=world-at-ruin-witness-discovery

plan() {
  jq -n --arg operation "$1" --arg account "$account" --arg bucket "$bucket" '
    def resource($type; $resource; $changes; $before; $after): {
      address: ($type + "." + $resource + "[" + ($bucket | @json) + "]"),
      mode: "managed",
      provider_name: "registry.opentofu.org/cloudflare/cloudflare",
      type: $type,
      change: {actions: $changes, before: $before, after: $after}
    };
    {name: $bucket, account_id: $account, jurisdiction: "default", storage_class: "Standard", location: null} as $storage
    | {bucket_name: $bucket, account_id: $account, jurisdiction: "default"} as $domain
    | ($operation == "publish") as $public
    | {
        format_version: "1.2",
        errored: false,
        variables: {
          account_id: {value: $account},
          r2_buckets: {value: {($bucket): {
            jurisdiction: "default", storage_class: "Standard", witness_discovery_public: $public
          }}},
          r2_lifecycle_rules: {value: {}}
        },
        resource_changes: [
          (if $operation == "provision" then
            resource("cloudflare_r2_bucket"; "buckets"; ["create"]; null; $storage),
            resource("cloudflare_r2_managed_domain"; "witness_discovery"; ["create"]; null; ($domain + {enabled: false}))
          else
            resource("cloudflare_r2_bucket"; "buckets"; ["no-op"]; $storage; $storage),
            resource("cloudflare_r2_managed_domain"; "witness_discovery"; ["update"];
              ($domain + {enabled: ($public | not)}); ($domain + {enabled: $public}))
          end)
        ]
      }'
}

check() {
  jq -se --arg account "$account" --arg operation "$1" -f "$root/scripts/check-witness-discovery-plan.jq" >/dev/null
}

reject() {
  if plan "$1" | jq "$2" | check "$1"; then
    printf 'The witness plan guard accepted %s.\n' "$3" >&2
    exit 1
  fi
}

for operation in provision publish retire; do
  plan "$operation" | check "$operation"
done
plan provision | jq --arg bucket "$bucket" '
  .variables.r2_buckets.value[$bucket] = {}
  | .resource_changes[0].change.after.location = "provider-selected"
' | check provision

reject provision '.resource_changes[1].change.after.enabled = true' 'initial public exposure'
reject provision '.resource_changes[0].change.after.name = "different-bucket"' 'a different storage bucket'
reject provision '.variables.r2_buckets.value["world-at-ruin-witness-discovery"].location = "forced-location"' 'a configured storage location'
reject publish '.resource_changes[1].change.before.enabled = true' 'an already-public endpoint'
reject publish '.resource_changes[1].change.before.account_id = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' 'foreign prior state'
reject publish '.resource_changes[1].change.after.bucket_name = "different-bucket"' 'a different development URL owner'
reject publish '.resource_changes[0].change.after.storage_class = "InfrequentAccess"' 'a storage class change'
reject publish '.resource_changes[1].change.actions = ["delete","create"]' 'a replacement'
reject publish '.resource_changes[1].change.importing.id = "unreviewed"' 'an import'
reject publish '.resource_drift = [{"address":"cloudflare_zone.primary"}]' 'unresolved drift'
reject retire '.resource_changes += [{address:"cloudflare_dns_record.primary",change:{actions:["delete"]}}]' 'an unrelated deletion'
reject retire '.resource_changes += [.resource_changes[1]]' 'a duplicate domain resource'
reject retire '.variables.r2_buckets.value["world-at-ruin-witness-discovery"].retention_lock_days = 90' 'an object retention lock'

diagnostics=$(plan provision | jq '
  .resource_drift = [{address:"example.private.drift"}]
  | .resource_changes[1].change.after.enabled = true
  | .resource_changes += [{address:"example.private.replacement", change:{actions:["delete","create"]}}]
' | jq -rs --arg account "$account" --arg operation provision --arg diagnostics true \
  -f "$root/scripts/check-witness-discovery-plan.jq")
[[ $diagnostics == $'resource-drift\ndomain-change\nchange-scope' ]]

retire_drift='
  .resource_drift = [(.resource_changes[1] | .change |= {actions, before:.after, after:.before})]
'
plan retire | jq "$retire_drift" | check retire
public_drift=$(plan retire | jq -c "$retire_drift | .resource_drift")
if plan publish | jq --argjson drift "$public_drift" '.resource_drift=$drift' | check publish; then
  echo 'The witness plan guard accepted private-to-public drift during publication.' >&2
  exit 1
fi
reject retire "$retire_drift | .resource_drift += [.resource_drift[0]]" 'duplicate domain drift'
reject retire "$retire_drift | .resource_drift[0].address = \"cloudflare_zone.primary\"" 'drift in another resource'
reject retire "$retire_drift | .resource_drift[0].change.after.domain = \"other.invalid\"" 'a drifted origin identity'
reject retire "$retire_drift | .resource_drift[0].change.before.enabled = true" 'drift without the known private baseline'
reject retire "$retire_drift | .resource_drift[0].change.after = (.resource_drift[0].change.after | .unknown = true)" 'non-visibility drift'

if {
  plan publish
  plan publish
} | check publish; then
  echo 'The witness plan guard accepted more than one plan.' >&2
  exit 1
fi

echo 'PASS: the witness plan allows one private bucket and exact public URL toggles.'
