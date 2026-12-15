#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
# shellcheck source=scripts/portal-journal-apply-common.shlib
source "$root/scripts/portal-journal-apply-common.shlib"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

main=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
custody_run=123456788
plan_run=123456789
apply_run=123456790
bucket=fixture-portal-journal
mkdir -p "$scratch/root/.github" "$scratch/root/recovery" "$scratch/proposal" "$scratch/bin"
ln -s "$root/scripts" "$scratch/root/scripts"
touch "$scratch/root/main.tf" "$scratch/root/.terraform.lock.hcl"
age-keygen -o "$scratch/identity" 2>/dev/null
recipient=$(age-keygen -y "$scratch/identity")
printf '%s\n' "$recipient" >"$scratch/root/.github/dns-recovery-recipient.txt"
cat >"$scratch/original.json" <<'JSON'
{"account_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","zone_name":"example.invalid","dns_records":{},"r2_buckets":{"cloudflare-bootstrap-state":{}},"r2_lifecycle_rules":{},"account_tokens":{}}
JSON
cat >"$scratch/before.json" <<'JSON'
{"version":4,"terraform_version":"1.12.6","serial":2,"lineage":"12345678-1234-1234-1234-123456789abc","outputs":{},"resources":[{"mode":"managed","type":"cloudflare_zone","name":"primary","instances":[{"attributes":{"name":"example.invalid","account":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}]}],"check_results":[{"object_kind":"resource","config_addr":"cloudflare_zone.primary","status":"pass","objects":[{"object_addr":"cloudflare_zone.primary","status":"pass"}]},{"object_kind":"var","config_addr":"var.r2_buckets","status":"pass","objects":[{"object_addr":"var.r2_buckets","status":"pass"}]},{"object_kind":"resource","config_addr":"cloudflare_dns_record.records","status":"pass","objects":[{"object_addr":"cloudflare_dns_record.records[\"a\"]","status":"pass"},{"object_addr":"cloudflare_dns_record.records[\"b\"]","status":"pass"}]}]}
JSON
jq '.serial+=1 | .resources += [{mode:"managed", type:"cloudflare_r2_bucket",name:"buckets"}]' \
  "$scratch/before.json" >"$scratch/after.json"
jq '.serial+=1 | .outputs.unexpected={value:true}' "$scratch/before.json" >"$scratch/stale.json"
bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/root" "$scratch/before.json" "$scratch/original.json" \
  "$scratch/root/recovery/backend-source" "$main" "$plan_run" 2026-12-01T22:00:00Z >/dev/null
profile=portal-journal
portal_journal_configuration "$scratch/root" "$scratch/original.json" "$bucket" "$profile" >"$scratch/desired.json"

jq -n --arg bucket "$bucket" --slurpfile config "$scratch/desired.json" '
  def create($kind; $name; $value):
    {address:($kind+"."+$name+"["+($bucket|@json)+"]"),type:$kind,mode:"managed",
      provider_name:"registry.opentofu.org/cloudflare/cloudflare",
      change:{actions:["create"],before:null,after:($value+{account_id:("a"*32),jurisdiction:"eu"})}};
  {format_version:"1.2",errored:false,variables:($config[0]|map_values({value:.})),resource_changes:[
    create("cloudflare_r2_bucket";"buckets";{name:$bucket}),
    create("cloudflare_r2_bucket_lock";"retention";{bucket_name:$bucket,
      rules:[{id:"account-removal-retention",prefix:"",enabled:true,condition:{type:"Age",max_age_seconds:2592000}}]})]}
' >"$scratch/plan.json"
age -r "$recipient" -o "$scratch/proposal/configuration.json.age" "$scratch/desired.json"
age -r "$recipient" -o "$scratch/proposal/plan.json.age" "$scratch/plan.json"
manifest="$scratch/proposal/manifest.json"
jq -n --arg source "$main" --argjson run "$plan_run" --arg state "$(state_hash "$scratch/before.json")" \
  --arg cfg "$(state_hash "$scratch/desired.json")" --arg cfg_cipher "$(state_hash "$scratch/proposal/configuration.json.age")" \
  --arg plan "$(state_hash "$scratch/plan.json")" --arg plan_cipher "$(state_hash "$scratch/proposal/plan.json.age")" '
  {schemaVersion:1,kind:"cloudflare-portal-journal-plan",sourceCommit:$source,sourceRun:$run,
    retainedStateSha256:$state,configurationPlaintextSha256:$cfg,configurationCiphertextSha256:$cfg_cipher,
    planPlaintextSha256:$plan,planCiphertextSha256:$plan_cipher,resourceCreates:2,resourceUpdates:0,resourceDeletes:0}
' >"$manifest"
receipt=$(state_hash "$manifest")
after_sha=$(state_hash "$scratch/after.json")

# Stubs supply fictional provider and GitHub replies. Every command outside
# these exact test routes is refused and no request can reach the network.
# shellcheck source=scripts/tests/provider-cli-fixture.shlib
source "$root/scripts/tests/provider-cli-fixture.shlib"
fixture_portal_tmpfs "$scratch/bin" /dev/shm/cloudflare-portal-journal-apply.XXXXXXXX
cat >"$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
[[ ${GH_TOKEN:-} == synthetic-github-workflow-token && ${GH_PROMPT_DISABLED:-} == 1 ]]
case "$*" in
  'api repos/devantler-tech/cloudflare/actions/runs/123456788')
    printf '%s\n' '{"id":123456788,"head_branch":"main","head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","repository":{"full_name":"devantler-tech/cloudflare"},"head_repository":{"full_name":"devantler-tech/cloudflare"},"event":"workflow_dispatch","path":".github/workflows/portal-journal-custody.yaml","actor":{"login":"devantler"},"triggering_actor":{"login":"devantler"},"run_attempt":1,"status":"completed","conclusion":"success"}'
    ;;
  'api repos/devantler-tech/cloudflare/actions/runs/123456789')
    printf '%s\n' '{"id":123456789,"head_branch":"main","head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","repository":{"full_name":"devantler-tech/cloudflare"},"head_repository":{"full_name":"devantler-tech/cloudflare"},"event":"workflow_dispatch","path":".github/workflows/portal-journal-plan.yaml","actor":{"login":"devantler"},"triggering_actor":{"login":"devantler"},"run_attempt":1,"status":"completed","conclusion":"success"}'
    ;;
  'run download 123456789 --repo devantler-tech/cloudflare --name encrypted-portal-journal-plan --dir '*)
    [[ $# == 9 && -d $9 ]]
    cp -- "$base/proposal/"* "$9/"
    ;;
  'run download 123456788 --repo devantler-tech/cloudflare --name encrypted-portal-journal-custody --dir '*)
    [[ $# == 9 && -d $9 ]]
    cp -R -- "$base/custody/"* "$9/"
    if [[ $(cat "$base/scenario") == replaced-custody ]]; then
      printf '\n' >>"$9/recovery/state.json.age"
    fi
    ;;
  'api repos/devantler-tech/cloudflare/commits/main --jq '*)
    if [[ $(cat "$base/scenario") == moved-main ]]; then
      printf '%s\n' 'ffffffffffffffffffffffffffffffffffffffff'
    else
      printf '%s\n' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    fi
    ;;
  *) exit 25 ;;
esac
SH
cat >"$scratch/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
source "$base/root/scripts/tests/provider-cli-fixture.shlib"
fixture_portal_curl_request synthetic-cloudflare-apply-token "$@"
printf '%s\n' "${curl_args[method]} ${curl_args[url]#"$prefix/"}" >>"$base/provider-calls"
case "${curl_args[method]} ${curl_args[url]}" in
  "GET $prefix/tokens/verify")
    printf '%s' '{"success":true,"errors":[],"result":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"active"}}' >"${curl_args[output]}"
    printf 200
    ;;
  "POST $prefix/r2/temp-access-credentials")
    jq -e '.permission=="object-read-write" and .prefixes==["cloudflare/"] and
      .bucket=="cloudflare-bootstrap-state" and .ttlSeconds==900' "${curl_args[request_body]}" >/dev/null
    jq -n '{success:true,errors:[],result:{accessKeyId:("a"*32),secretAccessKey:("b"*64),sessionToken:"SYNTHETIC_SESSION_TOKEN"}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/fixture-portal-journal")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    if cmp -s "$base/live.json" "$base/after.json"; then
      printf '%s' '{"success":true,"errors":[],"result":{"name":"fixture-portal-journal","jurisdiction":"eu","storage_class":"Standard"}}' >"${curl_args[output]}"
      printf 200
    else
      printf '%s' '{"success":false,"result":null,"errors":[{"code":10006}]}' >"${curl_args[output]}"
      printf 404
    fi
    ;;
  "GET $prefix/r2/buckets/fixture-portal-journal/lock")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    seconds=2592000
    if [[ $(cat "$base/scenario") == expired-lock ]]; then seconds=2591999; fi
    jq -n --argjson seconds "$seconds" '{success:true,errors:[],result:{rules:[{id:"account-removal-retention",enabled:true,prefix:"",condition:{type:"Age",maxAgeSeconds:$seconds}}]}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/fixture-portal-journal/lifecycle")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/platform-recovery" | "GET $prefix/r2/buckets/world-at-ruin-witness-discovery" | "GET $prefix/r2/buckets/portal-rehearsal-control")
    jurisdiction=default
    if [[ ${curl_args[url]} == */portal-rehearsal-control ]]; then
      [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
      jurisdiction=eu
    else
      [[ -z ${curl_args[header]} ]]
    fi
    if cmp -s "$base/live.json" "$base/after.json"; then
      jq -n --arg name "${curl_args[url]##*/}" --arg jurisdiction "$jurisdiction" \
        '{success:true,errors:[],result:{name:$name,jurisdiction:$jurisdiction,storage_class:"Standard"}}' >"${curl_args[output]}"
      printf 200
    else
      printf '%s' '{"success":false,"result":null,"errors":[{"code":10006}]}' >"${curl_args[output]}"
      printf 404
    fi
    ;;
  "GET $prefix/r2/buckets/platform-recovery/lock"|"GET $prefix/r2/buckets/world-at-ruin-witness-discovery/lock")
    [[ -z ${curl_args[header]} ]]
    if [[ $(cat "$base/scenario") == locked-recovery ]]; then
      printf '%s' '{"success":true,"errors":[],"result":{"rules":[{"id":"unreviewed","enabled":true,"prefix":"","condition":{"type":"Age","maxAgeSeconds":86400}}]}}' >"${curl_args[output]}"
    else
      printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"${curl_args[output]}"
    fi
    printf 200
    ;;
  "GET $prefix/r2/buckets/platform-recovery/lifecycle"|"GET $prefix/r2/buckets/world-at-ruin-witness-discovery/lifecycle")
    [[ -z ${curl_args[header]} ]]
    printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/world-at-ruin-witness-discovery/domains/managed")
    [[ -z ${curl_args[header]} ]]
    enabled=false
    if [[ $(cat "$base/scenario") == public-witness ]]; then enabled=true; fi
    jq -n --argjson enabled "$enabled" '{success:true,errors:[],result:{bucketId:"fixture-witness",enabled:$enabled}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/portal-rehearsal-control/lock")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    printf '%s' '{"success":true,"errors":[],"result":{"rules":[]}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/portal-rehearsal-control/lifecycle")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    case $(cat "$base/scenario") in
      control-omitted-lifecycle) result='{}' ;;
      control-null-lifecycle) result='{"rules":null}' ;;
      control-malformed-lifecycle) result='{"rules":[{}]}' ;;
      control-expiring-lifecycle) result='{"rules":[{"enabled":true,"deleteObjectsTransition":{"condition":{"type":"Age","maxAge":60}}}]}' ;;
      *) result='{"rules":[]}' ;;
    esac
    jq -nc --argjson result "$result" '{success:true,errors:[],result:$result}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/portal-rehearsal-control/domains/managed")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    enabled=false
    if [[ $(cat "$base/scenario") == public-control ]]; then enabled=true; fi
    jq -n --argjson enabled "$enabled" '{success:true,errors:[],result:{bucketId:"fixture-control",enabled:$enabled}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/portal-rehearsal-control/domains/custom")
    [[ ${curl_args[header]} == 'cf-r2-jurisdiction: eu' ]]
    domains='[]'
    if [[ $(cat "$base/scenario") == custom-control ]]; then domains='[{"domain":"example.invalid","enabled":true}]'; fi
    jq -n --argjson domains "$domains" '{success:true,errors:[],result:{domains:$domains}}' >"${curl_args[output]}"
    printf 200
    ;;
  "GET $prefix/r2/buckets/platform-recovery-rehearsal"*)
    [[ -z ${curl_args[header]} ]]
    case ${curl_args[url]#*"/buckets/platform-recovery-rehearsal"} in
      '') reply=fixture-bucket.json ;;
      /lock) reply=fixture-rules.json ;;
      /lifecycle) reply=fixture-default-multipart.json ;;
      /domains/managed) reply=fixture-managed.json ;;
      /domains/custom) reply=fixture-custom.json ;;
      *) exit 26 ;;
    esac
    cp -- "$base/$reply" "${curl_args[output]}"
    printf 200
    ;;
  'GET https://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.r2.cloudflarestorage.com/cloudflare-bootstrap-state/cloudflare/production.tfstate')
    expected=$(printf '%s\n' 'user = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' 'header = "x-amz-security-token: SYNTHETIC_SESSION_TOKEN"')
    [[ ${curl_args[signing]} == aws:amz:auto:s3 && ${curl_args[authorization]} == "$expected" ]]
    cp -- "$base/live.json" "${curl_args[output]}"
    printf 200
    ;;
  *) exit 26 ;;
