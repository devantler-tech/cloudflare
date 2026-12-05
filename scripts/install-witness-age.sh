#!/usr/bin/env bash
set -euo pipefail

[[ ${RUNNER_TEMP:-} == /* && -d $RUNNER_TEMP ]] || exit 1
scratch=$(mktemp -d "$RUNNER_TEMP/witness-age.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

curl --disable --fail --silent --show-error --proto '=https' --location --max-redirs 3 \
  --connect-timeout 10 --max-time 60 --output "$scratch/age.tar.gz" \
  https://github.com/FiloSottile/age/releases/download/v1.3.2/age-v1.3.2-linux-amd64.tar.gz
printf '%s  %s\n' cbe24006683f8eb669266162894b9a522a1af52f2665fbc63a4bb032ed26ac10 \
  "$scratch/age.tar.gz" | sha256sum --check --status
tar -xzf "$scratch/age.tar.gz" -C "$scratch" age/age
mkdir -m 700 "$RUNNER_TEMP/witness-age-bin"
install -m 700 "$scratch/age/age" "$RUNNER_TEMP/witness-age-bin/age"
