# AGENTS.md — devantler-tech/cloudflare

This is the canonical repository guidance. The portfolio-wide engineering
contract in [`devantler-tech/monorepo`](https://github.com/devantler-tech/monorepo/blob/main/AGENTS.md)
also applies.

## What this repo is

The cluster-independent declarative owner for Cloudflare resources that must
exist before the Kubernetes platform, Flux, or Crossplane can start. It manages
the account boundary, the primary zone, bootstrap DNS, R2 buckets and lifecycle
rules, and scoped Cloudflare service tokens with OpenTofu.

This repository is becoming a Crossplane GitOps platform tenant
([ADR 0003](docs/adr/0003-the-repository-becomes-the-crossplane-tenant.md)).
`deploy/` holds what the platform applies: the zone's DNS records as an
external-dns `DNSEndpoint`, and `provider-cloudflare` managed resources. Each
object moves from OpenTofu to `deploy/` by adoption, never by recreation. A
managed resource stays Observe-only until OpenTofu can no longer write it: until
the change that deletes the OpenTofu apply workflows has merged with no apply
queued or running. DNS records move one record set at a time through the
runbook's handover instead, and every handover finishes first (ADR 0003, decisions 5 and 6).
Never write a zone or account ID, a token scope or an IP condition into
`deploy/`: those come from OpenBao. A private value that `deploy/` must still
use, such as the portal journal's bucket name, is a Flux variable,
`${CLOUDFLARE_PORTAL_JOURNAL_BUCKET}`: the platform's Flux Kustomization
substitutes it from OpenBao (`secret/infrastructure/cloudflare/tenant-variables`).
A new variable goes into OpenBao and the CI `Build manifests` step's list in the
same change. A changed record in
`deploy/dns-endpoint.yaml` needs the platform's `restrict-explicit-dns-records`
allow-list changed first. CI validates `deploy/` against the provider release
and the external-dns `DNSEndpoint` CRD the platform runs
(`scripts/validate-crossplane-schemas.sh` and its self-test), after
`scripts/substitute-flux-variables.sh` puts placeholders in for the variables.

Platform-specific consumers stay in `devantler-tech/platform`: ExternalSecrets,
external-dns, cert-manager issuers, backup destinations, egress, admission
policy, and the capabilities granted to tenants.

CI checks links in `README.md` and this file against the repository-owned retired
catalogue list in `.github/retired-repo-links.json`. The required guard verifies
clean documentation, rejected retired links, and missing configuration. Run
`bash scripts/test-retired-repo-links.sh <released-validator-binary>` to repeat
the clean and disposable failure fixtures locally.

Required CI also runs MegaLinter on pull requests and merge groups, and verifies
protected `main` on push. The scan requires zero findings and fixes.

## Maintenance

- Use OpenTofu 1.12.x and the official Cloudflare provider version pinned in
  `versions.tf`.
- Pass credentials only through environment variables or the approved private
  CI secret store. Never commit plaintext credentials, private keys, state or
  plans. The maintainer-approved exception is authenticated ciphertext for
  essential bootstrap recovery in `recovery/`, bound by its registered package
  validator and an independently recoverable key. Ordinary service credentials
  stay in OpenBao. Paired state packages bind encrypted state and desired
  configuration to their reviewed source and run; authenticate recovery with
  the independently held identity before using either file.
- Import every existing resource before any apply. During migration, convert
  the plan to JSON and run `scripts/assert-no-destructive-plan.sh`; any delete
  or replacement is a hard stop.
- Keep the state backend and execution path independent of Kubernetes, Flux,
  Crossplane, OpenBao, and cluster-hosted runners. GitHub-hosted runners are the
  automation boundary.
- Keep `prevent_destroy` on the zone and every R2 bucket. A reviewed change may
  replace a DNS record only after the import migration is complete; zone or
  bucket destruction requires a separate, explicit change to that lifecycle
  boundary.
- The guarded DNS apply deletes a DNS record only through
  `.github/dns-retirements.json`: one reviewed entry per record, naming its
  `address`, `name`, `type` and current `content`, in the change that removes
  the record from `dns.tf`. `scripts/assert-no-destructive-plan.sh` and
  `scripts/check-dns-plan.jq` admit only a pure delete that matches its entry;
  replacements, unlisted deletes and deletes of anything but a DNS record stay
  refused. Remove an entry once its deletion is applied.
- Run `scripts/test.sh` before every PR.
- The confirmed main-only state-bootstrap workflow is a programmed data writer.
  It owns `recovery/cloudflare-state-<run>` branches and immutable
  `cloudflare-state-<run>-before` / `-result` tags. It writes only the registered
  ciphertext package and its fixed custody receipt, never `main` or credentials.
  Provider apply requires a successful custody check at that exact main revision.

