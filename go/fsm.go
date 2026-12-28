// Package fsm is the Go implementation of the fsm state machine.
//
// It reads the language-neutral specification (spec/) and passes the
// contract tests (contracts/). Contract v1 is documented in contracts/README.md.
package fsm

import (
	"errors"
	"fmt"
	"sort"
)

// Transition is one entry of the machine specification.
type Transition struct {
	Name string      `json:"name"`
	From interface{} `json:"from"` // string or []string
	To   string      `json:"to"`
}

// Spec is the machine specification.
type Spec struct {
	Init        string       `json:"init"`
	Transitions []Transition `json:"transitions"`
}

// ErrInvalid is raised when firing an event unavailable in the current state.
var ErrInvalid = errors.New("transition is invalid in current state")

// Machine is a finite state machine.
type Machine struct {
	init   string
	state  string
	states map[string]bool
	// map[state][event] = destination
	mapState map[string]map[string]string
	// events declared per state (for wildcard resolution)
	wildcard map[string]string
}

const wild = "*"

// New builds a Machine from a specification.
func New(spec Spec) (*Machine, error) {
	if spec.Init == "" {
		return nil, errors.New("fsm: init state is required")
	}
	m := &Machine{
		init:     spec.Init,
		state:    spec.Init,
		states:   map[string]bool{},
		mapState: map[string]map[string]string{},
		wildcard: map[string]string{},
	}
	m.addState(spec.Init)
	for _, t := range spec.Transitions {
		froms, err := fromList(t.From)
		if err != nil {
			return nil, fmt.Errorf("fsm: transition %q: %w", t.Name, err)
		}
		if t.To == "" {
			return nil, fmt.Errorf("fsm: transition %q: to state is required", t.Name)
		}
		for _, from := range froms {
			m.addState(from)
			if from == wild {
				m.wildcard[t.Name] = t.To
			} else {
				if m.mapState[from] == nil {
					m.mapState[from] = map[string]string{}
				}
				m.mapState[from][t.Name] = t.To
			}
		}
	}
	return m, nil
}

func fromList(from interface{}) ([]string, error) {
	switch v := from.(type) {
	case string:
		if v == "" {
			return nil, errors.New("from state is required")
		}
		return []string{v}, nil
	case []interface{}:
		out := make([]string, 0, len(v))
		for _, item := range v {
			s, ok := item.(string)
			if !ok {
				return nil, errors.New("from list must contain strings")
			}
			out = append(out, s)
		}
		if len(out) == 0 {
			return nil, errors.New("from list must not be empty")
		}
		return out, nil
	default:
		return nil, errors.New("from must be a string or a list of strings")
	}
}

func (m *Machine) addState(name string) {
	m.states[name] = true
}

// State returns the current state.
func (m *Machine) State() string { return m.state }

// Can reports whether the event is available from the current state.
// A state-specific mapping wins; otherwise the wildcard mapping is used.
func (m *Machine) Can(event string) bool {
	if _, ok := m.mapState[m.state][event]; ok {
		return true
	}
	_, ok := m.wildcard[event]
	return ok
}

// Cannot is the negation of Can.
func (m *Machine) Cannot(event string) bool { return !m.Can(event) }

// Fire runs the event. It returns true on success; when the event is not
// available it returns ErrInvalid without changing state.
func (m *Machine) Fire(event string) (bool, error) {
	to, ok := m.mapState[m.state][event]
	if !ok {
		to, ok = m.wildcard[event]
	}
	if !ok {
		return false, fmt.Errorf("%w: %s from %s", ErrInvalid, event, m.state)
	}
	m.addState(to)
	m.state = to
	return true, nil
}

// Transitions returns the events available from the current state, sorted.
func (m *Machine) Transitions() []string {
	set := map[string]bool{}
	for name := range m.mapState[m.state] {
		set[name] = true
	}
	for name := range m.wildcard {
		set[name] = true
	}
	out := make([]string, 0, len(set))
	for name := range set {
		out = append(out, name)
	}
	sort.Strings(out)
	return out
}

// AllStates returns every state known to the machine, sorted.
func (m *Machine) AllStates() []string {
	out := make([]string, 0, len(m.states))
	for s := range m.states {
		out = append(out, s)
	}
	sort.Strings(out)
	return out
}

// AllTransitions returns every event declared, sorted.
func (m *Machine) AllTransitions() []string {
	set := map[string]bool{}
	for _, evs := range m.mapState {
		for name := range evs {
			set[name] = true
		}
	}
	for name := range m.wildcard {
		set[name] = true
	}
	out := make([]string, 0, len(set))
	for name := range set {
		out = append(out, name)
	}
	sort.Strings(out)
	return out
}
