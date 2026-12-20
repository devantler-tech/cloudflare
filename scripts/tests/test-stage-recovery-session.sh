#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/stage-recovery-session-common.shlib
source "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/stage-recovery-session-common.shlib"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

run=234567890
issuer=345678901
workflow=123456789
head=1111111111111111111111111111111111111111
created=$(date -u '+%Y-%m-%dT%H:%M:%SZ')

jq -n --argjson run "$run" --argjson workflow "$workflow" --arg path "$stage_platform_workflow" --arg head "$head" '
  {id:$run,workflow_id:$workflow,repository:{id:494599576,full_name:"devantler-tech/platform"},
   head_repository:{id:494599576,full_name:"devantler-tech/platform"},head_branch:"main",
   path:$path,event:"workflow_dispatch",run_attempt:1,
   actor:{id:26203420,login:"devantler",type:"User"},status:"in_progress",head_sha:$head}
' >"$scratch/run.json"
[[ $(stage_platform_head "$scratch/run.json" "$run" "$workflow") == "$head" ]]
for change in '.head_branch = "feature"' '.run_attempt = 2' '.actor.id = 1' '.status = "completed"' '.path = ".github/workflows/another.yaml"'; do
  jq "$change" "$scratch/run.json" >"$scratch/rejected.json"
  if stage_platform_head "$scratch/rejected.json" "$run" "$workflow" >/dev/null; then
    printf 'Accepted an incompatible Platform run: %s\n' "$change" >&2
    exit 1
  fi
done

jq -n --arg run "$run" --arg sha "$head" --arg issuer "$issuer" --arg created "$created" '
  {schemaVersion:1,kind:"stage-recovery-authorization",platformRun:$run,platformHead:$sha,
   issuerRun:$issuer,phase:"seed",recipient:("age1"+("x"*58)),createdAt:$created}
' >"$scratch/authorization.json"
stage_authorization_valid "$scratch/authorization.json" "$run" "$head" "$issuer"
for change in '.platformRun = "123456789"' '.issuerRun = "123456789"' '.phase = "production"' '.createdAt = "2020-01-01T00:00:00Z"' '.recipient = "invalid"' '.extra = true'; do
  jq "$change" "$scratch/authorization.json" >"$scratch/rejected.json"
  if stage_authorization_valid "$scratch/rejected.json" "$run" "$head" "$issuer"; then
    printf 'Accepted an incompatible Stage authorization: %s\n' "$change" >&2
    exit 1
  fi
done
printf '%s\n' 'Stage recovery authorization binds the protected run, phase, recipient and issuer.'