esac
SH
cat >"$scratch/bin/tofu" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
[[ $1 == -chdir=* && -z ${GH_TOKEN:-} && -z ${TF_CLI_ARGS_plan:-} ]]
dir=${1#-chdir=}
shift
if [[ ${dir##*/} == local-state ]]; then
  [[ $* == 'state pull' && -z ${CLOUDFLARE_API_TOKEN:-} ]]
  jq . "$dir/terraform.tfstate"
  exit
fi
[[ ${AWS_ACCESS_KEY_ID:-} == aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa && ${AWS_SESSION_TOKEN:-} == SYNTHETIC_SESSION_TOKEN ]]
printf '%s\n' "$*" >>"$base/native-calls"
scenario=$(cat "$base/scenario")
case "$*" in
  'version -json')
    [[ -z ${CLOUDFLARE_API_TOKEN:-} ]]
    printf '%s\n' '{"terraform_version":"1.12.6"}'
    ;;
  'init -input=false -lockfile=readonly -no-color -backend-config='*)
    [[ -z ${CLOUDFLARE_API_TOKEN:-} ]]
    grep -Fxq 'use_lockfile = true' "${5#-backend-config=}"
    ;;
  'state pull')
    [[ -z ${CLOUDFLARE_API_TOKEN:-} ]]
    if [[ $scenario == stale-state && $(grep -c '^state pull$' "$base/native-calls") -eq 2 ]]; then
      cat "$base/stale.json"
    elif [[ $scenario == raw-custody || $scenario == canonical-custody || $scenario == mismatched-raw ]]; then
      if [[ $scenario == mismatched-raw ]]; then
        jq '.outputs.diverged={value:true}' "$base/live.json"
      else
        jq -S . "$base/live.json"
      fi
    elif [[ $scenario == reordered-checks || $scenario == reordered-recovery ]]; then
      # OpenTofu writes check results in map order, so two reads of one
      # state can list them differently. Alternate the order on each read.
      if (($(grep -c '^state pull$' "$base/native-calls") % 2)); then
        jq '.check_results |= (reverse | map(.objects |= reverse))' "$base/live.json"
      else
        cat "$base/live.json"
      fi
    elif [[ $scenario == changed-check ]]; then
      jq '.check_results[0].status = "fail"' "$base/live.json"
    else
      cat "$base/live.json"
    fi
    ;;
  'plan -input=false -lock-timeout=0s -no-color -out=portal-journal.tfplan')
    [[ ${CLOUDFLARE_API_TOKEN:-} == synthetic-cloudflare-apply-token ]]
    cmp -s "$base/desired.json" "$dir/production.auto.tfvars.json"
    touch "$dir/portal-journal.tfplan"
    ;;
  'show -json portal-journal.tfplan')
    [[ -z ${CLOUDFLARE_API_TOKEN:-} && -f $dir/portal-journal.tfplan ]]
    if [[ $scenario == unrelated-plan ]]; then
      jq '.resource_changes += [{address:"cloudflare_dns_record.unrelated",change:{actions:["update"]}}]' "$base/plan.json"
    else
      cat "$base/plan.json"
    fi
    ;;
  'apply -input=false -lock-timeout=0s -no-color portal-journal.tfplan')
    [[ ${CLOUDFLARE_API_TOKEN:-} == synthetic-cloudflare-apply-token && -f $dir/portal-journal.tfplan ]]
    case $scenario in
      unsaved-result) cp "$base/after.json" "$dir/errored.tfstate"; exit 1 ;;
      corrupt-unsaved-result) printf '{' >"$dir/errored.tfstate"; exit 1 ;;
    esac
    cp "$base/after.json" "$base/live.json"
    ;;
  'plan -input=false -detailed-exitcode -lock-timeout=0s -no-color')
    [[ ${CLOUDFLARE_API_TOKEN:-} == synthetic-cloudflare-apply-token ]]
    if [[ $scenario == drifted-recovery ]]; then exit 2; fi
    ;;
  *) exit 27 ;;
