#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
plan=$(mktemp)
trap 'rm -f -- "$plan"' EXIT

if (($# == 1)); then
  cp -- "$1" "$plan"
else
  cat >"$plan" <<'JSON'
{
  "format_version": "1.2",
  "errored": false,
  "variables": {
    "account_id": {"value":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    "r2_buckets": {"value":{"fixture-portal-journal":{"jurisdiction":"eu","account_removal_journal":true,"retention_lock_days":30}}},
    "r2_lifecycle_rules":{"value":{}}
  },
  "resource_changes": [
    {
      "address": "cloudflare_r2_bucket.buckets[\"fixture-portal-journal\"]",
      "mode":"managed",
      "type":"cloudflare_r2_bucket",
      "provider_name":"registry.opentofu.org/cloudflare/cloudflare",
      "change":{"actions":["create"],"before":null,"after":{"name":"fixture-portal-journal","account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","jurisdiction":"eu"}}
    },
    {
      "address":"cloudflare_r2_bucket_lock.retention[\"fixture-portal-journal\"]",
      "mode":"managed",
      "type":"cloudflare_r2_bucket_lock",
      "provider_name":"registry.opentofu.org/cloudflare/cloudflare",
      "change":{"actions":["create"],"before":null,"after":{"bucket_name":"fixture-portal-journal","account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","jurisdiction":"eu","rules":[{"id":"account-removal-retention","prefix":"","enabled":true,"condition":{"type":"Age","date":null,"max_age_seconds":2592000}}]}}
    }
  ]
}
JSON
fi

check() {
  jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket fixture-portal-journal \
    -f "$root/scripts/check-portal-journal-plan.jq" >/dev/null
}

if ! check <"$plan"; then
  echo 'The exact EU journal and its 30-day lock should be accepted.' >&2
  exit 1
fi
jq '.resource_changes[].change |= (.actions = ["no-op"] | .before = .after)' "$plan" | check
jq '.resource_changes[0].change |= (.actions = ["no-op"] | .before = .after)' "$plan" | check

reject() {
  if jq "$1" "$plan" | check; then
    printf 'The guard accepted a plan that should be refused: %s\n' "$2" >&2
    exit 1
  fi
}

reject '.resource_changes |= .[0:1]' 'missing retention lock'
reject '.resource_changes += [.resource_changes[0]]' 'duplicate journal resource'
reject '.resource_changes[0].change.actions = ["delete","create"]' 'replaced journal'
reject '.resource_changes[0].change.after.account_id = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' 'foreign account'
reject '.resource_changes[0].change.after.jurisdiction = "default"' 'non-EU storage'
reject '.resource_changes[0].change.after.name = "foreign-bucket"' 'different bucket'
reject '.resource_changes[0].change.importing.id = "unreviewed"' 'unexpected import'
reject '.resource_changes[1].previous_address = "cloudflare_r2_bucket_lock.retention[\"other\"]"' 'resource move'
reject '.resource_changes[1].change.after.rules[0].enabled = false' 'disabled lock'
reject '.resource_changes[1].change.after.rules[0].prefix = "other/"' 'partial lock'
reject '.resource_changes[1].change.after.rules[0].condition.max_age_seconds = 86400' 'short retention'
reject '.variables.r2_buckets.value["fixture-portal-journal"].account_removal_journal = false' 'ordinary archive'
reject '.variables.r2_lifecycle_rules.value["fixture-portal-journal"] = [{"enabled":true,"delete_objects_after_days":31}]' 'automatic record expiration'
reject '.variables.r2_lifecycle_rules.value["fixture-portal-journal"] = false' 'malformed lifecycle declaration'
reject '.resource_changes += [{"address":"cloudflare_dns_record.primary","change":{"actions":["update"]}}]' 'DNS change'
reject '.resource_drift = [{"address":"cloudflare_r2_bucket.buckets[\"other\"]"}]' 'unresolved drift'

if { cat "$plan"; cat "$plan"; } | check; then
  echo 'The guard accepted more than one plan.' >&2
  exit 1
fi
echo 'PASS: the portal journal plan protects only the dedicated EU bucket and retention lock.'
