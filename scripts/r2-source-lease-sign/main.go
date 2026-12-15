// r2-source-lease-sign signs the provider's native R2 session token offline.
package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"regexp"
	"time"
)

const maxInputSize = 32768

var accountID = regexp.MustCompile(`^[0-9a-f]{32}$`)

type objectScope struct {
	Prefixes []string `json:"prefixPaths"`
	Objects  []string `json:"objectPaths"`
}

type leaseRequest struct {
	Bucket     string      `json:"bucket"`
	Scope      string      `json:"scope"`
	TTLSeconds int64       `json:"ttl_seconds"`
	Paths      objectScope `json:"paths"`
}

type parentCredential struct {
	AccessKeyID     string `json:"parent_access_key_id"`
	SecretAccessKey string `json:"parent_secret_access_key"`
	KopiaPassword   string `json:"kopia_password"`
}

type request struct {
	Method             string           `json:"method"`
	AccountID          string           `json:"account_id"`
	ApprovalExpiresUTC time.Time        `json:"approval_expires_utc"`
	Lease              leaseRequest     `json:"lease"`
	Parent             parentCredential `json:"parent"`
}

type claims struct {
	Bucket   string      `json:"bucket"`
	Scope    string      `json:"scope"`
	Paths    objectScope `json:"paths"`
	Subject  string      `json:"sub"`
	Issuer   string      `json:"iss"`
	Audience string      `json:"aud"`
	IssuedAt int64       `json:"iat"`
	Expires  int64       `json:"exp"`
}

type handoff struct {
	AccessKeyID     string    `json:"access_key_id"`
	SecretAccessKey string    `json:"secret_access_key"`
	SessionToken    string    `json:"session_token"`
	ExpiresUTC      time.Time `json:"expires_utc"`
	KopiaPassword   string    `json:"kopia_password"`
}

func sign(req request, now time.Time) (handoff, error) {
	lease := req.Lease
	parent := req.Parent
	if req.Method != "r2-jwt-v1" || !accountID.MatchString(req.AccountID) ||
		lease.Bucket == "" || lease.Bucket == "platform-backups" || lease.Scope != "object-read-only" ||
		lease.TTLSeconds < 1 || lease.TTLSeconds > 604800 || len(lease.Paths.Prefixes) != 2 || len(lease.Paths.Objects) != 3 ||
		len(parent.AccessKeyID) < 8 || len(parent.SecretAccessKey) < 16 || len(parent.KopiaPassword) < 8 {
		return handoff{}, errors.New("invalid recovery lease input")
	}
	issued := now.Unix()
	deadline := time.Unix(issued+lease.TTLSeconds, 0).UTC()
	if !deadline.After(now) || deadline.After(req.ApprovalExpiresUTC) {
		return handoff{}, errors.New("lease exceeds approval window")
	}

	payload, err := json.Marshal(claims{
		Bucket: lease.Bucket, Scope: lease.Scope, Paths: lease.Paths,
		Subject: req.AccountID, Issuer: parent.AccessKeyID, Audience: req.AccountID + ".r2.cloudflarestorage.com",
		IssuedAt: issued, Expires: deadline.Unix(),
	})
	if err != nil {
		return handoff{}, err
	}
	// Follow Cloudflare's local signing format for native R2 session tokens.
	encode := base64.RawURLEncoding.EncodeToString
	unsigned := encode([]byte(`{"alg":"HS256","typ":"JWT"}`)) + "." + encode(payload)
	mac := hmac.New(sha256.New, []byte(parent.SecretAccessKey))
	_, _ = mac.Write([]byte(unsigned))
	jwt := unsigned + "." + encode(mac.Sum(nil))
	digest := sha256.Sum256([]byte(jwt))
	return handoff{
		AccessKeyID: parent.AccessKeyID, SecretAccessKey: hex.EncodeToString(digest[:]),
		SessionToken: base64.StdEncoding.EncodeToString([]byte("jwt/" + jwt)),
		ExpiresUTC:   deadline, KopiaPassword: parent.KopiaPassword,
	}, nil
}

func main() {
	data, err := io.ReadAll(io.LimitReader(os.Stdin, maxInputSize+1))
	var req request
	if err != nil || len(data) > maxInputSize || json.Unmarshal(data, &req) != nil {
		os.Exit(1)
	}
	credentials, err := sign(req, time.Now())
	if err != nil || json.NewEncoder(os.Stdout).Encode(credentials) != nil {
		os.Exit(1)
	}
}
