#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

# shellcheck source=scripts/stage-recovery-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/stage-recovery-session-common.shlib"

fail() {
  printf '::error::Stage recovery session admission failed (%s).\n' "$1" >&2
  exit 1
}

stage_issuer_dispatch_valid || fail dispatch
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" && -f ${GITHUB_OUTPUT:-} &&
${RUNNER_TEMP:-} == /* && -d $RUNNER_TEMP && ! -L $RUNNER_TEMP ]] || fail source
[[ ${GH_TOKEN:-} =~ ^ghs_[A-Za-z0-9._-]{36,}$ && ${#GH_TOKEN} -le 1024 ]] || fail github-authorization
unset GH_DEBUG GH_HOST GH_ENTERPRISE_HOST GH_ENTERPRISE_TOKEN CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_PAGER=cat

scratch=$(mktemp -d "$RUNNER_TEMP/stage-session-admission.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

github_read() {
  local route=$1 destination=$2
  gh api --hostname github.com -H 'X-GitHub-Api-Version: 2026-03-10' "$route" >"$destination" 2>/dev/null &&
    [[ $(wc -c <"$destination") -le 1048576 ]] &&
    state_unique_json "$destination"
}

api="repos/$stage_platform_repo"
workflow_name=${stage_platform_workflow##*/}
github_read "$api/actions/workflows/$workflow_name" "$scratch/workflow.json" || fail workflow
workflow_id=$(jq -er --arg path "$stage_platform_workflow" '
  select(.path == $path and .state == "active") |
  .id | tostring | select(test("\\A[1-9][0-9]{6,15}\\z"))
' "$scratch/workflow.json") || fail workflow
github_read "$api/actions/runs/$PLATFORM_RUN" "$scratch/run.json" || fail platform-run
head=$(stage_platform_head "$scratch/run.json" "$PLATFORM_RUN" "$workflow_id") || fail platform-run
github_read "$api/commits/$head" "$scratch/commit.json" || fail signature
jq -e --arg sha "$head" '.sha == $sha and .commit.verification.verified == true and
  .commit.verification.reason == "valid"' "$scratch/commit.json" >/dev/null || fail signature

name="stage-recovery-authorization-$GITHUB_RUN_ID"
for ((attempt = 0; attempt < 18; attempt++)); do
  github_read "$api/actions/runs/$PLATFORM_RUN/artifacts?per_page=2&name=$name" "$scratch/artifacts.json" || fail artifacts
  count=$(jq -er 'select((.artifacts|type) == "array" and .total_count == (.artifacts|length)) | .total_count' \
    "$scratch/artifacts.json") || fail artifacts
  [[ $count == 0 ]] || break
  sleep 5
done
[[ $count == 1 ]] || fail artifacts
artifact_id=$(jq -er --arg name "$name" --arg head "$head" --arg run "$PLATFORM_RUN" --argjson repo "$stage_platform_repo_id" '
  .artifacts[0] | select(.name == $name and .expired == false and
    (.size_in_bytes|type == "number" and floor == . and . > 0 and . <= 32768) and
    (.workflow_run.id|tostring) == $run and .workflow_run.head_sha == $head and
    .workflow_run.repository_id == $repo and .workflow_run.head_repository_id == $repo and
    (.digest|type == "string" and test("\\Asha256:[a-f0-9]{64}\\z"))) |
  .id | tostring | select(test("\\A[1-9][0-9]{6,15}\\z"))
' "$scratch/artifacts.json") || fail artifact-metadata
printf 'artifact-id=%s\nplatform-head=%s\n' "$artifact_id" "$head" >>"$GITHUB_OUTPUT"
