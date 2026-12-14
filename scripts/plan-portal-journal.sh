#!/usr/bin/env bash
# Plan one portal journal against authenticated state. The live backend session
# can read state only, and the provider plan runs with a local state copy.
set +x
set -euo pipefail
umask 077

stage=dispatch scratch='' output_created=false
stop() { exit 2; }
finish() {
  local rc=$?
  if [[ -n $scratch ]]; then rm -rf -- "$scratch"; fi
  if ((rc != 0)); then
    if [[ $output_created == true ]]; then rm -rf -- "$OUTPUT_DIR"; fi
    printf 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=UNVERIFIED stage=%s\n' "$stage" >&2
    exit 2
  fi
  printf '%s\n' 'CLOUDFLARE_PORTAL_JOURNAL_PLAN=ENCRYPTED provider_writes=0'
}
trap finish EXIT
trap 'exit 2' INT TERM

[[ ${BASH_VERSINFO[0]} -ge 5 && $# == 1 && -d $1 && ! -L $1 &&
  ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
  ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_ACTOR:-} == devantler && ${GITHUB_RUN_ATTEMPT:-} == 1 &&
  ${RUNNER_ENVIRONMENT:-} == github-hosted && ${CONFIRMATION:-} == PLAN_PORTAL_JOURNAL &&
  ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/portal-journal-plan.yaml@refs/heads/main &&
  ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{5,15}$ ]] || stop
root=$1
# shellcheck source=scripts/portal-journal-plan-common.shlib
source "$root/scripts/portal-journal-plan-common.shlib"

