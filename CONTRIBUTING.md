# Contributing to the Cloudflare configuration

You can help by making an explanation clearer, correcting a step in the
documentation, or tightening a check. Discuss a substantial change in an
[issue](https://github.com/devantler-tech/cloudflare/issues) first: this
configuration describes the live DNS and storage that the portfolio's
platform depends on. Report a sensitive vulnerability through this
repository's private
[Report a vulnerability](https://github.com/devantler-tech/cloudflare/security/advisories/new)
form, not in a public issue or pull request.

Nothing in this guide needs a Cloudflare account, an API token or access to
the maintainers' infrastructure.

## Make a first documentation change

You need Git and the tools the
[README](README.md#check-the-configuration-locally) lists: among them
[ShellCheck](https://github.com/koalaman/shellcheck#installing), `jq`, age,
`kubectl` with its built-in Kustomize, and [yq](https://github.com/mikefarah/yq)
v4.44 or newer. There are no submodules.

Fork `devantler-tech/cloudflare` on GitHub. Replace `YOUR-LOGIN` with your
login:

```sh
git clone https://github.com/YOUR-LOGIN/cloudflare.git
cd cloudflare
git switch -c docs/first-contribution
```

Make a small wording improvement in `README.md` that leaves the commands and
the ownership rules as they are. Then, from the repository root, run the local
checks:

```sh
scripts/test.sh
git diff --check
```

`scripts/test.sh` exits 0, and its last line is
`CLOUDFLARE_RECOVERY_PACKAGE=CHECKED format=age_v1 checksum=match`;
`git diff --check` prints nothing. The
[README](README.md#check-the-configuration-locally) explains what the script
covers and what it does not prove.

[CI](.github/workflows/ci.yaml) runs the same script. It also scans
`README.md` and `AGENTS.md` for links to retired repositories and checks that
scan against failing fixtures. You do not need to run that part locally.
Repeating it needs Go and a build of the released validator; `AGENTS.md`
describes how.

## Changing the configuration

Read [AGENTS.md](AGENTS.md) before changing a file in `deploy/` or a script.
In short:

- Give a managed resource in `deploy/` either `[Observe]` or `[Observe, Create,
  Update]`; `scripts/tests/test-deploy-management-policies.sh` refuses any other
  set.
- Never give the zone or an R2 bucket the `Delete` management policy.
- Never write an account or zone ID, a token scope or a private name into
  `deploy/`. A private value is a Flux variable.
- Never commit credentials or tokens in plaintext. The narrow
  authenticated-ciphertext recovery exception is defined by `AGENTS.md` and the
  recovery package checker.

A pull request can only be checked for form and schema here. What it would
change in the live account is decided by the platform once it applies the
release, so say in the pull request which resources you expect it to change.

## What is not part of contributing

Inventory, rehearsal sessions and recovery are maintainer operations with
their own credentials and review. They are described in the
[bootstrap and recovery runbook](docs/runbooks/bootstrap-and-recovery.md). Do
not run them to validate a pull request, and do not export
`CLOUDFLARE_API_TOKEN` for the local checks.

## Submit your change

Review the diff,
[configure commit signing](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits)
and stage only the paths you changed. Use a [Conventional Commits](https://www.conventionalcommits.org)
subject that describes the outcome. For the README-only change above:

```sh
git add README.md
git commit -S -m "docs: clarify the local configuration check"
git push -u origin docs/first-contribution
```

Open a **draft** pull request to `devantler-tech/cloudflare:main` using the
inherited
[pull request template](https://github.com/devantler-tech/.github/blob/main/.github/PULL_REQUEST_TEMPLATE.md).
Keep Why and What focused on the problem and the outcome for the reader, link
the issue for substantial work, and put detailed validation evidence in a
comment. Say so if you used AI assistance.

Before a pull request merges, the required CI checks must pass, every review
conversation must be resolved, and a substantive review must have succeeded on
the exact current head, so a new push needs a new review. Pull requests are
squash-merged. Follow the inherited
[code of conduct](https://github.com/devantler-tech/.github/blob/main/.github/CODE_OF_CONDUCT.md)
and preserve the [Apache-2.0 license](LICENSE).
