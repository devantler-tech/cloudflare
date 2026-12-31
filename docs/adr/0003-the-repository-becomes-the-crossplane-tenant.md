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
   - the DNS records no product owns, as external-dns `DNSEndpoint` resources, except the
     apex CNAME. external-dns discards a CNAME whose name also has other record types it
     manages, and deletes the CNAME once it owns it. The apex also has the mail domain's MX and
     TXT records, so the apex CNAME is a `provider-cloudflare` `DNSRecord` managed resource,
     adopted like every other object (decision 4), and its external-dns ownership record is
     never created. (Added on 2026-12-13, from the external-dns v0.24.0 planner's conflict
     rule.) The apex MX and TXT records are `DNSRecord` managed resources too. external-dns
     names a record's ownership record by splitting the name at its first dot, so the apex's
     would be `_externaldns.<type>-devantler.tech`, outside the zone, and external-dns can
     never own an apex record. These apex `DNSRecord`s are not external-dns handovers. They
     stay in `dns.tf` and only observe until the change that deletes OpenTofu (decision 5),
     which comes after every handover. (Added on 2026-12-14, from the external-dns v0.24.0 TXT
     name mapper.)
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
5. **OpenTofu goes last, and all at once.** DNS records move to external-dns one record set at
   a time (decision 6). Nothing else is forgotten one by one. Once every DNS handover has
   finished all three of its applies, and every other object is observed by Crossplane and
   matches Git, one change deletes the OpenTofu apply and journal workflows, the OpenTofu files
   and the recovery scripts, and OpenTofu can never write again. The state bucket is retired
   once no state in it is needed.
6. **Writes never overlap.** An OpenTofu apply runs from the commit it was dispatched at, and
   applies queue behind each other, so an older apply can still run after a newer commit lands.
   - **A DNS record set**, every record with the same name and type, moves as one in the three
     applies the runbook lists:
     1. Forget every record in the set.
     2. Add the set's ownership record.
     3. Forget the ownership record.

     The `_dmarc` TXT records, for example, move together. Each apply runs only after the
     previous one has finished, with no older apply queued or running. All three go through the
     guarded `dns-apply` workflow. Its handover validator admits A, AAAA, CNAME and TXT records,
     underscore names included, and keeps its ownership checks. (Changed on 2026-12-14: it first
     admitted only A, AAAA and CNAME records without underscores, and the example was the apex
     TXT records. No apex record set moves to external-dns, see decision 2, and the only MX
     record is at the apex.)
   - **Every other object** stays Observe-only in Crossplane until the change that deletes the
     OpenTofu apply workflows has merged, with no apply queued or running when it lands. Every
     apply is a manual dispatch from `main`, so once the workflows are gone from `main`, none
     can run. Only a later change gives Crossplane `Update`. Because nothing is forgotten
     first, the plan guard and the state recovery checks never have to admit a state without
     the zone.

## Bootstrap and recovery

- **The provider's own token** is minted by hand by the account owner, read-only, and its value
  put in OpenBao. It is a user token, so no `AccountToken` can adopt or observe it: that kind
  finds only account tokens. (Changed on 2026-12-25 from "the provider then adopts it by name
  like every other token".) It is the only
  credential that has to exist before the provider can work. Read-only is decision 6 enforced
  by the credential: Crossplane cannot write anything while OpenTofu still can. The account
  owner widens it to the edit permissions by hand when the OpenTofu apply workflows are gone,
  and that edit keeps its value. (Changed on 2026-12-13 from "minted by one last OpenTofu
  apply": no workflow can apply a token, because the DNS apply's plan guard refuses every
  change that is not DNS or a zone setting, so that apply would have been a local one, run by
  hand, in about ten steps.)
- **The provider's token is an ordinary service key.** Only the provider in the cluster uses
  it, so OpenBao holds its only copy, like the platform's other service keys. The custody that
  ADR 0001 requires to stay reachable during a full platform outage is for what recovery needs
  without a cluster, and nothing does without a cluster. Its recovery path is the dashboard,
  which needs no cluster.
- **If the provider's token leaks or its value is lost**, nothing in Git can replace it,
  because the provider needs a working token before it can mint one. This is the one recorded
  bootstrap exception. The account owner rolls it in the dashboard, which keeps its
  permissions and stops the old value at once, and puts the new value in OpenBao. Only a
  deleted token is minted again, with the permissions OpenBao records next to it. The
  ExternalSecret refreshes the provider's Secret from OpenBao so the provider can resume
  reconciliation. Follow [The Crossplane provider's token](../runbooks/bootstrap-and-recovery.md#the-crossplane-providers-token)
  in the recovery runbook.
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
- `provider-cloudflare` grows from zone settings and bot management to the zone, R2, API
  tokens, including tokens whose scopes come from a Secret, and DNS records for the one record
  external-dns cannot hold.
- Until OpenTofu is removed, it and Crossplane both see the same objects. Each object is
  written by exactly one of them at a time: Crossplane only observes it until OpenTofu can no
  longer write it (decision 6).
