#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/repo/scripts" "$scratch/bin"
cp "$root/scripts/read-witness-managed-origin.sh" "$scratch/repo/scripts/"
cat >"$scratch/repo/scripts/witness-discovery-configuration.shlib" <<'SH'
source "$FIXTURE_ROOT/scripts/witness-discovery-configuration.shlib"
SH

cat >"$scratch/bin/tool" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
case ${0##*/} in
  git)
    [[ $* == "-C $FIXTURE_DIR/repo rev-parse HEAD" ]]
    printf '%s\n' "$GITHUB_SHA" ;;
  gh)
    [[ $* == 'api --hostname github.com repos/devantler-tech/cloudflare/commits/main' ]]
    [[ -z ${CLOUDFLARE_API_TOKEN+x} ]]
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
    [[ -z ${GH_TOKEN+x} && -z ${CLOUDFLARE_API_TOKEN+x} && " $* " == *' --request GET '* ]]
    url='' output=''
    while (($#)); do
      case $1 in
        --url) url=$2; shift ;;
        --output) output=$2; shift ;;
      esac
      shift
    done
    case $url in
      'https://api.cloudflare.com/client/v4/zones?name=devantler.tech&per_page=50')
        name=devantler.tech
        [[ $FIXTURE_MODE != wrong-zone ]] || name=example.invalid
        jq -cn --arg name "$name" '{success:true,errors:[],result_info:{total_count:1,total_pages:1},
          result:[{id:("2"*32),name:$name,status:"active",account:{id:("1"*32)}}]}' >"$output"
        touch "$FIXTURE_DIR/zone-was-read" ;;
      'https://api.cloudflare.com/client/v4/accounts/11111111111111111111111111111111/r2/buckets/world-at-ruin-witness-discovery/domains/managed')
        jq -cn --arg domain "$FIXTURE_DOMAIN" '{success:true,result:{enabled:false,domain:$domain}}' >"$output"
        touch "$FIXTURE_DIR/provider-was-read" ;;
      *) exit 98 ;;
    esac
    printf 200 ;;
  *) exit 99 ;;
esac
SH
chmod +x "$scratch/bin/tool"
for command in git gh findmnt mktemp curl; do ln -s tool "$scratch/bin/$command"; done

domain=pub-0123456789abcdef0123456789abcdef.r2.dev
real_mktemp=$(command -v mktemp)
read_origin() {
  rm -f -- "$scratch/zone-was-read" "$scratch/provider-was-read"
  FIXTURE_MODE=$1 FIXTURE_ROOT=$root FIXTURE_DIR=$scratch FIXTURE_MKTEMP=$real_mktemp FIXTURE_DOMAIN=$domain \
    GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REPOSITORY=devantler-tech/cloudflare GITHUB_REF=refs/heads/main \
    GITHUB_REF_PROTECTED=true GITHUB_ACTOR=devantler GITHUB_ACTOR_ID=26203420 \
    GITHUB_RUN_ATTEMPT=1 RUNNER_ENVIRONMENT=github-hosted CONFIRMATION=RUN_WITNESS_DISCOVERY \
    GITHUB_WORKFLOW_REF=devantler-tech/cloudflare/.github/workflows/witness-discovery-trial.yaml@refs/heads/main \
    GITHUB_SHA=7777777777777777777777777777777777777777 GH_TOKEN=fixture-github-read \
    CLOUDFLARE_API_TOKEN="${3:-fixture-cloudflare-read-token}" \
    PATH="$scratch/bin:$PATH" bash "$scratch/repo/scripts/read-witness-managed-origin.sh" "$2"
}
refused() {
  if read_origin "$@" >"$scratch/out" 2>"$scratch/error"; then exit 1; fi
  [[ ! -s $scratch/out ]]
}

refused unsigned private
[[ ! -e $scratch/zone-was-read && ! -e $scratch/provider-was-read ]]
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=source' "$scratch/error"
refused valid private 'not a token'
[[ ! -e $scratch/zone-was-read && ! -e $scratch/provider-was-read ]]
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=account' "$scratch/error"
refused wrong-zone private
[[ -e $scratch/zone-was-read && ! -e $scratch/provider-was-read ]]
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=account' "$scratch/error"
[[ $(read_origin valid private) == "https://$domain" && -e $scratch/provider-was-read ]]
refused valid public
grep -Fxq 'WITNESS_DISCOVERY_ORIGIN=UNVERIFIED stage=readback' "$scratch/error"
printf '%s\n' 'PASS: signed-source readback binds the managed origin to the owned zone account and the fixed bucket'
