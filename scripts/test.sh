#!/usr/bin/env sh
set -eu

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

shellcheck scripts/*.sh scripts/*.shlib scripts/tests/*.sh scripts/tests/*.shlib
bash scripts/tests/test-witness-discovery-public.sh
bash scripts/tests/test-witness-discovery-artifact.sh
bash scripts/tests/test-witness-discovery-object-store.sh
bash scripts/tests/test-witness-discovery-configuration.sh
bash scripts/tests/test-witness-managed-origin.sh
bash scripts/tests/test-witness-discovery-workflow.sh
bash scripts/tests/test-portal-rehearsal-sessions.sh
bash scripts/tests/test-stage-recovery-session.sh
bash scripts/tests/test-portal-journal-protection.sh
bash scripts/tests/test-cloudflare-connection.sh
bash scripts/tests/test-dns-snapshot.sh
bash scripts/tests/test-bootstrap-inventory.sh
bash scripts/tests/test-recovery-package.sh
bash scripts/tests/test-recovery-package.sh pq
bash scripts/tests/test-deploy-management-policies.sh
bash scripts/tests/test-deploy-journal-retention.sh
bash scripts/tests/test-deploy-backup-expiry.sh
bash scripts/tests/test-substitute-flux-variables.sh
bash scripts/tests/test-r2-session.sh
GOWORK=off GOFLAGS='' GOTOOLCHAIN=local go test -count=1 ./scripts/r2-source-lease-sign
bash scripts/tests/test-r2-recovery-source-lease.sh
GOWORK=off GOFLAGS='' GOTOOLCHAIN=local go test -count=1 scripts/check-native-workspace-list.go scripts/check-native-workspace-list_test.go
bash scripts/check-recovery-package.sh "$repo_root"
