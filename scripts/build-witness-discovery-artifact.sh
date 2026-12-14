#!/usr/bin/env bash
# Build the public-only export in a dedicated credential-free runner job.
# The protected caller pins the reviewed World at Ruin revision.
set -euo pipefail

stop() {
  printf 'WITNESS_DISCOVERY_ARTIFACT=UNVERIFIED stage=%s\n' "$1" >&2
  exit 1
}

[[ $# == 4 ]] || stop input
checkout=$1
revision=$2
issuer=$3
output=$4
[[ $revision =~ ^[a-f0-9]{40}$ && $issuer =~ ^https://pub-[0-9a-f]{32}\.r2\.dev$ &&
  $output == /* && ! -e $output && ! -L $output ]] || stop input
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source_dir=$(cd -- "$checkout" && pwd -P) || stop source
[[ $(git -C "$source_dir" rev-parse --show-toplevel) == "$source_dir" &&
$(git -C "$source_dir" rev-parse HEAD) == "$revision" ]] || stop source
gh api --hostname github.com "repos/devantler-tech/world-at-ruin/commits/$revision" 2>/dev/null |
  jq -e --arg sha "$revision" '.sha==$sha and .commit.verification.verified==true' >/dev/null || stop signature
unset GH_TOKEN GITHUB_TOKEN

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' INT TERM
mkdir "$scratch/source"
# Only the reviewed Git tree enters Docker's build context.
git -C "$source_dir" archive --format=tar "$revision" | tar -xf - -C "$scratch/source" || stop source
dockerfile="$scratch/source/tools/spire-trial/Dockerfile"
smoke="$scratch/source/tools/smoke-spire-native.sh"
[[ -f $dockerfile && ! -L $dockerfile && -f $smoke && ! -L $smoke ]] || stop source

case $(docker info --format '{{.Architecture}}' 2>/dev/null) in
  amd64 | x86_64) arch=amd64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) stop architecture ;;
esac
docker build --platform "linux/$arch" --build-arg EXPERIMENTAL=true --build-arg "TARGETARCH=$arch" \
  --iidfile "$scratch/image-id" --file "$dockerfile" "$scratch/source" >"$scratch/build.log" 2>&1 || stop build
image=$(cat "$scratch/image-id") || stop build
[[ $image =~ ^sha256:[a-f0-9]{64}$ && $(docker image inspect --format '{{.Architecture}}' "$image") == "$arch" ]] || stop image
bash "$smoke" "$image" --experimental --witness-public-export "$issuer" >"$scratch/export.json" 2>"$scratch/export.log" || stop native-proof
bash "$root/scripts/validate-witness-discovery-artifact.sh" "$issuer" "$scratch/export.json" >"$scratch/public.json" || stop public-artifact
(
  set -o noclobber
  cat "$scratch/public.json" >"$output"
) || stop output
printf '%s\n' 'WITNESS_DISCOVERY_ARTIFACT=VERIFIED'
