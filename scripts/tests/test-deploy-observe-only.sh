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
# observe-only, as <file>: <kind>/<name>. Returns 1 if there is one, and 2 if
# yq cannot read a file, so a parse error never counts as a verdict. It reads
# the parsed YAML, so quoting, spacing, comments and flow lists do not matter.
observe_only() {
  local found
  found=$(yq e -N '
    select((.apiVersion // "") | test("^cloudflare\.m\.crossplane\.io/"))
    | select((.spec.managementPolicies | to_json(0)) != "[\"Observe\"]")
    | filename + ": " + .kind + "/" + .metadata.name
  ' "$@" </dev/null) || return 2
  if [[ -n $found ]]; then
    printf '%s\n' "$found"
    return 1
  fi
}

deployed=()
while IFS= read -r file; do
  deployed+=("$file")
done < <(find "$repo_root/deploy" -type f \( -name '*.yaml' -o -name '*.yml' \) | sort)

status=0
observe_only "${deployed[@]}" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: a provider-cloudflare resource in deploy/ is not observe-only (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: every provider-cloudflare resource in deploy/ only observes\n'

# verdict <expected status> <description> <document>: the check must return
# exactly the expected status for the document.
verdict() {
  local status=0
  printf '%s\n' "$3" >"$scratch/case.yaml"
  observe_only "$scratch/case.yaml" >/dev/null 2>&1 || status=$?
  if [[ $status -ne $1 ]]; then
    printf 'FAIL: %s: status %s, want %s\n' "$2" "$status" "$1" >&2
    exit 1
  fi
}
head='---
apiVersion: cloudflare.m.crossplane.io/v1alpha1
kind: Zone
metadata:
  name: example
spec:'

# Negative controls: each of these documents is refused.
verdict 1 'no managementPolicies (the default is *)' "$head
  forProvider:
    name: example.com"
verdict 1 'a quoted apiVersion without managementPolicies' '---
apiVersion: "cloudflare.m.crossplane.io/v1alpha1"
kind: Zone
metadata:
  name: example
spec:
  forProvider:
    name: example.com'
verdict 1 'extra spaces after apiVersion, without managementPolicies' '---
apiVersion:   cloudflare.m.crossplane.io/v1alpha1
kind: Zone
metadata:
  name: example
spec:
  forProvider:
    name: example.com'
verdict 1 'Delete next to Observe' "$head
  managementPolicies:
    - Observe
    - Delete"
verdict 1 'Delete after a blank line in the list' "$head
  managementPolicies:
    - Observe

    - Delete"
verdict 1 'Delete after a comment in the list' "$head
  managementPolicies:
    - Observe
    # a comment
    - Delete"
verdict 1 'a write policy instead of Observe' "$head
  managementPolicies:
    - Update"
verdict 1 'a flow-style list with *' "$head
  managementPolicies: [\"*\"]"
verdict 1 'a second document that writes' "$head
  managementPolicies:
    - Observe
$head
  managementPolicies:
    - Observe
    - Create"

# Positive controls: observe-only resources are admitted.
verdict 0 'an observe-only resource' "$head
  managementPolicies:
    - Observe
  forProvider:
    name: example.com"
verdict 0 'an observe-only flow-style list' "$head
  managementPolicies: [Observe]"

# A file yq cannot parse is an error, never a verdict.
verdict 2 'YAML that does not parse' "$head
  managementPolicies: [Observe"
printf 'PASS: a resource that can write, or gets the default policies, is refused\n'
