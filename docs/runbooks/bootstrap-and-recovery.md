# Bootstrap and recovery

These procedures run outside the Kubernetes platform. They never read
credentials from a cluster-hosted secret and never write plaintext credentials
into this repository. The retained DNS snapshot follows the custody procedure
below. The account's objects themselves are declared in `deploy/` and applied by
the platform; the README describes that path.

## Prerequisites

The manual **Cloudflare connection (read-only)** workflow can check the existing
`CLOUDFLARE_API_TOKEN` CI binding before another credential handoff is requested.
Run it from `main` with confirmation `VERIFY_READ_ONLY`. Its guard runs before
checkout and credential use; it makes only fixed GET requests for the owned zone
and active account token, and prints capability verdicts without account data.
Missing or unverifiable access fails the check. Verified read access does not
establish write permissions. The workflow never changes provider resources.

This follows GitHub's [manual workflow controls](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
and [environment-variable input handling](https://docs.github.com/en/actions/reference/security/secure-use#use-an-intermediate-environment-variable).

- `jq`, and `age` 1.3 or later, which the post-quantum recovery key needs (to
  decrypt and check the DNS snapshot).
- Private operator working custody and approved ciphertext recovery custody
  reachable during a platform outage; see Repository recovery custody below.

Export secrets through the operator's secure session. Do not place values in a
command, CI log, issue, or pull request.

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
lock live DNS: compare again before relying on a snapshot.
This is a DNS snapshot, not a full account inventory.

Download the single `dns-snapshot.json.age` from the completed run into the
approved private recovery folder. Decrypt privately with the recovery
identity, check the source revision, owned-zone binding and complete records,
then confirm the encrypted recovery copy is readable before deleting the
Actions artifact. Retention is capped at one day; it is transport, never the
recovery store. Do not print plaintext, account details or identity material.
Temporary local custody requires a verified transfer to permanent independent
custody before cleanup; do not delete the only recoverable copy.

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
configuration, and a conflicting reported jurisdiction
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
outside this observation. Provider reads are not an atomic snapshot: read live
facts again before relying on them. Do not retain this transient inventory as a
second permanent configuration backup.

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

## Company Email records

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

The MX and SPF records are `DNSRecord`s in `deploy/dns-record-apex.yaml`, and
the DMARC record is in the `DNSEndpoint` in `deploy/dns-endpoint.yaml`.
external-dns applies a DMARC change, and Crossplane applies an MX or SPF change
once the release that carries it is live. Never change these records in the
dashboard: Crossplane sets them back to `deploy/`. After a
change to these records, check them on 1.1.1.1 and 8.8.8.8, and after the old
TTL send one message from the company mailbox to an outside mailbox. Its headers
must say `spf=pass`, `dkim=pass` and `dmarc=pass`.

## Bucket credentials

A declared bucket alone does not activate customer removal. The portal and
recovery jobs require separate bucket-scoped credentials and a successful
fictional deletion and restore test against the registered journal. The
platform recovery bucket's own bucket-scoped credential is created by the
maintainer, outside this repository; no workflow here creates or hands over a
bucket credential.

## Verify the rehearsal scopes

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

If the journal bucket is lost, Crossplane creates the bucket and its lock again
as two resources, so a new bucket can briefly have no lock. In that gap an
object can be deleted or overwritten, and the lock then protects whatever is
left. The new bucket is protected only once this workflow succeeds, because it
reads the live bucket, lock and lifecycle back. That brings back no objects:
record what the lost bucket held as lost before calling the journal recovered.

## Exercise public witness discovery

The public witness discovery trial is being redesigned on Crossplane in
[#122](https://github.com/devantler-tech/cloudflare/issues/122) and
[#124](https://github.com/devantler-tech/cloudflare/issues/124). Its OpenTofu
workflow is gone. The private witness bucket and its development URL become
`deploy/` resources.

The trial's building blocks stay:

- `scripts/build-witness-discovery-artifact.sh` builds the public-only export
  on a credential-free runner. `scripts/validate-witness-discovery-artifact.sh`
  admits only the export that the isolated witness fixture produced.
- `scripts/witness-discovery-object-store.sh` stages and removes the two
  objects with short-lived grants from a dedicated bucket-only parent
  credential.
- `scripts/check-witness-discovery-public.sh` checks the two fixed discovery
  paths from a runner without write credentials.
- `scripts/read-witness-managed-origin.sh` reads the bucket's development URL
  and its visibility back from Cloudflare. It runs only from
  `witness-discovery-trial.yaml`, which the redesign brings back, so nothing can
  run it until then.
- `scripts/check-native-workspace-list.go` checks that a bucket listing is
  complete and holds exactly the expected objects.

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
3. **Widen it once.** The change that deleted the OpenTofu apply workflows (decision 5) made
   this step due. Edit the token to the Edit permissions of the same kinds. Editing keeps its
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
the cluster. The recovery key may not depend on a functioning cluster or its
OpenBao instance.

`recovery/dns-snapshot.json.age` retains the approved pre-migration export from
run 40282002745. `recovery/manifest.json` binds its original capture time and
source revision, the export run, current public recovery recipient and ciphertext
digest. It is historical DNS inventory, not current desired configuration. It does not
establish what `deploy/` manages.

The retained payload was authenticated with its original identity, re-encrypted
directly to the then-current X25519 recovery recipient, then decrypted and compared
byte-for-byte. The old snapshot identity cannot decrypt this new copy. New
exports use the same public recovery recipient, so another wrapped private
key is unnecessary. Preserve the temporary source copies until the protected
merge and a fresh repository checkout's authenticated recovery are verified.

On 16 December 2026 the retained snapshot moved to the post-quantum recovery key
the same way. It was decrypted with its previous identity and re-encrypted
directly to the new recipient in one private pipe, then decrypted with the new
identity, and its SHA-256 was compared with the original plaintext's. Its
plaintext digest and source bindings are unchanged; only the recipient and the
ciphertext digest changed. Workflow artifacts, evidence archives, tags and
data branches created before that date were encrypted to the previous recipient
and do not open with the recovery identity. Read an encrypted file's age header
before decrypting it: a second
line starting `-> X25519` needs the previous identity, and one starting
`-> mlkem768x25519` needs a post-quantum identity such as the recovery key.
Recover from the re-encrypted files in `recovery/`, not from older copies.

When the recovery key is replaced, move every file under `recovery/` the same
way, in one reviewed change that also updates the recipient file and manifest.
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

Reviewed desired configuration belongs here, in `deploy/`. Cloudflare's API can
provide a current inventory for comparison, so there is no need for a second
manually maintained configuration catalogue. It cannot recover a record that
has already been deleted, and token metadata cannot recover a token's one-time
secret value. See the
[token documentation](https://developers.cloudflare.com/fundamentals/api/get-started/create-token/).
