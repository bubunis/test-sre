package tokenrecord

import (
	"strings"
	"testing"
)

// A made-up token: 64 hex characters, built so it doesn't look like a real secret to scanners
var token = strings.Repeat("0123456789abcdef", 4)

func TestKeyHidesTheToken(t *testing.T) {
	k := Key(token)
	if !strings.HasPrefix(k, "token:") || len(k) != len("token:")+64 {
		t.Fatalf("Key = %q, want token:<64 hex>", k)
	}
	if strings.Contains(k, token) {
		t.Fatal("the key contains the raw token")
	}
	if Key(token) != k {
		t.Fatal("Key is not stable")
	}
	if Key(token[:63]+"0") == k {
		t.Fatal("different tokens share a key")
	}
}

func TestWellFormed(t *testing.T) {
	if !WellFormed(token) {
		t.Error("a valid token is not well formed")
	}
	for _, bad := range []string{"", "abc", token + "0", strings.ToUpper(token), token[:63] + "g"} {
		if WellFormed(bad) {
			t.Errorf("WellFormed(%q) = true", bad)
		}
	}
}

func TestRoundTrip(t *testing.T) {
	in := Record{Email: "alice@example.com", Permissions: []string{"read:data"}, ClientID: "login-service", IssuedAt: 1765000000}
	s, err := in.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	out, err := Parse(s)
	if err != nil {
		t.Fatal(err)
	}
	if out.Email != in.Email || out.ClientID != in.ClientID || out.IssuedAt != in.IssuedAt ||
		len(out.Permissions) != 1 || out.Permissions[0] != "read:data" {
		t.Fatalf("round trip changed the record: %+v", out)
	}
}

func TestParseRefusesDamagedValues(t *testing.T) {
	for _, v := range []string{"", "alice@example.com", "{}", `{"email":"a@b"}`, `{"client_id":"x"}`} {
		if _, err := Parse(v); err == nil {
			t.Errorf("Parse(%q) = nil error", v)
		}
	}
}