esac
SH
chmod +x "$scratch/bin/"*

printf '%s\n' custody-check >"$scratch/scenario"
custody_dispatch=(
  env -i PATH="$scratch/bin:$PATH" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main
  GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_ACTOR=devantler GITHUB_RUN_ATTEMPT=1
  RUNNER_ENVIRONMENT=github-hosted GITHUB_SHA="$main" GITHUB_RUN_ID="$custody_run"
  GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/portal-journal-custody.yaml@refs/heads/main
  CONFIRMATION=CHECK_PORTAL_JOURNAL_CUSTODY GH_TOKEN=synthetic-github-workflow-token OUTPUT_DIR="$scratch/custody"
)
if "${custody_dispatch[@]}" CONFIRMATION=APPLY_PORTAL_JOURNAL \
  bash "$root/scripts/check-portal-journal-custody.sh" "$scratch/root" >"$scratch/custody.out" 2>&1; then
  printf 'FAIL: admitted a custody check without confirmation\n' >&2
  exit 1
fi
[[ ! -e $scratch/custody ]]
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_CUSTODY=UNVERIFIED stage=dispatch' "$scratch/custody.out"
"${custody_dispatch[@]}" bash "$root/scripts/check-portal-journal-custody.sh" "$scratch/root" >"$scratch/custody.out" 2>&1
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_CUSTODY=VERIFIED provider_writes=0' "$scratch/custody.out"

