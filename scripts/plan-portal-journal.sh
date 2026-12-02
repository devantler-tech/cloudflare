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
# shellcheck source=scripts/portal-journal-plan-common.sh
source "$root/scripts/portal-journal-plan-common.sh"

stage=configuration
bucket=${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:-}
[[ -n ${CLOUDFLARE_BOOTSTRAP_CONFIGURATION:-} && ${#CLOUDFLARE_BOOTSTRAP_CONFIGURATION} -le 8388608 &&
  $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != cloudflare-bootstrap-state &&
  -n ${OUTPUT_DIR:-} && $OUTPUT_DIR == /* && ! -e $OUTPUT_DIR && ! -L $OUTPUT_DIR ]] || stop
for tool in jq curl age tofu timeout shasum findmnt; do command -v "$tool" >/dev/null 2>&1 || stop; done
[[ $(findmnt -n -o FSTYPE --target /dev/shm) == tmpfs ]] || stop
scratch=$(mktemp -d /dev/shm/cloudflare-portal-journal.XXXXXXXX)
mkdir "$scratch/home" "$scratch/remote" "$scratch/work" "$scratch/proposal"
recipient=$(state_recipient "$root")
printf '%s' "$CLOUDFLARE_BOOTSTRAP_CONFIGURATION" | backend_configuration_input >"$scratch/configuration.json"
unset CLOUDFLARE_BOOTSTRAP_CONFIGURATION CLOUDFLARE_PORTAL_JOURNAL_BUCKET
portal_journal_configuration "$root" "$scratch/configuration.json" "$bucket" >"$scratch/work/production.auto.tfvars.json" || stop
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
  status=$(request GET "r2/buckets/$bucket" "$scratch/bucket.json" --header 'cf-r2-jurisdiction: eu') || return 1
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
jq -n --arg parent "$parent" '{parentAccessKeyId:$parent,bucket:"cloudflare-bootstrap-state",permission:"object-read-only",ttlSeconds:900,prefixes:["cloudflare/"]}' >"$scratch/session-request.json"
unset parent
[[ $(request POST r2/temp-access-credentials "$scratch/session.json" --header 'Content-Type: application/json' --data-binary "@$scratch/session-request.json") == 200 ]] || stop
backend_session "$scratch/session.json" || stop

# Native calls are isolated from runner settings, plugins, and alternate endpoints.
native() (
  local mode=$1 dir=$2 name
  shift 2
  while IFS= read -r name; do [[ $name == PATH ]] || unset "$name"; done < <(compgen -e)
  export HOME="$scratch/home" TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1 AWS_EC2_METADATA_DISABLED=true
  case $mode in
    state)
      AWS_ACCESS_KEY_ID=$(jq -er .result.accessKeyId "$scratch/session.json")
      AWS_SECRET_ACCESS_KEY=$(jq -er .result.secretAccessKey "$scratch/session.json")
      AWS_SESSION_TOKEN=$(jq -er .result.sessionToken "$scratch/session.json")
      export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
      ;;
    provider) export CLOUDFLARE_API_TOKEN="$root_token" ;;
  esac
  timeout --kill-after=10s 240 tofu -chdir="$dir" "$@"
)

stage=source
for file in "$root"/*.tf "$root/.terraform.lock.hcl"; do
  [[ -f $file && ! -L $file && $file != *_override.tf && $file != */override.tf ]] || stop
  cp -- "$file" "$scratch/work/"
done
printf 'terraform {\n  backend "local" {}\n}\n' >"$scratch/work/backend_override.tf"
printf 'terraform {\n  required_version = "= 1.12.6"\n  backend "s3" {}\n}\n' >"$scratch/remote/main.tf"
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
use_lockfile = false
HCL
stage=runtime-version
native local "$scratch/work" version -json >"$scratch/version.json" 2>/dev/null || stop
jq -e '.terraform_version=="1.12.6"' "$scratch/version.json" >/dev/null 2>&1 || stop
stage=retained-state
native state "$scratch/remote" init -input=false -no-color -backend-config="$scratch/backend.hcl" >"$scratch/remote-init.log" 2>&1 || stop
native state "$scratch/remote" state pull >"$scratch/state.json" 2>"$scratch/state-pull.log" || stop
portal_journal_state "$root" "$scratch/state.json" || stop
cp -- "$scratch/state.json" "$scratch/work/terraform.tfstate"

stage=plan
native local "$scratch/work" init -input=false -lockfile=readonly -no-color >"$scratch/init.log" 2>&1 || stop
native provider "$scratch/work" plan -input=false -no-color -out=portal-journal.tfplan >"$scratch/plan.log" 2>&1 || stop
native local "$scratch/work" show -json portal-journal.tfplan >"$scratch/plan.json" 2>"$scratch/show.log" || stop
stage=boundary
[[ $(wc -c <"$scratch/plan.json") -le 16777216 ]] || stop
state_unique_json "$scratch/plan.json" || stop
jq -se --arg account "$account" --arg bucket "$bucket" -f "$root/scripts/check-portal-journal-plan.jq" "$scratch/plan.json" >/dev/null 2>&1 || stop
jq -e '[.resource_changes[] | select(.change.actions==["create"])] | length==2' "$scratch/plan.json" >/dev/null 2>&1 || stop

stage=recheck
native state "$scratch/remote" state pull >"$scratch/after.json" 2>"$scratch/after-pull.log" || stop
portal_journal_state "$root" "$scratch/after.json" || stop
cmp -s "$scratch/state.json" "$scratch/after.json" || stop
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
  --arg cfg "$config_digest" --arg cfgCipher "$config_cipher" --arg plan "$plan_digest" --arg planCipher "$plan_cipher" '
  {schemaVersion:1,kind:"cloudflare-portal-journal-plan",sourceCommit:$sha,sourceRun:$run,
    retainedStateSha256:$state,configurationPlaintextSha256:$cfg,configurationCiphertextSha256:$cfgCipher,
    planPlaintextSha256:$plan,planCiphertextSha256:$planCipher,resourceCreates:2,resourceUpdates:0,resourceDeletes:0}
' >"$scratch/proposal/manifest.json" || stop
mkdir -m 700 -- "$OUTPUT_DIR" || stop
output_created=true
cp -- "$scratch/proposal/configuration.json.age" "$scratch/proposal/plan.json.age" "$scratch/proposal/manifest.json" "$OUTPUT_DIR/" || stop
