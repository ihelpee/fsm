// Package fsm is the Go implementation of the fsm state machine.
//
// It reads the language-neutral specification in spec/ and must pass the
// contract tests in contracts/. This is a placeholder; the real engine is
// being ported from the TypeScript core.
package fsm

// Machine is a finite state machine.
type Machine struct {
	state string
}

// New creates a Machine from a specification. Not implemented yet.
func New(spec map[string]any) (*Machine, error) {
	return nil, errNotImplemented
}

// State returns the current state.
func (m *Machine) State() string { return m.state }

var errNotImplemented = &notImplementedError{}

type notImplementedError struct{}

func (e *notImplementedError) Error() string {
	return "fsm: Go implementation not implemented yet"
}