# ADR 0003: The repository becomes the Crossplane tenant

- Status: Accepted
- Date: 2026-12-12
- Supersedes: [ADR 0002](0002-bootstrap-minimum-and-the-rest-in-the-platform.md), except its fourth decision (nothing is recreated)
- Amends: [ADR 0001](0001-cluster-independent-cloudflare-owner.md)

## Context

ADR 0002 split the account in two: a bootstrap minimum (the zone, the R2 buckets and the API
tokens) stayed here in OpenTofu, and the DNS records, zone settings and bot management moved to
a new tenant, `devantler-tech/cloudflare-zone`. That left two repositories and two ways of
changing one Cloudflare account.

On 2026-12-12 the maintainer set a different end state: this repository is fully replaced by a
Crossplane GitOps tenant, keeps the name `cloudflare`, and absorbs `cloudflare-zone`. No
OpenTofu remains.

ADR 0001 kept these resources out of Kubernetes so that recovery would not depend on the system
being recovered. That concern is about creating resources, not about managing them. The zone,
the buckets and the tokens are Cloudflare objects: they outlive any cluster, and the platform
needs them to exist, not to be created, when it starts. ADR 0001's custody rule for token
values (a store that is reachable during a full platform outage) is independent of which tool
manages the tokens.

## Decision

1. **This repository becomes the tenant.** It publishes `deploy/` as a signed release, like
   every platform tenant, and the platform's Flux applies it. `cloudflare-zone` is retired
   (archived): its scaffold moves here.
2. **Everything in the account is declared in `deploy/`:**
   - the DNS records no product owns, as external-dns `DNSEndpoint` resources;
   - the zone, its settings and its bot management, as
     [`provider-cloudflare`](https://github.com/devantler-tech/provider-cloudflare) managed
     resources;
   - the R2 buckets, with their locks, lifecycle rules and managed domain, as managed resources;
   - the API tokens, as managed resources.
3. **Token definitions stay private.** Each token is declared in Git by name only. Its
   permission scopes, IP conditions and the account and zone IDs in its resources are read from
   OpenBao, never written here (maintainer's choice, 2026-12-12). A new token's value goes to the
   custody ADR 0001 requires.
4. **Nothing is recreated, and nothing is deleted by Crossplane.** Every existing object is
   adopted by name, observed until the provider's view matches Git, and only then managed. The
   zone, buckets and tokens never get the `Delete` management policy: that replaces OpenTofu's
   `prevent_destroy`. Records move to external-dns through one-time ownership records, as `www`
   did (#76, #78, #79).
5. **OpenTofu goes last.** Once every resource is adopted and checked, `removed` blocks make
   OpenTofu forget each one without destroying it. Then the OpenTofu files, the apply and journal
   workflows and the recovery scripts are deleted, and the state bucket is retired once no state
   in it is needed.
6. **The handoff is ordered, never simultaneous.** An OpenTofu apply runs from the commit it was
   dispatched at, and applies queue behind each other, so an older apply can still run after a
   newer commit lands. Each object therefore moves in three steps:
   1. Crossplane observes it only, so it cannot write.
   2. The `removed` change is applied, and that apply has finished with the object gone from the
      state. No other apply is queued or running at that point.
   3. Only then does a later change give Crossplane `Update`, or for DNS, let external-dns take
      the records over through their ownership records.

   An apply dispatched from a commit older than the `removed` change is never run after it:
   cancel it.

   Every `removed` change goes through the guarded `dns-apply` workflow, the only apply path for
   existing resources. Its plan guard, `scripts/check-dns-plan.jq`, admits only `no-op` today
   for anything except DNS records and the listed zone settings. The first change that forgets
   another kind of object widens the guard to admit `forget` for exactly that kind. The guard
   still rejects every `delete` and every replacement.

## Bootstrap and recovery

- **The provider's own token** is minted by one last OpenTofu apply, its value put in custody,
  and then adopted like every other token. It is the only credential that has to exist before
  the provider can work.
- **If the provider's token is lost or revoked**, nothing in Git can replace it, because the
  provider needs a working token before it can mint one. This is the one recorded bootstrap
  exception. The account owner mints a replacement by hand with the same permissions, which
  OpenBao records next to the token, and puts its value in custody. The provider then works
  again, and the next reconcile adopts the new token by name. The runbook lists these steps.
- **After a full cluster loss**, the platform starts with the buckets and token values that
  already exist, then Crossplane re-adopts every object. Nothing waits on Crossplane to create
  anything.
- **If a Cloudflare object is lost while the cluster is down**, it is recreated only when the
  platform is back. The bucket locks and the missing `Delete` policy make that loss unlikely.

## Consequences

- One repository and one way to change the account: a pull request to `deploy/`, released and
  applied by the platform.
- The OpenTofu state, its encrypted recovery package and the apply workflows' approval gates
  disappear. Review of `deploy/` and the platform's allow-list policies take their place.
- `provider-cloudflare` grows from zone settings and bot management to the zone, R2 and API
  tokens, including tokens whose scopes come from a Secret.
- Until OpenTofu is removed, it and Crossplane both see the same objects. Each object is
  written by exactly one of them at a time: Crossplane only observes it until OpenTofu has
  forgotten it (decision 6).
