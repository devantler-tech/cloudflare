#!/usr/bin/env bash
# shellcheck source=scripts/portal-journal-apply-common.sh
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portal-journal-apply-common.sh"

readonly rehearsal_platform_repository=devantler-tech/platform
readonly rehearsal_platform_repo_id=494599576
readonly rehearsal_platform_workflow_id=438806369
readonly rehearsal_platform_workflow=.github/workflows/verify-paired-portal-restore-fixture.yaml
readonly rehearsal_control_bucket=portal-rehearsal-control
readonly rehearsal_session_seconds=900

rehearsal_dispatch() {
  [[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REF:-} == refs/heads/main &&
    ${GITHUB_REF_PROTECTED:-} == true && ${GITHUB_REPOSITORY:-} == devantler-tech/cloudflare &&
    ${GITHUB_RUN_ATTEMPT:-} == 1 && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
    ${GITHUB_WORKFLOW_REF:-} == devantler-tech/cloudflare/.github/workflows/portal-rehearsal-session-issuer.yaml@refs/heads/main &&
    ${GITHUB_SHA:-} =~ ^[a-f0-9]{40}$ && ${GITHUB_RUN_ID:-} =~ ^[1-9][0-9]{6,15}$ &&
    ${PLATFORM_RUN:-} =~ ^[1-9][0-9]{6,15}$ ]] || return 1
  case "${GITHUB_ACTOR:-}:${GITHUB_ACTOR_ID:-}" in
    'botantler-1[bot]:185060876'|'botantler-2[bot]:296234498') ;;
    *) return 1 ;;
  esac
  [[ -f ${GITHUB_EVENT_PATH:-} && ! -L $GITHUB_EVENT_PATH && $(wc -c <"$GITHUB_EVENT_PATH") -le 1048576 ]] &&
    state_unique_json "$GITHUB_EVENT_PATH" &&
    jq -e --arg login "$GITHUB_ACTOR" --arg actor "$GITHUB_ACTOR_ID" --arg run "$PLATFORM_RUN" '
      .sender.login==$login and (.sender.id|tostring)==$actor and .sender.type=="Bot" and
      .repository.full_name=="devantler-tech/cloudflare" and .inputs.platform_run==$run
    ' "$GITHUB_EVENT_PATH" >/dev/null 2>&1
}

rehearsal_platform_head() {
  local file=$1 run=$2
  state_unique_json "$file" &&
    jq -er --arg run "$run" --arg path "$rehearsal_platform_workflow" \
      --arg repo "$rehearsal_platform_repository" --argjson repo_id "$rehearsal_platform_repo_id" \
      --argjson workflow "$rehearsal_platform_workflow_id" '
      select((.id|tostring)==$run and .repository.full_name==$repo and .repository.id==$repo_id and
        .head_repository.full_name==$repo and .head_repository.id==$repo_id and .head_branch=="main" and
        .path==$path and .workflow_id==$workflow and .event=="workflow_dispatch" and .run_attempt==1 and
        .status=="in_progress")
      | .head_sha | select(type=="string" and test("\\A[a-f0-9]{40}\\z"))
    ' "$file" 2>/dev/null
}

rehearsal_authorization() {
  local file=$1 platform_run=$2 platform_head=$3 issuer_run=$4 recipient
  [[ -f $file && ! -L $file && $(wc -c <"$file") -le 4096 ]] &&
    state_unique_json "$file" &&
    jq -e --arg platform_run "$platform_run" --arg platform_head "$platform_head" --arg issuer_run "$issuer_run" '
      def digest: type=="string" and test("\\A[a-f0-9]{64}\\z");
      def epoch: select(type=="string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")) | fromdateiso8601;
      keys==["controlScopeSha256","createdAt","issuerRun","journalScopeSha256","kind","platformHead","platformRun","recipient","schemaVersion"] and
      .schemaVersion==1 and .kind=="portal-rehearsal-authorization" and
      .platformRun==$platform_run and .platformHead==$platform_head and .issuerRun==$issuer_run and
      (.journalScopeSha256|digest) and (.controlScopeSha256|digest) and .journalScopeSha256!=.controlScopeSha256 and
      (.recipient|type=="string" and all(explode[]; .>=48 and .<=122)) and
      ((.createdAt|epoch) as $created | now as $now | $created<=$now and ($now-$created)<=300)
    ' "$file" >/dev/null 2>&1 || return 1
  recipient=$(jq -er .recipient "$file") && recovery_recipient_valid "$recipient"
}

rehearsal_session_request() {
  local account=$1 bucket=$2 control=$3 parent=$4 run=$5 mode=$6 actions
  [[ $account =~ ^[a-f0-9]{32}$ && $parent =~ ^[a-f0-9]{32}$ &&
    $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $bucket != "$control" &&
    $bucket != cloudflare-bootstrap-state && $bucket != platform-recovery &&
    $bucket != world-at-ruin-witness-discovery && $control == "$rehearsal_control_bucket" &&
    $run =~ ^[1-9][0-9]{6,15}$ ]] || return 1
  case "$mode" in
    writer) actions='["GetObject","PutObject"]' ;;
    reader) actions='["GetObject","ListObjectsV2"]' ;;
    *) return 1 ;;
  esac
  jq -nc --arg parent "$parent" --arg bucket "$bucket" --arg run "$run" --argjson actions "$actions" \
    --argjson ttl "$rehearsal_session_seconds" \
    '{parentAccessKeyId:$parent,bucket:$bucket,ttlSeconds:$ttl,
      prefixes:["account-deletion/v1/portal-recovery-"+$run+"/"],actions:$actions}'
}

rehearsal_session_bundle() {
  local writer=$1 reader=$2 expires=$3 auth=$4 sha=$5 account=$6 journal=$7 control=$8
  backend_session "$writer" && backend_session "$reader" || return 1
  jq -nec --slurpfile writer "$writer" --slurpfile reader "$reader" --slurpfile auth "$auth" \
    --arg head "$GITHUB_SHA" --arg sha "$sha" --arg expires "$expires" \
    --arg account "$account" --arg journal "$journal" --arg control "$control" '
      $writer[0].result as $w | $reader[0].result as $r | $auth[0] as $a
      | select($w.accessKeyId!=$r.accessKeyId and $w.secretAccessKey!=$r.secretAccessKey and $w.sessionToken!=$r.sessionToken)
      | {schemaVersion:1,kind:"portal-rehearsal-journal-sessions",platformRun:$a.platformRun,platformHead:$a.platformHead,
        issuerRun:$a.issuerRun,issuerHead:$head,authorizationSha256:$sha,journalScopeSha256:$a.journalScopeSha256,
        controlScopeSha256:$a.controlScopeSha256,account:$account,bucket:$journal,controlBucket:$control,
        writer:($w+{expiresAt:$expires}),reader:($r+{expiresAt:$expires})}
    '
}
