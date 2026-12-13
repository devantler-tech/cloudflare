#!/usr/bin/env bash
# Pure validation shared by the confirmed backend proof and its negative tests.
# shellcheck source=scripts/state-recovery-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/state-recovery-common.sh"
# gh trims final line endings from stdin secrets. Restore only a missing native
# JSON capture LF; authentication still requires the full reviewed byte digest.
backend_configuration_input() {
  jq -Rsje 'if endswith("\n") then . else . + "\n" end'
}
# Bind private configuration bytes to the reviewed encrypted capture before
# deriving any provider account or backend destination from those values.
retained_backend_configuration() {
  local root=$1 file=$2 package="$1/recovery/backend-source"
  [[ -f "$file" && ! -L "$file" && $(wc -c < "$file") -le 8388608 ]] || return 1
  bash "$root/scripts/check-state-recovery-package.sh" "$root" "$package" >/dev/null 2>&1 || return 1
  [[ $(state_hash "$file") == "$(jq -er .configurationPlaintextSha256 "$package/manifest.json")" ]] || return 1
  state_unique_json "$file" || return 1
  jq -e '
    keys==["account_id","account_tokens","dns_records","r2_buckets","r2_lifecycle_rules","zone_name"] and
    (.account_id|type=="string" and test("^[a-f0-9]{32}$")) and (.r2_buckets|type=="object")
  ' "$file" >/dev/null 2>&1
}
# Keep bootstrap and migration bound to the reviewed original storage scope.
backend_configuration() {
  retained_backend_configuration "$1" "$2" &&
    jq -e '(.r2_buckets|keys)==["cloudflare-bootstrap-state"]' "$2" >/dev/null 2>&1
}
# The buckets a configuration may hold beside the state bucket: the reviewed
# additions only. At most one EU account-removal journal with its 30-day lock
# and no object expiration, and at most the platform recovery bucket in the
# default jurisdiction, Standard class, with no lock, location hint or
# lifecycle rule. The dedicated witness bucket follows those same storage
# settings and is retained with its development URL disabled. The rehearsal
# control bucket uses the unlocked Standard settings in the EU jurisdiction.
reviewed_buckets() {
  jq -e '
    . as $c
    | def unlocked_standard($name; $jurisdiction):
        ($c.r2_buckets[$name] |
          .jurisdiction==$jurisdiction and (.storage_class//"Standard")=="Standard" and .location==null
          and .retention_lock_days==null and (.account_removal_journal//false)==false)
        and $c.r2_lifecycle_rules[$name]==null;
    ($c.r2_buckets|keys) as $buckets
    | ($buckets-["cloudflare-bootstrap-state","platform-recovery","portal-rehearsal-control","world-at-ruin-witness-discovery"]) as $journals
    | ($c.r2_buckets|has("cloudflare-bootstrap-state"))
    and all($c.r2_buckets[]; .witness_discovery_public==null or .witness_discovery_public==false)
    and ($journals|length)<=1
    and all($journals[]; . as $name
      | ($name|test("\\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\\z"))
      and ($c.r2_buckets[$name]|.jurisdiction=="eu" and .account_removal_journal==true and .retention_lock_days==30)
      and ($c.r2_lifecycle_rules[$name]|
        .==null or (type=="array" and all(.[]; .enabled==false or .delete_objects_after_days==null))))
    and (($c.r2_buckets|has("platform-recovery")|not) or unlocked_standard("platform-recovery"; "default"))
    and (($c.r2_buckets|has("portal-rehearsal-control")|not) or
      (($journals|length)==1 and unlocked_standard("portal-rehearsal-control"; "eu")))
    and (($c.r2_buckets|has("world-at-ruin-witness-discovery")|not) or unlocked_standard("world-at-ruin-witness-discovery"; "default"))
  ' "$1" >/dev/null 2>&1
}
# The live DNS workflow and the reviewed bucket additions may read a retained
# configuration after additions are provisioned. The DNS plan guard still
# limits its writes to DNS resources; an addition's plan guard to its bucket.
backend_live_configuration() {
  retained_backend_configuration "$1" "$2" && reviewed_buckets "$2"
}
# Decode one captured state through stdin. Base64 avoids transport trimming;
# the registered full byte digest remains mandatory before producing a file.
backend_migration_state() (
  set -euo pipefail
  local migration_root=$1 migration_configuration=$2 migration_output=$3 migration_private
  [[ ! -e "$migration_output" && ! -L "$migration_output" ]] || return 1
  backend_configuration "$migration_root" "$migration_configuration" || return 1
  migration_private=$(mktemp -d)
  trap 'rm -rf "$migration_private"' EXIT
  # Bound the input before buffering it; no partial accepted file is exposed.
  head -c 49153 > "$migration_private/input"
  [[ $(wc -c < "$migration_private/input") -le 49152 ]] || return 1
  jq -Rsje 'select(length>0 and test("^[A-Za-z0-9+/]*={0,2}$")) |
    . as $encoded | @base64d | select((@base64)==$encoded)' "$migration_private/input" > "$migration_private/state.json" 2>/dev/null || return 1
  [[ $(state_hash "$migration_private/state.json") == "$(jq -er .statePlaintextSha256 "$migration_root/recovery/backend-source/manifest.json")" ]] || return 1
  state_payloads "$migration_private/state.json" "$migration_configuration"
  (set -o noclobber; cat "$migration_private/state.json" > "$migration_output") 2>/dev/null || return 1
)
# Require an actual successful first-attempt proof from this same reviewed main.
backend_proof_run() {
  local proof_file=$1 proof_source=$2 proof_id=$3 migration_id=$4
  [[ $proof_source =~ ^[a-f0-9]{40}$ && $proof_id =~ ^[1-9][0-9]{5,15}$ &&
    $migration_id =~ ^[1-9][0-9]{5,15}$ && $proof_id != "$migration_id" &&
    -f $proof_file && ! -L $proof_file && $(wc -c < "$proof_file") -le 1048576 ]] || return 1
  state_unique_json "$proof_file" || return 1
  jq -e --arg source "$proof_source" --arg run "$proof_id" '
    (.id|tostring)==$run and .head_sha==$source and .head_branch=="main" and
    .event=="workflow_dispatch" and .path==".github/workflows/state-backend-proof.yaml" and
    .actor.login=="devantler" and .run_attempt==1 and
    .status=="completed" and .conclusion=="success"
  ' "$proof_file" >/dev/null 2>&1
}
# Admit only one unambiguous, bounded native temporary-credential response.
# Reject missing/extra fields and unsafe header characters without printing it.
backend_session() {
  local file=$1
  [[ -f "$file" && ! -L "$file" && $(wc -c < "$file") -le 32768 ]] || return 1
  state_unique_json "$file" || return 1
  jq -e '
    .success==true and (.errors==null or .errors==[]) and
    (.result|keys)==["accessKeyId","secretAccessKey","sessionToken"] and
    (.result.accessKeyId|type=="string" and test("^[a-f0-9]{32}$")) and
    (.result.secretAccessKey|type=="string" and test("^[a-f0-9]{64}$")) and
    (.result.sessionToken|type=="string" and length>=16 and length<=6144 and test("^[A-Za-z0-9._~+/=-]+$"))
  ' "$file" >/dev/null 2>&1
}
