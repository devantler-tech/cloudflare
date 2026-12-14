#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=scripts/tests/workflow-dispatch-fixture.shlib
source "$root/scripts/tests/workflow-dispatch-fixture.shlib"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# The dangerous break is reaching credentials/backend writes from an unreviewed
# dispatch, rerun, actor or phase. Run the real entrypoint for each refusal.
for scenario in ref actor repository event attempt confirmation runner workflow phase; do
  (
    cloudflare_dispatch_fixture MIGRATE_STATE_BACKEND
    export GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/state-backend-migrate.yaml@refs/heads/main
    export MIGRATION_PHASE=migrate
    case "$scenario" in
      ref) GITHUB_REF=refs/heads/unreviewed ;;
      actor) GITHUB_ACTOR=unapproved ;;
      repository) GITHUB_REPOSITORY=other/cloudflare ;;
      event) GITHUB_EVENT_NAME=pull_request ;;
      attempt) GITHUB_RUN_ATTEMPT=2 ;;
      confirmation) CONFIRMATION=UNCONFIRMED ;;
      runner) RUNNER_ENVIRONMENT=self-hosted ;;
      workflow) GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/other.yaml@refs/heads/main ;;
      phase) MIGRATION_PHASE=apply ;;
    esac
    rc=0
    bash "$root/scripts/migrate-state-backend.sh" "$root" >"$scratch/refusal" 2>&1 || rc=$?
    [[ $rc == 2 ]]
    grep -qx 'CLOUDFLARE_STATE_MIGRATION=UNVERIFIED stage=dispatch' "$scratch/refusal"
  )
done
printf '%s\n' 'PASS: real-state migration refuses unauthorized dispatch before credentials or backend access'
