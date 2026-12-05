// Command check-witness-public-keys checks the key material in a witness bundle.
package main

import (
	"crypto/elliptic"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"os"
)

type publicKey struct {
	Type  string `json:"kty"`
	Curve string `json:"crv"`
	X     string `json:"x"`
	Y     string `json:"y"`
	N     string `json:"n"`
	E     string `json:"e"`
}

func main() {
	var bundle struct {
		JWKS struct {
			Keys []publicKey `json:"keys"`
		} `json:"jwks"`
	}
	if err := json.NewDecoder(os.Stdin).Decode(&bundle); err != nil || len(bundle.JWKS.Keys) == 0 {
		os.Exit(1)
	}
	for _, key := range bundle.JWKS.Keys {
		if !key.valid() {
			os.Exit(1)
		}
	}
}

func (key publicKey) valid() bool {
	strict := base64.RawURLEncoding.Strict()
	switch key.Type {
	case "EC":
		var curve elliptic.Curve
		switch key.Curve {
		case "P-256":
			curve = elliptic.P256()
		case "P-384":
			curve = elliptic.P384()
		default:
			return false
		}
		size := curve.Params().BitSize / 8
		x, xErr := strict.DecodeString(key.X)
		y, yErr := strict.DecodeString(key.Y)
		return xErr == nil && yErr == nil && len(x) == size && len(y) == size &&
			curve.IsOnCurve(new(big.Int).SetBytes(x), new(big.Int).SetBytes(y))
	case "RSA":
		raw, err := strict.DecodeString(key.N)
		if err != nil || len(raw) == 0 || raw[0] == 0 || key.E != "AQAB" {
			return false
		}
		modulus := new(big.Int).SetBytes(raw)
		bits := modulus.BitLen()
		return bits >= 2048 && bits <= 8192 && modulus.Bit(0) == 1
	default:
		return false
	}
}