run_phase() {
  local scenario=$1 phase=$2 digest=$3 object=$4
  local custody_id=$custody_run
  if [[ $scenario == missing-custody ]]; then custody_id=''; fi
  printf '%s\n' "$scenario" >"$scratch/scenario"
  cp "$object" "$scratch/live.json"
  : >"$scratch/native-calls"
  : >"$scratch/provider-calls"
  env -i PATH="$scratch/bin:$PATH" TF_CLI_ARGS_plan=-target=ignored \
    GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main GITHUB_REPOSITORY=devantler-tech/cloudflare \
    GITHUB_ACTOR=devantler GITHUB_RUN_ATTEMPT=1 RUNNER_ENVIRONMENT=github-hosted GITHUB_SHA="$main" GITHUB_RUN_ID="$apply_run" \
    GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/portal-journal-apply.yaml@refs/heads/main \
    CONFIRMATION=APPLY_PORTAL_JOURNAL JOURNAL_PHASE="$phase" PLAN_RUN_ID="$plan_run" PLAN_RECEIPT_SHA256="$digest" \
    CUSTODY_RUN_ID="$custody_id" \
    EXPECTED_STATE_SHA256="$after_sha" GH_TOKEN=synthetic-github-workflow-token \
    CLOUDFLARE_API_TOKEN=synthetic-cloudflare-apply-token CLOUDFLARE_PORTAL_JOURNAL_BUCKET=fixture-portal-journal R2_BUCKET_PROFILE="$profile" \
    CLOUDFLARE_BOOTSTRAP_CONFIGURATION="$(cat "$scratch/original.json")" OUTPUT_DIR="$scratch/$scenario" \
    bash "$root/scripts/apply-portal-journal.sh" "$scratch/root" >"$scratch/run.out" 2>&1
}

