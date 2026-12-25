#!/usr/bin/env bash
# The trial's workflow must keep its own guards. Each guard is also broken on
# purpose, so a check that stops looking fails this test.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
workflow="$root/.github/workflows/witness-discovery-trial.yaml"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
yq -o=json '.' "$workflow" >"$scratch/workflow.json"

guarded() {
  jq -e '
    def secret_steps: [.steps[] | select(tostring | contains("secrets.")) | .name];
    (.on | keys) == ["workflow_dispatch"]
    and .permissions == {contents:"read"}
    and ([.jobs[] | has("permissions")] | any | not)
    and (.env == null) and ([.jobs[].env // {} | tostring | contains("secrets.")] | any | not)
    and (.jobs | keys) == ["closed","fixture","origin","trial"]
    and (.jobs.origin.if | contains("github.run_attempt == 1"))
    and ([.jobs.fixture, .jobs.trial, .jobs.closed | .steps[0] == {
      name:"Refuse a re-run", run:"[[ \"$GITHUB_RUN_ATTEMPT\" == 1 ]]"}] | all)
    and ([.jobs[], .jobs[].steps[] | has("continue-on-error")] | any | not)
    and ([.jobs[].if | contains("||")] | any | not)
    and (.jobs.origin.if | contains("github.ref == '\''refs/heads/main'\'' && github.ref_protected")
      and contains("github.event.sender.type == '\''User'\''")
      and contains("github.event.sender.id == 26203420")
      and contains("inputs.confirmation == '\''RUN_WITNESS_DISCOVERY'\''"))
    and (.jobs.fixture.if | contains("inputs.mode == '\''trial'\''"))
    and (.jobs.trial.if | contains("inputs.mode == '\''trial'\''"))
    and (.jobs.closed.if | contains("inputs.mode == '\''closed'\''"))
    and .jobs.fixture.needs == "origin" and .jobs.closed.needs == "origin"
    and .jobs.trial.needs == ["origin","fixture"]
    and (.jobs.origin | secret_steps) == ["Require the URL to be open for a trial and off afterwards"]
    and (.jobs.closed | secret_steps) == ["Remove any leftovers of the trial run and check from outside"]
    and (.jobs.fixture | secret_steps) == []
    and (.jobs.trial | secret_steps) == [
      "Require an empty bucket and no public documents",
      "Publish exactly the two documents",
      "Remove this run'\''s documents and verify the empty bucket"]
    and .jobs.trial.steps[-1].if == "${{ always() && steps.publish.outcome != '\''skipped'\'' }}"
    and ([.jobs[].steps[] | select(.uses // "" | startswith("actions/checkout@")) | .with["persist-credentials"] == false] | all)
    and ([.jobs[].steps[].run // "" | contains("${{")] | any | not)
  ' "$1" >/dev/null
}

guarded "$scratch/workflow.json" || {
  printf '%s\n' 'The witness trial workflow lost one of its guards' >&2
  exit 1
}

while IFS= read -r mutation; do
  jq "$mutation" "$scratch/workflow.json" >"$scratch/mutant.json"
  if cmp -s <(jq -S . "$scratch/workflow.json") <(jq -S . "$scratch/mutant.json"); then
    printf 'The mutation changed nothing: %s\n' "$mutation" >&2
    exit 1
  fi
  if guarded "$scratch/mutant.json"; then
    printf 'A broken guard went unnoticed: %s\n' "$mutation" >&2
    exit 1
  fi
done <<'MUTATIONS'
.jobs.origin.if |= sub("github.run_attempt == 1 && "; "")
del(.jobs.fixture.steps[0])
del(.jobs.trial.steps[0])
del(.jobs.closed.steps[0])
.jobs.closed.steps[0]["continue-on-error"] = true
.jobs.trial["continue-on-error"] = true
.jobs.origin.if |= sub("&&"; "||")
.jobs.origin.if |= sub("github.event.sender.type == 'User'"; "true")
.jobs.origin.if |= sub("inputs.confirmation == 'RUN_WITNESS_DISCOVERY'"; "true")
.jobs.fixture.if |= sub("trial"; "closed")
.jobs.trial.if |= sub("trial"; "closed")
.jobs.closed.if |= sub("closed"; "trial")
.jobs.closed.steps[1].env.CLOUDFLARE_API_TOKEN = "${{ secrets.CLOUDFLARE_API_TOKEN }}"
.jobs.origin.steps[0].env.CLOUDFLARE_API_TOKEN = "${{ secrets.CLOUDFLARE_API_TOKEN }}"
.jobs.origin.if |= sub("github.event.sender.id == 26203420"; "true")
.jobs.origin.if |= sub("github.ref_protected"; "true")
.jobs.trial.needs = ["fixture"]
.jobs.closed.needs = []
.on.push = {}
.permissions.contents = "write"
.jobs.trial.permissions = {contents:"write"}
.jobs.fixture.steps[-1].env.CLOUDFLARE_API_TOKEN = "${{ secrets.CLOUDFLARE_API_TOKEN }}"
.jobs.trial.env.CLOUDFLARE_API_TOKEN = "${{ secrets.CLOUDFLARE_API_TOKEN }}"
.jobs.trial.steps[-1].if = "${{ success() }}"
.jobs.trial.steps[1].with["persist-credentials"] = true
.jobs.closed.steps[-1].run += "echo ${{ inputs.trial_run }}"
MUTATIONS
printf '%s\n' 'PASS: the witness trial workflow keeps its attempt, sender, credential and cleanup guards'
