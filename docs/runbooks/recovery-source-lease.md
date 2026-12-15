# Delegate Cloudflare R2 reads for a recovery generation

The independent publisher uses the approved Platform source plan to collect
one OpenBao snapshot, its matching unseal copy and the selected mail backup.
The Cloudflare broker prepares a short-lived read-only credential for that
collection. The restore runner retrieves the published generation from its
independently held copy during an outage.
[Platform recovery runbook](https://github.com/devantler-tech/platform/pull/7592)

## Prepare an isolated rehearsal source

Use the [review example](../../examples/recovery-rehearsal-source/rehearsal-source.tfvars.example.json)
to propose a dedicated private Standard bucket for synthetic recovery data.
The guarded storage plan adds only the fixture bucket to the complete
owner configuration. Provisioning and provider charges need separate
approval. The fixture bucket uses the default R2 endpoint supported by the
publisher, and test objects can be removed after the rehearsal.
[Guarded bucket plan and apply](bootstrap-and-recovery.md#provision-a-reviewed-bucket-addition)

Before seeding, record a byte and request cap and the current Standard
operation usage for the account. Use a separately approved fixture writer
and a read-only parent for issuing the publisher's temporary lease. Verify
the bucket starts empty and use freshly generated synthetic native backup
records and an encrypted disposable Kopia repository. Bind the source plan
to the rehearsal bucket and the exact fixture paths. Preserve the seed
inventory for cleanup. The permanent recovery archive has its own
retention and permissions.
[R2 usage and pricing](https://developers.cloudflare.com/r2/pricing/)

After the rehearsal, reconcile the seed inventory against the fixture bucket
and approve deletion of those exact test objects. Verify that each is absent,
the bucket is empty and the temporary credentials have expired or been
revoked. Record the empty rehearsal bucket as a retained prerequisite for
the next run. Keep its ownership and deletion protection under the
declarative owner.

## Review the scope

Use the same private source plan that the Platform collector will receive.
Choose a lease duration that fits the approved collection window and the
expected time to copy the encrypted Kopia repository. The rendered scope
binds the local signing method, exact lifetime and approval deadline.

```sh
bash scripts/r2-recovery-source-lease.sh render "$SOURCE_PLAN" "$LEASE_SECONDS"
```

The offline output includes a digest and the proposed lease scope.
Review the account, bucket, read-only permission, lifetime, two exact backup
receipt paths, exact Raft snapshot path, unseal inventory prefix and mail
Kopia repository prefix. Approve the exact scope digest and expected
provider charges. Use an existing parent token scoped to object reads in
the approved bucket. Changing the parent permission or creating an
additional credential requires separate approval.
[Cloudflare temporary R2 credentials](https://developers.cloudflare.com/r2/api/s3/temporary-credentials/)

## Hand the lease to the publisher

Build the signer for the approved Linux publisher from the same reviewed
revision as the broker. Record and verify the binary digest in the publisher
release. The standard library build uses no Cloudflare access.

```sh
GOWORK=off GOTOOLCHAIN=local CGO_ENABLED=0 go build -trimpath \
  -o "$R2_LEASE_SIGNER" ./scripts/r2-source-lease-sign
```

On the publisher, create an owner-only directory on its private tmpfs.
The existing private credential store supplies a JSON record on descriptor
4 under `parent_access_key_id`, `parent_secret_access_key` and `kopia_password`.
Use the S3 credential pair of the scoped read-only parent. Supply the
descriptor directly from the store. Keep the parent material out of the
agent's invocation and output.

```sh
RECOVERY_R2_MINT_APPROVED=yes bash scripts/r2-recovery-source-lease.sh mint \
  "$SOURCE_PLAN" "$LEASE_SECONDS" "$APPROVED_SCOPE_SHA256" "$PRIVATE_TMPFS_DIR" \
  "$R2_LEASE_SIGNER" 4<&"$PARENT_LEASE_FD"
```

`R2_RECOVERY_SOURCE=LEASE_READY` confirms a mode-`0600`
`r2-source-lease.json` in the supplied directory. The credential broker
hands that file to the Platform collector as descriptor 4. Remove it after
the collector exits. The signer sets the absolute expiry in the signed token
and refuses to sign when the approved lifetime would end after the approved
deadline. The collector receives that same expiry. The publisher signs
locally without calling the Cloudflare management API. The collector uses
the Cloudflare S3 endpoint for object access. [Cloudflare local signing](https://developers.cloudflare.com/r2/examples/authenticate-r2-temp-credentials/#generate-locally-client-side-signing)

The synthetic checks verify the token encoding, signature, absolute expiry,
private handoff and refusal when the approval window or digest is insufficient.
The Platform collector uses the same handoff format as the local integration
that recovered the selected earlier synthetic mailbox message with native Kopia.

Before using the live path, verify the existing parent permission
and test that the temporary lease can enumerate its two approved prefixes,
read the exact objects and cannot read another prefix or write an isolated
test object. Check the provider's expired-lease denial against the signed
expiry under the same rehearsal approval. [Cloudflare temporary credentials](https://developers.cloudflare.com/r2/api/s3/temporary-credentials/)
