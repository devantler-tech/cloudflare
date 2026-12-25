#!/usr/bin/env bash
# The trial's workflow must keep its own guards. Each guard is also broken on
# purpose, so a check that stops looking fails this test.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
workflow="$root/.github/workflows/witness-discovery-trial.yaml"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
yq -o=json '.' "$workflow" >"$scratch/workflow.json"

# Every step that touches the bucket or the public address, compared whole. A single added
# line such as `set +e` or `exit 0` would otherwise turn a failed check into a success.
cat >"$scratch/steps" <<'STEPS'
== Require an empty bucket and no public documents
bash scripts/witness-discovery-object-store.sh census
bash scripts/check-witness-discovery-public.sh retired "$WITNESS_ISSUER"
== Publish exactly the two documents
bundle="$RUNNER_TEMP/witness-files/bundle.json"
bash scripts/witness-discovery-object-store.sh upload "$WITNESS_ISSUER" "$bundle"
bash scripts/witness-discovery-object-store.sh census-staged
bash scripts/witness-discovery-object-store.sh verify-staged "$WITNESS_ISSUER" "$bundle"
== Verify both public HTTPS responses
output="$RUNNER_TEMP/witness-files"
bash scripts/check-witness-discovery-public.sh published "$WITNESS_ISSUER" "$output/discovery.json" "$output/jwks.json"
== Remove this run's documents and verify the empty bucket
result=0
bash scripts/witness-discovery-object-store.sh cleanup || result=$?
bash scripts/witness-discovery-object-store.sh census || result=$?
bash scripts/check-witness-discovery-public.sh retired "$WITNESS_ISSUER" || result=$?
exit "$result"
== Remove any leftovers of the trial run and check from outside
if ! bash scripts/witness-discovery-object-store.sh census; then
  bash scripts/witness-discovery-object-store.sh cleanup
  bash scripts/witness-discovery-object-store.sh census
fi
bash scripts/check-witness-discovery-public.sh closed "$WITNESS_ISSUER"
STEPS

