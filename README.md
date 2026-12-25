# cloudflare

The devantler-tech Cloudflare account, declared as a Crossplane GitOps tenant of
the [`platform`](https://github.com/devantler-tech/platform).

[`deploy/`](deploy/) declares the account's objects:

- the `devantler.tech` zone, its settings and its bot management;
- the apex DNS records, as `DNSRecord`s, and the zone's other records, as one
  external-dns `DNSEndpoint`; and
- the R2 buckets, the account-removal journal's retention lock, the backup
  bucket's expiry rules and the witness trial bucket's development URL, kept off.

Each release publishes `deploy/` as a signed artifact, and the platform's Flux
applies it. Crossplane adopts each existing object, so nothing is recreated.
Crossplane keeps each object as `deploy/` declares it and never deletes one. The
zone only observes. The decision and its order are recorded in
[ADR 0003](docs/adr/0003-the-repository-becomes-the-crossplane-tenant.md).

The [`platform`](https://github.com/devantler-tech/platform) repository owns
the in-cluster consumers and tenant boundaries. A tenant can publish and roll
forward within those boundaries without a platform revision update. Changes to
Cloudflare privileges, shared DNS, storage, or other platform boundaries are
reviewed here or in `platform`, according to where the resource runs.

It is configuration for one organization's account, not a reusable module. You
can read it, check it locally and propose changes without any Cloudflare
access. These local checks grant no deployment access.

Beside `deploy/`, the repository keeps a few manual workflows. Each runs only
from `main` after a confirmed dispatch:

- **Cloudflare connection (read-only)** checks the CI token's read access.
- **DNS snapshot (encrypted, read-only)** and **Bootstrap inventory (encrypted,
  read-only)** export encrypted observations of the zone and the account.
- **Verify portal rehearsal scopes** checks the scopes of the platform's
  restore rehearsal. **Issue portal rehearsal journal sessions** gives that
  rehearsal short-lived R2 sessions.
- **Custody witness discovery trial** publishes, checks and removes two public
  files for World at Ruin's trial. See the
  [runbook](docs/runbooks/bootstrap-and-recovery.md#exercise-public-witness-discovery).

## Account removal journals

The portal's account-removal journal is a dedicated EU bucket with a 30-day
retention lock. The journal preserves portal account-removal evidence during
the supported backup window. Recovery controls determine when account records
can be cleaned up. `scripts/tests/test-deploy-journal-retention.sh` checks the
journal's protections in `deploy/`: the bucket and its lock stay in the EU, the
lock keeps exactly one 30-day rule, neither may be deleted, no lifecycle rule
expires the journal's objects or moves them to another storage class, and no
development URL is turned on for it. Rules for abandoned uploads are allowed.
The journal's name is private. It lives only in
`CLOUDFLARE_PORTAL_JOURNAL_BUCKET`, which `deploy/` uses as a Flux variable.

## Check the configuration locally

This is the first thing to run, and it needs no credentials and no Cloudflare
account.

You need:

- `kubectl`, whose built-in Kustomize renders `deploy/` for its
  checks, and [yq](https://github.com/mikefarah/yq) v4.44 or newer (v4.12 cannot
  parse its `to_json`);
- [ShellCheck](https://github.com/koalaman/shellcheck#installing), `jq`, and
  [age](https://github.com/FiloSottile/age) 1.3 or later (`age` and `age-keygen` on `PATH`;
  CI verifies the pinned 1.3.2 release archive before using it); and
- Bash 5 or newer as `bash` on `PATH`, GNU coreutils `timeout`, Go, curl
  with AWS V4 signing support, `zip`, and `unzip`.

On macOS, the system Bash 3.2 is insufficient. Install the additional tools
with Homebrew and select them for these checks:

```sh
brew install bash coreutils
export PATH="$(brew --prefix)/bin:$(brew --prefix coreutils)/libexec/gnubin:$PATH"
```

From the repository root:

```sh
scripts/test.sh
```

It lints the shell scripts, then runs the script tests, the management-policy
and journal checks of `deploy/` and the recovery-package check. On success it exits 0, and its
last line is:

```text
CLOUDFLARE_RECOVERY_PACKAGE=CHECKED format=age_v1 checksum=match
```

This check never contacts the Cloudflare API: every provider call in the tests
goes to a local stub. Do not set `CLOUDFLARE_API_TOKEN` to run it.

[CI](.github/workflows/ci.yaml) runs the same script on every pull request
and on every push to `main`, on a GitHub-hosted runner with no production
credentials. It also checks `deploy/` against the schemas of the provider and
external-dns releases the platform runs.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) walks through a first documentation change,
the local checks, and what a pull request needs before it can merge.

## Recovery

The manual workflows and the recovery checks are described in
[`docs/runbooks/bootstrap-and-recovery.md`](docs/runbooks/bootstrap-and-recovery.md).
They need the maintainers' private custody and are not part of local setup or
of a first contribution. The workflows read `CLOUDFLARE_API_TOKEN`. Keep it out
of shell history and plaintext repository files.

The retained pre-migration DNS snapshot lives as authenticated ciphertext in
[`recovery/`](recovery/). Its recovery key is the maintainer's post-quantum
recovery key, never stored in this repository, its Actions or the cluster. This
historical snapshot is not current desired configuration; the runbook
describes its limits and recovery checks.

The original ownership decision is recorded in
[`docs/adr/0001-cluster-independent-cloudflare-owner.md`](docs/adr/0001-cluster-independent-cloudflare-owner.md).
ADR 0003 records how the repository became the Crossplane tenant.

## Dependency updates

Dependabot proposes updates to the GitHub Actions this repository uses, as
configured in `.github/dependabot.yml`. A new third-party release waits seven
days before Dependabot proposes it as a version update; the wait does not
apply to Dependabot security updates. Updates require the existing CI and
review gates and are never auto-merged. CI reads the provider version from the
platform's `Provider` manifest, so no updater changes it here. Dependency
automation has no production credentials.
