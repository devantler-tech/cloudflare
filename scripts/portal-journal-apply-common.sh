#!/usr/bin/env bash
# shellcheck source=scripts/portal-journal-plan-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-journal-plan-common.sh"

# Accept a successful prerequisite dispatch from this exact protected source.
portal_journal_workflow_run() {
  local file=$1 source=$2 prerequisite=$3 apply_run=$4 path=$5
  [[ $source =~ ^[a-f0-9]{40}$ && $prerequisite =~ ^[1-9][0-9]{5,15}$ &&
    $apply_run =~ ^[1-9][0-9]{5,15}$ && $prerequisite != "$apply_run" &&
    -f $file && ! -L $file && $(wc -c <"$file") -le 1048576 ]] || return 1
  state_unique_json "$file" || return 1
  jq -e --arg source "$source" --arg run "$prerequisite" --arg path "$path" '
    (.id|tostring)==$run and .head_branch=="main" and .head_sha==$source and
    .repository.full_name=="devantler-tech/cloudflare" and .head_repository.full_name==.repository.full_name and
    .event=="workflow_dispatch" and .path==$path and
    .actor.login=="devantler" and .triggering_actor.login==.actor.login and .run_attempt==1 and
    .status=="completed" and .conclusion=="success"
  ' "$file" >/dev/null 2>&1
}

portal_journal_plan_run() {
  portal_journal_workflow_run "$@" .github/workflows/portal-journal-plan.yaml
}

# Verify the successful custody workflow's independent artifact readback,
# including the full ciphertext files currently retained in the signed tree.
portal_journal_custody_receipt() {
  local root=$1 directory=$2 source=$3 run=$4 file
  local retained="$1/recovery/backend-source" receipt="$2/receipt.json" digest
  [[ $source =~ ^[a-f0-9]{40}$ && $run =~ ^[1-9][0-9]{5,15}$ && -d $directory && ! -L $directory &&
    -f $receipt && ! -L $receipt && $(wc -c <"$receipt") -le 8192 ]] || return 1
  for file in manifest.json state.json.age configuration.json.age; do
    [[ -f $directory/recovery/$file && ! -L $directory/recovery/$file ]] || return 1
    cmp -s "$retained/$file" "$directory/recovery/$file" || return 1
  done
  bash "$root/scripts/check-state-recovery-package.sh" "$root" "$directory/recovery" >/dev/null 2>&1 || return 1
  digest=$(state_hash "$directory/recovery/manifest.json") || return 1
  state_unique_json "$receipt" || return 1
  jq -e --arg source "$source" --arg run "$run" --arg digest "$digest" '
    keys==["kind","retainedManifestSha256","schemaVersion","sourceCommit","sourceRun"] and
    .schemaVersion==1 and .kind=="cloudflare-portal-journal-custody" and .sourceCommit==$source and
    (.sourceRun|tostring)==$run and .retainedManifestSha256==$digest
  ' "$receipt" >/dev/null 2>&1
}

