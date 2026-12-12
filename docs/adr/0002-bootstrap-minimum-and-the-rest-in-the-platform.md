# ADR 0002: Keep only the bootstrap minimum here; manage the rest from the platform

- Status: Superseded by ADR 0003, except decision 4
- Date: 2026-12-12
- Amends: [ADR 0001](0001-cluster-independent-cloudflare-owner.md)

## Context

ADR 0001 made this repository the OpenTofu owner of every Cloudflare resource, so
that recovery does not depend on the system being recovered. That reasoning
holds only for what the platform needs before it starts.

The portfolio now manages every system declaratively from Git, each by the
first tier that can hold all of its configuration: the system's own CRDs, then
Helm values, then plain manifests, then Crossplane managed resources
([devantler-tech/monorepo#5328](https://github.com/devantler-tech/monorepo/issues/5328)).
OpenTofu outside Crossplane may remain only for the bootstrap minimum
([#128](https://github.com/devantler-tech/cloudflare/issues/128)).

The platform already runs external-dns against this zone. It manages A, AAAA,
CNAME, MX and TXT records from `DNSEndpoint` resources, behind a reviewed
allow-list, and owns each record through a `_externaldns.` TXT registry entry.
This repository has already handed `www` to it that way (#76, #78, #79).

No upstream Crossplane provider fits the rest. The native
`crossplane-contrib/provider-cloudflare` is archived, and
`crossplane-contrib/provider-upjet-cloudflare` has never published a release.

## Decision

1. **The bootstrap minimum stays here, in OpenTofu.** These must exist, or be
   rebuildable, without a working cluster:
   - the account boundary and the zone;
   - the R2 buckets, with their locks, lifecycle rules and managed domain. The
     state bucket, the backup destinations, the platform recovery bucket and
     the account-removal journal hold recovery data. The witness-discovery
     bucket must stay independent of the cluster it serves as a witness for;
   - the scoped service tokens the platform reads before it starts, for DNS,
     certificates and storage, and the token of the Crossplane provider below.
2. **DNS records move to external-dns `DNSEndpoint` resources** (tier 1: the
   operator's own CRD). Records that belong to a platform product, such as `www`,
   the mail host and the Amazon SES records, already live with that product. The
   rest move to a new tenant, `devantler-tech/cloudflare-zone`: the apex, the
   documentation CNAME, the mail MX, SPF and DMARC records, and the
   domain-ownership proofs. Each one also needs an entry in the platform's
   `restrict-explicit-dns-records` allow-list.
3. **Zone settings and bot management move to Crossplane** (tier 4). No other
   tier can hold them. A native Go `devantler-tech/provider-cloudflare` manages
   them, built like `provider-anthropic`, and the same `cloudflare-zone` tenant
   declares them. The tenant publishes its manifests as a signed release, and
   the platform applies it like the other tenants. The tenant is not called
   `cloudflare` because this repository already has that name.
4. **Nothing is recreated.** A record moves the way `www` did. A one-time
   `_externaldns.` ownership record hands it to external-dns, then `removed`
   blocks with `destroy = false` drop both from this state. A zone setting
   exists for as long as the zone does: the provider first observes it,
   then manages it, and only then is it removed from this state the same way.

## Consequences

- This repository shrinks to the bootstrap minimum. A record or setting change
  outside it becomes a pull request to `cloudflare-zone`, and a new record also
  changes the platform's allow-list.
- A platform outage leaves every record and setting as it is at Cloudflare.
  Only changes wait for the platform. After a full rebuild, this repository
  restores its minimum first, then the platform reconciles the rest.
- Moved resources leave this state through `removed` blocks, never deletes,
  so `scripts/assert-no-destructive-plan.sh` stays a hard stop.
- The provider's own API token is minted here with the other bootstrap tokens,
  scoped to the zone's settings and bot management.
