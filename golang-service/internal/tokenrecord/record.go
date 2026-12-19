// Package tokenrecord is what Redis keeps for each token.
//
// The key is a SHA-256 of the token, never the token itself: someone who can
// read Redis (a backup, MONITOR, a memory dump) learns who has a token, but
// gets nothing they can present as one. A plain hash is enough because a token
// is 256 random bits, so it can't be guessed from its hash.
package tokenrecord

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
)

// Record is stored as JSON under Key(token), with the token's lifetime as its TTL.
type Record struct {
	Email       string   `json:"email"`
	Permissions []string `json:"permissions"`
	ClientID    string   `json:"client_id"` // the service that asked for the token
	IssuedAt    int64    `json:"issued_at"` // Unix seconds
}

// Key is the Redis key for a token.
func Key(token string) string {
	sum := sha256.Sum256([]byte(token))
	return "token:" + hex.EncodeToString(sum[:])
}

// WellFormed reports whether a string looks like a token this service issues
// (64 lowercase hex characters), so junk is turned away without a Redis call.
func WellFormed(token string) bool {
	if len(token) != 64 {
		return false
	}
	for _, c := range token {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// Marshal returns the value to store.
func (r Record) Marshal() (string, error) {
	b, err := json.Marshal(r)
	return string(b), err
}

// Parse reads a stored value back. A value without an email or a client is
// treated as damaged, so it never validates.
func Parse(value string) (Record, error) {
	var r Record
	if err := json.Unmarshal([]byte(value), &r); err != nil {
		return Record{}, err
	}
	if r.Email == "" || r.ClientID == "" {
		return Record{}, errors.New("token record is missing its email or client_id")
	}
	return r, nil
}
