package fsm

import "testing"

// TestPlaceholder ensures the package compiles and tests run.
// Replace with contract-driven tests once the engine is ported.
func TestPlaceholder(t *testing.T) {
	_, err := New(nil)
	if err == nil {
		t.Fatal("expected not-implemented error, got nil")
	}
}