verify_capture() {
  local capture=$1 state=$2 configuration=$3
  bash "$root/scripts/check-state-recovery-package.sh" "$scratch/root" "$capture" --identity-file "$scratch/identity" >/dev/null
  age -d -i "$scratch/identity" "$capture/state.json.age" | cmp -s "$state" -
  age -d -i "$scratch/identity" "$capture/configuration.json.age" | cmp -s "$configuration" -
}

run_phase applied apply "$receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/applied/before" "$scratch/before.json" "$scratch/original.json"
verify_capture "$scratch/applied/after" "$scratch/after.json" "$scratch/desired.json"

require_refusal() {
  local stage=$1
  shift
  if run_phase "$@"; then
    printf 'FAIL: admitted %s\n' "$1" >&2
    exit 1
  fi
  grep -qx "CLOUDFLARE_PORTAL_JOURNAL_APPLY=UNVERIFIED stage=$stage" "$scratch/run.out" || {
    cat "$scratch/run.out" >&2
    exit 1
  }
}
require_no_apply() {
  if grep -q '^apply ' "$scratch/native-calls"; then
    printf 'FAIL: %s attempted an apply\n' "$(cat "$scratch/scenario")" >&2
    exit 1
  fi
}
require_refusal custody missing-custody apply "$receipt" "$scratch/before.json"
[[ ! -s $scratch/provider-calls && ! -s $scratch/native-calls ]]
require_refusal custody replaced-custody apply "$receipt" "$scratch/before.json"
[[ ! -s $scratch/provider-calls && ! -s $scratch/native-calls ]]
require_refusal plan-receipt unknown-receipt apply "$after_sha" "$scratch/before.json"
[[ ! -s $scratch/provider-calls && ! -s $scratch/native-calls ]]
require_refusal boundary unrelated-plan apply "$receipt" "$scratch/before.json"
require_no_apply
require_refusal state-current stale-state apply "$receipt" "$scratch/before.json"
require_no_apply
require_refusal source-current moved-main apply "$receipt" "$scratch/before.json"
require_no_apply
require_refusal retained-state mismatched-raw apply "$receipt" "$scratch/before.json"
require_no_apply
# Check results in another order are the same state; a changed result is not.
run_phase reordered-checks apply "$receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/reordered-checks/before" "$scratch/before.json" "$scratch/original.json"
verify_capture "$scratch/reordered-checks/after" "$scratch/after.json" "$scratch/desired.json"
require_refusal retained-state changed-check apply "$receipt" "$scratch/before.json"
require_no_apply
run_phase raw-custody apply "$receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/raw-custody/before" "$scratch/before.json" "$scratch/original.json"
verify_capture "$scratch/raw-custody/after" "$scratch/after.json" "$scratch/desired.json"
jq -c '.check_results |= (reverse | map(.objects |= reverse))' "$scratch/before.json" >"$scratch/reordered-state.json"
run_phase canonical-custody apply "$receipt" "$scratch/reordered-state.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/canonical-custody/before" "$scratch/reordered-state.json" "$scratch/original.json"
verify_capture "$scratch/canonical-custody/after" "$scratch/after.json" "$scratch/desired.json"
require_refusal apply unsaved-result apply "$receipt" "$scratch/before.json"
verify_capture "$scratch/unsaved-result/unsaved" "$scratch/after.json" "$scratch/desired.json"
verify_capture "$scratch/unsaved-result/after" "$scratch/before.json" "$scratch/desired.json"
require_refusal result-capture corrupt-unsaved-result apply "$receipt" "$scratch/before.json"
[[ ! -e $scratch/corrupt-unsaved-result/unsaved/manifest.json ]]
verify_capture "$scratch/corrupt-unsaved-result/after" "$scratch/before.json" "$scratch/desired.json"

