#!/usr/bin/env bash
# The bucket protection readback the rehearsal uses, with every bucket profile
# it still checks. Synthetic provider responses only.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root"
base=$(mktemp -d)
trap 'rm -rf -- "$base"' EXIT

# shellcheck source=scripts/portal-journal-common.shlib
source scripts/portal-journal-common.shlib
scratch="$base/protection"
mkdir "$scratch"
cat >"$scratch/bucket.json" <<'JSON'
{"success":true,"errors":[],"result":{"name":"fixture-portal-journal","jurisdiction":"eu","storage_class":"Standard"}}
JSON
cat >"$scratch/lock.json" <<'JSON'
{"success":true,"errors":[],"result":{"rules":[{"id":"account-removal-retention","enabled":true,"prefix":"","condition":{"type":"Age","maxAgeSeconds":2592000}}]}}
JSON
cat >"$scratch/lifecycle.json" <<'JSON'
{"success":true,"errors":[],"result":{"rules":[{"id":"default-multipart","conditions":{"prefix":""},"enabled":true,"abortMultipartUploadsTransition":{"condition":{"type":"Age","maxAge":604800}}}]}}
JSON

check_protection() {
  portal_journal_live_protection portal-journal fixture-portal-journal "$1/bucket.json" "$1/lock.json" "$1/lifecycle.json"
}
check_protection "$scratch"
mkdir "$scratch/changed"
for mutation in '.result.jurisdiction="default"' '.result.name="different-bucket"' \
  '.result.storage_class="InfrequentAccess"'; do
  cp "$scratch/lock.json" "$scratch/lifecycle.json" "$scratch/changed/"
  jq "$mutation" "$scratch/bucket.json" >"$scratch/changed/bucket.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted a bucket with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/bucket.json" "$scratch/changed/"
for mutation in '.result.rules[0].enabled=false' '.result.rules[0].condition.maxAgeSeconds=2591999' \
  '.result.rules[0].prefix="only-some-objects/"' '.result.rules += .result.rules'; do
  jq "$mutation" "$scratch/lock.json" >"$scratch/changed/lock.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted a lock with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/lock.json" "$scratch/changed/"
for mutation in '.result.rules[0].deleteObjectsTransition={condition:{type:"Age",maxAge:86400}}' \
  '.result.rules=null' '.success=false'; do
  jq "$mutation" "$scratch/lifecycle.json" >"$scratch/changed/lifecycle.json"
  if check_protection "$scratch/changed"; then
    printf 'FAIL: admitted lifecycle settings with %s\n' "$mutation" >&2
    exit 1
  fi
done
printf '%s\n' 'PASS: provider readback requires the exact EU journal, 30-day lock and no enabled object expiration.'

# The platform recovery bucket: default jurisdiction, Standard, no lock, and
# no lifecycle rule that expires objects.
mkdir "$scratch/recovery"
jq '.result.name="platform-recovery" | .result.jurisdiction="default"' "$scratch/bucket.json" >"$scratch/recovery/bucket.json"
jq '.result.rules=[]' "$scratch/lock.json" >"$scratch/recovery/lock.json"
cp "$scratch/lifecycle.json" "$scratch/recovery/"
check_recovery() {
  portal_journal_live_protection platform-recovery platform-recovery "$1/bucket.json" "$1/lock.json" "$1/lifecycle.json"
}
check_recovery "$scratch/recovery"
jq 'del(.result.jurisdiction)' "$scratch/recovery/bucket.json" >"$scratch/recovery/implicit.json"
mkdir "$scratch/recovery-implicit"
cp "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json" "$scratch/recovery-implicit/"
mv "$scratch/recovery/implicit.json" "$scratch/recovery-implicit/bucket.json"
check_recovery "$scratch/recovery-implicit"
jq '.result.rules=null' "$scratch/lock.json" >"$scratch/recovery/lock.json"
check_recovery "$scratch/recovery"
if portal_journal_live_protection portal-journal platform-recovery "$scratch/recovery/bucket.json" \
  "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json"; then
  printf '%s\n' 'FAIL: the journal profile admitted an unlocked default-jurisdiction bucket' >&2
  exit 1
