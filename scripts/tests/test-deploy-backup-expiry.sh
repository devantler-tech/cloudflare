#!/usr/bin/env bash
# The backup bucket holds every platform database's backups. Its expiry rules in
# deploy/ delete objects only in hosted-projects/, only after 29 days, and never
# move an object to another storage class. Every other lifecycle resource must
# leave this bucket alone, so a second resource cannot replace the rules.
set -euo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# expiry_contained <kustomization dir>: renders the directory the way Flux does
# and checks the bucket's rules. Returns 1 if they reach further than allowed or
# the hosted-project rule is missing, and 2 if the directory does not render, so
# an error never counts as a verdict.
expiry_contained() {
  local rendered resources status=0
  rendered=$(kubectl kustomize "$1") || return 2
  resources=$(yq e -o=json -I=0 '.' - <<<"$rendered") || return 2
  jq -s -e '
    [.[] | select(.kind == "R2BucketLifecycle" and .spec.forProvider.bucketName == "platform-backups")] |
    length == 1 and (.[0].spec.forProvider.rules | type == "array"
      and all(.[]; ((.storageClassTransitions // []) | length) == 0)
      and ([.[] | select(.deleteObjectsTransition != null)] | length == 1 and all(.[];
        .id == "expire-hosted-projects" and .enabled == true and
        .conditions == {prefix: "hosted-projects/"} and
        .deleteObjectsTransition == {condition: {type: "Age", maxAge: 2505600}})))
  ' <<<"$resources" >/dev/null || status=$?
  case $status in
    0) return 0 ;;
    1) return 1 ;;
    *) return 2 ;;
  esac
}

status=0
expiry_contained "$repo_root/deploy" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: the backup bucket rules in deploy/ reach beyond hosted-projects/ or lost their rule (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: only backups in hosted-projects/ expire, after 29 days\n'

# verdict <expected status> <description> <yq edit>: the check must return
# exactly the expected status for the committed file with one edit.
printf 'resources:\n  - case.yaml\n' >"$scratch/kustomization.yaml"
verdict() {
  local status=0
  yq "$3" "$repo_root/deploy/r2-bucket-lifecycles.yaml" >"$scratch/case.yaml"
  expiry_contained "$scratch" >/dev/null 2>&1 || status=$?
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
