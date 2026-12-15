#!/usr/bin/env bash
# Until the change that deletes OpenTofu (ADR 0003, decision 5), Crossplane only
# observes what OpenTofu still writes (decision 6): every provider-cloudflare
# resource this tenant deploys sets managementPolicies to exactly [Observe]. A
# resource without managementPolicies gets the default `*`, which includes
# Delete, so it is refused too.
set -euo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# observe_only <file>...: prints every provider-cloudflare document that is not
# observe-only, as <file>: <kind>/<name>, and fails if there is one.
observe_only() {
  awk '
    function check() {
      if (cf && !(policy_count == 1 && pol == "Observe" && !other))
        { print file ": " kind "/" name; bad = 1 }
    }
    FNR == 1 || /^---/ { check(); file = FILENAME; cf = 0; kind = ""; name = ""; in_policies = 0; policy_count = 0; pol = ""; other = 0 }
    /^apiVersion: cloudflare\.m\.crossplane\.io\// { cf = 1 }
    /^kind: / { kind = $2 }
    /^  name: / && name == "" { name = $2 }
    in_policies && /^    - / { policy_count++; pol = $2; next }
    in_policies { in_policies = 0 }
    /^  managementPolicies:/ { if ($0 ~ /^  managementPolicies:[[:space:]]*$/) in_policies = 1; else other = 1 }
    END { check(); exit bad }
  ' "$@"
}

if ! observe_only "$repo_root"/deploy/*.yaml; then
  printf 'FAIL: a provider-cloudflare resource in deploy/ is not observe-only\n' >&2
  exit 1
fi
printf 'PASS: every provider-cloudflare resource in deploy/ only observes\n'

# Negative controls: each of these documents is refused.
refuse() {
  printf '%s\n' "$2" >"$scratch/case.yaml"
  if observe_only "$scratch/case.yaml" >/dev/null; then
    printf 'FAIL: admitted %s\n' "$1" >&2
    exit 1
  fi
}
head='---
apiVersion: cloudflare.m.crossplane.io/v1alpha1
kind: Zone
metadata:
  name: example
spec:'
refuse 'no managementPolicies (the default is *)' "$head
  forProvider:
    name: example.com"
refuse 'Delete next to Observe' "$head
  managementPolicies:
    - Observe
    - Delete"
refuse 'a write policy instead of Observe' "$head
  managementPolicies:
    - Update"
refuse 'a flow-style list' "$head
  managementPolicies: [\"*\"]"
refuse 'a second document that writes' "$head
  managementPolicies:
    - Observe
$head
  managementPolicies:
    - Observe
    - Create"
printf '%s\n' "$head
  managementPolicies:
    - Observe
  forProvider:
    name: example.com" >"$scratch/case.yaml"
observe_only "$scratch/case.yaml" >/dev/null || {
  printf 'FAIL: refused an observe-only resource\n' >&2
  exit 1
}
printf 'PASS: a resource that can write, or gets the default policies, is refused\n'
