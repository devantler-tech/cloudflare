#!/usr/bin/env bash
# Authorize an exact Platform rehearsal, then return encrypted R2 sessions.
set +x
set -euo pipefail
umask 077
github_token=${GH_TOKEN:-}
provider_token=${CLOUDFLARE_API_TOKEN:-}
journal_bucket=${CLOUDFLARE_PORTAL_JOURNAL_BUCKET:-}
unset GH_TOKEN CLOUDFLARE_API_TOKEN CLOUDFLARE_PORTAL_JOURNAL_BUCKET
fail() {
  printf 'PORTAL_REHEARSAL_ISSUER=UNVERIFIED stage=%s\n' "$1" >&2
  exit 2
}

# shellcheck source=scripts/portal-rehearsal-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-rehearsal-session-common.shlib"

[[ $# == 1 && ($1 == admit || $1 == issue) ]] || fail command
mode=$1
rehearsal_dispatch || fail dispatch
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" && ${RUNNER_TEMP:-} == /* &&
-d $RUNNER_TEMP && ! -L $RUNNER_TEMP ]] || fail source
unset CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
[[ ${#github_token} -ge 20 && ${#github_token} -le 1024 &&
  $github_token =~ ^[A-Za-z0-9_]+$ ]] || fail github-authorization
if [[ $mode == admit && -n $provider_token ]]; then fail provider-before-admission; fi
scratch=$(mktemp -d "$RUNNER_TEMP/portal-issuer.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 2' HUP INT TERM
authorization="$RUNNER_TEMP/portal-rehearsal-authorization.json"
output="$RUNNER_TEMP/portal-rehearsal-sessions.age"

github_read() {
  local url=$1 file=$2
  printf 'header = "Authorization: Bearer %s"\n' "$github_token" |
    curl --disable --config - --fail --silent --proto '=https' --noproxy '*' --max-redirs 0 \
      --header 'Accept: application/vnd.github+json' --header 'X-GitHub-Api-Version: 2026-03-10' \
      --connect-timeout 5 --max-time 12 --max-filesize 1048576 --output "$file" --url "$url" 2>/dev/null
}

platform_api="https://api.github.com/repos/$rehearsal_platform_repository"
request_name=portal-rehearsal-authorization
get_platform_head() {
  github_read "$platform_api/actions/runs/$PLATFORM_RUN" "$scratch/run.json" &&
    rehearsal_platform_head "$scratch/run.json" "$PLATFORM_RUN"
}

platform_head=$(get_platform_head) || fail platform-run
if [[ $mode == admit ]]; then
  [[ ! -e $authorization && ! -L $authorization && -f ${GITHUB_OUTPUT:-} ]] || fail authorization-output
  github_read "$platform_api/commits/$platform_head" "$scratch/commit.json" || fail platform-signature
  state_unique_json "$scratch/commit.json" || fail platform-signature
  jq -e --arg head "$platform_head" '.sha==$head and .commit.verification.verified==true and
    .commit.verification.reason=="valid"' "$scratch/commit.json" >/dev/null 2>&1 || fail platform-signature

  count=''
  for ((attempt = 0; attempt < 12; attempt++)); do
    github_read "$platform_api/actions/runs/$PLATFORM_RUN/artifacts?per_page=2&name=$request_name" \
      "$scratch/artifacts.json" || fail artifact-list
    state_unique_json "$scratch/artifacts.json" || fail artifact-list
    count=$(jq -er 'select((.artifacts|type)=="array" and
      (.total_count|type)=="number" and .total_count==(.artifacts|length)) | .total_count' \
      "$scratch/artifacts.json" 2>/dev/null) || fail artifact-list
    [[ $count == 0 ]] || break
    sleep 5
  done
  [[ $count == 1 ]] || fail artifact-count
  artifact=$(jq -er --arg name "$request_name" --arg head "$platform_head" \
    --arg run "$PLATFORM_RUN" --argjson repo "$rehearsal_platform_repo_id" '
      .artifacts[0] | select(.name==$name and .expired==false and
        (.size_in_bytes|type=="number" and floor==. and .>0 and .<=32768) and
        (.workflow_run.id|tostring)==$run and .workflow_run.head_sha==$head and
        .workflow_run.repository_id==$repo and .workflow_run.head_repository_id==$repo and
        (.id|tostring|test("\\A[1-9][0-9]{6,15}\\z")) and
        (.digest|type=="string" and test("\\Asha256:[a-f0-9]{64}\\z")))
      | [(.id|tostring),(.digest|ltrimstr("sha256:"))] | @tsv
    ' "$scratch/artifacts.json" 2>/dev/null) || fail artifact-metadata
  IFS=$'\t' read -r artifact_id archive_sha <<<"$artifact"

  # GitHub requires an authenticated download request. Its signed storage
  # redirect is fetched separately so the GitHub token never reaches storage.
  redirect=$(printf 'header = "Authorization: Bearer %s"\n' "$github_token" |
    curl --disable --config - --silent --proto '=https' --noproxy '*' --max-redirs 0 \
      --header 'X-GitHub-Api-Version: 2026-03-10' --connect-timeout 5 --max-time 12 \
      --output /dev/null --write-out '%{http_code} %{redirect_url}' \
      --url "$platform_api/actions/artifacts/$artifact_id/zip" 2>/dev/null) || fail artifact-redirect
  unset github_token
  [[ $redirect == '302 https://'* ]] || fail artifact-redirect
  archive_url=${redirect#302 }
  archive_host=${archive_url#https://}
  archive_host=${archive_host%%/*}
  [[ $archive_host =~ ^[a-z0-9]+\.blob\.core\.windows\.net$ && $archive_url != *$'\n'* ]] || fail artifact-redirect
  printf 'url = %s\n' "$(jq -nc --arg url "$archive_url" '$url')" |
    curl --disable --config - --fail --silent --proto '=https' --noproxy '*' --max-redirs 0 \
      --connect-timeout 5 --max-time 15 --max-filesize 32768 --output "$scratch/authorization.zip" 2>/dev/null ||
    fail artifact-download
  unset archive_url redirect
  [[ $(state_hash "$scratch/authorization.zip") == "$archive_sha" ]] || fail artifact-digest
  unzip -Z1 "$scratch/authorization.zip" >"$scratch/members" 2>/dev/null || fail artifact-members
  [[ $(wc -l <"$scratch/members") -eq 1 && $(cat "$scratch/members") == authorization.json ]] ||
    fail artifact-members
  unzip -p "$scratch/authorization.zip" authorization.json 2>/dev/null |
    head -c 4097 >"$scratch/authorization.json" || fail artifact-member
  rehearsal_authorization "$scratch/authorization.json" "$PLATFORM_RUN" "$platform_head" "$GITHUB_RUN_ID" ||
    fail authorization
  recipient=$(jq -er .recipient "$scratch/authorization.json")
  printf 'recipient check\n' | age -r "$recipient" -o "$scratch/recipient.age" 2>/dev/null || fail recipient
  (
    set -o noclobber
    cat "$scratch/authorization.json" >"$authorization"
  ) || fail authorization-output
  authorization_sha=$(state_hash "$authorization") || fail authorization-digest
  [[ $authorization_sha =~ ^[a-f0-9]{64}$ ]] || fail authorization-digest
  printf 'sha256=%s\n' "$authorization_sha" >>"$GITHUB_OUTPUT"
  printf '%s\n' 'PORTAL_REHEARSAL_ISSUER=AUTHORIZED'
  exit 0
fi
unset github_token

[[ ! -e $output && ! -L $output && ${AUTHORIZATION_SHA256:-} =~ ^[a-f0-9]{64}$ ]] ||
  fail issue-output
rehearsal_authorization "$authorization" "$PLATFORM_RUN" "$platform_head" "$GITHUB_RUN_ID" &&
  [[ $(state_hash "$authorization") == "$AUTHORIZATION_SHA256" ]] || fail authorization
rehearsal_provider_configuration_valid "$provider_token" "$journal_bucket" || fail provider-configuration
account=$(rehearsal_provider_account "$provider_token" "$scratch") || fail account
[[ $(rehearsal_scope_digest "$account" "$journal_bucket") == "$(jq -er .journalScopeSha256 "$authorization")" &&
$(rehearsal_scope_digest "$account" "$rehearsal_control_bucket") == "$(jq -er .controlScopeSha256 "$authorization")" ]] || fail scope

rehearsal_verify_journal_bucket "$provider_token" "$account" "$journal_bucket" "$scratch" || fail journal
rehearsal_verify_control_bucket "$provider_token" "$account" "$scratch" || fail control

r2_api="$rehearsal_provider_api/accounts/$account/r2"
rehearsal_provider_request "$provider_token" GET "$rehearsal_provider_api/accounts/$account/tokens/verify" "$scratch/parent.json" || fail parent
parent=$(jq -er '.result | select(.status=="active") | .id | select(type=="string" and test("\\A[a-f0-9]{32}\\z"))' \
  "$scratch/parent.json" 2>/dev/null) || fail parent

# Use the earliest possible expiration across the two provider grants.
expires=$(jq -nr --argjson ttl "$rehearsal_session_seconds" '(now|floor)+$ttl | todateiso8601') || fail expiry
for role in writer reader; do
  rehearsal_session_request "$account" "$journal_bucket" "$rehearsal_control_bucket" "$parent" "$PLATFORM_RUN" "$role" \
    >"$scratch/request.json" || fail session-request
  rehearsal_provider_request "$provider_token" POST "$r2_api/temp-access-credentials" "$scratch/$role.json" "$scratch/request.json" eu || fail session
  backend_session "$scratch/$role.json" || fail session
  jq -e --arg parent "$parent" '.result.accessKeyId != $parent' "$scratch/$role.json" >/dev/null 2>&1 ||
    fail session
done
unset provider_token parent
recipient=$(jq -er .recipient "$authorization")
rehearsal_session_bundle "$scratch/writer.json" "$scratch/reader.json" "$expires" "$authorization" \
  "$AUTHORIZATION_SHA256" "$account" "$journal_bucket" "$rehearsal_control_bucket" |
  age -r "$recipient" -o "$scratch/sessions.age" 2>/dev/null || fail encrypted-output
[[ -s $scratch/sessions.age ]] || fail encrypted-output
mv "$scratch/sessions.age" "$output" || fail encrypted-output
printf '%s\n' 'PORTAL_REHEARSAL_ISSUER=VERIFIED'
