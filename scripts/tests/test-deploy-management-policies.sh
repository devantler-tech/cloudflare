#!/usr/bin/env bash
# Crossplane never deletes anything in the account (ADR 0003, decision 4):
# every provider-cloudflare resource this tenant deploys sets managementPolicies
# to exactly [Observe], or to Observe, Create and Update. Never Delete, never `*`
# and never LateInitialize, which would copy live values into resources Git
# does not declare. A resource without managementPolicies gets the default `*`,
# which includes Delete, so it is refused too.
set -euo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# policies_allowed <kustomization dir>: renders the directory the way Flux does
# and prints every provider-cloudflare resource in the result whose management
# policies are not one of the two allowed sets, as <kind>/<name>. Returns 1 if
# there is one, and 2 if the directory does not render, so an error never
# counts as a verdict. Checking the rendered resources means YAML quoting,
# comments, anchors and merge keys resolve exactly as they do when the release
# is applied.
policies_allowed() {
  local rendered found
  rendered=$(kubectl kustomize "$1") || return 2
  found=$(yq e -N '
    select((.apiVersion // "") | test("^cloudflare\.m\.crossplane\.io/"))
    | select(((.spec.managementPolicies // []) | sort | to_json(0)) as $p
      | ($p != "[\"Observe\"]" and $p != "[\"Create\",\"Observe\",\"Update\"]"))
    | .kind + "/" + .metadata.name
  ' - <<<"$rendered") || return 2
  if [[ -n $found ]]; then
    printf '%s\n' "$found"
    return 1
  fi
}

status=0
policies_allowed "$repo_root/deploy" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: a provider-cloudflare resource in deploy/ has other management policies (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: every provider-cloudflare resource in deploy/ observes, or observes, creates and updates\n'

# verdict <expected status> <description> <document>: the check must return
# exactly the expected status for a kustomization holding only the document.
printf 'resources:\n  - case.yaml\n' >"$scratch/kustomization.yaml"
verdict() {
  local status=0
  printf '%s\n' "$3" >"$scratch/case.yaml"
  policies_allowed "$scratch" >/dev/null 2>&1 || status=$?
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
verdict 1 'Update without Observe' "$head
  managementPolicies:
    - Update"
verdict 1 'a flow-style list with *' "$head
  managementPolicies: [\"*\"]"
verdict 1 'a second document with Create but not Update' "$head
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

verdict 1 'Delete next to Observe, Create and Update' "$head
  managementPolicies: [Observe, Create, Update, Delete]"
verdict 1 'LateInitialize next to Observe, Create and Update' "$head
  managementPolicies: [Observe, Create, Update, LateInitialize]"
verdict 1 'Update without Create' "$head
  managementPolicies: [Observe, Update]"
verdict 1 'Observe twice' "$head
  managementPolicies: [Observe, Observe]"
verdict 1 'an empty list' "$head
  managementPolicies: []"

# Positive controls: the two allowed sets are admitted, in any order.
verdict 0 'a resource that observes, creates and updates' "$head
  managementPolicies:
    - Observe
    - Create
    - Update
  forProvider:
    name: example.com"
verdict 0 'the same set in another order' "$head
  managementPolicies: [Update, Observe, Create]"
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
printf 'PASS: a resource that can delete, or gets other policies, is refused\n'
