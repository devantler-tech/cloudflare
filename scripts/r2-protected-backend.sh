#!/usr/bin/env bash
# Native R2 backend operations for the protected storage workflows.
# Callers supply the authenticated account, private scratch and credential,
# and admit the complete saved plan before using the provider to apply it.

protected_backend_bind() {
  backend_root=$1
  backend_scratch=$2
  backend_account=$3
  backend_token=$4
}

request() {
  local method=$1 path=$2 output=$3
  shift 3
  printf 'header = "Authorization: Bearer %s"\n' "$backend_token" |
    curl --disable --config - --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 10 --max-time 30 --max-filesize 32768 --silent \
      --request "$method" --output "$output" --write-out '%{http_code}' \
      --url "https://api.cloudflare.com/client/v4/accounts/$backend_account/$path" "$@" 2>/dev/null
}

new_session() {
  [[ $(request POST r2/temp-access-credentials "$backend_scratch/session.json" --header 'Content-Type: application/json' --data-binary "@$backend_scratch/session-request.json") == 200 ]] &&
    backend_session "$backend_scratch/session.json"
}

protected_backend_session() {
  local permission=${1:-object-read-write} parent
  [[ $permission == object-read-write || $permission == object-read-only ]] || return 1
  [[ $(request GET tokens/verify "$backend_scratch/token.json") == 200 ]] || return 1
  state_unique_json "$backend_scratch/token.json" || return 1
  parent=$(jq -er 'select(.success==true and (.errors==null or .errors==[]) and .result.status=="active")
    | .result.id | strings | select(test("^[a-f0-9]{32}$"))' "$backend_scratch/token.json" 2>/dev/null) || return 1
  jq -n --arg parent "$parent" --arg permission "$permission" \
    '{parentAccessKeyId:$parent,bucket:"cloudflare-bootstrap-state",permission:$permission,ttlSeconds:900,prefixes:["cloudflare/"]}' >"$backend_scratch/session-request.json" || return 1
  unset parent
  new_session
}

native() (
  local mode=$1 name
  shift
  while IFS= read -r name; do [[ $name == PATH ]] || unset "$name"; done < <(compgen -e)
  export HOME="$backend_scratch/home" TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1 AWS_EC2_METADATA_DISABLED=true
  if [[ $mode != local ]]; then
    AWS_ACCESS_KEY_ID=$(jq -er .result.accessKeyId "$backend_scratch/session.json")
    AWS_SECRET_ACCESS_KEY=$(jq -er .result.secretAccessKey "$backend_scratch/session.json")
    AWS_SESSION_TOKEN=$(jq -er .result.sessionToken "$backend_scratch/session.json")
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
  fi
  if [[ $mode == provider ]]; then
    CLOUDFLARE_API_TOKEN="$backend_token" "$@"
  else
    "$@"
  fi
)
tf() { native "$1" timeout --kill-after=10s 240 tofu -chdir="$backend_scratch/work" "${@:2}"; }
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
  cp -- "$raw" "$backend_scratch/local-state/terraform.tfstate" || return 1
  native local timeout --kill-after=10s 30 tofu -chdir="$backend_scratch/local-state" state pull >"$backend_scratch/raw-decoded.json" 2>/dev/null || return 1
  canonical_state "$backend_scratch/raw-decoded.json" >"$backend_scratch/raw-canonical.json" || return 1
  cmp -s "$normalized" "$backend_scratch/raw-canonical.json"
}
require_backend_matches_object() {
  local object=$1
  tf state state pull >"$backend_scratch/native-current.json" 2>/dev/null || return 1
  canonical_state "$backend_scratch/native-current.json" >"$backend_scratch/native-current-canonical.json" || return 1
  require_same_state "$object" "$backend_scratch/native-current-canonical.json"
}
capture() {
  TMPDIR="$backend_scratch" bash "$backend_root/scripts/prepare-state-recovery-package.sh" "$backend_root" "$1" "$2" "$OUTPUT_DIR/$3" \
    "$GITHUB_SHA" "$GITHUB_RUN_ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1
}

protected_backend_initialize() {
  local file
  for file in "$backend_root"/*.tf "$backend_root/.terraform.lock.hcl"; do
    [[ -f $file && ! -L $file && $file != *_override.tf && $file != */override.tf ]] || return 1
    cp -- "$file" "$backend_scratch/work/" || return 1
  done
  cat >"$backend_scratch/backend.hcl" <<HCL || return 1
bucket = "cloudflare-bootstrap-state"
key = "cloudflare/production.tfstate"
workspace_key_prefix = "cloudflare/workspaces"
region = "auto"
endpoints = { s3 = "https://$backend_account.r2.cloudflarestorage.com" }
use_path_style = true
skip_credentials_validation = true
skip_region_validation = true
skip_requesting_account_id = true
skip_metadata_api_check = true
skip_s3_checksum = true
use_lockfile = true
HCL
  tf state version -json >"$backend_scratch/version.json" 2>/dev/null || return 1
  jq -e '.terraform_version=="1.12.6"' "$backend_scratch/version.json" >/dev/null 2>&1 || return 1
  tf state init -input=false -lockfile=readonly -no-color -backend-config="$backend_scratch/backend.hcl" >/dev/null 2>&1
}