fi
if portal_journal_live_protection archive platform-recovery "$scratch/recovery/bucket.json" \
  "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json"; then
  printf '%s\n' 'FAIL: admitted readback for an unknown profile' >&2
  exit 1
fi
mkdir "$scratch/recovery-changed"
for mutation in '.result.jurisdiction="eu"' '.result.name="other-recovery"' '.result.storage_class="InfrequentAccess"'; do
  cp "$scratch/recovery/lock.json" "$scratch/recovery/lifecycle.json" "$scratch/recovery-changed/"
  jq "$mutation" "$scratch/recovery/bucket.json" >"$scratch/recovery-changed/bucket.json"
  if check_recovery "$scratch/recovery-changed"; then
    printf 'FAIL: admitted a recovery bucket with %s\n' "$mutation" >&2
    exit 1
  fi
done
cp "$scratch/recovery/bucket.json" "$scratch/recovery-changed/"
cp "$scratch/lock.json" "$scratch/recovery-changed/lock.json"
if check_recovery "$scratch/recovery-changed"; then
  printf '%s\n' 'FAIL: admitted a recovery bucket with a retention lock' >&2
  exit 1
fi
cp "$scratch/recovery/lock.json" "$scratch/recovery-changed/"
jq '.result.rules[0].deleteObjectsTransition={condition:{type:"Age",maxAge:86400}}' "$scratch/lifecycle.json" \
  >"$scratch/recovery-changed/lifecycle.json"
if check_recovery "$scratch/recovery-changed"; then
  printf '%s\n' 'FAIL: admitted a recovery bucket whose lifecycle expires objects' >&2
  exit 1
fi
printf '%s\n' 'PASS: provider readback requires the unlocked default-jurisdiction recovery bucket without object expiration.'

# The witness bucket: as the recovery bucket, with its development URL off.
witness=world-at-ruin-witness-discovery
jq -n --arg name "$witness" '{success:true,errors:[],result:{name:$name,jurisdiction:"default",storage_class:"Standard"}}' \
  >"$scratch/witness-bucket.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"rules":[]}}' >"$scratch/no-rules.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"bucketId":"fixture","enabled":false}}' >"$scratch/private-url.json"
jq '.result.enabled=true' "$scratch/private-url.json" >"$scratch/public-url.json"
check_witness() {
  portal_journal_live_protection witness-discovery "$witness" "$scratch/witness-bucket.json" \
    "$scratch/no-rules.json" "$scratch/no-rules.json" "$1"
}
check_witness "$scratch/private-url.json"
if check_witness "$scratch/public-url.json"; then
  printf '%s\n' 'FAIL: admitted a witness bucket with a public development URL' >&2
  exit 1
fi
printf '%s\n' 'PASS: provider readback requires the witness bucket development URL to be off.'

# The rehearsal control bucket: EU, no lock, no object expiration, no
# development URL and no custom domain. Its lifecycle may omit its rules.
control=portal-rehearsal-control
jq -n --arg name "$control" '{success:true,errors:[],result:{name:$name,jurisdiction:"eu",storage_class:"Standard"}}' \
  >"$scratch/control-bucket.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"domains":[]}}' >"$scratch/no-domains.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"domains":[{"domain":"example.invalid","enabled":true}]}}' \
  >"$scratch/custom-domain.json"
check_control() {
  portal_journal_live_protection "$control" "$control" "$scratch/control-bucket.json" "$scratch/no-rules.json" \
    "$1" "$2" "$3"
}
check_control "$scratch/no-rules.json" "$scratch/private-url.json" "$scratch/no-domains.json"
printf '%s\n' '{"success":true,"errors":[],"result":{}}' >"$scratch/control-lifecycle.json"
check_control "$scratch/control-lifecycle.json" "$scratch/private-url.json" "$scratch/no-domains.json"
for result in '{"rules":null}' '{"rules":[{}]}' \
  '{"rules":[{"enabled":true,"deleteObjectsTransition":{"condition":{"type":"Age","maxAge":60}}}]}'; do
  jq -nc --argjson result "$result" '{success:true,errors:[],result:$result}' >"$scratch/control-lifecycle.json"
  if check_control "$scratch/control-lifecycle.json" "$scratch/private-url.json" "$scratch/no-domains.json"; then
    printf 'FAIL: admitted control lifecycle settings %s\n' "$result" >&2
    exit 1
  fi
