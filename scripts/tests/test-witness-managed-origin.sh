#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/repo/scripts" "$scratch/bin"
cp "$root/scripts/read-witness-managed-origin.sh" "$scratch/repo/scripts/"
cat > "$scratch/repo/scripts/witness-discovery-configuration.sh" <<'SH'
source "$FIXTURE_ROOT/scripts/witness-discovery-configuration.sh"
backend_live_configuration() {
  [[ $1 == "$FIXTURE_DIR/repo" && $FIXTURE_MODE != bad-configuration && -s $2 ]]
}
SH

cat > "$scratch/bin/tool" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
case ${0##*/} in
  git)
    [[ $* == "-C $FIXTURE_DIR/repo rev-parse HEAD" ]]
    printf '%s\n' "$GITHUB_SHA" ;;
  gh)
    [[ $* == 'api --hostname github.com repos/devantler-tech/cloudflare/commits/main' ]]
    [[ -z ${CLOUDFLARE_API_TOKEN+x} && -z ${CLOUDFLARE_BOOTSTRAP_CONFIGURATION+x} ]]
    verified=true
    [[ $FIXTURE_MODE != unsigned ]] || verified=false
    jq -cn --arg sha "$GITHUB_SHA" --argjson verified "$verified" '{sha:$sha,commit:{verification:{verified:$verified}}}' ;;
  findmnt)
    [[ $* == '-n -o FSTYPE --target /dev/shm' ]]
    echo tmpfs ;;
  mktemp)
    [[ $* == '-d /dev/shm/cloudflare-witness-origin.XXXXXXXX' ]]
    exec "$FIXTURE_MKTEMP" -d "$FIXTURE_DIR/request.XXXXXXXX" ;;
  curl)
    config=$(cat)
    [[ $config == 'header = "Authorization: Bearer fixture-cloudflare-read-token"' ]]
    [[ -z ${GH_TOKEN+x} && -z ${CLOUDFLARE_API_TOKEN+x} && -z ${CLOUDFLARE_BOOTSTRAP_CONFIGURATION+x} ]]
    [[ " $* " == *' --request GET '* &&
      " $* " == *' --url https://api.cloudflare.com/client/v4/accounts/11111111111111111111111111111111/r2/buckets/world-at-ruin-witness-discovery/domains/managed '* ]]
    while [[ $# -ge 2 && $1 != --output ]]; do shift; done
    jq -cn --arg domain "$FIXTURE_DOMAIN" '{success:true,result:{enabled:false,domain:$domain}}' > "$2"
    touch "$FIXTURE_DIR/provider-was-read"
    printf 200 ;;
  *) exit 99 ;;
esac
SH
chmod +x "$scratch/bin/tool"
for command in git gh findmnt mktemp curl; do ln -s tool "$scratch/bin/$command"; done

domain=pub-0123456789abcdef0123456789abcdef.r2.dev
configuration='{"account_id":"11111111111111111111111111111111","r2_buckets":{"cloudflare-bootstrap-state":{"jurisdiction":"default"},"world-at-ruin-witness-discovery":{"jurisdiction":"default","storage_class":"Standard"}},"r2_lifecycle_rules":{}}'
real_mktemp=$(command -v mktemp)
read_origin() {
  FIXTURE_MODE=$1 FIXTURE_ROOT=$root FIXTURE_DIR=$scratch FIXTURE_MKTEMP=$real_mktemp FIXTURE_DOMAIN=$domain \
    GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_REF=refs/heads/main \
    GITHUB_REF_PROTECTED=true GITHUB_ACTOR=devantler GITHUB_ACTOR_ID=26203420 \
    GITHUB_RUN_ATTEMPT=1 RUNNER_ENVIRONMENT=github-hosted CONFIRMATION=RUN_WITNESS_DISCOVERY \
    GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/witness-discovery-trial.yaml@refs/heads/main \
    GITHUB_SHA=7777777777777777777777777777777777777777 GH_TOKEN=fixture-github-read \
    CLOUDFLARE_API_TOKEN=fixture-cloudflare-read-token CLOUDFLARE_BOOTSTRAP_CONFIGURATION=$configuration \
    PATH="$scratch/bin:$PATH" bash "$scratch/repo/scripts/read-witness-managed-origin.sh" "$2"
}

for mode in unsigned bad-configuration; do
  if read_origin "$mode" private > "$scratch/out" 2> "$scratch/error"; then exit 1; fi
  [[ ! -s $scratch/out && ! -e $scratch/provider-was-read ]]
done
[[ $(read_origin valid private) == "https://$domain" && -e $scratch/provider-was-read ]]
if read_origin valid public > "$scratch/out" 2> "$scratch/error"; then exit 1; fi
[[ ! -s $scratch/out ]]
printf '%s\n' 'PASS: signed-source readback binds the managed origin to the fixed retained bucket'