stage=configuration
profile=${R2_BUCKET_PROFILE:-}
bucket_profile "$profile" || stop
bucket=$(bucket_profile_name "$profile" "${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:-}") || stop
jurisdiction=$(bucket_profile_jurisdiction "$profile") || stop
creates=$(bucket_profile_creates "$profile") || stop
# Only a bucket in a jurisdiction is addressed with the jurisdiction header.
jurisdiction_header=()
if [[ $jurisdiction != default ]]; then jurisdiction_header=(--header "cf-r2-jurisdiction: $jurisdiction"); fi
[[ -n ${CLOUDFLARE_BOOTSTRAP_CONFIGURATION:-} && ${#CLOUDFLARE_BOOTSTRAP_CONFIGURATION} -le 8388608 &&
  $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != cloudflare-bootstrap-state &&
  -n ${OUTPUT_DIR:-} && $OUTPUT_DIR == /* && ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR ]] || stop
if [[ -n ${DIAGNOSTIC_OUTPUT_DIR:-} ]]; then
  [[ $DIAGNOSTIC_OUTPUT_DIR == /* && $DIAGNOSTIC_OUTPUT_DIR != "$OUTPUT_DIR" &&
    ! -e $DIAGNOSTIC_OUTPUT_DIR && ! -L $DIAGNOSTIC_OUTPUT_DIR ]] || stop
fi
for tool in jq curl age tofu timeout shasum findmnt; do command -v "$tool" >/dev/null 2>&1 || stop; done
[[ $(findmnt -n -o FSTYPE --target /dev/shm) == tmpfs ]] || stop
scratch=$(mktemp -d /dev/shm/cloudflare-portal-journal.XXXXXXXX)
mkdir "$scratch/home" "$scratch/remote" "$scratch/work" "$scratch/proposal"
recipient=$(state_recipient "$root")
printf '%s' "$CLOUDFLARE_BOOTSTRAP_CONFIGURATION" | backend_configuration_input >"$scratch/configuration.json"
unset CLOUDFLARE_BOOTSTRAP_CONFIGURATION CLOUDFLARE_PORTAL_JOURNAL_BUCKET
portal_journal_configuration "$root" "$scratch/configuration.json" "$bucket" "$profile" >"$scratch/work/production.auto.tfvars.json" || stop
account=$(jq -er .account_id "$scratch/configuration.json")

stage=credential
root_token=${CLOUDFLARE_API_TOKEN:-}
unset CLOUDFLARE_API_TOKEN
[[ ${#root_token} -ge 20 && ${#root_token} -le 512 && $root_token =~ ^[A-Za-z0-9._~+/-]+=*$ ]] || stop

# Curl receives the credential through stdin. Provider replies stay on tmpfs.
request() {
  local method=$1 path=$2 output=$3
  shift 3
  printf 'header = "Authorization: Bearer %s"\n' "$root_token" |
    curl --disable --config - --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 10 --max-time 30 --max-filesize 32768 --silent \
      --request "$method" --output "$output" --write-out '%{http_code}' \
      --url "https://api.cloudflare.com/client/v4/accounts/$account/$path" "$@" 2>/dev/null
}

require_bucket_absence() {
  local status
  status=$(request GET "r2/buckets/$bucket" "$scratch/bucket.json" "${jurisdiction_header[@]}") || return 1
  [[ $status == 404 ]] && state_unique_json "$scratch/bucket.json" &&
    jq -e '.success==false and .result==null and (.errors|type=="array" and length>0 and all(.[]; .code==10006))' \
      "$scratch/bucket.json" >/dev/null 2>&1
}

stage='bucket-absence'
require_bucket_absence || stop
stage=session
[[ $(request GET tokens/verify "$scratch/parent.json") == 200 ]] || stop
state_unique_json "$scratch/parent.json" || stop
parent=$(jq -er 'select(.success==true and (.errors==null or .errors==[]) and .result.status=="active")
  | .result.id | strings | select(test("^[a-f0-9]{32}$"))' "$scratch/parent.json" 2>/dev/null) || stop
state_key=cloudflare/production.tfstate
jq -n --arg parent "$parent" --arg key "$state_key" '{parentAccessKeyId:$parent,bucket:"cloudflare-bootstrap-state",permission:"object-read-only",ttlSeconds:900,objects:[$key]}' >"$scratch/session-request.json"
unset parent
[[ $(request POST r2/temp-access-credentials "$scratch/session.json" --header 'Content-Type: application/json' --data-binary "@$scratch/session-request.json") == 200 ]] || stop
backend_session "$scratch/session.json" || stop

# Native calls are isolated from runner settings, plugins, and alternate endpoints.
native() (
  local mode=$1 dir=$2 name
  shift 2
  while IFS= read -r name; do [[ $name == PATH ]] || unset "$name"; done < <(compgen -e)
  export HOME="$scratch/home" TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1 AWS_EC2_METADATA_DISABLED=true
  if [[ $mode == provider ]]; then export CLOUDFLARE_API_TOKEN="$root_token"; fi
  timeout --kill-after=10s 240 tofu -chdir="$dir" "$@"
)

# Read just the state object. Backend discovery needs bucket listing, while
# OpenTofu can normalize an isolated local copy without any cloud credentials.
read_state() {
  local output=$1 raw="$scratch/remote/terraform.tfstate"
  stage=state-read
  portal_journal_get_state_object "$account" "$scratch/session.json" "$raw" || stop
  stage=state-parse
  state_unique_json "$raw" || stop
  native local "$scratch/remote" state pull >"$output" 2>"$scratch/state-pull.log" || stop
}

# Preserve only a consistent authenticated-encryption capture for independent
# diagnosis. An unregistered state cannot generate a proposal or authorize apply.
capture_state_conflict() {
  local verdict=$1
  if [[ -n ${DIAGNOSTIC_OUTPUT_DIR:-} ]]; then
    read_state "$scratch/conflict-recheck.json"
    stage='retained-capture-changed'
    cmp -s "$scratch/state-object.json" "$scratch/remote/terraform.tfstate" || stop
    stage='retained-capture'
    TMPDIR="$scratch" bash "$root/scripts/prepare-state-recovery-package.sh" "$root" "$scratch/state-object.json" \
      "$scratch/configuration.json" "$DIAGNOSTIC_OUTPUT_DIR" "$GITHUB_SHA" "$GITHUB_RUN_ID" \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1 || stop
  fi
  stage=$verdict
  stop
}

stage=source
for file in "$root"/*.tf "$root/.terraform.lock.hcl"; do
  [[ -f $file && ! -L $file && $file != *_override.tf && $file != */override.tf ]] || stop
  cp -- "$file" "$scratch/work/"
done
printf 'terraform {\n  backend "local" {}\n}\n' >"$scratch/work/backend_override.tf"
stage=runtime-version
native local "$scratch/work" version -json >"$scratch/version.json" 2>/dev/null || stop
jq -e '.terraform_version=="1.12.6"' "$scratch/version.json" >/dev/null 2>&1 || stop
read_state "$scratch/state.json"
cp -- "$scratch/remote/terraform.tfstate" "$scratch/state-object.json"
stage=retained-state
if ! portal_journal_state "$root" "$scratch/state.json"; then
  # A snapshot written by the backend can have different bytes from the
  # equivalent OpenTofu CLI serialization. Require an exact registered digest
  # in either representation and re-read the authoritative object later.
  if portal_journal_state "$root" "$scratch/state-object.json"; then
    cp -- "$scratch/state-object.json" "$scratch/state.json"
  elif jq -e --slurpfile retained "$root/recovery/backend-source/manifest.json" \
    '.lineage==$retained[0].lineage and .serial==$retained[0].serial' "$scratch/state.json" >/dev/null 2>&1; then
    capture_state_conflict retained-content
  else
    capture_state_conflict retained-generation
  fi
fi
cp -- "$scratch/state.json" "$scratch/work/terraform.tfstate"

stage=plan
native local "$scratch/work" init -input=false -lockfile=readonly -no-color >"$scratch/init.log" 2>&1 || stop
native provider "$scratch/work" plan -input=false -no-color -out=portal-journal.tfplan >"$scratch/plan.log" 2>&1 || stop
native local "$scratch/work" show -json portal-journal.tfplan >"$scratch/plan.json" 2>"$scratch/show.log" || stop
stage=boundary-size
[[ $(wc -c <"$scratch/plan.json") -le 16777216 ]] || stop
stage=boundary-json
state_unique_json "$scratch/plan.json" || stop
stage=boundary
if ! bucket_provision_plan "$root" "$profile" "$account" "$bucket" "$scratch/plan.json"; then
  if [[ $profile == witness-discovery ]]; then
    jq -rs --arg account "$account" --arg operation provision --arg diagnostics true \
      -f "$root/scripts/check-witness-discovery-plan.jq" "$scratch/plan.json" 2>/dev/null |
      while IFS= read -r reason; do
        printf 'CLOUDFLARE_WITNESS_PLAN_CHECK=FAILED check=%s\n' "$reason" >&2
      done || true
  fi
  stop
fi
stage=boundary-count
jq -e '[.resource_changes[] | select(.change.actions==["create"])] | length==$creates' --argjson creates "$creates" "$scratch/plan.json" >/dev/null 2>&1 || stop

read_state "$scratch/after.json"
stage=state-changed
cmp -s "$scratch/state-object.json" "$scratch/remote/terraform.tfstate" || stop
stage='bucket-recheck'
require_bucket_absence || stop
unset root_token account bucket

stage=package
desired="$scratch/work/production.auto.tfvars.json"
age -r "$recipient" -o "$scratch/proposal/configuration.json.age" "$desired" 2>/dev/null || stop
age -r "$recipient" -o "$scratch/proposal/plan.json.age" "$scratch/plan.json" 2>/dev/null || stop
state_digest=$(state_hash "$scratch/state.json") || stop
config_digest=$(state_hash "$desired") || stop
config_cipher=$(state_hash "$scratch/proposal/configuration.json.age") || stop
plan_digest=$(state_hash "$scratch/plan.json") || stop
plan_cipher=$(state_hash "$scratch/proposal/plan.json.age") || stop
for digest in "$state_digest" "$config_digest" "$config_cipher" "$plan_digest" "$plan_cipher"; do
  [[ $digest =~ ^[a-f0-9]{64}$ ]] || stop
done
jq -n --arg sha "$GITHUB_SHA" --argjson run "$GITHUB_RUN_ID" --arg state "$state_digest" \
  --arg cfg "$config_digest" --argjson creates "$creates" --arg cfgCipher "$config_cipher" --arg plan "$plan_digest" --arg planCipher "$plan_cipher" '
  {schemaVersion:1,kind:"cloudflare-portal-journal-plan",sourceCommit:$sha,sourceRun:$run,
    retainedStateSha256:$state,configurationPlaintextSha256:$cfg,configurationCiphertextSha256:$cfgCipher,
    planPlaintextSha256:$plan,planCiphertextSha256:$planCipher,resourceCreates:$creates,resourceUpdates:0,resourceDeletes:0}
' >"$scratch/proposal/manifest.json" || stop
mkdir -m 700 -- "$OUTPUT_DIR" || stop
output_created=true
cp -- "$scratch/proposal/configuration.json.age" "$scratch/proposal/plan.json.age" "$scratch/proposal/manifest.json" "$OUTPUT_DIR/" || stop