done
if check_control "$scratch/no-rules.json" "$scratch/public-url.json" "$scratch/no-domains.json" ||
  check_control "$scratch/no-rules.json" "$scratch/private-url.json" "$scratch/custom-domain.json"; then
  printf '%s\n' 'FAIL: admitted a control bucket with a public or custom domain' >&2
  exit 1
fi
printf '%s\n' 'PASS: provider readback requires the private EU control bucket without object expiration.'

fixture_bucket=platform-recovery-rehearsal
jq -n --arg name "$fixture_bucket" '{success:true,errors:[],result:{name:$name,jurisdiction:"default",storage_class:"Standard"}}' >"$scratch/fixture-bucket.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"rules":[]}}' >"$scratch/fixture-rules.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"enabled":false}}' >"$scratch/fixture-managed.json"
printf '%s\n' '{"success":true,"errors":[],"result":{"domains":[]}}' >"$scratch/fixture-custom.json"
fixture_protection=("$fixture_bucket" "$fixture_bucket" "$scratch/fixture-bucket.json" "$scratch/fixture-rules.json"
  "$scratch/fixture-rules.json" "$scratch/fixture-managed.json" "$scratch/fixture-custom.json")
portal_journal_live_protection "${fixture_protection[@]}"
jq '.result.rules=[{id:"Default Multipart Abort Rule",enabled:true,conditions:{prefix:""},
  abortMultipartUploadsTransition:{condition:{type:"Age",maxAge:604800}}}]' \
  "$scratch/fixture-rules.json" >"$scratch/fixture-default-multipart.json"
portal_journal_live_protection "${fixture_protection[@]:0:4}" "$scratch/fixture-default-multipart.json" "${fixture_protection[@]:5}"
for mutation in '.result.rules[0].conditions.prefix="other/"' '.result.rules[0].enabled=false' \
  '.result.rules[0].abortMultipartUploadsTransition.condition.maxAge=604799' '.result.rules += .result.rules' \
  '.result.rules[0].deleteObjectsTransition={condition:{type:"Age",maxAge:86400}}' \
  '.result.rules[0].storageClassTransitions=[{storageClass:"InfrequentAccess"}]' \
  '.result.rules[0].unreviewedTransition={enabled:true}'; do
  jq "$mutation" "$scratch/fixture-default-multipart.json" >"$scratch/fixture-other-lifecycle.json"
  if portal_journal_live_protection "${fixture_protection[@]:0:4}" "$scratch/fixture-other-lifecycle.json" \
    "${fixture_protection[@]:5}"; then exit 1; fi
done
jq '.result.enabled=true' "$scratch/fixture-managed.json" >"$scratch/fixture-public.json"
if portal_journal_live_protection "${fixture_protection[@]:0:5}" "$scratch/fixture-public.json" "$scratch/fixture-custom.json"; then exit 1; fi
jq '.result.domains=[{domain:"example.invalid"}]' "$scratch/fixture-custom.json" >"$scratch/fixture-domains.json"
if portal_journal_live_protection "${fixture_protection[@]:0:6}" "$scratch/fixture-domains.json"; then exit 1; fi
jq '.result.rules=[{enabled:true,storageClassTransitions:[{storageClass:"InfrequentAccess"}]}]' \
  "$scratch/fixture-rules.json" >"$scratch/fixture-transition.json"
if portal_journal_live_protection "${fixture_protection[@]:0:4}" "$scratch/fixture-transition.json" "${fixture_protection[@]:5}"; then exit 1; fi
printf '%s\n' 'PASS: recovery rehearsal readback allows default multipart abort and rejects public access, object expiration and storage transitions.'
