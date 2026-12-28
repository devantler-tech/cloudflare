#!/usr/bin/env bash
# The backup bucket holds every platform database's backups. Its expiry rules in
# deploy/ delete objects only in hosted-projects/, only after 29 days, and never
# move an object to another storage class. Every other lifecycle resource must
# leave this bucket alone, so a second resource cannot replace the rules. A
# fixture checks how the guard handles a separately approved database folder.
set -euo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
hosted_scope='[{"id":"expire-hosted-projects","prefix":"hosted-projects/"}]'

# expiry_contained <kustomization dir> <expected scopes>: render the directory
# and compare its deletion rules with the approved rule IDs and exact prefixes.
# A difference returns 1. A render or parsing error returns 2.
expiry_contained() {
  local rendered resources status=0
  rendered=$(kubectl kustomize "$1") || return 2
  resources=$(yq e -o=json -I=0 '.' - <<<"$rendered") || return 2
  jq -s -e --argjson scopes "$2" '
    ($scopes | map({id, enabled: true, conditions: {prefix},
      deleteObjectsTransition: {condition: {type: "Age", maxAge: 2505600}}}) | sort_by(.id)) as $expected |
    [.[] | select(.kind == "R2BucketLifecycle" and .spec.forProvider.bucketName == "platform-backups")] |
    length == 1 and (.[0].spec.forProvider.rules | type == "array"
      and all(.[]; ((.storageClassTransitions // []) | length) == 0)
      and ((map(select(.deleteObjectsTransition != null) | {id, enabled, conditions, deleteObjectsTransition})
        | sort_by(.id)) == $expected))
  ' <<<"$resources" >/dev/null || status=$?
  case $status in
    0) return 0 ;;
    1) return 1 ;;
    *) return 2 ;;
  esac
}

status=0
expiry_contained "$repo_root/deploy" "$hosted_scope" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: the backup bucket rules in deploy/ reach beyond hosted-projects/ or lost their rule (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: only backups in hosted-projects/ expire, after 29 days\n'

# verdict <expected status> <description> <yq edit> [expected scopes]: require
# the expected result when checking the committed file with one edit.
printf 'resources:\n  - case.yaml\n' >"$scratch/kustomization.yaml"
verdict() {
  local status=0
  yq "$3" "$repo_root/deploy/r2-bucket-lifecycles.yaml" >"$scratch/case.yaml"
  expiry_contained "$scratch" "${4:-$hosted_scope}" >/dev/null 2>&1 || status=$?
  if [[ $status -ne $1 ]]; then
    printf 'FAIL: %s: status %s, want %s\n' "$2" "$status" "$1" >&2
    exit 1
  fi
}
rule='(.spec.forProvider.rules[] | select(.id == "expire-hosted-projects"))'
verdict 0 'the committed rules' '.'
verdict 1 'no folder, so every backup' "del($rule.conditions)"
verdict 1 'an empty folder, so every backup' "$rule.conditions.prefix = \"\""
verdict 1 'another database folder' "$rule.conditions.prefix = \"cnpg/\""
verdict 1 'a folder without its slash' "$rule.conditions.prefix = \"hosted-projects\""
verdict 1 'a shorter age' "$rule.deleteObjectsTransition.condition.maxAge = 86400"
verdict 1 'a longer age than promised' "$rule.deleteObjectsTransition.condition.maxAge = 2678400"
verdict 1 'a date instead of an age' "$rule.deleteObjectsTransition.condition = {\"type\": \"Date\", \"date\": \"2027-01-01T00:00:00Z\"}"
verdict 1 'the rule switched off' "$rule.enabled = false"
verdict 1 'the rule removed' "del($rule)"
verdict 1 'a second rule that deletes' '.spec.forProvider.rules += [{"id": "other", "enabled": true, "conditions": {"prefix": "cnpg/"}, "deleteObjectsTransition": {"condition": {"type": "Age", "maxAge": 2505600}}}]'
verdict 1 'a move to another storage class' '.spec.forProvider.rules += [{"id": "other", "enabled": true, "storageClassTransitions": [{"storageClass": "InfrequentAccess", "condition": {"type": "Age", "maxAge": 86400}}]}]'
verdict 1 'the rules of another bucket' '.spec.forProvider.bucketName = "platform-recovery"'
verdict 2 'a document that does not render' '"not a resource"'
printf 'PASS: rules that delete or move any other backup are refused\n'

fixture_rule='{"id":"expire-fixture-db","enabled":true,"conditions":{"prefix":"cnpg/fixture-db/"},"deleteObjectsTransition":{"condition":{"type":"Age","maxAge":2505600}}}'
two_scopes='[{"id":"expire-fixture-db","prefix":"cnpg/fixture-db/"},{"id":"expire-hosted-projects","prefix":"hosted-projects/"}]'
add_fixture_rule=".spec.forProvider.rules += [$fixture_rule]"
fixture_condition='(.spec.forProvider.rules[] | select(.id == "expire-fixture-db")).conditions.prefix'
verdict 0 'both configured rules in a different order' "$add_fixture_rule" "$two_scopes"
verdict 1 'the entire database folder' "$add_fixture_rule | $fixture_condition = \"cnpg/\"" "$two_scopes"
verdict 1 'a sibling database folder' "$add_fixture_rule | $fixture_condition = \"cnpg/other-db/\"" "$two_scopes"
verdict 1 'the database folder without its slash' "$add_fixture_rule | $fixture_condition = \"cnpg/fixture-db\"" "$two_scopes"
verdict 1 'a duplicate database expiry rule' "$add_fixture_rule | $add_fixture_rule" "$two_scopes"
verdict 1 'the configured database rule omitted' '.' "$two_scopes"
verdict 1 'a database expiry rule outside the live policy' "$add_fixture_rule"
printf 'PASS: a database rule must match its configured folder exactly\n'