run_phase recovered recover "$receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
verify_capture "$scratch/recovered/recovered" "$scratch/after.json" "$scratch/desired.json"
run_phase reordered-recovery recover "$receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
require_refusal recovered-state wrong-recovery recover "$receipt" "$scratch/stale.json"
require_no_apply
require_refusal live-protection expired-lock recover "$receipt" "$scratch/after.json"
require_no_apply
require_refusal convergence drifted-recovery recover "$receipt" "$scratch/after.json"
require_no_apply

# The platform recovery profile: the same guarded path adds one default-
# jurisdiction Standard bucket and requires it to carry no retention lock.
profile=platform-recovery
portal_journal_configuration "$scratch/root" "$scratch/original.json" platform-recovery "$profile" >"$scratch/desired.json"
jq -n --slurpfile config "$scratch/desired.json" '
  {format_version:"1.2",errored:false,variables:($config[0]|map_values({value:.})),resource_changes:[
    {address:"cloudflare_r2_bucket.buckets[\"platform-recovery\"]",type:"cloudflare_r2_bucket",mode:"managed",
      provider_name:"registry.opentofu.org/cloudflare/cloudflare",
      change:{actions:["create"],before:null,after:{name:"platform-recovery",account_id:("a"*32),
        jurisdiction:"default",storage_class:"Standard"}}}]}
' >"$scratch/plan.json"
refresh_proposal() {
  local creates=$1
  rm -f -- "$scratch/proposal/"*
  age -r "$recipient" -o "$scratch/proposal/configuration.json.age" "$scratch/desired.json"
  age -r "$recipient" -o "$scratch/proposal/plan.json.age" "$scratch/plan.json"
  jq -n --arg source "$main" --argjson run "$plan_run" --arg state "$(state_hash "$scratch/before.json")" \
    --arg cfg "$(state_hash "$scratch/desired.json")" --arg cfg_cipher "$(state_hash "$scratch/proposal/configuration.json.age")" \
    --arg plan "$(state_hash "$scratch/plan.json")" --arg plan_cipher "$(state_hash "$scratch/proposal/plan.json.age")" \
    --argjson creates "$creates" '
    {schemaVersion:1,kind:"cloudflare-portal-journal-plan",sourceCommit:$source,sourceRun:$run,
      retainedStateSha256:$state,configurationPlaintextSha256:$cfg,configurationCiphertextSha256:$cfg_cipher,
      planPlaintextSha256:$plan,planCiphertextSha256:$plan_cipher,resourceCreates:$creates,resourceUpdates:0,resourceDeletes:0}
  ' >"$manifest"
}
refresh_proposal 1
recovery_receipt=$(state_hash "$manifest")
run_phase recovery-applied apply "$recovery_receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
if grep -q 'r2/buckets/fixture-portal-journal' "$scratch/provider-calls"; then
  printf '%s\n' 'FAIL: the platform recovery apply addressed the journal bucket' >&2
  exit 1
