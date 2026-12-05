package main

import (
	"strings"
	"testing"
)

func TestWorkspaceListingRefusesIncompleteOrAmbiguousEvidence(t *testing.T) {
	valid := `<ListBucketResult><Name>state-fixture</Name><Prefix>proof/workspaces/</Prefix><IsTruncated>false</IsTruncated></ListBucketResult>`
	for _, test := range []struct {
		name, raw string
		want      bool
	}{
		{"empty", valid, true},
		{"namespaced-response", `<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>state-fixture</Name><Prefix>proof/workspaces/</Prefix><KeyCount>0</KeyCount><MaxKeys>1000</MaxKeys><IsTruncated>false</IsTruncated></ListBucketResult>`, true},
		{"truncated", strings.Replace(valid, "false", "true", 1), false},
		{"wrong-bucket", strings.Replace(valid, "state-fixture", "different", 1), false},
		{"wrong-prefix", strings.Replace(valid, "proof/workspaces/", "different/", 1), false},
		{"duplicate-prefix", strings.Replace(valid, "<Prefix>", "<Prefix>different/</Prefix><Prefix>", 1), false},
		{"duplicate-status", strings.Replace(valid, "<IsTruncated>", "<IsTruncated>true</IsTruncated><IsTruncated>", 1), false},
		{"occupied", strings.Replace(valid, "</ListBucketResult>", "<Contents><Key>retained</Key></Contents></ListBucketResult>", 1), false},
		{"continuation", strings.Replace(valid, "</ListBucketResult>", "<NextContinuationToken>more</NextContinuationToken></ListBucketResult>", 1), false},
		{"second-document", valid + valid, false},
		{"error", `<Error><Code>AccessDenied</Code></Error>`, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if got := completeObjectListing([]byte(test.raw), "state-fixture", "proof/workspaces/", nil); got != test.want {
				t.Fatalf("got %v want %v", got, test.want)
			}
		})
	}
}

func TestWitnessListingRequiresOnlyTheTwoStagedKeys(t *testing.T) {
	const bucket = "world-at-ruin-witness-discovery"
	expected := []string{".well-known/openid-configuration", "keys"}
	valid := `<ListBucketResult><Name>` + bucket + `</Name><Prefix></Prefix><KeyCount>2</KeyCount><IsTruncated>false</IsTruncated><Contents><Key>.well-known/openid-configuration</Key></Contents><Contents><Key>keys</Key></Contents></ListBucketResult>`
	for _, test := range []struct {
		name, raw string
		want      bool
	}{
		{"complete", valid, true},
		{"foreign key", strings.Replace(valid, "<Key>keys</Key>", "<Key>extra</Key>", 1), false},
		{"duplicate key", strings.Replace(valid, "<Key>keys</Key>", "<Key>.well-known/openid-configuration</Key>", 1), false},
		{"ambiguous key", strings.Replace(valid, "<Key>keys</Key>", "<Key>extra</Key><Key>keys</Key>", 1), false},
		{"foreign prefix", strings.Replace(valid, "<Prefix></Prefix>", "<Prefix>foreign/</Prefix>", 1), false},
		{"wrong count", strings.Replace(valid, "<KeyCount>2", "<KeyCount>3", 1), false},
		{"truncated", strings.Replace(valid, "false", "true", 1), false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if got := completeObjectListing([]byte(test.raw), bucket, "", expected); got != test.want {
				t.Fatalf("got %v want %v", got, test.want)
			}
		})
	}
}
