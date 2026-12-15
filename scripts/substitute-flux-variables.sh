#!/usr/bin/env bash
#
# Does to rendered manifests what the platform's Flux Kustomization does after build, so
# they can be validated: every ${NAME} the platform provides is replaced, here by a
# placeholder its schemas accept (the name in lowercase, underscores as hyphens) instead of
# the private value OpenBao holds. A ${...} the platform does not provide fails, because
# Flux would substitute an empty string for it.
#
# Usage: substitute-flux-variables.sh <NAME>... <rendered-manifests >substituted
# Exit: 0 substituted, 1 the manifests use a variable not named, 2 usage error.

set -euo pipefail

content="$(
  cat
  printf x
)"
content="${content%x}"
for name in "$@"; do
  if ! [[ "${name}" =~ ^[_[:alpha:]][_[:alpha:][:digit:]]*$ ]]; then
    echo "substitute-flux-variables: '${name}' is not a Flux variable name" >&2
    exit 2
  fi
  placeholder="$(printf '%s' "${name}" | tr '[:upper:]_' '[:lower:]-')"
  content="${content//"\${${name}}"/${placeholder}}"
done
# A literal ${ is what is searched for: nothing here should expand.
# shellcheck disable=SC2016
if [[ "${content}" == *'${'* ]]; then
  echo "substitute-flux-variables: the manifests use a variable the platform does not provide:" \
    "$(grep -o '\${[^}]*}' <<<"${content}" | sort -u | tr '\n' ' ')" >&2
  exit 1
fi
printf '%s' "${content}"