fi
verify_capture "$scratch/recovery-applied/after" "$scratch/after.json" "$scratch/desired.json"
# A receipt for the journal profile cannot be reused for the recovery bucket.
require_refusal plan-receipt journal-receipt apply "$receipt" "$scratch/before.json"
run_phase recovery-recovered recover "$recovery_receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
verify_capture "$scratch/recovery-recovered/recovered" "$scratch/after.json" "$scratch/desired.json"
require_refusal live-protection locked-recovery recover "$recovery_receipt" "$scratch/after.json"
require_no_apply
printf '%s\n' 'PASS: the platform recovery bucket uses the same guarded apply and requires no retention lock.'

profile=witness-discovery
bucket=world-at-ruin-witness-discovery
portal_journal_configuration "$scratch/root" "$scratch/original.json" "$bucket" "$profile" >"$scratch/desired.json"
jq --arg bucket "$bucket" --slurpfile config "$scratch/desired.json" '
  .variables=($config[0]|map_values({value:.}))
  | .resource_changes[0].address = ("cloudflare_r2_bucket.buckets["+($bucket|@json)+"]")
  | .resource_changes[0].change.after.name=$bucket
  | .resource_changes += [{
      address:("cloudflare_r2_managed_domain.witness_discovery["+($bucket|@json)+"]"),
      type:"cloudflare_r2_managed_domain", mode:"managed", provider_name:"registry.opentofu.org/cloudflare/cloudflare",
      change:{actions:["create"],before:null,after:{bucket_name:$bucket,account_id:("a"*32),jurisdiction:"default",enabled:false}}
    }]
' "$scratch/plan.json" >"$scratch/witness-plan.json"
cp -- "$scratch/witness-plan.json" "$scratch/plan.json"
refresh_proposal 2
witness_receipt=$(state_hash "$manifest")
require_refusal plan-receipt journal-as-witness apply "$receipt" "$scratch/before.json"
require_no_apply
run_phase witness-applied apply "$witness_receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/witness-applied/after" "$scratch/after.json" "$scratch/desired.json"
run_phase witness-recovered recover "$witness_receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
verify_capture "$scratch/witness-recovered/recovered" "$scratch/after.json" "$scratch/desired.json"
require_refusal live-protection public-witness recover "$witness_receipt" "$scratch/after.json"
require_no_apply
printf '%s\n' 'PASS: the witness apply provisions only private discovery and the independent readback rejects a public URL.'

profile=portal-rehearsal-control
bucket=portal-rehearsal-control
jq '.r2_buckets["fixture-portal-journal"]={jurisdiction:"eu",storage_class:"Standard",retention_lock_days:30,account_removal_journal:true}' \
  "$scratch/original.json" >"$scratch/with-journal.json"
mv "$scratch/with-journal.json" "$scratch/original.json"
rm -rf -- "$scratch/root/recovery/backend-source" "$scratch/custody"
bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/root" "$scratch/before.json" "$scratch/original.json" \
  "$scratch/root/recovery/backend-source" "$main" "$plan_run" 2026-12-01T22:00:00Z >/dev/null
"${custody_dispatch[@]}" bash "$root/scripts/check-portal-journal-custody.sh" "$scratch/root" >"$scratch/custody.out" 2>&1
portal_journal_configuration "$scratch/root" "$scratch/original.json" "$bucket" "$profile" >"$scratch/desired.json"
jq --arg bucket "$bucket" --slurpfile config "$scratch/desired.json" '
  .variables=($config[0]|map_values({value:.}))
  | .resource_changes |= .[0:1]
  | .resource_changes[0].address = ("cloudflare_r2_bucket.buckets["+($bucket|@json)+"]")
  | .resource_changes[0].change.after |= (.name=$bucket | .jurisdiction="eu")