guarded() {
  jq -e --rawfile steps "$scratch/steps" '
    def secret_steps: [.steps[] | select(tostring | test("\\bsecrets\\b")) | .name];
    (.on | keys) == ["workflow_dispatch"]
    and .permissions == {contents:"read"}
    and ([.jobs[] | has("permissions")] | any | not)
    and (.env == null) and ([.jobs[].env // {} | tostring | test("\\bsecrets\\b")] | any | not)
    and (.jobs | keys) == ["closed","fixture","origin","trial"]
    and ([.jobs[] | .steps[0] == {
      name:"Refuse a re-run", run:"[[ \"$GITHUB_RUN_ATTEMPT\" == 1 ]]"}] | all)
    and ([.jobs[], .jobs[].steps[] | has("continue-on-error")] | any | not)
    and ([.jobs[].if | contains("||")] | any | not)
    and (.jobs.origin.if | contains("github.ref == '\''refs/heads/main'\'' && github.ref_protected")
      and contains("github.event.sender.type == '\''User'\''")
      and contains("github.event.sender.id == 26203420")
      and contains("inputs.confirmation == '\''RUN_WITNESS_DISCOVERY'\''"))
    and .jobs.fixture.if == "${{ inputs.mode == '\''trial'\'' }}"
    and .jobs.trial.if == "${{ inputs.mode == '\''trial'\'' }}"
    and .jobs.closed.if == "${{ inputs.mode == '\''closed'\'' }}"
    and .jobs.fixture.needs == "origin" and .jobs.closed.needs == "origin"
    and .jobs.trial.needs == ["origin","fixture"]
    and (.jobs.origin | secret_steps) == ["Require the URL to be open for a trial and off afterwards"]
    and (.jobs.closed | secret_steps) == ["Remove any leftovers of the trial run and check from outside"]
    and (.jobs.fixture | secret_steps) == []
    and (.jobs.trial | secret_steps) == [
      "Require an empty bucket and no public documents",
      "Publish exactly the two documents",
      "Remove this run'\''s documents and verify the empty bucket"]
    and ([(.jobs.trial, .jobs.closed).steps[]
      | select(.run // "" | test("witness-discovery-object-store|check-witness-discovery-public"))
      | "== \(.name)\n\(.run | rtrimstr("\n"))\n"] | add) == $steps
    # Every step runs, and stops at its first error.
    and .defaults == {run:{shell:"bash"}}
    and ([.jobs[], .jobs[].steps[] | has("shell") or has("defaults")] | any | not)
    and [.jobs[].steps[] | select(has("if")) | .name] == ["Remove this run'\''s documents and verify the empty bucket"]
    and [.jobs[].steps[] | select(.id == "publish") | .name] == ["Publish exactly the two documents"]
    and .jobs.trial.steps[-1].if == "${{ always() && steps.publish.outcome != '\''skipped'\'' }}"
    and ([.jobs[].steps[] | select(.uses // "" | startswith("actions/checkout@")) | .with["persist-credentials"] == false] | all)
    and ([.jobs[].steps[].run // "" | contains("${{")] | any | not)
  ' "$1" >/dev/null
}

# The rules above name what must never go. This names the rest: a new step, variable, address,
# stamp, runner or repository can switch off a check whose own text is unchanged. Only the
# versions of the actions are left out, because Renovate moves them.
readonly reviewed=a0a24434bd363d7d4a72443180aea883136e2609a1d8902750192cbf054b2ecd
fingerprint() {
  local sum
  sum=$(jq -cS '(.jobs[].steps[] | select(.uses) | .uses) |= sub("@.*"; "")' "$1" | shasum -a 256)
  printf '%s' "${sum%% *}"
}
[[ $(fingerprint "$scratch/workflow.json") == "$reviewed" ]] || {
  printf 'The witness trial workflow changed. Check that every step still runs the reviewed code\n' >&2
  printf 'against the right address, and then set "reviewed" to %s\n' "$(fingerprint "$scratch/workflow.json")" >&2
  exit 1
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
.jobs.fixture.env.TOKEN = "${{ secrets['CLOUDFLARE_API_TOKEN'] }}"
.jobs.fixture.steps[-1].env.ALL = "${{ toJSON(secrets) }}"
.jobs.closed.steps[1].env.TOKEN = "${{ secrets['CLOUDFLARE_API_TOKEN'] }}"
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
.jobs.closed.steps[-1].if = "${{ false }}"
(.jobs.trial.steps[] | select(.name | startswith("Verify both"))).if = "${{ false }}"
.jobs.closed.steps[-1].run |= "set +e\n" + .
.jobs.closed.steps[-1].run |= "exit 0\n" + .
.jobs.closed.steps[-1].run += "exit 0\n"
.jobs.trial.steps[-1].run |= sub("exit "; "result=0\nexit ")
.jobs.closed.steps[-1].shell = "bash {0}"
.jobs.closed.defaults.run.shell = "bash {0}"
.defaults.run.shell = "bash {0}"
del(.jobs.trial.steps[] | select(.id == "publish").id)
.jobs.closed.if = "${{ inputs.mode == 'closed' && false }}"
.jobs.trial.if = "${{ always() && inputs.mode == 'trial' }}"
(.jobs.trial.steps[] | select(.name | startswith("Verify both")).run) |= "exit 0\n" + .
(.jobs.trial.steps[] | select(.name | startswith("Require an empty")).run) |= "set +e\n" + .
(.jobs.trial.steps[] | select(.id == "publish").run) |= sub("(?<up>[^\n]*upload[^\n]*\n)"; "\(.up)exit 0\n")
MUTATIONS

while IFS= read -r mutation; do
  jq "$mutation" "$scratch/workflow.json" >"$scratch/mutant.json"
  if [[ $(fingerprint "$scratch/mutant.json") == "$reviewed" ]]; then
    printf 'A change went unnoticed: %s\n' "$mutation" >&2
    exit 1
  fi
done <<'MUTATIONS'
.jobs.closed.env.WITNESS_ISSUER = "https://pub-0123456789abcdef0123456789abcdef.r2.dev"
.jobs.closed.steps[-1].env.WITNESS_ISSUER = "https://pub-0123456789abcdef0123456789abcdef.r2.dev"
.jobs.origin.outputs.issuer = "https://pub-0123456789abcdef0123456789abcdef.r2.dev"
.jobs.trial.env.WITNESS_RUN_STAMP = "1.1"
.jobs.closed.steps |= .[0:3] + [{name:"New", run:"echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\""}] + .[3:]
.jobs.closed.steps[1].with.repository = "someone/else"
.jobs.closed["runs-on"] = "self-hosted"
.jobs.closed.strategy.matrix.none = []
del(.concurrency)
MUTATIONS
jq '(.jobs[].steps[] | select(.uses) | .uses) |= sub("@.*"; "@new")' "$scratch/workflow.json" >"$scratch/updated.json"
[[ $(fingerprint "$scratch/updated.json") == "$reviewed" ]] || {
  printf 'An update of an action would need a new fingerprint\n' >&2
  exit 1
}
printf '%s\n' 'PASS: the witness trial workflow keeps its attempt, sender, credential and cleanup guards'
