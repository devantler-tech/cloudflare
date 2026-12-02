#!/usr/bin/env bash
# shellcheck source=scripts/r2-backend-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/r2-backend-common.sh"

# Derive the new journal from the authenticated retained variables. The private
# bucket name is the only new input, and the retained state bucket stays bound.
portal_journal_configuration() {
  local root=$1 file=$2 bucket=$3
  [[ $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != cloudflare-bootstrap-state ]] || return 1
  backend_configuration "$root" "$file" || return 1
  jq -e --arg bucket "$bucket" '
    select((.r2_buckets|has($bucket)|not) and (.r2_lifecycle_rules|has($bucket)|not))
    | .r2_buckets[$bucket] = {
        jurisdiction:"eu",storage_class:"Standard",retention_lock_days:30,account_removal_journal:true
      }
  ' "$file" 2>/dev/null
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
