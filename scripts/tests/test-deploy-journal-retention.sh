#!/usr/bin/env bash
# The portal's account-removal journal keeps its protections in deploy/, as the
# OpenTofu validations required before it was retired: the bucket and its lock
# are in the EU, the lock has exactly one enabled whole-bucket rule of 30 days,
# no lifecycle rule expires its objects or moves them to another storage class,
# neither may be deleted, and only the witness bucket may have a development
# URL. A rule that aborts abandoned uploads is allowed.
set -euo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# The journal's name is private, so deploy/ names it by this Flux variable.
journal="\${CLOUDFLARE_PORTAL_JOURNAL_BUCKET}"
# The only bucket OpenTofu gave a development URL.
witness=world-at-ruin-witness-discovery

# journal_protected <kustomization dir>: renders the directory the way Flux does
# and checks the journal's resources, found by the bucket-name variable. Returns
# 1 if a protection is missing, and 2 if the directory does not render, so an
# error never counts as a verdict.
journal_protected() {
  local rendered resources status=0
  rendered=$(kubectl kustomize "$1") || return 2
  resources=$(yq e -o=json -I=0 '.' - <<<"$rendered") || return 2
  jq -s -e --arg bucket "$journal" --arg witness "$witness" '
    def of(kind; field): [.[] | select(.kind == kind and .spec.forProvider[field] == $bucket)];
    def deletes: (.spec.managementPolicies // ["*"]) | any(.[]; . == "*" or . == "Delete");
    # Flux substitutes variables after this render, so the only one allowed is the
    # journal, spelled exactly, as the bucket an R2 resource names. Anywhere else a
    # variable could change a kind, a policy or a name the checks below compare,
    # or publish the private name of the journal, as a DNS record would.
    def bucket_field($p):
      ((.apiVersion // "") | test("^cloudflare\\.m\\.crossplane\\.io/")) and
      ((.kind == "R2Bucket" and $p == ["spec", "forProvider", "name"]) or
        (.kind as $k | ["R2BucketLock", "R2BucketLifecycle", "R2ManagedDomain"] | index($k)) != null and
        $p == ["spec", "forProvider", "bucketName"]);
    ([.[] as $d | $d | paths(type == "string") as $p | ($d | getpath($p)) as $v |
      select(($v | contains("$")) and ($v != $bucket or ($d | bucket_field($p) | not)))]
      | length == 0)
    and ([.[] | paths | .[] | strings | select(contains("$"))] | length == 0)
    and ([.[] | select((.apiVersion // "") | test("^cloudflare\\.m\\.crossplane\\.io/"))] |
      (of("R2Bucket"; "name") | length == 1 and all(.[];
        .spec.forProvider.jurisdiction == "eu" and (deletes | not)))
      and (of("R2BucketLock"; "bucketName") | length == 1 and all(.[];
        .spec.forProvider.jurisdiction == "eu" and (deletes | not) and
        (.spec.forProvider.rules | type == "array" and length == 1 and all(.[];
          .enabled == true and (.prefix // "") == "" and
          .condition.type == "Age" and .condition.maxAgeSeconds == 2592000))))
      and all(of("R2BucketLifecycle"; "bucketName")[]; (.spec.forProvider.rules // []) | type == "array")
      and ([of("R2BucketLifecycle"; "bucketName")[] | .spec.forProvider.rules[]? |
        select(.deleteObjectsTransition != null or ((.storageClassTransitions // []) | length > 0))] | length == 0)
      # As under OpenTofu, only the witness bucket may have a development URL.
      and all(.[] | select(.kind == "R2ManagedDomain");
        .spec.forProvider.enabled == false or .spec.forProvider.bucketName == $witness))
  ' <<<"$resources" >/dev/null || status=$?
  case $status in
    0) return 0 ;;
    1) return 1 ;;
    *) return 2 ;;
  esac
}

# verdict <expected status> <description> <documents>: the check must return
# exactly the expected status for a kustomization holding only the documents.
printf 'resources:\n  - case.yaml\n' >"$scratch/kustomization.yaml"
verdict() {
  local status=0
  printf '%s\n' "$3" >"$scratch/case.yaml"
  journal_protected "$scratch" >/dev/null 2>&1 || status=$?
  if [[ $status -ne $1 ]]; then
    printf 'FAIL: %s: status %s, want %s\n' "$2" "$status" "$1" >&2
    exit 1
  fi
}

# resource <kind> <forProvider lines, indented four spaces>
resource() {
  printf -- '---\napiVersion: cloudflare.m.crossplane.io/v1alpha1\nkind: %s\nmetadata:\n  name: portal-journal\nspec:\n  managementPolicies:\n%s\n  forProvider:\n%s\n' "$1" "${policies:-    - Observe}" "$2"
}
# bucket <jurisdiction>
bucket() {
  resource R2Bucket "$(printf '    name: %s\n    jurisdiction: %s' "$journal" "$1")"
}
# lock <jurisdiction> <enabled> <maxAgeSeconds> [prefix]
lock() {
  local prefix=''
  [[ -z ${4:-} ]] || prefix=$(printf '\n        prefix: %s' "$4")
  resource R2BucketLock "$(printf '    bucketName: %s\n    jurisdiction: %s\n    rules:\n      - id: account-removal-retention\n        enabled: %s%s\n        condition:\n          type: Age\n          maxAgeSeconds: %s' \
    "$journal" "$1" "$2" "$prefix" "$3")"
}
# lifecycle <rule lines, indented eight spaces> [bucket name]
lifecycle() {
  resource R2BucketLifecycle "$(printf '    bucketName: %s\n    jurisdiction: eu\n    rules:\n      - id: rule\n        enabled: true\n%s' "${2:-$journal}" "$1")"
}
# domain <enabled> [bucket name]
domain() {
  resource R2ManagedDomain "$(printf '    bucketName: %s\n    jurisdiction: eu\n    enabled: %s' "${2:-$journal}" "$1")"
}
expire='        deleteObjectsTransition:
          condition:
            type: Age
            maxAge: 86400'
# renamed <document>: the same document under another metadata name.
renamed() {
  local from=$'metadata:\n  name: portal-journal\n' to=$'metadata:\n  name: portal-journal-2\n'
  printf '%s\n' "${1/"$from"/"$to"}"
}
good="$(bucket eu)
$(lock eu true 2592000)"

# Positive control: the protected journal, with an abandoned-upload rule and its
# development URL off.
verdict 0 'the protected journal' "$good
$(lifecycle '        abortMultipartUploadsTransition:
          condition:
            type: Age
            maxAge: 604800')
$(domain false)"

# Negative controls: each of these is refused.
verdict 1 'a shorter lock' "$(bucket eu)
$(lock eu true 86400)"
verdict 1 'a longer lock' "$(bucket eu)
$(lock eu true 5184000)"
verdict 1 'a disabled lock rule' "$(bucket eu)
$(lock eu false 2592000)"
verdict 1 'a lock on a prefix only' "$(bucket eu)
$(lock eu true 2592000 journal/)"
verdict 1 'a lock outside the EU' "$(bucket eu)
$(lock default true 2592000)"
verdict 1 'a bucket outside the EU' "$(bucket default)
$(lock eu true 2592000)"
verdict 1 'an enabled flag written as a string' "$(bucket eu)
$(lock eu true 2592000 | sed 's/enabled: true$/enabled: "true"/')"
verdict 1 'a date condition' "$(bucket eu)
$(lock eu true 2592000 | sed 's/type: Age$/type: Date/')"
verdict 1 'a second lock rule' "$(bucket eu)
$(lock eu true 2592000)
      - id: second
        enabled: true
        condition:
          type: Age
          maxAgeSeconds: 2592000"
verdict 1 'a second lock' "$good
$(renamed "$(lock eu true 2592000)")"
verdict 1 'a second bucket' "$good
$(renamed "$(bucket eu)")"
verdict 1 'no lock' "$(bucket eu)"
verdict 1 'no bucket' "$(lock eu true 2592000)"
verdict 1 'the development URL on' "$good
$(domain true)"
verdict 1 'object expiration' "$good
$(lifecycle '        deleteObjectsTransition:
          condition:
            type: Age
            maxAge: 2592000')"
verdict 1 'a storage class transition' "$good
$(lifecycle '        storageClassTransitions:
          - storageClass: InfrequentAccess
            condition:
              type: Age
              maxAge: 2592000')"
verdict 1 'lock rules written as a map' "$(bucket eu)
$(resource R2BucketLock "$(printf '    bucketName: %s\n    jurisdiction: eu\n    rules:\n      retention:\n        enabled: true\n        condition:\n          type: Age\n          maxAgeSeconds: 2592000' "$journal")")"
verdict 1 'lifecycle rules written as a map' "$good
$(resource R2BucketLifecycle "$(printf '    bucketName: %s\n    jurisdiction: eu\n    rules:\n      expire:\n        enabled: true\n        deleteObjectsTransition:\n          condition:\n            type: Age\n            maxAge: 86400' "$journal")")"
verdict 0 'the development URL on the witness bucket' "$good
$(domain true "$witness")"
verdict 1 'the development URL on another bucket' "$good
$(domain true other-bucket)"
verdict 1 'the development URL on the journal, named another way' "$good
$(domain true "\${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:=}")"
verdict 1 'object expiration on the journal named another way' "$good
$(lifecycle "$expire" "\${OTHER_BUCKET}")"
verdict 1 'a bucket that may be deleted' "$(policies=$'    - Observe\n    - Delete' bucket eu)
$(lock eu true 2592000)"
verdict 1 'a lock with every policy' "$(bucket eu)
$(policies='    - "*"' lock eu true 2592000)"
verdict 1 'lifecycle rules that are not a list' "$good
$(resource R2BucketLifecycle "$(printf '    bucketName: %s\n    jurisdiction: eu\n    rules: nope' "$journal")")"
verdict 1 'a bucket with no management policies' "$(printf -- '---\napiVersion: cloudflare.m.crossplane.io/v1alpha1\nkind: R2Bucket\nmetadata:\n  name: portal-journal\nspec:\n  forProvider:\n    name: %s\n    jurisdiction: eu\n' "$journal")
$(lock eu true 2592000)"
verdict 1 'a variable in the management policies' "$(policies="    - \${MANAGEMENT_POLICY:=Delete}" bucket eu)
$(lock eu true 2592000)"
verdict 1 'a variable in a kind' "$good
$(domain true | sed "s/^kind: R2ManagedDomain\$/kind: \${DOMAIN_KIND:=R2ManagedDomain}/")"
verdict 1 'a variable in an apiVersion' "$good
$(lifecycle "$expire" | sed "s|^apiVersion: cloudflare.m.crossplane.io/|apiVersion: \${GROUP:=cloudflare.m.crossplane.io}/|")"
verdict 1 'a variable in a key' "$good
$(lifecycle "$expire" "$witness" | sed "s/^    bucketName: /    \${FIELD:=bucketName}: /")"
verdict 1 'the journal variable in another field' "$good
$(lifecycle "$expire" "$witness" | sed "s/^    jurisdiction: eu$/    jurisdiction: $journal/")"
verdict 1 'the journal variable as a DNS record name' "$good
$(resource DNSRecord "$(printf '    name: %s\n    type: TXT' "$journal")")"
verdict 1 'the journal variable as the name of a lock' "$good
$(renamed "$(resource R2BucketLock "$(printf '    name: %s\n    bucketName: %s\n    jurisdiction: eu' "$journal" "$witness")")")"
verdict 1 'the journal variable in a bucket of another API group' "$good
$(renamed "$(bucket eu)" | sed 's|^apiVersion: cloudflare.m.crossplane.io/v1alpha1$|apiVersion: example.com/v1|')"
verdict 1 'a custom domain on the journal' "$good
$(resource R2CustomDomain "$(printf '    bucketName: %s\n    domain: journal.example.com' "$journal")")"
verdict 2 'a document that does not render' 'not: [valid'

status=0
journal_protected "$repo_root/deploy" || status=$?
if [[ $status -ne 0 ]]; then
  printf 'FAIL: deploy/ fails a journal check (status %s)\n' "$status" >&2
  exit 1
fi
printf 'PASS: the journal in deploy/ keeps its protections\n'
