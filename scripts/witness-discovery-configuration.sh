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

# Establish continuity between two native state captures within this trial.
# Only the caller-authenticated baseline and the matching live origin may
# establish the authority for a toggle. Readback permits just that state
# change and a new serial, keeping any other change a custody conflict.
witness_trial_state_transition() {
  local operation=$1 account=$2 issuer=$3 previous=$4 current=$5 enabled file
  case $operation in
    publish) enabled=true ;;
    retire) enabled=false ;;
    *) return 1 ;;
  esac
  [[ $account =~ ^[a-f0-9]{32}$ && $issuer =~ ^https://pub-[0-9a-f]{32}\.r2\.dev$ ]] || return 1
  for file in "$previous" "$current"; do
    [[ -f $file && -s $file && ! -L $file && $(wc -c < "$file") -le 16777216 ]] || return 1
    state_unique_json "$file" || return 1
  done
  jq -e --arg account "$account" --arg domain "${issuer#https://}" --argjson enabled "$enabled" \
    --slurpfile before "$previous" '
      def native:
        .version==4 and (.serial|type=="number" and .>=0 and .<9007199254740992 and .==floor)
        and (.lineage|type=="string" and length==36) and (.resources|type=="array");
      def witness_domain:
        .mode=="managed" and .type=="cloudflare_r2_managed_domain" and .name=="witness_discovery"
        and .module==null and .provider=="provider[\"registry.opentofu.org/cloudflare/cloudflare\"]";
      def witness_attributes:
        .instances|type=="array" and length==1 and (.[0] |
          .index_key=="world-at-ruin-witness-discovery" and .deposed==null and
          (.attributes | .account_id==$account and .bucket_name=="world-at-ruin-witness-discovery" and
            .jurisdiction=="default" and .domain==$domain and .enabled==($enabled|not)));
      # The CLI can emit check results in a different order between pulls.
      def canonical_checks:
        if (.check_results|type)=="array" then
          .check_results |= (map(if (.objects|type)=="array" then .objects |= sort_by(.object_addr) else . end)
            | sort_by(.object_kind,.config_addr))
        else . end;
      . as $after | $before[0] as $prior
      | ($prior|native) and ($after|native) and $after.serial>$prior.serial
      and ([$prior.resources[]|select(witness_domain)] | length==1 and (.[0]|witness_attributes))
      and (($prior | .serial=$after.serial
        | (.resources[]|select(witness_domain)|.instances[0].attributes.enabled)=$enabled
        | canonical_checks) == ($after|canonical_checks))
    ' "$current" >/dev/null 2>&1
}
