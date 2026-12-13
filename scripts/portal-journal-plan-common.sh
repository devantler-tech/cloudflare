#!/usr/bin/env bash
# shellcheck source=scripts/r2-backend-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/r2-backend-common.sh"

# Each reviewed bucket addition has a fixed profile: its declaration, its
# jurisdiction and the number of resources its plan creates. The portal
# journal's name is private. The other reviewed additions have fixed names.
bucket_profile() { bucket_profile_jurisdiction "${1:-}" >/dev/null; }
bucket_profile_jurisdiction() {
  case ${1:-} in portal-journal|portal-rehearsal-control) printf eu ;; platform-recovery|witness-discovery) printf default ;; *) return 1 ;; esac
}
bucket_profile_creates() {
  case ${1:-} in portal-journal|witness-discovery) printf 2 ;; platform-recovery|portal-rehearsal-control) printf 1 ;; *) return 1 ;; esac
}
bucket_profile_name() {
  local profile=$1 private=${2:-}
  case $profile in
    portal-journal) printf '%s' "$private" ;;
    platform-recovery|portal-rehearsal-control) printf '%s' "$profile" ;;
    witness-discovery) printf world-at-ruin-witness-discovery ;;
    *) return 1 ;;
  esac
}

# Derive the new bucket from the authenticated retained variables. The bucket
# name is the only new input, and the retained state bucket stays bound. The
# retained variables may already hold earlier reviewed additions; the result
# must still hold only reviewed additions (so never a second journal).
portal_journal_configuration() {
  local root=$1 file=$2 bucket=$3 profile=${4:-} derived
  bucket_profile "$profile" || return 1
  [[ $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != cloudflare-bootstrap-state ]] || return 1
  # Reserve the fixed names for their own profiles.
  if [[ $profile == portal-journal ]]; then
    [[ $bucket != platform-recovery && $bucket != portal-rehearsal-control && $bucket != world-at-ruin-witness-discovery ]] || return 1
  else
    [[ $bucket == "$(bucket_profile_name "$profile")" ]] || return 1
  fi
  backend_live_configuration "$root" "$file" || return 1
  derived=$(jq -e --arg bucket "$bucket" --arg profile "$profile" '
    select((.r2_buckets|has($bucket)|not) and (.r2_lifecycle_rules|has($bucket)|not))
    | .r2_buckets[$bucket] = (if $profile == "portal-journal" then
        {jurisdiction:"eu",storage_class:"Standard",retention_lock_days:30,account_removal_journal:true}
      elif $profile == "witness-discovery" then
        {jurisdiction:"default",storage_class:"Standard",witness_discovery_public:false}
      elif $profile == "portal-rehearsal-control" then
        {jurisdiction:"eu",storage_class:"Standard"}
      else
        {jurisdiction:"default",storage_class:"Standard"}
      end)
  ' "$file" 2>/dev/null) || return 1
  # jq ends its output with exactly one newline, which $(...) removed.
  reviewed_buckets <(printf '%s\n' "$derived") || return 1
  printf '%s\n' "$derived"
}

bucket_provision_plan() {
  local root=$1 profile=$2 account=$3 bucket=$4 plan=$5
  case $profile in
    witness-discovery)
      [[ $bucket == "$(bucket_profile_name "$profile")" ]] || return 1
      jq -se --arg account "$account" --arg operation provision \
        -f "$root/scripts/check-witness-discovery-plan.jq" "$plan"
      ;;
    portal-journal|platform-recovery|portal-rehearsal-control)
      jq -se --arg account "$account" --arg bucket "$bucket" --arg profile "$profile" \
        -f "$root/scripts/check-portal-journal-plan.jq" "$plan"
      ;;
    *) return 1 ;;
  esac >/dev/null 2>&1
}

# Verify the native state against the independently retained package. A shared
# lineage and serial alone cannot authenticate its resource contents.
portal_journal_state() {
  local root=$1 file=$2 package="$1/recovery/backend-source" expected actual
  [[ -f $file && ! -L $file && $(wc -c <"$file") -le 16777216 ]] || return 1
  bash "$root/scripts/check-state-recovery-package.sh" "$root" "$package" >/dev/null 2>&1 || return 1
  expected=$(jq -er .statePlaintextSha256 "$package/manifest.json") || return 1
  actual=$(state_hash "$file") || return 1
  [[ $actual =~ ^[a-f0-9]{64}$ && $actual == "$expected" ]] || return 1
  state_unique_json "$file"
}

# Read the single authoritative object. The validated credential reaches
# curl through stdin, and neither provider nor state output is printed.
portal_journal_get_state_object() {
  local account=$1 session=$2 output=$3 status
  [[ $account =~ ^[a-f0-9]{32}$ && ! -L $output ]] && backend_session "$session" || return 1
  status=$(jq -er '
    "user = \"\(.result.accessKeyId):\(.result.secretAccessKey)\"\nheader = \"x-amz-security-token: \(.result.sessionToken)\""
  ' "$session" |
    curl --disable --config - --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 10 --max-time 30 --max-filesize 16777216 --silent \
      --aws-sigv4 'aws:amz:auto:s3' --request GET --output "$output" --write-out '%{http_code}' \
      --url "https://$account.r2.cloudflarestorage.com/cloudflare-bootstrap-state/cloudflare/production.tfstate" 2>/dev/null) || return 1
  [[ $status == 200 && -s $output && $(wc -c <"$output") -le 16777216 ]]
}
