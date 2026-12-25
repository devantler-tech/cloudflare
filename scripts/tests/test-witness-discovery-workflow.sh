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
    # Every call to the two scripts that touch the bucket or the public address, in order.
    def calls: [.steps[].run // "" | split("\n")[]
      | select(test("witness-discovery-object-store|check-witness-discovery-public"))
      | gsub("^ +| +$"; "") | sub("^bash scripts/"; "")];
    def secret_steps: [.steps[] | select(tostring | contains("secrets.")) | .name];
    (.on | keys) == ["workflow_dispatch"]
    and .permissions == {contents:"read"}
    and ([.jobs[] | has("permissions")] | any | not)
    and (.env == null) and ([.jobs[].env // {} | tostring | contains("secrets.")] | any | not)
    and (.jobs | keys) == ["closed","fixture","origin","trial"]
    and ([.jobs[] | .steps[0] == {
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
    and (.jobs.trial | calls) == [
      "witness-discovery-object-store.sh census",
      "check-witness-discovery-public.sh retired \"$WITNESS_ISSUER\"",
      "witness-discovery-object-store.sh upload \"$WITNESS_ISSUER\" \"$bundle\"",
      "witness-discovery-object-store.sh census-staged",
      "witness-discovery-object-store.sh verify-staged \"$WITNESS_ISSUER\" \"$bundle\"",
      "check-witness-discovery-public.sh published \"$WITNESS_ISSUER\" \"$output/discovery.json\" \"$output/jwks.json\"",
      "witness-discovery-object-store.sh cleanup || result=$?",
      "witness-discovery-object-store.sh census || result=$?",
      "check-witness-discovery-public.sh retired \"$WITNESS_ISSUER\" || result=$?"]
    and (.jobs.trial.steps[-1].run | endswith("exit \"$result\"\n") or endswith("exit \"$result\""))
    and (.jobs.closed | calls) == [
      "if ! bash scripts/witness-discovery-object-store.sh census; then",
      "witness-discovery-object-store.sh cleanup",
      "witness-discovery-object-store.sh census",
      "check-witness-discovery-public.sh closed \"$WITNESS_ISSUER\""]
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
del(.jobs.origin.steps[0])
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
.jobs.closed.steps[-1].run |= sub("bash scripts/check-witness-discovery-public.sh closed[^\n]*"; "")
.jobs.closed.steps[-1].run |= sub("public.sh closed"; "public.sh retired")
(.jobs.trial.steps[] | select(.name | startswith("Require an empty")).run) |= sub("[^\n]*census\n"; "")
(.jobs.trial.steps[] | select(.name | startswith("Require an empty")).run) |= sub("[^\n]*retired[^\n]*"; "")
(.jobs.trial.steps[] | select(.name | startswith("Verify both")).run) |= sub("bash scripts[^\n]*"; "")
.jobs.trial.steps[-1].run |= sub("[^\n]*cleanup[^\n]*\n"; "")
.jobs.trial.steps[-1].run |= sub("exit \"\\$result\""; "exit 0")
MUTATIONS
printf '%s\n' 'PASS: the witness trial workflow keeps its attempt, sender, credential and cleanup guards'
