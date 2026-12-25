# AGENTS.md — devantler-tech/cloudflare

This is the canonical repository guidance. The portfolio-wide engineering
contract in [`devantler-tech/monorepo`](https://github.com/devantler-tech/monorepo/blob/main/AGENTS.md)
also applies.

## What this repo is

The devantler-tech Cloudflare account as a Crossplane GitOps platform tenant
([ADR 0003](docs/adr/0003-the-repository-becomes-the-crossplane-tenant.md)).
`deploy/` holds what the platform applies: the zone's DNS records as an
external-dns `DNSEndpoint`, and `provider-cloudflare` managed resources for the
zone, its settings, the apex records, the R2 buckets, the journal's retention
lock, the backup bucket's expiry rules, the witness trial bucket's development
URL and the account API tokens that services depend on. Each object that already
existed came to `deploy/` by adoption, never by recreation.
OpenTofu is gone. Crossplane observes, creates and updates; it never deletes
(ADR 0003, decision 4). The zone and the tokens only observe.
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
(the shared `validate-crossplane-manifests` action), after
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

- Pass credentials only through environment variables or the approved private
  CI secret store. Never commit plaintext credentials, private keys or token
  values. The maintainer-approved exception is authenticated ciphertext for
  essential bootstrap recovery in `recovery/`, bound by its registered package
  validator and an independently recoverable key. Ordinary service credentials
  stay in OpenBao.
- Keep the manual workflows on GitHub-hosted runners, never cluster-hosted
  ones. The read-only checks and the DNS snapshot depend on nothing in the
  cluster, so they still work while the platform is down.
- Never give the zone or an R2 bucket the `Delete` management policy. Deleting
  the resource would then delete the zone or the bucket.
- Run `scripts/test.sh` before every PR.
