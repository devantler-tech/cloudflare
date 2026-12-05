#!/usr/bin/env bash
# Pure input handling for the protected publication and retirement plans.
# shellcheck source=scripts/r2-backend-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/r2-backend-common.sh"

# The caller first authenticates the retained configuration through the
# protected backend path. Derive public settings from that private baseline
# and pass its original bytes through for retirement.
witness_trial_configuration() {
  local operation=$1 file=$2 name=world-at-ruin-witness-discovery
  [[ $operation == publish || $operation == retire ]] || return 1
  [[ -f $file && -s $file && ! -L $file && $(wc -c < "$file") -le 8388608 ]] || return 1
  state_unique_json "$file" && reviewed_buckets "$file" || return 1
  jq -e --arg name "$name" '.r2_buckets|has($name)' "$file" >/dev/null 2>&1 || return 1
  if [[ $operation == publish ]]; then
    jq -e --arg name "$name" '.r2_buckets[$name].witness_discovery_public=true' "$file"
  else
    cat -- "$file"
  fi
}

# The caller requests the managed-domain endpoint for the exact account and
# bucket. Refuse an ambiguous value, an unexpected public setting or an
# origin outside the fixed R2 development domain format.
witness_trial_managed_issuer() {
  local visibility=$1 file=$2 enabled
  case $visibility in
    private) enabled=false ;;
    public) enabled=true ;;
    *) return 1 ;;
  esac
  [[ -f $file && -s $file && ! -L $file && $(wc -c < "$file") -le 32768 ]] || return 1
  state_unique_json "$file" || return 1
  jq -er --argjson enabled "$enabled" '
    select(.success==true and (.errors==null or .errors==[]) and .result.enabled==$enabled)
    | .result.domain | strings
    | select(test("\\Apub-[0-9a-f]{32}\\.r2\\.dev\\z"))
    | "https://"+.
  ' "$file" 2>/dev/null
}
