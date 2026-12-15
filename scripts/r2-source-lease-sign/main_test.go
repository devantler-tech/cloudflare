package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"testing"
	"time"
)

func TestSignRecoveryLease(t *testing.T) {
	issued := time.Unix(1800000000, 0).UTC()
	deadline := issued.Add(15 * time.Minute)
	req := request{
		Method: "r2-jwt-v1", AccountID: "0123456789abcdef0123456789abcdef", ApprovalExpiresUTC: deadline,
		Lease: leaseRequest{
			Bucket: "fixture-source-recovery", Scope: "object-read-only", TTLSeconds: 900,
			Paths: objectScope{
				Prefixes: []string{"openbao-unseal/", "fixture/kopia/private-mail/"},
				Objects:  []string{"snapshot", "backup", "volume-receipts"},
			},
		},
		Parent: parentCredential{
			AccessKeyID: "synthetic-parent-s3-access", SecretAccessKey: "synthetic-parent-secret",
			KopiaPassword: "synthetic-kopia-password",
		},
	}
	result, err := sign(req, issued)
	if err != nil {
		t.Fatal(err)
	}
	if result.AccessKeyID != req.Parent.AccessKeyID || result.KopiaPassword != req.Parent.KopiaPassword || !result.ExpiresUTC.Equal(deadline) {
		t.Fatal("incorrect collector handoff")
	}

	token, err := base64.StdEncoding.DecodeString(result.SessionToken)
	if err != nil {
		t.Fatal("incorrect session token encoding")
	}
	// This independent test vector includes the R2 audience, exact paths, and absolute expiry.
	const signature = "LpErXO1tm1DXIjbvFS9TLcMTR4OW0eRQby5J4iJj5tc"
	jwt, ok := strings.CutPrefix(string(token), "jwt/")
	parts := strings.Split(jwt, ".")
	if !ok || len(parts) != 3 {
		t.Fatal("incorrect JWT envelope")
	}
	header, err := base64.RawURLEncoding.DecodeString(parts[0])
	digest := sha256.Sum256([]byte(jwt))
	if err != nil || string(header) != `{"alg":"HS256","typ":"JWT"}` ||
		parts[2] != signature || result.SecretAccessKey != hex.EncodeToString(digest[:]) {
		t.Fatal("credentials do not match the reviewed R2 signing format")
	}
	if _, err := sign(req, issued.Add(time.Second)); err == nil {
		t.Fatal("issuance one second later would outlast the approved window")
	}

	req.Lease.Scope = "object-read-write"
	if _, err := sign(req, issued); err == nil {
		t.Fatal("accepted write access for a recovery source")
	}
}