' "$scratch/witness-plan.json" >"$scratch/plan.json"
refresh_proposal 1
control_receipt=$(state_hash "$manifest")
run_phase control-applied apply "$control_receipt" "$scratch/before.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=apply' "$scratch/run.out"
[[ $(grep -c '^apply ' "$scratch/native-calls") -eq 1 ]]
verify_capture "$scratch/control-applied/after" "$scratch/after.json" "$scratch/desired.json"
run_phase control-recovered recover "$control_receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
verify_capture "$scratch/control-recovered/recovered" "$scratch/after.json" "$scratch/desired.json"
run_phase control-omitted-lifecycle recover "$control_receipt" "$scratch/after.json" || {
  cat "$scratch/run.out" >&2
  exit 1
}
grep -qx 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=recover' "$scratch/run.out"
require_no_apply
verify_capture "$scratch/control-omitted-lifecycle/recovered" "$scratch/after.json" "$scratch/desired.json"
for case_name in control-null-lifecycle control-malformed-lifecycle control-expiring-lifecycle; do
  require_refusal live-protection "$case_name" recover "$control_receipt" "$scratch/after.json"
  require_no_apply
done
require_refusal live-protection public-control recover "$control_receipt" "$scratch/after.json"
require_no_apply
require_refusal live-protection custom-control recover "$control_receipt" "$scratch/after.json"
require_no_apply
printf '%s\n' 'PASS: the control apply creates the EU bucket and recovery requires private managed and custom domain readback.'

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

jq --arg bucket "$fixture_bucket" '.r2_buckets[$bucket]={jurisdiction:"default",storage_class:"Standard"}' \
  "$scratch/original.json" >"$scratch/rehearsal-configuration.json"
rm -rf -- "$scratch/root/recovery/backend-source"
bash "$root/scripts/prepare-state-recovery-package.sh" "$scratch/root" "$scratch/after.json" \
  "$scratch/rehearsal-configuration.json" "$scratch/root/recovery/backend-source" "$main" "$apply_run" 2026-12-01T22:00:00Z >/dev/null
checkpoint=$(state_hash "$scratch/root/recovery/backend-source/manifest.json")
if [[ $(uname -s) != Linux ]]; then
  fixture_portal_tmpfs "$scratch/bin" /dev/shm/cloudflare-rehearsal-source.XXXXXXXX
  cat >"$scratch/bin/stat" <<'SH'
#!/usr/bin/env bash
if [[ $* == '-f -c %T /dev/shm' ]]; then
  printf '%s\n' tmpfs
else
  exec /usr/bin/stat "$@"
fi
SH
  chmod 700 "$scratch/bin/stat"
fi
verify_rehearsal() {
  PATH="$scratch/bin:$PATH" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main \
    GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_ACTOR=devantler GITHUB_RUN_ATTEMPT=1 GITHUB_SHA="$main" \
    GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/recovery-rehearsal-source-verify.yaml@refs/heads/main \
    RUNNER_ENVIRONMENT=github-hosted CONFIRMATION=VERIFY_REHEARSAL_SOURCE CHECKPOINT_SHA256="$1" \
    CLOUDFLARE_API_TOKEN=synthetic-cloudflare-apply-token CLOUDFLARE_BOOTSTRAP_CONFIGURATION="$2" \
    bash "$root/scripts/verify-recovery-rehearsal-source.sh" "$scratch/root"
}
: >"$scratch/provider-calls"
if verify_rehearsal "$receipt" "$(<"$scratch/rehearsal-configuration.json")" >"$scratch/verify.out" 2>&1 ||
  verify_rehearsal "$checkpoint" "$(<"$scratch/original.json")" >"$scratch/verify.out" 2>&1; then exit 1; fi
[[ ! -s $scratch/provider-calls ]]
verify_rehearsal "$checkpoint" "$(<"$scratch/rehearsal-configuration.json")" >"$scratch/verify.out"
grep -qx 'CLOUDFLARE_REHEARSAL_SOURCE=VERIFIED provider_writes=0' "$scratch/verify.out"
diff -u <(printf 'GET r2/buckets/%s%s\n' "$fixture_bucket" '' "$fixture_bucket" /lock \
  "$fixture_bucket" /lifecycle "$fixture_bucket" /domains/managed "$fixture_bucket" /domains/custom) "$scratch/provider-calls"
printf '%s\n' 'PASS: the existing rehearsal source admits the authenticated checkpoint and makes exactly five fixed GET requests.'
printf '%s\n' 'PASS: the protected journal apply verifies authority, preserves encrypted outcomes and independently proves recovery without another apply.'
