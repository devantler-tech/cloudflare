# Bootstrap, import, and recovery

This procedure keeps Cloudflare recovery independent of the Kubernetes
platform. It never reads credentials from a cluster-hosted secret and never
writes plaintext credentials or state into this repository. Essential encrypted
state and configuration recovery packages use the custody procedure below.

## Prerequisites

The manual **Cloudflare connection (read-only)** workflow can check the existing
`CLOUDFLARE_API_TOKEN` CI binding before another credential handoff is requested.
Run it from `main` with confirmation `VERIFY_READ_ONLY`. Its guard runs before
checkout and credential use; it makes only fixed GET requests for the owned zone
and active account token, and prints capability verdicts without account data.
Missing or unverifiable access fails the check. Verified read access does not
establish state custody, import coverage or write permissions.
The workflow never imports, plans, applies or changes provider resources.

This follows GitHub's [manual workflow controls](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
and [environment-variable input handling](https://docs.github.com/en/actions/reference/security/secure-use#use-an-intermediate-environment-variable).

- OpenTofu 1.12.x, `jq`, and `age` 1.3 or later, which the post-quantum recovery
  key needs (to decrypt and check the DNS snapshot).
- A short-lived Cloudflare bootstrap token with only the permissions needed to
  read and import the inventoried resources.
- Separate R2 S3 credentials scoped only to the state bucket and state object.
- Private operator working custody and approved ciphertext recovery custody
  reachable during a platform outage; see Repository recovery custody below.

Export secrets through the operator's secure session. Do not place values in a
command, `.tfvars`, backend file, CI log, issue, or pull request.

## Encrypted DNS inventory

The **DNS snapshot (encrypted, read-only)** workflow is disabled until a manual
dispatch by the maintainer on `main` with `EXPORT_ENCRYPTED_DNS`. Before its
first real dispatch, obtain explicit approval for the transport: this is a
public repository, so its short-lived Actions artifact is downloadable by
other signed-in GitHub users. Only authenticated age ciphertext is uploaded;
the matching private identity is the maintainer's post-quantum recovery key,
never stored in this repository, its Actions or the cluster.
The public recipient is reviewed in `.github/dns-recovery-recipient.txt`.
Never dispatch unless that identity is recoverable and the destination is
approved. The workflow rejects reruns; a fresh snapshot needs a fresh dispatch.

This makes only fixed GET requests for the owned zone and its DNS records.
It verifies pagination counts, zone membership and record IDs, and preserves
all returned record fields. Missing access, partial pages, changing counts,
duplicates or invalid responses fail without an export. Pagination cannot
lock live DNS: retain a quiet change window and compare again before import.
This is a DNS snapshot, not a full account inventory or independent state.

Download the single `dns-snapshot.json.age` from the completed run into the
approved private recovery folder. Decrypt privately with the recovery
identity, check the source revision, owned-zone binding and complete records,
then confirm the encrypted recovery copy is readable before deleting the
Actions artifact. Retention is capped at one day; it is transport, never the
recovery store. Do not print plaintext, account details or identity material.
Temporary local custody requires a verified transfer to permanent independent
custody before cleanup; do not delete the only recoverable copy.

Existing import, state, no-destroy plan and first-apply approval requirements
below remain in effect. A completed snapshot does not enable an apply.

## Current bootstrap observations

The manual **Bootstrap inventory (encrypted, read-only)** workflow accepts only
`EXPORT_BOOTSTRAP_INVENTORY`, the approved operator, reviewed `main`, and a first
attempt. It uses the existing approved `CLOUDFLARE_API_TOKEN` Actions binding,
also used by the read-only connection check. No additional credential handoff
is required. The workflow never changes permissions or provider resources;
invalid dispatches stop before the credential-bearing step. A missing credential
stops before a provider call, and any insufficient read permission refuses the
entire export. There is no fallback to other DNS, tunnel or object-backup
credentials. Keep service credentials in OpenBao and the existing independent
runner copy in the approved repository secret store. This does not change the
token or its consumers. Never put credential values into an issue, plan,
command argument or chat.

The one-day artifact contains exactly two age-encrypted observations: the complete
owned-zone DNS result and the source-bound account metadata, visible token rows,
current token policy, and bucket metadata/lifecycle rules from the commercial
`default`, `eu`, and `us` jurisdictions. Each returned result set must have complete,
consistent pagination and unique identities. Bucket inventory is capped at 100
per jurisdiction, with at most 100 cursor pages, and token inventory at 1,000
visible rows. A denied or ambiguous read refuses the whole export. No object
contents or token secret values are read.

R2's response page-size hint may be absent or smaller than the requested limit.
Completeness requires stable total counts, cursor exhaustion and unique observed
bucket names; a page-size echo alone proves none of these. Explicit size hints
must remain consistent with the observed page and the bounded request. Optional
bucket hints stay exactly as returned: each encrypted entry retains its raw
`list_observation` separately from detail `metadata`, with the requested
jurisdiction recorded separately. Missing hints do not become desired
configuration or migration clearance, and a conflicting reported jurisdiction
or malformed hint is refused.

See the [R2 list response contract](https://developers.cloudflare.com/api/resources/r2/subresources/buckets/methods/list/).

`ENCRYPTED_READS` proves only that these scoped reads and encryption succeeded.
Failed runs report a fixed `INVENTORY_STAGE` and `INVENTORY_FAILURE` category,
plus `INVENTORY_HTTP_STATUS` as three digits or `none`. These diagnostics contain
no provider response bodies, URLs, account identifiers, bucket names or token
values. A reported HTTP status does not establish complete inventory access;
read the failure category before deciding whether another observation is useful.
Cloudflare may limit a token list to tokens created by the caller; the package
therefore labels token coverage `credential-visible-only`. It proves neither
account-wide token coverage nor write permissions. Government jurisdictions are
outside this observation. Provider reads are not an atomic snapshot: rebind live
facts immediately before import and plan. Migration readiness remains
`UNVERIFIED` until ownership, selected imports, state custody and the actual plan
are reviewed. Do not retain this transient inventory as a second permanent
configuration backup.

Before selecting imports, compare the current platform declarations and live
writers. Leave ExternalDNS-managed records and their paired TXT registry under
ExternalDNS; preserve certificate challenge ownership and static challenge
delegations. Import every existing resource in the explicitly selected adoption
set before any apply; do not import every record or account token merely because
it appeared in a provider list. Bucket objects and application prefixes remain
owned by their existing consumers.

API contracts: [account token listing](https://developers.cloudflare.com/api/resources/accounts/subresources/tokens/methods/list/),
[bucket listing](https://developers.cloudflare.com/api/resources/r2/subresources/buckets/methods/list/),
and [bucket lifecycle reads](https://developers.cloudflare.com/api/resources/r2/subresources/buckets/subresources/lifecycle/methods/get/).

The lifecycle response may omit its optional `rules` member. The encrypted
observation preserves that omission; it is not an instruction to configure an
empty rule list. A present `rules` value must be an array of valid, uniquely
identified rules. Explicit nulls, malformed rules and missing required rule
fields refuse the export with a fixed lifecycle failure category.

Cloudflare's [pinned Wrangler lifecycle model](https://github.com/cloudflare/workers-sdk/blob/96c555434f99ce05954432d8edd511233f569ed4/packages/wrangler/src/r2/helpers/bucket.ts#L472-L490)
permits the rule's prefix to be omitted, although the generated API reference
describes it as required. The reader accepts and preserves an omitted prefix
within a valid conditions object. A present prefix must be a string; explicit
nulls and malformed or missing conditions objects remain refusals. Omission is
an observation, never a generated empty prefix or desired rule change.

## First migration

### First state-bucket proposal

Run **State bootstrap plan (encrypted, read-only)** from reviewed `main` with
`PLAN_STATE_BOOTSTRAP`. It uses the existing CI credential, reads the owned zone
and verifies that the proposed default-jurisdiction state bucket is absent.
Only Cloudflare's documented [NoSuchBucket response](https://developers.cloudflare.com/r2/api/error-codes/)
counts as absence; permission errors and an existing bucket stop the proposal.

The workflow initializes a private local backend and imports only the existing
zone. It then saves a real OpenTofu plan using the repository's pinned provider.
The permitted proposal is exactly one unchanged zone and one new protected state
bucket. All existing DNS records, buckets and tokens remain outside this first
adoption set. An unrelated change, zone update, deletion, replacement, deferred
evaluation or provider error stops export. No apply command exists in this path.

The one-day `encrypted-state-bootstrap-plan` artifact contains the imported
state and complete desired configuration in the registered state-recovery
format, plus encrypted binary and JSON plans. `plan-manifest.json` binds their
plaintext and ciphertext digests to that state generation, source revision and
run. Tool output and decrypted files stay in transient private scratch.

A failed proposal exports no successful plan package. After recipient validation,
it may retain a separate one-day `encrypted-state-bootstrap-diagnostics` artifact
containing an encrypted, bounded archive of the fixed provider observations and
tool logs. Decrypt only in private custody and inspect its source/run and failure
stage before reading the logs. This evidence is not an approved plan or a state
recovery generation. Early dispatch or credential refusals collect nothing.

Before approving an apply, download into private custody, verify the source/run
against Actions, run `check-state-recovery-package.sh` with the independent
identity, decrypt both plans privately, and check every manifest digest. Read
the complete JSON plan and compare its state/configuration binding. A successful
encrypted export proves a proposal, not custody publication, backend locking,
write permission or disaster recovery. The saved imported lineage must be
preserved when preparing its reviewed apply; do not initialize a second lineage
or silently regenerate the approved plan. Apply and state migration remain
separate gated work below.

### Guarded first apply and independent recovery publication

The **State bootstrap (guarded apply and independent custody)** workflow is
manual, main-only, first-attempt-only and serialized with the bootstrap plan.
It does not activate the remote backend or adopt DNS records. General applies
remain disabled. Never rerun a failed invocation: inspect its retained evidence
and establish the actual provider/state outcome before a new confirmed run.

First run `mode=check`, `confirmation=CHECK_STATE_CUSTODY`. It uses no provider
credential or plaintext state. The existing Actions token publishes only the
retained ciphertext package and a custody receipt. GitHub's native
[commit API](https://docs.github.com/en/graphql/reference/commits#createcommitonbranch)
signs the data commit; the driver checks its signature, parent and exact remote
file bytes. Immutable `cloudflare-state-<run>-before` and `-result` tags retain
the generation independently of both the cluster and branch cleanup. The
programmed data branch is `recovery/cloudflare-state-<run>`. Nothing writes main.

The approved proposal metadata is `.github/bootstrap-plan-approval.json`. After
authenticating the original encrypted plan package privately, prepare a JSON
envelope with exactly four base64 strings: `state`, `configuration`, `plan` and
`planJson`. These are respectively the verified imported state, complete JSON
variables, saved binary plan and its original JSON rendering. Keep the envelope
in private custody, below 48 KiB, and save it as the protected Actions DATA secret
`CLOUDFLARE_BOOTSTRAP_APPROVED_DATA`. It is not a new provider key. Never put a
recovery private key in Actions, arguments, output, or the envelope.

Verify the existing provider token's current write capability before selecting
`mode=apply`, `confirmation=APPLY_STATE_BOOTSTRAP`, and the prior `custody_run`.
The driver independently authenticates that successful check's native Actions
run, same reviewed main revision, signed result commit, check-mode receipt and
unchanged recovery files. A stale, failed, different-source or apply-mode run
cannot satisfy this gate. A main revision change requires a new custody check.

Apply decodes the approved bytes only into verified runner tmpfs, preserves the
imported lineage, checks the pinned native saved-plan rendering and exact
one-bucket/no-update/no-delete boundary, and freshly verifies bucket absence.
It applies that saved binary once. It captures and encrypts the resulting state
even after a partial apply or unsuccessful convergence, then verifies permanent
Git publication. A failed apply, changed provider plan, unsigned/moved Git
commit or incomplete readback is UNVERIFIED even if recovery bytes were retained.

The fixed ciphertext-only artifact is a seven-day fallback if publication fails.
Failed native capture also encrypts bounded local state/log diagnostics; it never
publishes plaintext. Cancellation or missing capture is unverified: retain all
evidence and reconcile the provider with the last authenticated lineage before
retrying. Recover the tagged package into private custody and authenticate it
with the independent identity before later migration steps. Keep the prior
verified generation until this succeeds. Remove the one-use DATA secret only
after the resulting recovery generation has been verified independently.

The first apply proves only this selected bootstrap change and local-state
provider convergence. It does not prove remote backend locking, independent
clean-environment recovery, later imports or general automation readiness.

### Migration and recovery gates

1. Inventory zones, records, buckets, lifecycle and lock settings, members, and
   tokens by identifier and purpose. Record no token values.
2. Fill a gitignored `production.auto.tfvars` from
   `production.tfvars.example`. Keep resource keys stable and descriptive. It is
   the production inventory every plan depends on: without it OpenTofu prompts
   for `account_id` and `zone_name`, and the empty resource maps plan removals.
   Keep its reviewed desired configuration encrypted with this repository's
   owner, alongside the state recovery copy, and refresh it in the same change.
   Never commit the plaintext file or replace a complete inventory with empty maps.
3. Copy `backend.hcl.example` to the gitignored `backend.hcl`, omitting backend
   credentials. Supply those through `AWS_ACCESS_KEY_ID` and
   `AWS_SECRET_ACCESS_KEY`.
4. Before the R2 state bucket is available, select the local backend with a
   temporary, gitignored override and initialize. `tofu init -backend=false`
   does not work here: it skips backend initialization, so `tofu import` and
   `tofu plan` stop with "Backend initialization required" while `versions.tf`
   declares the S3 backend.

   ```sh
   printf 'terraform {\n  backend "local" {}\n}\n' >backend_override.tf
   tofu init
   ```

5. Import the zone, DNS records, R2 buckets, and account tokens using the import
   formats in the official Cloudflare provider documentation. R2 lifecycle
   resources cannot currently be imported; copy their live rules exactly into
   configuration and review the provider's read/plan result before applying.
6. Create a saved plan and enforce the migration invariant:

   ```sh
   tofu plan -out=migration.tfplan
   tofu show -json migration.tfplan >migration.tfplan.json
   scripts/assert-no-destructive-plan.sh migration.tfplan.json
   ```

7. Review every create and update. A delete or replacement is a failed
   migration, even when the resource appears obsolete. The only expected
   creates are the lifecycle rules from step 5, any new account tokens, and the
   protected state bucket when it was absent from the inventory.
8. Apply exactly that reviewed plan, still on local state, with a write-scoped
   bootstrap token:

   ```sh
   tofu apply migration.tfplan
   ```

9. Hand every new token value to approved custody without printing or writing
   it: pipe `tofu output -json account_token_values` straight into the custody
   system's stdin import, then confirm receipt by reading back each entry's name
   and version, never its value. A token that exists only in state is not
   delivered.
10. Before migrating state, capture `tofu state pull` into a private transient
    file and convert the complete `production.auto.tfvars` from HCL to JSON using
    the commands below. Pass both files to the state packaging helper, verify
    authenticated recovery, then transfer the encrypted package to this
    repository's approved recovery custody independently of R2. Remove the
    caller-created plaintext capture files only after that permanent copy is
    verified. The historical DNS observation is not a state backup.
    Refresh that copy after every apply, and do not enable apply automation
    until it refreshes the copy after each successful apply.
11. Once the state bucket exists and has recovery access, remove the override and
    migrate the local state into R2:

    ```sh
    rm backend_override.tf
    tofu init -migrate-state -backend-config=backend.hcl
    ```

12. From a fresh operator environment, initialize only from the repository,
    private custody, and R2 backend: restore `production.auto.tfvars` from its
    encrypted custody copy before planning. Confirm `tofu plan -detailed-exitcode`
    returns exit code 0 before enabling apply automation. While one plan holds
    the state lock, confirm a second `tofu plan -lock-timeout=0s` fails to
    acquire it; a second plan that proceeds means locking is not in effect.

## Isolated native alert-journal proof

The opt-in **Alert journal native R2 proof** workflow validates the existing
[journal implementation](https://github.com/devantler-tech/platform/pull/5329)
against actual R2 conditional writes before alert-route activation. Dispatch
once from reviewed `main` with `PROVE_ALERT_JOURNAL`. It compiles the fixed,
reviewed Platform revision before restoring the existing CI credential.

The workflow obtains a fifteen-minute session restricted to one synthetic proof
object in the independently managed state bucket. It first requires that object
to be absent and verifies that the same session cannot read infrastructure-state
metadata. It then runs the journal's existing native test for competing writers,
a lost acknowledgement and a process exit after persisting an intent. The
parent credential never enters the test process; no new permanent token is
created. Infrastructure state, provider resources and DNS remain unchanged.

The proof object is retained. Never delete or overwrite it to repeat a failed
trial: inspect the encrypted evidence and establish its actual outcome first.
Only authenticated ciphertext and source/run binding metadata leave private
runner scratch. Download the one-day `encrypted-alert-journal-native-proof`
artifact and decrypt it with the independently held recovery identity.
Verify its source/run, the pinned journal source, successful native receipt,
positive authentication and scope-denial observations before accepting it.

This tests the storage protocol, not production journal custody, rotation,
retention, route cutovers or user notification delivery. Those remain under
[the alerting migration](https://github.com/devantler-tech/platform/issues/4683).
Do not configure the infrastructure-state bucket as the production journal.

## DNS changes

The records this repository owns are declared in `dns.tf`. Records that the
platform's external-dns owns stay with it, together with their `_externaldns.`
TXT registry. That includes the Email sender's SES `bounce` records.
Certificate challenges stay with their issuer. Never declare the typeless
`_externaldns.devantler.tech`: external-dns would read it as owning the apex,
then delete the apex MX and TXT records that company Email depends on. The
plan check refuses it.

Every change is a reviewed pull request, then two dispatches of **DNS plan and
guarded apply** from `main` at that merged revision:

1. `mode=plan`, confirmation `PLAN_DNS`. This changes nothing.
2. `mode=apply`, confirmation `APPLY_DNS`, after reading the plan's summary.

For the paired portal rehearsal prerequisite, select `scope=portal-rehearsal`
for both dispatches. This scope admits only the Apple verification record's TTL
correction to 3600 seconds. A bot-management refresh is allowed only when the
provider has no bot-management change to apply. Both post-apply checks require a
plan with zero changes and zero drift before the recovery checkpoint is retained.

Both runs work against the authoritative R2 state through a 15-minute storage
session derived from the existing `CLOUDFLARE_API_TOKEN`; the configuration
comes from `CLOUDFLARE_BOOTSTRAP_CONFIGURATION`. The live state must still be
exactly the retained `recovery/backend-source/` generation, so an earlier apply
that was not yet retained refuses every new run. A declared record that the
plan would create is imported when exactly one live record that nothing here
manages yet has the same name, type and content. It stays a real create only
when no such record has that name and type. A changed content, more than one
match, a record already managed here, or a record that external-dns owns
refuses the run.

The saved plan must then pass `scripts/assert-no-destructive-plan.sh` and
`scripts/check-dns-plan.jq`. Only DNS records and the zone settings in `zone.tf`
may change. Those settings, the bot management configuration and the listed
zone settings, always exist, so they are imported by zone, never created or
forgotten, and may be updated by the change that imports them. Imports must leave
their record exactly as it is. Creates, updates and `removed` blocks with
`destroy = false` are admitted; replacements are not. A delete is admitted only
as a reviewed retirement of a DNS record, described below. A created or
updated record must have a known name and must not be owned by external-dns.
An `_externaldns.` ownership record must claim at least one live record. Each
record it claims must be one the same plan stops managing, or one nothing here
manages that `.github/dns-handover.json` names. That reviewed list hands a
record to external-dns explicitly, so a marker can never hand over a mail
record, or any record nobody chose, by accident. The public
log shows `DNS_PLAN` and `DNS_DRIFT` lines, with the `dns.tf` addresses,
actions and changed attribute names, plus counts for anything keyed by the
private configuration and one `DNS_UNMANAGED` count, by type, of live records
that nothing owns. Names, values, identifiers and tool output stay in the
encrypted evidence.

In apply mode the run encrypts the state before and after the apply, even
when the apply fails, and then requires a clean plan. The script never force-kills
the apply, because a killed apply would leave the R2 lock and unrecorded
changes behind. After a successful apply, a second job initializes from R2 on
a fresh runner and must also find nothing to change. Afterwards,
download the `encrypted-dns-change` and `encrypted-dns-recovery` artifacts,
authenticate the `after` and `recovered` packages with the independent
identity (`check-state-recovery-package.sh --identity-file`), and retain the
`after` package in `recovery/backend-source/` through a signed pull request:
a data-only one, or the next DNS change. The configuration does not change, so the configuration secret stays
as it is. The next DNS change is possible only after that pull request merges.

If an apply fails or stops part-way, do not dispatch again. The state has
moved on, so every new run is refused until it is retained. Authenticate the
`after` package from `encrypted-dns-change`, and the `errored.tfstate` in its
evidence if OpenTofu could not save to R2. Compare the state with the live zone
and retain the package that matches what Cloudflare actually holds. Then
dispatch a plan to see what is still pending.

To hand records to external-dns without a gap, move a whole record set at once:
every record with the same name and type, such as all the `_dmarc` TXT records.
Its `DNSEndpoint` entries must already be live, because external-dns deletes a
record it owns that no source declares. They must match the live records
exactly, TTL included: external-dns gives a record set one TTL, so first make
the TTLs in a set equal through an ordinary DNS change.

Never hand over an apex record set, and never create an apex ownership record.
external-dns names a record's ownership record by splitting the name at its
first dot, so the apex's would be `_externaldns.<type>-devantler.tech`, a name
outside the zone. It also discards a CNAME whose name has other record types it
manages, and deletes it once it owns it. The plan guard refuses the apex in
`.github/dns-handover.json`. The apex CNAME, MX and TXT records are
`provider-cloudflare` `DNSRecord`s instead (ADR 0003, decision 2). Like every
object that is not a handed-over record set, they stay in `dns.tf`, observed by
Crossplane, until the change that deletes OpenTofu (ADR 0003, decision 5).

Every other record set moves in three changes. Apply each only after the
previous apply has finished and no older apply is queued or running (ADR 0003,
decision 6):

1. Replace the resource of every record in the set with a `removed` block that
   keeps the record (`lifecycle { destroy = false }`). The records stay in
   Cloudflare, and neither OpenTofu nor external-dns writes them.
2. Create the set's ownership TXT record. external-dns owns the set from then on.
   The same change lists the set in `.github/dns-handover.json`, because
   nothing here manages it any more. The plan guard admits A, AAAA, CNAME and
   TXT records in that list, underscore names included, and lets only the
   set's own typed ownership record claim them.
3. Forget the ownership record the same way, because external-dns now owns it.
   The same change drops the set from `.github/dns-handover.json`: no plan here
   writes an ownership record that claims it any more.

Finish all three changes for every record set before the change that deletes
the OpenTofu apply workflows (ADR 0003, decision 5). Without those workflows, a
forgotten record that has no ownership record yet would have no writer at all.

To undo an
apply, revert its pull request and run the same two dispatches; a revert that
would delete a record is refused unless that record gets a retirement entry, as
below. Restore deleted values by declaring them again.

To delete a record this repository manages, remove its resource from `dns.tf`
and, in the same pull request, add one entry for it to
`.github/dns-retirements.json`:

```json
{
  "retire": [
    {
      "address": "cloudflare_dns_record.<name>",
      "name": "<record name>",
      "type": "MX",
      "content": "<current content>"
    }
  ]
}
```

`type` is one of `A`, `AAAA`, `CNAME`, `MX` and `TXT`. Both
`scripts/assert-no-destructive-plan.sh` and `scripts/check-dns-plan.jq` admit
the plan's delete only when its actions are exactly `delete`, the resource is a
DNS record at the listed address, and its name (in full, lower-case form), type
and content before the change equal the entry. The plan check also refuses a
record that external-dns owns. A listed record is still never replaced, and
nothing but a DNS record is ever deleted. The list holds at most 20 entries
with unique addresses and nothing else; a malformed list refuses every run.
Once the deletion is applied, remove its entry in a later change.

### Company Email records

The company's mail for `devantler.tech` is delivered to the platform's own mail
server and sent through Amazon SES (devantler-tech/platform#5481). The MX moved from
iCloud on 28 November 2026. The addresses were removed from iCloud on 29 November
2026, so **iCloud is no longer a fallback**: never point the MX back at it, because
it would refuse the mail. When the mail server is down, senders retry for days;
restore the server instead of moving the MX.

- **MX:** `10 mail.devantler.tech`, the only one.
- **SPF:** `v=spf1 -all`. SES uses `bounce.devantler.tech`, with its own SPF record,
  as the envelope domain, so no server needs the domain itself.
- **DKIM:** the SES records, which external-dns owns. The mail server signs nothing.
- **DMARC:** `p=quarantine`, so mail that claims the domain and passes neither check
  goes to spam. SES passes both, and its users are the mail server, the business
  site and the customer sign-in. Give any other service that should send as the
  domain its own DKIM record first.

After an apply that changes these records:

1. Check the records on 1.1.1.1 and 8.8.8.8, and after the old TTL send one message
   from the company mailbox to an outside mailbox. Its headers must say `spf=pass`,
   `dkim=pass` and `dmarc=pass`.
2. The same day, retain the apply's `after` package from `encrypted-dns-change` in
   `recovery/backend-source/` through a signed pull request. Authenticate it with the
   independent identity first, and the `recovered` package from
   `encrypted-dns-recovery` too if the apply succeeded. The artifacts expire after
   7 days, and until this merges every DNS run is refused.

To undo such a change, revert its pull request, including section 4 of
`scripts/tests/test-dns-apply.sh`, then plan and apply. If the retention pull request
has not merged yet, the revert must carry the authenticated `after` package itself.
Until the revert merges, the account owner can edit a record by hand in the
Cloudflare dashboard, for example DMARC back to `p=none` if genuine mail lands in
spam. Dispatch no DNS run between that edit and the revert's merge: it would undo the
edit.

If an apply fails or stops part-way, follow the failed-apply steps above and do not
dispatch again. The `after` package is what the state holds whatever the zone was
edited to since, so retain that one even after a hand edit. The one exception is an
`errored.tfstate` in its evidence: OpenTofu could not save to R2 then, so compare both
with the live zone and retain the one that matches.

## Provision a reviewed bucket addition

The portal journal workflows add one reviewed R2 bucket at a time. Choose the
same `bucket` input in the plan and the apply: `portal-journal` (the private EU
journal with its 30-day lock), `platform-recovery` (the platform's separate
bucket for recovery data), `platform-recovery-rehearsal` (the synthetic
recovery source), or `witness-discovery` (the isolated SPIRE test bucket and
its disabled development URL). The default-jurisdiction bucket profiles
use automatic location and Standard class.
Choose `portal-rehearsal-control` after retaining the portal journal to add
the private EU control bucket for the fictional restore rehearsal. Recovery
checks its jurisdiction, disabled development URL and empty custom domain
list before the rehearsal can register its scope. The Platform rehearsal
source also requires a disabled development URL and no custom domains.
Additions run one after another. Retain the state from each apply before the next plan.

Run **Check portal journal recovery custody** with `CHECK_PORTAL_JOURNAL_CUSTODY`
at the signed main revision that will execute the apply. This checkpoints the
repository's encrypted recovery package and requires no provider credentials.
It does not replace independent authentication of a new recovery package.

Run **Portal journal plan** with the chosen `bucket` and `PLAN_PORTAL_JOURNAL`
at the signed main revision that will execute the apply. A successful first
attempt must produce `encrypted-portal-journal-plan` with exactly two creates
for the journal or witness, or one for either Platform recovery bucket or
the portal rehearsal control bucket. It allows zero updates or deletes. Record the SHA-256 of that
artifact's `manifest.json` after download.

The plan and apply bind to the same retained recovery manifest. A version 2
manifest authenticates the original state bytes and the complete state with
check results in a fixed order. The workflow accepts that order difference
while still refusing changes to state values. A version 1 manifest requires an
exact byte match.
Keep the privately configured journal name out of operational output.

Dispatch **Provision the protected portal journal** from the same signed main
revision with the same `bucket`, the custody run ID, plan run ID, manifest
SHA-256 and `APPLY_PORTAL_JOURNAL`. A proposal for one profile cannot be
applied as another: the apply derives its desired configuration from the
chosen profile and requires the proposal's digest.
The workflow independently checks the retained state, regenerates the scoped
plan and applies the saved native plan under the remote state lock. The fresh
runner pulls the resulting state, reads the bucket back from Cloudflare and
requires a clean provider plan. For the journal it checks the EU bucket,
30-day lock and lack of object expiration; for the platform recovery bucket it
checks the default jurisdiction, Standard class, no retention lock and lack of
object expiration. For the witness bucket it also verifies that the dedicated
development URL is disabled.

Independently authenticate the `after` and `recovered` state packages before
retaining the new generation in `recovery/backend-source/` through a signed
pull request. Update the private configuration input to the authenticated
paired configuration. If the apply fails part-way, retain and inspect any
`unsaved` capture as well as the remote `after` capture. Resolve custody and
the provider result before another apply. Do not retry an uncertain create.

For `platform-recovery-rehearsal`, Cloudflare's default seven-day cleanup of
incomplete multipart uploads can remain enabled. The bucket must have no rule
that expires completed objects or changes their storage class. When the
bucket already exists, retain its independently authenticated checkpoint and
update the paired private configuration input. Dispatch **Verify the existing
recovery rehearsal source** from reviewed signed main with that checkpoint
manifest's SHA-256 and `VERIFY_REHEARSAL_SOURCE`. This check sends five GET
requests for the bucket and its protections. The bucket addition workflow is
reserved for an absent bucket.

Storage provisioning alone does not activate customer removal. The portal and
recovery jobs require separate bucket-scoped credentials and a successful
fictional deletion and restore test against the registered journal. The
platform recovery bucket's own bucket-scoped credential is created by the
maintainer, outside this repository; no workflow here creates or hands over a
bucket credential.

### Verify the rehearsal scopes

An authorized operator or agent using the existing maintainer GitHub session can
run **Verify portal rehearsal scopes** from signed `main`. Generate a dedicated
age key for this receipt. Pass its public recipient as `receipt_recipient`,
the verified commit as `expected_head`, and `VERIFY_PORTAL_REHEARSAL_SCOPES` as
`confirmation`. The workflow reads the live retention and privacy controls
before writing the encrypted `portal-rehearsal-scopes` artifact.

Confirm the verification job succeeded on the first attempt at the expected
commit. Download its artifact, check its published digest, and decrypt it
locally with the temporary identity. Match the receipt's run and commit to the
verified workflow. Pass its journal and control digests as the respective scope
inputs to the protected Platform rehearsal through standard input. Keep the
receipt and identity out of logs and remove the temporary files after dispatch.

## Exercise public witness discovery

The trial requires the independently authenticated private witness bucket
generation and the reviewed World at Ruin fixture pinned by the trial workflow.
Run **Check portal journal recovery custody** on that signed Cloudflare main
revision. Configure `CLOUDFLARE_WITNESS_ACCOUNT_ID`,
`CLOUDFLARE_WITNESS_ACCESS_KEY_ID` and `CLOUDFLARE_WITNESS_DISCOVERY_TOKEN` in the
approved GitHub secret store for a dedicated bucket-only R2 parent credential.
The workflow uses it to issue short-lived grants for the two exact objects and
separate read-only inventory. The managed URL stays under the declarative owner
and its authenticated state.

Dispatch **Custody witness discovery trial** with mode `trial`,
`RUN_WITNESS_DISCOVERY` and the custody run ID. The workflow builds the public
bundle on a separate credential-free runner. The protected runner revalidates
the public bundle, records a private checkpoint and verifies the two staged
objects while the bucket is private. It briefly enables the registered development
URL and checks unauthenticated HTTPS, JSON media types and exact bytes. It
restores the private URL, removes the trial-owned objects, verifies the empty
bucket and checks that both public paths are unreachable.

After a successful run, use the independently held recovery identity to
authenticate the `witness-retire/after` state and configuration package in
`encrypted-witness-discovery-state`. Retain that private generation in
`recovery/backend-source/` through a signed pull request and update the
private configuration input from the authenticated pair before another
protected apply.

If a failed run has no `witness-private-checkpoint` receipt, inspect the
failure before dispatching again. The staging step requires successful receipt
upload, so the recovery dispatch has no checkpoint to authenticate in this case.

For an interrupted run with the receipt, dispatch mode `recover` with
`RECOVER_WITNESS_DISCOVERY`, the current custody run ID and the failed or
cancelled trial run ID. The workflow uses that run's protected checkpoint to
verify that only the managed URL could have changed, then retires it and cleans
up the objects owned by that run. Recovery authenticates the checkpoint against
the retained generation at the original signed trial revision. The current
custody check still verifies the active workspace. If retirement took effect
before its state write, the workflow reapplies the private setting through
OpenTofu. If publication took effect before its state write, the authenticated
state is already private. The workflow requires a zero-change locked plan and
disables only the checkpointed development URL in the Cloudflare API. It then
verifies that the native state is unchanged and the URL is private. Use the
resulting encrypted captures for independent authentication and retain the
verified private state generation before the next protected apply.

If a protected state step fails, the workflow reports the stage without
printing sensitive diagnostics. In private scratch, initialize the production
workspace from the verified configuration and scoped backend session. Run
`tofu plan -input=false -lock-timeout=0s` there and keep its output private.
For a lock error, use the diagnostic's lock ID and backend path to correlate
the lock with the original protected run. Confirm that its hosted runner has ended,
that no other workflow in the protected concurrency group is active or queued,
and that no other authorized writer holds the lock. If any of those checks
cannot be confirmed, leave the lock in place. For a confirmed orphan, the
maintainer runs `tofu force-unlock LOCK_ID` from that workspace for the exact ID,
then verifies the lock cleared before dispatching recovery. Leave locking
enabled throughout recovery and continue to protect the state object.

## Recovery

Retrieve short-lived Cloudflare and R2 state credentials from the independent
custody path, clone this repository on a clean machine, recreate `backend.hcl`,
restore `production.auto.tfvars` from its encrypted custody copy, and run
`tofu init -reconfigure -backend-config=backend.hcl`. A successful
state pull and clean plan proves the recovery path without Kubernetes.

If the state bucket itself is unavailable, stop automated applies. Restore or
import the protected bucket using a temporary local state (the
`backend_override.tf` from step 4 of the first migration) and reconcile the
remote state object from the encrypted recovery copy that step 10 creates and
every apply refreshes.
Never create a second authoritative state lineage.

## The Crossplane provider's token

`provider-cloudflare` signs in with one account API token, `provider-cloudflare`. Nothing in
Git can create it, because the provider needs it before it can create anything (ADR 0003,
Bootstrap and recovery). The account owner keeps it by hand:

1. **Mint it.** In the dashboard, go to **Manage Account → API Tokens → Create Token →
   Custom token** and name it `provider-cloudflare`. Give it only the Read permissions that the
   provider's README lists for the kinds in `deploy/`, with its zone resources limited to the
   zone. Its exact permissions stay out of Git (ADR 0003, decision 3).
2. **Put it in custody.** Store its value in OpenBao at `infrastructure/cloudflare/provider`,
   key `api_token`, and nowhere else. It is an ordinary service key: only the provider in the
   cluster uses it, and its recovery path is the dashboard, so it needs no copy outside the
   cluster (ADR 0003, Bootstrap and recovery). The platform's ExternalSecret builds the
   provider's Secret from it. Its definition joins it there in the change that adopts the
   token as an `AccountToken`.
3. **Widen it once.** After the change that deletes the OpenTofu apply workflows has merged
   (decision 5), edit the token to the Edit permissions of the same kinds. Editing keeps its
   value, so nothing else changes.

If the token leaks or its value is lost, including with OpenBao's data after a full platform
outage, **Roll** it in the dashboard and overwrite `api_token` in OpenBao. A rolled token keeps
its permissions, and the old value stops working at once. Never mint a second token instead: a
new token leaves the leaked one working. Only if the token was deleted, mint it again as in
step 1, with the Edit permissions once step 3 has happened, and store its value as in step 2.
The ExternalSecret picks up the new value within its refresh interval.


## Repository recovery custody

The maintainer approved retaining essential encrypted recovery data in its
owning repository on 29 October 2026. Ordinary service keys remain in OpenBao.
The recovery key is a post-quantum (ML-KEM-768 + X25519) age key held by the
maintainer; its private half is never stored in this repository, its Actions or
the cluster. Neither the live state backend nor its sole recovery key may depend
on a functioning cluster or its OpenBao instance.

`recovery/dns-snapshot.json.age` retains the approved pre-migration export from
run 40282002745. `recovery/manifest.json` binds its original capture time and
source revision, the export run, current public recovery recipient and ciphertext
digest. It is historical DNS inventory, not a current plan or OpenTofu state.
It does not establish that this repository has imported or manages live resources.

The retained payload was authenticated with its original identity, re-encrypted
directly to the then-current X25519 recovery recipient, then decrypted and compared
byte-for-byte. The old snapshot identity cannot decrypt this new copy. New
exports use the same public recovery recipient, so another wrapped private
key is unnecessary. Preserve the temporary source copies until the protected
merge and a fresh repository checkout's authenticated recovery are verified.

On 16 December 2026 every retained file in `recovery/`, `recovery/state/` and
`recovery/backend-source/` moved to the post-quantum recovery key the same way.
Each file was decrypted with its previous identity and re-encrypted directly to
the new recipient in one private pipe, then decrypted with the new identity, and
its SHA-256 was compared with the original plaintext's. Plaintext digests, lineage,
serial and source bindings are unchanged; only the recipient and the ciphertext
digests changed. The first-apply approval's `stateManifestSha256` follows the
re-encrypted initial generation. Workflow artifacts, evidence archives, tags and
data branches created before that date were encrypted to the previous recipient
and do not open with the recovery identity. Only state manifests record a
recipient, so read an encrypted file's age header before decrypting it: a second
line starting `-> X25519` needs the previous identity, and one starting
`-> mlkem768x25519` needs a post-quantum identity such as the recovery key.
Recover from the re-encrypted files in `recovery/`, not from older copies.

When the recovery key is replaced, move every file under `recovery/` the same
way, in one reviewed change that also updates the recipient file and manifests.
The package checks never decrypt, so they keep printing `CHECKED` for files the
retired key alone can open: authenticate every moved file with the new identity
from a fresh checkout after merge. Retire the previous identity only after that,
and only once no package made before the change still awaits retention: such a
package is encrypted to the previous recipient, and only the previous identity
can re-encrypt it.

Run `bash scripts/check-recovery-package.sh .` before using the package. CI
checks the exact file inventory, metadata shape, recipient binding, age header
and ciphertext digest. Its `CHECKED` result does not claim decryption or provider
recovery. Actual recovery must use the independently held identity through an
approved secure identity input and verify authenticated decryption. Keep any
operator scratch private and temporary; never put key values into shell commands,
history, logs or this repository. Nothing here fetches the recovery key
automatically.

Reviewed desired configuration belongs here. Cloudflare's API can provide a
current inventory for comparison and import, so there is no need for a second
manually maintained configuration catalogue. It cannot recover a record that
has already been deleted, and token metadata cannot recover a token's one-time
secret value. OpenTofu state also retains the binding between each remote object
and its stable configuration address. See the [Cloudflare import guidance](https://developers.cloudflare.com/terraform/advanced-topics/import-cloudflare-resources/),
[token documentation](https://developers.cloudflare.com/fundamentals/api/get-started/create-token/)
and [OpenTofu state purpose](https://opentofu.org/docs/language/state/).

Active state still belongs in the independently accessible locked R2 backend.
Its minimum authenticated encrypted recovery copy belongs with this owner,
including source revision, lineage and serial bindings. That state format,
publication path, actual lock-contention test and clean-environment recovery
remain part of the first migration. The retained initial generation contains the
runner-local zone import and matching desired configuration from the confirmed
bootstrap plan; it does not establish provider convergence or remote locking.
No apply automation is enabled by the packaging helpers.

### State recovery format

The optional `recovery/state/` generation contains exactly `manifest.json`,
`state.json.age` and `configuration.json.age`. It is separate from the historical
DNS observation. The repository checker validates this directory when present
and rejects additional plaintext files, symlinks and malformed packages.

From the reviewed, initialized OpenTofu working directory, capture state and
convert the current HCL variables in a private shell. These files may contain
credentials; retain them only in the new private capture directory and keep
command output there:

```bash
set -euo pipefail
umask 077
cloudflare_capture="$(mktemp -d)"
tofu state pull > "$cloudflare_capture/state.json" 2> "$cloudflare_capture/capture.err"
tofu console -var-file=production.auto.tfvars \
  > "$cloudflare_capture/variables.console.json" 2>> "$cloudflare_capture/capture.err" <<'TFVARS'
jsonencode({ account_id = var.account_id, zone_name = var.zone_name, dns_records = var.dns_records, r2_buckets = var.r2_buckets, r2_lifecycle_rules = var.r2_lifecycle_rules, account_tokens = var.account_tokens })
TFVARS
jq -er 'select(type == "string") | fromjson | select(type == "object")' \
  "$cloudflare_capture/variables.console.json" > "$cloudflare_capture/configuration.json"
bash scripts/prepare-state-recovery-package.sh "$PWD" \
  "$cloudflare_capture/state.json" "$cloudflare_capture/configuration.json" "$new_private_package" \
  "$reviewed_commit" "$capture_run_id" "$capture_time_utc"
```

The inputs are an OpenTofu version-4 state and the JSON form of the complete
`production.auto.tfvars` configuration. The canonical `cloudflare_zone.primary`
in state must bind the same account and zone as those variables. Packaging
freezes both input files, encrypts them to the existing recovery recipient
and reserves a new destination; it never overwrites an existing generation,
contacts a provider, imports, initializes a backend or applies anything. Private
scratch is removed on exit. Keep input files in approved private custody.

The public manifest binds capture time, reviewed source commit and capture run,
state lineage and serial, account/zone hashes, and both plaintext and ciphertext
digests. It contains no credential, account identifier, hostname or configuration
value. These labels do not authenticate a capture's provenance: independently
match its source and run against the actual reviewed pipeline before recovery.

Validate structure without a key, then authenticate the files privately:

```sh
bash scripts/check-state-recovery-package.sh "$PWD" "$new_private_package"
bash scripts/check-state-recovery-package.sh "$PWD" "$new_private_package" \
  --identity-file "$independent_identity_file"
```

The identity store must be an owned, regular, nonsymlink file with mode `0600`.
It may hold up to 32 native identities, including older SOPS identities. The
checker derives their public identities and streams only the unique matching
key through a private pipe; it ignores public-key comments and refuses unknown
identity formats. No private key is copied to another file, logged, put in a
shell/environment variable or supplied as a command argument. `CHECKED` verifies
only public structure and ciphertext digests. `VERIFIED scope=authenticated-files`
additionally proves authenticated decryption, plaintext digests, lineage/serial
and the paired account/zone configuration. An unrelated identity or inconsistent
pair refuses recovery. Nothing is restored to an active backend by either mode.

Publish a real encrypted generation only after its actual file-authentication
check, trusted capture/source verification and review. Preserve the previous
recoverable copy until a fresh checkout has passed the same check. After that
transfer and verification, remove only the caller-created plaintext capture:

```sh
rm -rf "$cloudflare_capture"
```

Retain the authoritative backend state and previous verified generation. A synthetic
test package is never an infrastructure recovery receipt. Recreating a clean
environment, restoring the sole state lineage, proving lock contention and
observing a clean provider plan are still separate required gates above. Never
enable apply automation before the after-apply capture/publication path exists.

## Isolated native backend prerequisite

Before migrating the imported state, review and merge the dispatch-only
`state-backend-proof.yaml` workflow. Store the privately authenticated
`recovery/backend-source/` configuration as the approved Actions configuration
secret `CLOUDFLARE_BOOTSTRAP_CONFIGURATION`, preserving its exact bytes. Its
plaintext digest must match that reviewed generation. The input boundary restores
the capture's single final LF if the secret-upload tool removed it, without
changing other bytes or relaxing the digest check. No independent recovery
private key is uploaded to Actions. Ordinary provider access continues to use
the existing `CLOUDFLARE_API_TOKEN`.

Run the workflow once from `main` as the approved operator with confirmation
`VERIFY_STATE_BACKEND`. It uses a GitHub-hosted runner and the common bootstrap
serialization group. It requests a 15-minute, object-read-write R2 session
restricted to its own synthetic prefix, without creating a long-lived token.
The parent token is withheld from all OpenTofu children, and inherited AWS and
OpenTofu configuration is excluded from their environment.

The pinned native OpenTofu CLI initializes a local synthetic module without
provider resources and writes its state. It then migrates that state to its
isolated R2 prefix using `init -migrate-state`. The confirmation helper accepts
only the pinned native empty-destination prompt, while OpenTofu holds both locks
and refreshes both states. A separate state-free declaration first enumerates
the destination with the native structured workspace API, then rechecks it while
the migration lock is held before confirmation. Only default is admitted; the
source's own saved backend and data are not used for this census. Local fixtures
require absolute state and workspace paths, so probing cannot silently inspect
a different relative location. Non-empty state, additional workspaces, unexpected
prompts and inherited command overrides refuse; no force-copy or overwrite is
accepted. The imported lineage and contents must match, and the native serial
may advance but never decrease. The workflow then holds the real backend lock through its
console while a second native plan must fail specifically on lock contention.
The console releases normally; no force-unlock is used. A fresh directory then
initializes using only HCL and short-lived credentials, pulls the same lineage,
serial and contents, and produces a zero-change plan. The synthetic state is
retained in its isolated run prefix as bounded diagnostic evidence. It is not
an authoritative infrastructure state generation.

Only `CLOUDFLARE_STATE_BACKEND=VERIFIED scope=synthetic-state` together with the
native encrypted evidence accepts this prerequisite. Download and authenticate
the encrypted archive with the independently held recovery identity.
Credential responses and authorization headers are excluded from that archive.
An early dispatch or configuration refusal may produce no archive. A failed
run is not rerun: diagnose its recorded stage and native evidence before a new
confirmed first attempt. This prerequisite alone neither migrates real state
nor accepts production recovery or general provider applies.

The pinned remote state manager resets imported metadata when its first
persistence refreshes an absent destination. The migration helper therefore
initializes only a verified empty S3 destination using a separate module with
no providers, resources or outputs. Its saved native plan must report zero
changes and empty prior/planned values before it can be applied. The native
saved-plan identity and locking refuse a competing state written between plan
and apply. No state metadata is hand-edited, and the original lineage and
nondecreasing serial remain mandatory after migration.

Before each native workspace census, curl's native AWS V4 signer requires a
successful listing of the exact workspace prefix. A bounded standard-library
XML validator requires the matching bucket and prefix, one explicit untruncated
result, no continuation and no objects. This compensates for the native
backend's compatibility behavior that hides denied workspace listings.
Credentials reach the signer only through an inherited input pipe, and the
numeric status remains in encrypted evidence. Raw responses stay outside that
evidence until success, complete validation and a credential-echo check pass.
Go and curl with
AWS V4 signing are required on the runner. The local S3 protocol fixture tests
the actual CLI's state behavior; only the independent real R2 trial accepts
provider behavior and credential scoping.

## Guarded production-state migration

The separately reviewed `state-backend-migrate.yaml` workflow performs only the
native backend initialization/copy and read-only provider checks. It never imports resources,
applies a provider-resource change, forces a copy, overwrites occupied state, or enables general
applies. Keep the original authenticated recovery generation throughout.

1. At the exact reviewed `main` revision, complete a first-attempt synthetic
   backend proof and independently authenticate its native evidence. The real
   migration checks that run's repository, workflow, operator, revision, first
   attempt and successful conclusion through the Actions API.
2. Through the approved private handoff, save the original authenticated state
   as canonical base64 in the one-use Actions secret
   `CLOUDFLARE_BOOTSTRAP_MIGRATION_STATE`. This is captured infrastructure data,
   not an additional provider credential. The input must match the complete
   registered state digest; the existing configuration input must match its
   paired digest. No private recovery key enters CI.
3. Dispatch once from `main` with `MIGRATE_STATE_BACKEND` and that `proof_run`.
   The first job initializes the captured local state and requires a zero-change
   provider plan before copying it into the empty production S3 backend. The
   original lineage and logical contents must survive; native serial advances
   are admitted only when they do not change those contents.
4. A separate hosted runner initializes from repository configuration and a new
   15-minute storage session. It receives no first-job artifact, local state,
   backend cache or plan. The frozen input is only an authenticated comparison
   reference. Both jobs prove native lock contention and normal release, capture
   paired encrypted recovery, and require a zero-change provider plan. The
   recovery job also runs after a first-job failure so a completed copy can be
   inspected without repeating or forcing it.
5. Download and authenticate both encrypted captures with the independent
   recovery identity. Check the recovered lineage, logical contents and
   serial, native migration log, actual lock refusal and provider plans. Retain
   the authenticated post-migration generation in `recovery/backend-source/`
   through a signed, reviewed data-only PR, preserving the earlier generation in
   history. Read it back and authenticate it again. Expiring artifacts alone do
   not accept custody. Remove the one-use Actions state setting after capture
   and independent verification. General applies remain disabled pending their
   own guarded execution and permanent after-apply recovery publication.

The backend key and workspace prefix are fixed in reviewed code, and the storage
session is restricted to that prefix. Each stage uses private RAM-backed scratch;
only selected encrypted evidence and the paired ciphertext package leave it.
Credential responses and headers are never archived. On any failure, inspect
the recorded stage and authenticated native evidence before a new confirmed
attempt; never rerun the migration or force-unlock to make the gate green.
