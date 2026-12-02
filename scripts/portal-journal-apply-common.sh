#!/usr/bin/env bash
# shellcheck source=scripts/portal-journal-plan-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-journal-plan-common.sh"

# Accept a successful dispatch of the planner from this exact protected source.
portal_journal_plan_run() {
  local file=$1 source=$2 plan_run=$3 apply_run=$4
  [[ $source =~ ^[a-f0-9]{40}$ && $plan_run =~ ^[1-9][0-9]{5,15}$ &&
    $apply_run =~ ^[1-9][0-9]{5,15}$ && $plan_run != "$apply_run" &&
    -f $file && ! -L $file && $(wc -c <"$file") -le 1048576 ]] || return 1
  state_unique_json "$file" || return 1
  jq -e --arg source "$source" --arg run "$plan_run" '
    (.id|tostring)==$run and .head_branch=="main" and .head_sha==$source and
    .repository.full_name=="devantler-tech/cloudflare" and .head_repository.full_name==.repository.full_name and
    .event=="workflow_dispatch" and .path==".github/workflows/portal-journal-plan.yaml" and
    .actor.login=="devantler" and .triggering_actor.login==.actor.login and .run_attempt==1 and
    .status=="completed" and .conclusion=="success"
  ' "$file" >/dev/null 2>&1
}

# Verify the selected manifest and both ciphertexts. The fresh configuration
# must match the proposal byte for byte before an apply can generate its plan.
portal_journal_plan_receipt() (
  local directory=$1 source=$2 run=$3 receipt=$4 retained=$5 desired=$6
  local manifest="$directory/manifest.json" manifest_sha desired_sha configuration_cipher plan_cipher
  [[ $source =~ ^[a-f0-9]{40}$ && $run =~ ^[1-9][0-9]{5,15}$ &&
    $receipt =~ ^[a-f0-9]{64}$ && $retained =~ ^[a-f0-9]{64}$ &&
    -d $directory && ! -L $directory && -f $manifest && ! -L $manifest &&
    $(wc -c <"$manifest") -le 8192 &&
    -f $desired && ! -L $desired && $(wc -c <"$desired") -le 8388608 ]] || return 1
  manifest_sha=$(state_hash "$manifest") || return 1
  [[ $manifest_sha == "$receipt" ]] && state_unique_json "$manifest" || return 1
  desired_sha=$(state_hash "$desired") || return 1
  jq -e --arg source "$source" --arg run "$run" --arg retained "$retained" --arg desired "$desired_sha" '
    def digest: type=="string" and test("\\A[a-f0-9]{64}\\z");
    keys==["configurationCiphertextSha256","configurationPlaintextSha256","kind","planCiphertextSha256",
      "planPlaintextSha256","resourceCreates","resourceDeletes","resourceUpdates","retainedStateSha256",
      "schemaVersion","sourceCommit","sourceRun"] and
    .schemaVersion==1 and .kind=="cloudflare-portal-journal-plan" and
    .sourceCommit==$source and (.sourceRun|tostring)==$run and .retainedStateSha256==$retained and
    .configurationPlaintextSha256==$desired and
    all(.configurationCiphertextSha256,.planCiphertextSha256,.planPlaintextSha256; digest) and
    .resourceCreates==2 and .resourceUpdates==0 and .resourceDeletes==0
  ' "$manifest" >/dev/null 2>&1 || return 1
  configuration_cipher=$(jq -er .configurationCiphertextSha256 "$manifest") || return 1
  plan_cipher=$(jq -er .planCiphertextSha256 "$manifest") || return 1
  state_cipher "$directory/configuration.json.age" "$configuration_cipher" >/dev/null 2>&1 || return 1
  state_cipher "$directory/plan.json.age" "$plan_cipher" >/dev/null 2>&1
)

# Use Cloudflare readback to establish the bucket's effective protections even
# when the desired OpenTofu configuration and its state agree.
portal_journal_live_protection() {
  local bucket=$1 properties=$2 lock=$3 lifecycle=$4 file
  for file in "$properties" "$lock" "$lifecycle"; do
    [[ -f $file && ! -L $file && $(wc -c <"$file") -le 32768 ]] || return 1
    state_unique_json "$file" || return 1
    jq -e '.success==true and (.errors==null or .errors==[]) and (.result|type=="object")' "$file" >/dev/null 2>&1 || return 1
  done
  jq -e --arg bucket "$bucket" '.result | .name==$bucket and .jurisdiction=="eu" and .storage_class=="Standard"' \
    "$properties" >/dev/null 2>&1 || return 1
  jq -e '.result.rules | type=="array" and length==1 and
    (.[0] | .id=="account-removal-retention" and .enabled==true and .prefix=="" and
      .condition.type=="Age" and .condition.maxAgeSeconds==2592000 and .condition.date==null)' \
    "$lock" >/dev/null 2>&1 || return 1
  jq -e '.result.rules | type=="array" and all(.[];
    (.enabled|type=="boolean") and (.enabled==false or .deleteObjectsTransition==null))' \
    "$lifecycle" >/dev/null 2>&1
}
