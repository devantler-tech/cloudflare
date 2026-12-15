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

# observe_only <kustomization dir>: renders the directory the way Flux does and
# prints every provider-cloudflare resource in the result that is not
# observe-only, as <kind>/<name>. Returns 1 if there is one, and 2 if the
# directory does not render, so an error never counts as a verdict. Checking the
# rendered resources means YAML quoting, comments, anchors and merge keys
# resolve exactly as they do when the release is applied.
observe_only() {
  local rendered found
  rendered=$(kubectl kustomize "$1") || return 2
  found=$(yq e -N '
    select((.apiVersion // "") | test("^cloudflare\.m\.crossplane\.io/"))
    | select((.spec.managementPolicies | to_json(0)) != "[\"Observe\"]")
    | .kind + "/" + .metadata.name
  ' - <<<"$rendered") || return 2
  if [[ -n $found ]]; then
    printf '%s\n' "$found"
    return 1
  fi
}

status=0
observe_only "$repo_root/deploy" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: a provider-cloudflare resource in deploy/ is not observe-only (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: every provider-cloudflare resource in deploy/ only observes\n'

# verdict <expected status> <description> <document>: the check must return
# exactly the expected status for a kustomization holding only the document.
printf 'resources:\n  - case.yaml\n' >"$scratch/kustomization.yaml"
verdict() {
  local status=0
  printf '%s\n' "$3" >"$scratch/case.yaml"
  observe_only "$scratch" >/dev/null 2>&1 || status=$?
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
---
apiVersion: cloudflare.m.crossplane.io/v1alpha1
kind: Zone
metadata:
  name: second
spec:
  managementPolicies:
    - Observe
    - Create"
verdict 1 'an explicit Delete that a later merge key would hide' "$head
  managementPolicies: [Delete]
  <<: &safe {managementPolicies: [Observe]}"

# Positive controls: observe-only resources are admitted.
verdict 0 'an observe-only resource' "$head
  managementPolicies:
    - Observe
  forProvider:
    name: example.com"
verdict 0 'an observe-only flow-style list' "$head
  managementPolicies: [Observe]"

# A document that does not render is an error, never a verdict.
verdict 2 'YAML that does not parse' "$head
  managementPolicies: [Observe"
printf 'PASS: a resource that can write, or gets the default policies, is refused\n'
