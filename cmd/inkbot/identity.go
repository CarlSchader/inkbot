package main

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"math/big"
	"net/http"
	"strings"
	"time"
)

var errIdentity = errors.New("Could not verify the ChatGPT account. Check the tablet clock and sign in again.")

// OpenAI currently advertises only RS256. Pin the issuer, algorithm and JWKS
// endpoint; never follow URLs, keys or algorithms supplied in a token header.
func verifyIdentity(ctx context.Context, client *http.Client, raw, clientID, nonce string) (registration, error) {
	var none registration
	parts := strings.Split(raw, ".")
	if len(parts) != 3 || nonce == "" || clientID == "" || len(raw) > 64<<10 {
		return none, errIdentity
	}
	decode := base64.RawURLEncoding.Strict().DecodeString
	hdr, err := decode(parts[0])
	var header struct {
		Algorithm string   `json:"alg"`
		KeyID     string   `json:"kid"`
		Critical  []string `json:"crit"`
	}
	if err != nil || json.Unmarshal(hdr, &header) != nil || header.Algorithm != "RS256" || header.KeyID == "" || len(header.Critical) != 0 {
		return none, errIdentity
	}
	sig, err := decode(parts[2])
	if err != nil {
		return none, errIdentity
	}
	var jwks struct {
		Keys []struct{ Kid, Kty, Alg, Use, N, E string } `json:"keys"`
	}
	status, err := openAIJSON(ctx, client, issuer+"/.well-known/jwks.json", "", nil, &jwks)
	if err != nil {
		return none, err
	}
	if status != 200 {
		return none, errIdentity
	}
	var key *rsa.PublicKey
	for _, j := range jwks.Keys {
		if j.Kid != header.KeyID || j.Kty != "RSA" || j.Use != "sig" || j.Alg != "RS256" || j.E != "AQAB" {
			continue
		}
		n, err := decode(j.N)
		if err != nil || len(n) > 1024 || key != nil {
			return none, errIdentity
		}
		key = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: 65537}
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if key == nil || key.N.BitLen() < 2048 || rsa.VerifyPKCS1v15(key, crypto.SHA256, digest[:], sig) != nil {
		return none, errIdentity
	}
	var claims struct {
		Iss, Sub, Nonce, Email, Azp string
		Exp, Iat, Nbf               int64
		Aud                         json.RawMessage
	}
	payload, err := decode(parts[1])
	if err != nil || json.Unmarshal(payload, &claims) != nil {
		return none, errIdentity
	}
	now := time.Now().Unix()
	if claims.Iss != issuer || claims.Sub == "" || claims.Nonce != nonce || claims.Exp <= now || claims.Iat <= 0 || claims.Iat > now+60 || claims.Nbf > now+60 || (claims.Azp != "" && claims.Azp != clientID) {
		return none, errIdentity
	}
	// This client trusts no additional audiences.
	var only string
	if json.Unmarshal(claims.Aud, &only) != nil {
		var all []string
		if json.Unmarshal(claims.Aud, &all) != nil || len(all) != 1 {
			return none, errIdentity
		}
		only = all[0]
	}
	if only != clientID {
		return none, errIdentity
	}
	return registration{ClientID: clientID, Subject: claims.Sub, Email: claims.Email}, nil
}
