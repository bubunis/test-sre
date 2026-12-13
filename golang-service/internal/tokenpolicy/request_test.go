package tokenpolicy

import (
	"strings"
	"testing"
)

func TestValidateClientID(t *testing.T) {
	ok := []string{"login-service", "research-portal", "a.b_c-1"}
	bad := []string{"", "ab", "has space", "semi;colon", strings.Repeat("a", 64)}
	for _, id := range ok {
		if err := ValidateClientID(id); err != nil {
			t.Errorf("ValidateClientID(%q) = %v, want nil", id, err)
		}
	}
	for _, id := range bad {
		if err := ValidateClientID(id); err == nil {
			t.Errorf("ValidateClientID(%q) = nil, want an error", id)
		}
	}
}

func TestValidatePermissions(t *testing.T) {
	if err := ValidatePermissions([]string{"read:data", "write:data"}); err != nil {
		t.Errorf("valid permissions refused: %v", err)
	}
	tooMany := make([]string, MaxPermissions+1)
	for i := range tooMany {
		tooMany[i] = "read:data"
	}
	bad := [][]string{nil, {}, {""}, {"read data"}, {strings.Repeat("p", MaxPermissionLength+1)}, tooMany}
	for _, perms := range bad {
		if err := ValidatePermissions(perms); err == nil {
			t.Errorf("ValidatePermissions(%d items) = nil, want an error", len(perms))
		}
	}
}
