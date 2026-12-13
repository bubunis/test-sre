package tokenpolicy

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
)

// The API passes the client id from the caller's verified JWT. Same rule as
// the API's own check (python-service/auth.py), so both sides agree.
var clientIDPattern = regexp.MustCompile(`^[A-Za-z0-9._-]{3,63}$`)

// MaxPermissions and MaxPermissionLength bound what one token can carry
// (permission names are VARCHAR(100) in the database).
const (
	MaxPermissions      = 64
	MaxPermissionLength = 100
)

// ValidateClientID refuses a mint request that doesn't say which service asked
// for it. Every stored token records its client, so it can be traced and revoked.
func ValidateClientID(id string) error {
	if !clientIDPattern.MatchString(id) {
		return errors.New("client_id must be 3 to 63 letters, digits, '.', '_' or '-'")
	}
	return nil
}

// ValidatePermissions refuses a token with no permissions, too many, or ones
// that can't be real permission names.
func ValidatePermissions(perms []string) error {
	if len(perms) == 0 {
		return errors.New("a token needs at least one permission")
	}
	if len(perms) > MaxPermissions {
		return fmt.Errorf("at most %d permissions per token", MaxPermissions)
	}
	for _, p := range perms {
		if p == "" || len(p) > MaxPermissionLength || strings.ContainsAny(p, " \t\r\n") {
			return fmt.Errorf("permission %q is not a valid name", p)
		}
	}
	return nil
}