# Verify the selected manifest and both ciphertexts. The fresh configuration
# must match the proposal byte for byte before an apply can generate its plan.
portal_journal_plan_receipt() (
  local directory=$1 source=$2 run=$3 receipt=$4 retained=$5 desired=$6 creates=${7:-}
  local manifest="$directory/manifest.json" manifest_sha desired_sha configuration_cipher plan_cipher
  [[ $source =~ ^[a-f0-9]{40}$ && $run =~ ^[1-9][0-9]{5,15}$ &&
    $receipt =~ ^[a-f0-9]{64}$ && $retained =~ ^[a-f0-9]{64}$ && ($creates == 1 || $creates == 2) &&
    -d $directory && ! -L $directory && -f $manifest && ! -L $manifest &&
    $(wc -c <"$manifest") -le 8192 &&
    -f $desired && ! -L $desired && $(wc -c <"$desired") -le 8388608 ]] || return 1
  manifest_sha=$(state_hash "$manifest") || return 1
  [[ $manifest_sha == "$receipt" ]] && state_unique_json "$manifest" || return 1
  desired_sha=$(state_hash "$desired") || return 1
  jq -e --arg source "$source" --arg run "$run" --arg retained "$retained" --arg desired "$desired_sha" --argjson creates "$creates" '
    def digest: type=="string" and test("\\A[a-f0-9]{64}\\z");
    keys==["configurationCiphertextSha256","configurationPlaintextSha256","kind","planCiphertextSha256",
      "planPlaintextSha256","resourceCreates","resourceDeletes","resourceUpdates","retainedStateSha256",
      "schemaVersion","sourceCommit","sourceRun"] and
    .schemaVersion==1 and .kind=="cloudflare-portal-journal-plan" and
    .sourceCommit==$source and (.sourceRun|tostring)==$run and .retainedStateSha256==$retained and
    .configurationPlaintextSha256==$desired and
    all(.configurationCiphertextSha256,.planCiphertextSha256,.planPlaintextSha256; digest) and
    .resourceCreates==$creates and .resourceUpdates==0 and .resourceDeletes==0
  ' "$manifest" >/dev/null 2>&1 || return 1
  configuration_cipher=$(jq -er .configurationCiphertextSha256 "$manifest") || return 1
  plan_cipher=$(jq -er .planCiphertextSha256 "$manifest") || return 1
  state_cipher "$directory/configuration.json.age" "$configuration_cipher" >/dev/null 2>&1 || return 1
  state_cipher "$directory/plan.json.age" "$plan_cipher" >/dev/null 2>&1
)

# Use Cloudflare readback to establish the bucket's effective protections even
# when the desired OpenTofu configuration and its state agree. The journal must
# carry its 30-day lock. The recovery and witness buckets must permit their
# owners to remove objects. The provisioned witness and rehearsal control URLs
# must be disabled. The rehearsal control bucket has no custom domains.
portal_journal_live_protection() {
  local profile=$1 bucket=$2 properties=$3 lock=$4 lifecycle=$5 domain=${6:-} custom_domains=${7:-} file jurisdiction
  jurisdiction=$(bucket_profile_jurisdiction "$profile") || return 1
  for file in "$properties" "$lock" "$lifecycle"; do
    [[ -f $file && ! -L $file && $(wc -c <"$file") -le 32768 ]] || return 1
    state_unique_json "$file" || return 1
    jq -e '.success==true and (.errors==null or .errors==[]) and (.result|type=="object")' "$file" >/dev/null 2>&1 || return 1
  done
  jq -e --arg bucket "$bucket" --arg jurisdiction "$jurisdiction" \
    '.result | .name==$bucket and (.jurisdiction // "default")==$jurisdiction and .storage_class=="Standard"' \
    "$properties" >/dev/null 2>&1 || return 1
  if [[ $profile != portal-journal ]]; then
    jq -e '.result.rules | . == null or (type=="array" and length==0)' "$lock" >/dev/null 2>&1 || return 1
  else
    jq -e '.result.rules | type=="array" and length==1 and
      (.[0] | .id=="account-removal-retention" and .enabled==true and .prefix=="" and
        .condition.type=="Age" and .condition.maxAgeSeconds==2592000 and .condition.date==null)' \
      "$lock" >/dev/null 2>&1 || return 1
  fi
  if [[ $profile == witness-discovery || $profile == portal-rehearsal-control ]]; then
    [[ $bucket == "$(bucket_profile_name "$profile")" && -f $domain && ! -L $domain &&
      $(wc -c <"$domain") -le 32768 ]] || return 1
    state_unique_json "$domain" || return 1
    jq -e '.success==true and (.errors==null or .errors==[]) and .result.enabled==false' \
      "$domain" >/dev/null 2>&1 || return 1
  fi
  if [[ $profile == portal-rehearsal-control ]]; then
    [[ -f $custom_domains && ! -L $custom_domains && $(wc -c <"$custom_domains") -le 32768 ]] || return 1
    state_unique_json "$custom_domains" || return 1
    jq -e '.success==true and (.errors==null or .errors==[]) and .result.domains==[]' \
      "$custom_domains" >/dev/null 2>&1 || return 1
  fi
  jq -e '.result | (if has("rules") then .rules else [] end) |
    type=="array" and all(.[];
    (.enabled|type=="boolean") and (.enabled==false or .deleteObjectsTransition==null))' \
    "$lifecycle" >/dev/null 2>&1
}
