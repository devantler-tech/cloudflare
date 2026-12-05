#!/usr/bin/env bash
# Provision one separately reviewed R2 bucket addition (R2_BUCKET_PROFILE).
set +x
set -euo pipefail
umask 077
stage=dispatch scratch=''
stop() { exit 2; }
finish() {
  local rc=$?
  if [[ -n $scratch ]]; then rm -rf -- "$scratch"; fi
  if ((rc != 0)); then
    printf 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=UNVERIFIED stage=%s\n' "$stage" >&2
    exit 2
  fi
  printf 'CLOUDFLARE_PORTAL_JOURNAL_APPLY=VERIFIED phase=%s\n' "$JOURNAL_PHASE"
}
trap finish EXIT
trap 'exit 2' INT TERM
[[ ${BASH_VERSINFO[0]} -ge 5 && $# == 1 && -d $1 && ! -L $1 &&
  ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_ACTOR:-} == devantler && ${GITHUB_RUN_ATTEMPT:-} == 1 &&
  ${RUNNER_ENVIRONMENT:-} == github-hosted && ${CONFIRMATION:-} == APPLY_PORTAL_JOURNAL &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/portal-journal-apply.yaml@refs/heads/main &&
  ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ &&
  (${JOURNAL_PHASE:-} == apply || ${JOURNAL_PHASE:-} == recover) ]] || stop
root=$1
# shellcheck source=scripts/portal-journal-apply-common.sh
source "$root/scripts/portal-journal-apply-common.sh"

