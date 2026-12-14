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
  jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket fixture-portal-journal --arg profile portal-journal \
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

if {
  cat "$plan"
  cat "$plan"
} | check; then
  echo 'The guard accepted more than one plan.' >&2
  exit 1
fi
echo 'PASS: the portal journal plan protects only the dedicated EU bucket and retention lock.'

# The platform recovery profile: one Standard bucket in the default
# jurisdiction, with no retention lock and no lifecycle rule.
recovery=$(mktemp)
trap 'rm -f -- "$plan" "$recovery"' EXIT
cat >"$recovery" <<'JSON'
{
  "format_version": "1.2",
  "errored": false,
  "variables": {
    "account_id": {"value":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    "r2_buckets": {"value":{"platform-recovery":{"jurisdiction":"default","location":null,"storage_class":"Standard","retention_lock_days":null,"account_removal_journal":false}}},
    "r2_lifecycle_rules":{"value":{}}
  },
  "resource_changes": [
    {
      "address": "cloudflare_r2_bucket.buckets[\"platform-recovery\"]",
      "mode":"managed",
      "type":"cloudflare_r2_bucket",
      "provider_name":"registry.opentofu.org/cloudflare/cloudflare",
      "change":{"actions":["create"],"before":null,"after":{"name":"platform-recovery","account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","jurisdiction":"default","storage_class":"Standard"}}
    }
  ]
}
JSON
check_recovery() {
  jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket platform-recovery --arg profile platform-recovery \
    -f "$root/scripts/check-portal-journal-plan.jq" >/dev/null
}
if ! check_recovery <"$recovery"; then
  echo 'The platform recovery bucket should be accepted.' >&2
  exit 1
fi
reject_recovery() {
  if jq "$1" "$recovery" | check_recovery; then
    printf 'The guard accepted a recovery plan that should be refused: %s\n' "$2" >&2
    exit 1
  fi
}
reject_recovery '.resource_changes += [{"address":"cloudflare_r2_bucket_lock.retention[\"platform-recovery\"]","mode":"managed","type":"cloudflare_r2_bucket_lock","provider_name":"registry.opentofu.org/cloudflare/cloudflare","change":{"actions":["create"],"before":null,"after":{"bucket_name":"platform-recovery","account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","jurisdiction":"default"}}}]' 'retention lock'
reject_recovery '.resource_changes += [{"address":"cloudflare_r2_bucket_lifecycle.rules[\"platform-recovery\"]","mode":"managed","type":"cloudflare_r2_bucket_lifecycle","provider_name":"registry.opentofu.org/cloudflare/cloudflare","change":{"actions":["create"],"before":null,"after":{"bucket_name":"platform-recovery","account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","jurisdiction":"default"}}}]' 'lifecycle rule'
reject_recovery '.variables.r2_buckets.value["platform-recovery"].retention_lock_days = 90' 'declared retention lock'
reject_recovery '.variables.r2_buckets.value["platform-recovery"].account_removal_journal = true' 'declared journal'
reject_recovery '.variables.r2_buckets.value["platform-recovery"].jurisdiction = "eu"' 'declared jurisdiction'
reject_recovery '.variables.r2_buckets.value["platform-recovery"].location = "weur"' 'declared location hint'
reject_recovery '.variables.r2_lifecycle_rules.value["platform-recovery"] = []' 'declared lifecycle rules'
reject_recovery '.resource_changes[0].change.after.jurisdiction = "eu"' 'EU bucket'
reject_recovery '.resource_changes[0].change.after.storage_class = "InfrequentAccess"' 'Infrequent Access class'
reject_recovery '.resource_changes[0].change.after.name = "other-recovery"' 'different bucket'
reject_recovery '.resource_changes[0].change.actions = ["delete","create"]' 'replaced bucket'
reject_recovery '.resource_changes[0].change.importing.id = "unreviewed"' 'unexpected import'
reject_recovery '.resource_changes += [{"address":"cloudflare_dns_record.primary","change":{"actions":["update"]}}]' 'DNS change'
if jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket other-recovery --arg profile platform-recovery \
  -f "$root/scripts/check-portal-journal-plan.jq" <"$recovery" >/dev/null; then
  echo 'The guard accepted another name for the platform recovery bucket.' >&2
  exit 1
fi
if check <"$recovery"; then
  echo 'The journal guard accepted the platform recovery bucket.' >&2
  exit 1
fi
if jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket fixture-portal-journal --arg profile archive \
  -f "$root/scripts/check-portal-journal-plan.jq" <"$plan" >/dev/null; then
  echo 'The guard accepted an unknown profile.' >&2
  exit 1
fi
echo 'PASS: the platform recovery plan adds only one default-jurisdiction Standard bucket, without lock or lifecycle rule.'

control=$(mktemp)
trap 'rm -f -- "$plan" "$recovery" "$control"' EXIT
jq --slurpfile journal "$plan" '
  .variables.r2_buckets.value = ($journal[0].variables.r2_buckets.value + {
    "portal-rehearsal-control":{jurisdiction:"eu",storage_class:"Standard"}})
  | .resource_changes[0].address = "cloudflare_r2_bucket.buckets[\"portal-rehearsal-control\"]"
  | .resource_changes[0].change.after |= (.name = "portal-rehearsal-control" | .jurisdiction = "eu")
' "$recovery" >"$control"
check_control() {
  jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket portal-rehearsal-control \
    --arg profile portal-rehearsal-control -f "$root/scripts/check-portal-journal-plan.jq" >/dev/null
}
check_control <"$control"
jq '.resource_changes[0].change |= (.actions = ["no-op"] | .before = .after)' "$control" | check_control
reject_control() {
  if jq "$1" "$control" | check_control; then
    printf 'The guard accepted a rehearsal control plan that should be refused: %s\n' "$2" >&2
    exit 1
  fi
}
reject_control 'del(.variables.r2_buckets.value["fixture-portal-journal"])' 'missing journal declaration'
reject_control '.variables.r2_buckets.value["portal-rehearsal-control"].witness_discovery_public = true' 'declared public access'
reject_control '.resource_changes[0].change.after.jurisdiction = "default"' 'wrong jurisdiction'
reject_control '.resource_changes[0].change.after.account_id = ("b"*32)' 'foreign account'
reject_control '.resource_changes += [{"address":"cloudflare_r2_managed_domain.witness_discovery[\"portal-rehearsal-control\"]","change":{"actions":["create"]}}]' 'new public domain resource'
reject_control '.resource_changes += [{"address":"cloudflare_r2_bucket_lifecycle.rules[\"portal-rehearsal-control\"]","change":{"actions":["create"]}}]' 'new lifecycle resource'
echo 'PASS: the rehearsal plan creates only the private EU control bucket beside the registered journal.'

rehearsal_bucket=platform-recovery-rehearsal
rehearsal_plan=$(jq -c --arg bucket "$rehearsal_bucket" '
  .variables.r2_buckets.value[$bucket] = .variables.r2_buckets.value["platform-recovery"]
  | .resource_changes[0] |= (.address = ("cloudflare_r2_bucket.buckets["+($bucket|@json)+"]") | .change.after.name=$bucket)
' "$recovery")
check_rehearsal_plan() {
  jq -se --arg account aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --arg bucket "$rehearsal_bucket" \
    --arg profile "$rehearsal_bucket" -f "$root/scripts/check-portal-journal-plan.jq" >/dev/null
}
check_rehearsal_plan <<<"$rehearsal_plan"
for patch in '.variables.r2_buckets.value["platform-recovery-rehearsal"].recovery_generation_archive=true' \
  '.variables.r2_buckets.value["platform-recovery-rehearsal"].witness_discovery_public=true' \
  '.resource_changes += [{address:"cloudflare_r2_bucket.buckets[\"platform-recovery\"]",change:{actions:["update"]}}]'; do
  if jq "$patch" <<<"$rehearsal_plan" | check_rehearsal_plan; then
    printf 'The guard accepted a recovery rehearsal plan outside its bucket boundary.\n' >&2
    exit 1
  fi
done
echo 'PASS: the recovery rehearsal adds one dedicated private bucket and refuses changes to backup storage.'