stage=configuration
profile=${R2_BUCKET_PROFILE:-}
bucket_profile "$profile" || stop
bucket=$(bucket_profile_name "$profile" "${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:-}") || stop
jurisdiction=$(bucket_profile_jurisdiction "$profile") || stop
creates=$(bucket_profile_creates "$profile") || stop
# Only a bucket in a jurisdiction is addressed with the jurisdiction header.
jurisdiction_header=()
if [[ $jurisdiction != default ]]; then jurisdiction_header=(--header "cf-r2-jurisdiction: $jurisdiction"); fi
[[ ${PLAN_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ && ${PLAN_RECEIPT_SHA256:-} =~ ^[a-f0-9]{64}$ &&
  -n ${GH_TOKEN:-} && -n ${CLOUDFLARE_BOOTSTRAP_CONFIGURATION:-} &&
  ${#CLOUDFLARE_BOOTSTRAP_CONFIGURATION} -le 8388608 &&
  $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != cloudflare-bootstrap-state &&
  -n ${OUTPUT_DIR:-} && $OUTPUT_DIR == /* && ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR ]] || stop
for tool in jq curl age tofu timeout shasum findmnt gh; do command -v "$tool" >/dev/null 2>&1 || stop; done
[[ $(findmnt -n -o FSTYPE --target /dev/shm) == tmpfs ]] || stop
scratch=$(mktemp -d /dev/shm/cloudflare-portal-journal-apply.XXXXXXXX)
mkdir "$scratch/home" "$scratch/work" "$scratch/proposal" "$scratch/custody" "$scratch/gh" "$scratch/local-state"
printf '%s' "$CLOUDFLARE_BOOTSTRAP_CONFIGURATION" | backend_configuration_input >"$scratch/original.json" || stop
unset CLOUDFLARE_BOOTSTRAP_CONFIGURATION CLOUDFLARE_PORTAL_JOURNAL_BUCKET
desired="$scratch/work/production.auto.tfvars.json"
portal_journal_configuration "$root" "$scratch/original.json" "$bucket" "$profile" >"$desired" || stop
account=$(jq -er .account_id "$scratch/original.json")
retained="$root/recovery/backend-source/manifest.json"
retained_sha=$(jq -er .statePlaintextSha256 "$retained")

stage=custody
unset GH_HOST GH_ENTERPRISE_HOST GH_ENTERPRISE_TOKEN GH_DEBUG GH_FORCE_TTY
export GH_CONFIG_DIR="$scratch/gh" GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_PAGER=cat
[[ ${CUSTODY_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ && $CUSTODY_RUN_ID != "$PLAN_RUN_ID" ]] || stop
gh api "repos/devantler-tech/cloudflare/actions/runs/$CUSTODY_RUN_ID" >"$scratch/custody-run.json" 2>/dev/null || stop
portal_journal_workflow_run "$scratch/custody-run.json" "$GITHUB_SHA" "$CUSTODY_RUN_ID" "$GITHUB_RUN_ID" \
  .github/workflows/portal-journal-custody.yaml || stop
gh run download "$CUSTODY_RUN_ID" --repo devantler-tech/cloudflare --name encrypted-portal-journal-custody \
  --dir "$scratch/custody" >/dev/null 2>&1 || stop
portal_journal_custody_receipt "$root" "$scratch/custody" "$GITHUB_SHA" "$CUSTODY_RUN_ID" || stop

stage='plan-receipt'
gh api "repos/devantler-tech/cloudflare/actions/runs/$PLAN_RUN_ID" >"$scratch/plan-run.json" 2>/dev/null || stop
portal_journal_plan_run "$scratch/plan-run.json" "$GITHUB_SHA" "$PLAN_RUN_ID" "$GITHUB_RUN_ID" || stop
gh run download "$PLAN_RUN_ID" --repo devantler-tech/cloudflare --name encrypted-portal-journal-plan \
  --dir "$scratch/proposal" >/dev/null 2>&1 || stop
portal_journal_plan_receipt "$scratch/proposal" "$GITHUB_SHA" "$PLAN_RUN_ID" "$PLAN_RECEIPT_SHA256" "$retained_sha" "$desired" "$creates" || stop

stage=credential
root_token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN
[[ ${#root_token} -ge 20 && ${#root_token} -le 512 && $root_token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop
request() {
  local method=$1 path=$2 output=$3
  shift 3
  printf 'header = "Authorization: Bearer %s"\n' "$root_token" |
    curl --disable --config - --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 10 --max-time 30 --max-filesize 32768 --silent \
      --request "$method" --output "$output" --write-out '%{http_code}' \
      --url "https://api.cloudflare.com/client/v4/accounts/$account/$path" "$@" 2>/dev/null
}
bucket_request() {
  request GET "r2/buckets/$bucket${1}" "$2" "${jurisdiction_header[@]}"
}
stage=session
[[ $(request GET tokens/verify "$scratch/token.json") == 200 ]] || stop
state_unique_json "$scratch/token.json" || stop
parent=$(jq -er 'select(.success==true and (.errors==null or .errors==[]) and .result.status=="active")
  | .result.id | strings | select(test("^[a-f0-9]{32}$"))' "$scratch/token.json" 2>/dev/null) || stop
jq -n --arg parent "$parent" '{parentAccessKeyId:$parent,bucket:"cloudflare-bootstrap-state",permission:"object-read-write",ttlSeconds:900,prefixes:["cloudflare/"]}' >"$scratch/session-request.json"
unset parent
new_session() {
  [[ $(request POST r2/temp-access-credentials "$scratch/session.json" --header 'Content-Type: application/json' --data-binary "@$scratch/session-request.json") == 200 ]] &&
    backend_session "$scratch/session.json"
}
new_session || stop

native() (
  local mode=$1 name
  shift
  while IFS= read -r name; do [[ $name == PATH ]] || unset "$name"; done < <(compgen -e)
  export HOME="$scratch/home" TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1 AWS_EC2_METADATA_DISABLED=true
  if [[ $mode != local ]]; then
    AWS_ACCESS_KEY_ID=$(jq -er .result.accessKeyId "$scratch/session.json")
    AWS_SECRET_ACCESS_KEY=$(jq -er .result.secretAccessKey "$scratch/session.json")
    AWS_SESSION_TOKEN=$(jq -er .result.sessionToken "$scratch/session.json")
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
  fi
  if [[ $mode == provider ]]; then export CLOUDFLARE_API_TOKEN="$root_token"; fi
  "$@"
)
tf() { native "$1" timeout --kill-after=10s 240 tofu -chdir="$scratch/work" "${@:2}"; }
# OpenTofu writes check results in map iteration order, so two reads of one
# state can list them differently. Compare them in a fixed order; every
# check result, status and message is still compared.
canonical_state() {
  local file=$1
  [[ -s $file && $(wc -c <"$file") -le 16777216 ]] && state_unique_json "$file" &&
    jq -ceS 'if (.check_results|type) == "array" then
        .check_results |= (map(if (.objects|type) == "array" then .objects |= sort_by(.object_addr) else . end)
          | sort_by(.object_kind, .config_addr))
      else . end' "$file" 2>/dev/null
}
require_same_state() {
  local raw=$1 normalized=$2
  cp -- "$raw" "$scratch/local-state/terraform.tfstate" || return 1
  native local timeout --kill-after=10s 30 tofu -chdir="$scratch/local-state" state pull >"$scratch/raw-decoded.json" 2>/dev/null || return 1
  canonical_state "$scratch/raw-decoded.json" >"$scratch/raw-canonical.json" || return 1
  cmp -s "$normalized" "$scratch/raw-canonical.json"
}
require_backend_matches_object() {
  local object=$1
  tf state state pull >"$scratch/native-current.json" 2>/dev/null || return 1
  canonical_state "$scratch/native-current.json" >"$scratch/native-current-canonical.json" || return 1
  require_same_state "$object" "$scratch/native-current-canonical.json"
}
capture() {
  TMPDIR="$scratch" bash "$root/scripts/prepare-state-recovery-package.sh" "$root" "$1" "$2" "$OUTPUT_DIR/$3" \
    "$GITHUB_SHA" "$GITHUB_RUN_ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1
}

stage=source
for file in "$root"/*.tf "$root/.terraform.lock.hcl"; do
  [[ -f $file && ! -L $file && $file != *_override.tf && $file != */override.tf ]] || stop
  cp -- "$file" "$scratch/work/"
done
cat >"$scratch/backend.hcl" <<HCL
bucket = "cloudflare-bootstrap-state"
key = "cloudflare/production.tfstate"
workspace_key_prefix = "cloudflare/workspaces"
region = "auto"
endpoints = { s3 = "https://$account.r2.cloudflarestorage.com" }
use_path_style = true
skip_credentials_validation = true
skip_region_validation = true
skip_requesting_account_id = true
skip_metadata_api_check = true
skip_s3_checksum = true
use_lockfile = true
HCL
stage=runtime-version
tf state version -json >"$scratch/version.json" 2>/dev/null || stop
jq -e '.terraform_version=="1.12.6"' "$scratch/version.json" >/dev/null 2>&1 || stop
stage=initialize
tf state init -input=false -lockfile=readonly -no-color -backend-config="$scratch/backend.hcl" >/dev/null 2>&1 || stop
mkdir -m 700 -- "$OUTPUT_DIR" || stop

if [[ $JOURNAL_PHASE == recover ]]; then
  unset GH_TOKEN GITHUB_TOKEN
  stage=recovered-state
  [[ ${EXPECTED_STATE_SHA256:-} =~ ^[a-f0-9]{64}$ ]] || stop
  portal_journal_get_state_object "$account" "$scratch/session.json" "$scratch/recovered.json" || stop
  recovered_sha=$(state_hash "$scratch/recovered.json") || stop
  [[ $recovered_sha == "$EXPECTED_STATE_SHA256" ]] || stop
  state_unique_json "$scratch/recovered.json" || stop
  jq -e --slurpfile retained "$retained" '.lineage==$retained[0].lineage and .serial>$retained[0].serial' "$scratch/recovered.json" >/dev/null 2>&1 || stop
  require_backend_matches_object "$scratch/recovered.json" || stop
  capture "$scratch/recovered.json" "$desired" recovered || stop
  stage=live-protection
  [[ $(bucket_request '' "$scratch/bucket.json") == 200 &&
    $(bucket_request /lock "$scratch/lock.json") == 200 &&
    $(bucket_request /lifecycle "$scratch/lifecycle.json") == 200 ]] || stop
  domain=''
  if [[ $profile == witness-discovery ]]; then
    domain="$scratch/managed-domain.json"
    [[ $(bucket_request /domains/managed "$domain") == 200 ]] || stop
  fi
  portal_journal_live_protection "$profile" "$bucket" "$scratch/bucket.json" "$scratch/lock.json" "$scratch/lifecycle.json" "$domain" || stop
  stage=convergence
  tf provider plan -input=false -detailed-exitcode -lock-timeout=0s -no-color >/dev/null 2>&1 || stop
  exit 0
fi

stage='retained-state'
tf state state pull >"$scratch/before.json" 2>/dev/null || stop
canonical_state "$scratch/before.json" >"$scratch/before-canonical.json" || stop
checkpoint="$scratch/before.json"
use_raw_state=false
if ! portal_journal_state "$root" "$checkpoint"; then
  # Authenticate the raw byte representation accepted by the planner. Its
  # isolated OpenTofu read must agree with the live backend used by apply.
  checkpoint="$scratch/before-raw.json"
  portal_journal_get_state_object "$account" "$scratch/session.json" "$checkpoint" || stop
  portal_journal_state "$root" "$checkpoint" || stop
  require_same_state "$checkpoint" "$scratch/before-canonical.json" || stop
  use_raw_state=true
fi
stage='bucket-absence'
[[ $(bucket_request '' "$scratch/bucket.json") == 404 ]] || stop
state_unique_json "$scratch/bucket.json" || stop
jq -e '.success==false and .result==null and (.errors|type=="array" and length>0 and all(.[]; .code==10006))' \
  "$scratch/bucket.json" >/dev/null 2>&1 || stop
stage=plan
tf provider plan -input=false -lock-timeout=0s -no-color -out=portal-journal.tfplan >/dev/null 2>&1 || stop
tf state show -json portal-journal.tfplan >"$scratch/native-plan.json" 2>/dev/null || stop
stage=boundary
[[ $(wc -c <"$scratch/native-plan.json") -le 16777216 ]] || stop
state_unique_json "$scratch/native-plan.json" || stop
bucket_provision_plan "$root" "$profile" "$account" "$bucket" "$scratch/native-plan.json" || stop
jq -e '[.resource_changes[] | select(.change.actions==["create"])] | length==$creates' --argjson creates "$creates" "$scratch/native-plan.json" >/dev/null 2>&1 || stop
stage=before-capture
capture "$checkpoint" "$scratch/original.json" before || stop
stage='session-refresh'
new_session || stop
stage='source-current'
main=$(gh api repos/devantler-tech/cloudflare/commits/main --jq 'select(.commit.verification.verified==true)|.sha' 2>/dev/null) || stop
[[ $main == "$GITHUB_SHA" ]] || stop
unset GH_TOKEN GITHUB_TOKEN
stage=state-current
tf state state pull >"$scratch/current.json" 2>/dev/null || stop
canonical_state "$scratch/current.json" >"$scratch/current-canonical.json" || stop
cmp -s "$scratch/before-canonical.json" "$scratch/current-canonical.json" || stop
if [[ $use_raw_state == true ]]; then
  portal_journal_get_state_object "$account" "$scratch/session.json" "$scratch/current-raw.json" || stop
  cmp -s "$checkpoint" "$scratch/current-raw.json" || stop
fi

stage=apply
apply_rc=0
# Send SIGINT to OpenTofu alone so it can retain state and release the lock.
native provider timeout --foreground -s INT 240 tofu -chdir="$scratch/work" apply \
  -input=false -lock-timeout=0s -no-color portal-journal.tfplan >/dev/null 2>&1 || apply_rc=$?
stage=result-capture
capture_failed=false
if [[ -f $scratch/work/errored.tfstate ]]; then
  capture "$scratch/work/errored.tfstate" "$desired" unsaved || capture_failed=true
fi
portal_journal_get_state_object "$account" "$scratch/session.json" "$scratch/after.json" || stop
capture "$scratch/after.json" "$desired" after || stop
[[ $capture_failed == false ]] || stop
stage=apply
[[ $apply_rc == 0 && ! -e $scratch/work/errored.tfstate ]] || stop
stage='result-state'
require_backend_matches_object "$scratch/after.json" || stop
