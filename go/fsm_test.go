package fsm

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
)

// Contract v2 runner: reads spec/examples/*.json and asserts the shared
// behaviour documented in contracts/README.md.

type transition struct {
	Name string      `json:"name"`
	From interface{} `json:"from"`
	To   string      `json:"to"`
}

type fixtureSpec struct {
	Init        string                            `json:"init"`
	Transitions []transition                      `json:"transitions"`
	Callbacks   map[string]map[string]interface{} `json:"callbacks"`
	Data        map[string]interface{}            `json:"data"`
}

type contractCase struct {
	Setup []string `json:"setup"`
	Event string   `json:"event"`
	To    string   `json:"to"`
	State string   `json:"state"`
}

type lifecycleCase struct {
	contractCase
	Order []string `json:"order"`
}

type haltedCase struct {
	contractCase
	Veto   string   `json:"veto"`
	NotRun []string `json:"notRun"`
}

type exceptionCase struct {
	Setup []string `json:"setup"`
	Event string   `json:"event"`
	Hook  string   `json:"hook"`
	State string   `json:"state"`
}

type introspectionCase struct {
	Setup []string `json:"setup"`
	// Can maps event -> expected Can result (state-scoped; unknown events
	// are false, Can never errors).
	Can map[string]bool `json:"can"`
	// Is maps target -> expected Is result. Keys prefixed with "list-" are
	// membership checks over the "-"-separated states that follow
	// (list-idle-active = Is("idle","active")); plain keys are single
	// targets (Is is variadic).
	Is map[string]bool `json:"is"`
	Transitions    []string `json:"transitions"`
	AllStates      []string `json:"allStates"`
	AllTransitions []string `json:"allTransitions"`
}

type fixtureExpect struct {
	InitialState string                 `json:"initialState"`
	Data         map[string]interface{} `json:"data"`
	Cases        []contractCase         `json:"cases"`
	Invalid      []contractCase         `json:"invalid"`
	Lifecycle    []lifecycleCase        `json:"lifecycle"`
	Halted       []haltedCase           `json:"halted"`
	Exceptions   []exceptionCase        `json:"exceptions"`
	Introspection       []introspectionCase `json:"introspection"`
	IndependentInstances bool               `json:"independentInstances"`
}

type fixture struct {
	Name   string        `json:"name"`
	Spec   fixtureSpec   `json:"spec"`
	Expect fixtureExpect `json:"expect"`
}

func loadFixtures(t *testing.T) []fixture {
	t.Helper()
	dir := filepath.Join("..", "spec", "examples")
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read examples dir: %v", err)
	}
	var out []fixture
	for _, e := range entries {
		if filepath.Ext(e.Name()) != ".json" {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatalf("read %s: %v", e.Name(), err)
		}
		var f fixture
		if err := json.Unmarshal(raw, &f); err != nil {
			t.Fatalf("parse %s: %v", e.Name(), err)
		}
		out = append(out, f)
	}
	if len(out) == 0 {
		t.Fatal("no fixtures found")
	}
	return out
}

func toSpec(f fixture) Spec {
	transitions := make([]Transition, 0, len(f.Spec.Transitions))
	for _, tr := range f.Spec.Transitions {
		transitions = append(transitions, Transition{Name: tr.Name, From: tr.From, To: tr.To})
	}
	return Spec{
		Init:        f.Spec.Init,
		Transitions: transitions,
		Callbacks:   f.Spec.Callbacks,
		Data:        f.Spec.Data,
	}
}

func build(t *testing.T, f fixture) *Machine {
	t.Helper()
	m, err := New(toSpec(f))
	if err != nil {
		t.Fatalf("build machine: %v", err)
	}
	return m
}

func setup(t *testing.T, m *Machine, events []string) {
	t.Helper()
	for _, ev := range events {
		ok, err := m.Fire(ev)
		if err != nil || !ok {
			t.Fatalf("setup event %q: ok=%v err=%v", ev, ok, err)
		}
	}
}

// sameSet compares two string slices as SETS (sorted copies, so order and
// the fixtures' lack of duplicates are irrelevant). Contract-runner
// decision for the introspection lists: the TS core returns
// transitions()/allStates()/allTransitions() in DECLARATION order
// (including the pseudo-state "none" in allStates and the implicit "init"
// in allTransitions), while Go follows the contract convention: sorted +
// deduplicated. Content is additionally normalized for the documented
// Go choices (go/PARITY.md): AllStates DOES include "none" (kept as-is);
// AllTransitions OMITS the implicit "init", so "init" is stripped from the
// expected list before comparing.
func sameSet(got, want []string) bool {
	sortedGot := append([]string{}, got...)
	sort.Strings(sortedGot)
	sortedWant := append([]string{}, want...)
	sort.Strings(sortedWant)
	return reflect.DeepEqual(sortedGot, sortedWant)
}

func without(s []string, drop string) []string {
	out := make([]string, 0, len(s))
	for _, v := range s {
		if v != drop {
			out = append(out, v)
		}
	}
	return out
}

// allHookIDs collects every hook id referenced by the fixture's lifecycle
// and halted entries.
func allHookIDs(f fixture) []string {
	set := map[string]bool{}
	for _, c := range f.Expect.Lifecycle {
		for _, id := range c.Order {
			set[id] = true
		}
	}
	for _, c := range f.Expect.Halted {
		set[c.Veto] = true
		for _, id := range c.NotRun {
			set[id] = true
		}
	}
	out := make([]string, 0, len(set))
	for id := range set {
		out = append(out, id)
	}
	sort.Strings(out)
	return out
}

func TestContract(t *testing.T) {
	fixtures := loadFixtures(t)

	for _, f := range fixtures {
		f := f
		t.Run(f.Name+"/initial", func(t *testing.T) {
			m := build(t, f)
			if m.State() != f.Expect.InitialState {
				t.Fatalf("initial state = %q, want %q", m.State(), f.Expect.InitialState)
			}
		})

		if f.Expect.Data != nil {
			t.Run(f.Name+"/data", func(t *testing.T) {
				m := build(t, f)
				got := m.Data()
				for k, want := range f.Expect.Data {
					if !reflect.DeepEqual(got[k], want) {
						t.Fatalf("data[%q] = %v, want %v", k, got[k], want)
					}
				}
			})
		}

		for i, c := range f.Expect.Cases {
			c := c
			t.Run(f.Name+"/case_"+itoa(i), func(t *testing.T) {
				m := build(t, f)
				setup(t, m, c.Setup)
				if !m.Can(c.Event) {
					t.Fatalf("can(%q) = false, want true", c.Event)
				}
				if ok, err := m.Fire(c.Event); err != nil || !ok {
					t.Fatalf("fire(%q): ok=%v err=%v", c.Event, ok, err)
				}
				if m.State() != c.To {
					t.Fatalf("state = %q, want %q", m.State(), c.To)
				}
			})
		}

		for i, c := range f.Expect.Invalid {
			c := c
			t.Run(f.Name+"/invalid_"+itoa(i), func(t *testing.T) {
				m := build(t, f)
				setup(t, m, c.Setup)
				_, err := m.Fire(c.Event)
				if err == nil {
					t.Fatalf("fire(%q) succeeded, want error", c.Event)
				}
				if !errors.Is(err, ErrInvalid) {
					t.Fatalf("fire(%q) error = %v, want ErrInvalid", c.Event, err)
				}
				if m.State() != c.State {
					t.Fatalf("state = %q, want %q (unchanged)", m.State(), c.State)
				}
				if c.Event == "nonexistent" && m.Can(c.Event) {
					t.Fatalf("can(%q) = true for unknown event", c.Event)
				}
			})
		}

		// Issue #17: exceptions raised inside lifecycle hooks propagate to
		// the caller (not swallowed). In Go the idiom is panic (see
		// TestHookPanicIsNotSwallowed in suite_test.go): the panic escapes
		// Fire untouched. Before the state-change step the state is
		// unchanged; after it, the state has already changed. The observer
		// is registered after construction because the implicit init
		// transition already ran inside New.
		for i, c := range f.Expect.Exceptions {
			c := c
			t.Run(f.Name+"/exception_"+itoa(i), func(t *testing.T) {
				m := build(t, f)
				m.Observe(c.Hook, func(lc Lifecycle) interface{} { panic("boom") })
				setup(t, m, c.Setup)
				var recovered interface{}
				func() {
					defer func() { recovered = recover() }()
					m.Fire(c.Event)
				}()
				if recovered != "boom" {
					t.Fatalf("recovered = %v, want \"boom\" (exception must propagate)", recovered)
				}
				if m.State() != c.State {
					t.Fatalf("state = %q, want %q", m.State(), c.State)
				}
			})
		}

		// Introspection surface (spec/examples/introspection.json): Can is
		// state-scoped and reports false for unknown events (never errors);
		// Is is variadic — fixture keys prefixed with "list-" are membership
		// checks over the "-"-separated states that follow. Ordering
		// decision: Go follows the contract convention (sorted + dedup) while
		// the TS core returns declaration order, so transitions/allStates/
		// allTransitions are compared as SETS via sameSet (see its comment
		// for the "none"/"init" normalization).
		for i, c := range f.Expect.Introspection {
			c := c
			t.Run(f.Name+"/introspection_"+itoa(i), func(t *testing.T) {
				m := build(t, f)
				setup(t, m, c.Setup)
				for ev, want := range c.Can {
					if got := m.Can(ev); got != want {
						t.Fatalf("can(%q) = %v, want %v", ev, got, want)
					}
				}
				for target, want := range c.Is {
					var got bool
					if strings.HasPrefix(target, "list-") {
						got = m.Is(strings.Split(strings.TrimPrefix(target, "list-"), "-")...)
					} else {
						got = m.Is(target)
					}
					if got != want {
						t.Fatalf("is(%q) = %v, want %v", target, got, want)
					}
				}
				if !sameSet(m.Transitions(), c.Transitions) {
					t.Fatalf("transitions = %v, want %v (as set)", m.Transitions(), c.Transitions)
				}
				if !sameSet(m.AllStates(), c.AllStates) {
					t.Fatalf("allStates = %v, want %v (as set)", m.AllStates(), c.AllStates)
				}
				// Go omits the implicit "init" from AllTransitions
				// (documented choice, go/PARITY.md); strip it from the
				// expected list before comparing.
				if !sameSet(m.AllTransitions(), without(c.AllTransitions, "init")) {
					t.Fatalf("allTransitions = %v, want %v minus init (as set)", m.AllTransitions(), c.AllTransitions)
				}
			})
		}

		// Issue #19: instances built from the same spec are independent —
		// firing an event on one machine must not touch another machine
		// built from the same spec.
		if f.Expect.IndependentInstances {
			t.Run(f.Name+"/independent_instances", func(t *testing.T) {
				a := build(t, f)
				b := build(t, f)
				available := a.Transitions()
				if len(available) == 0 {
					t.Fatal("machine has no available transitions to fire")
				}
				if ok, err := a.Fire(available[0]); err != nil || !ok {
					t.Fatalf("fire(%q): ok=%v err=%v", available[0], ok, err)
				}
				if b.State() != f.Expect.InitialState {
					t.Fatalf("instance b state = %q, want %q (unchanged)", b.State(), f.Expect.InitialState)
				}
				if !sameSet(b.Transitions(), available) {
					t.Fatalf("instance b transitions = %v, want %v (unchanged)", b.Transitions(), available)
				}
			})
		}

		if len(f.Expect.Lifecycle) > 0 || len(f.Expect.Halted) > 0 {
			ids := allHookIDs(f)

			for i, c := range f.Expect.Lifecycle {
				c := c
				t.Run(f.Name+"/lifecycle_"+itoa(i), func(t *testing.T) {
					m := build(t, f)
					var fired []string
					for _, id := range ids {
						id := id
						m.Observe(id, func(lc Lifecycle) interface{} {
							fired = append(fired, id)
							return nil
						})
					}
					setup(t, m, c.Setup)
					fired = nil
					ok, err := m.Fire(c.Event)
					if err != nil || !ok {
						t.Fatalf("fire(%q): ok=%v err=%v", c.Event, ok, err)
					}
					if !reflect.DeepEqual(fired, c.Order) {
						t.Fatalf("hook order = %v, want %v", fired, c.Order)
					}
				})
			}

			for i, c := range f.Expect.Halted {
				c := c
				t.Run(f.Name+"/halted_"+itoa(i), func(t *testing.T) {
					m := build(t, f)
					var fired []string
					for _, id := range ids {
						id := id
						if id == c.Veto {
							m.Observe(id, func(lc Lifecycle) interface{} {
								fired = append(fired, id)
								return false
							})
						} else {
							m.Observe(id, func(lc Lifecycle) interface{} {
								fired = append(fired, id)
								return nil
							})
						}
					}
					setup(t, m, c.Setup)
					fired = nil
					ok, err := m.Fire(c.Event)
					if err != nil {
						t.Fatalf("fire(%q): err=%v", c.Event, err)
					}
					if ok {
						t.Fatalf("fire(%q) = true, want false (halted)", c.Event)
					}
					if m.State() != c.State {
						t.Fatalf("state = %q, want %q", m.State(), c.State)
					}
					for _, id := range c.NotRun {
						for _, f := range fired {
							if f == id {
								t.Fatalf("hook %q ran despite veto at %q", id, c.Veto)
							}
						}
					}
				})
			}
		}
	}
}

func TestTransitionsSorted(t *testing.T) {
	m, err := New(Spec{
		Init: "a",
		Transitions: []Transition{
			{Name: "zeta", From: "a", To: "b"},
			{Name: "alpha", From: "a", To: "c"},
			{Name: "mid", From: "*", To: "a"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	got := m.Transitions()
	want := []string{"alpha", "mid", "zeta"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("transitions = %v, want %v", got, want)
	}
}

func TestInvalidSpec(t *testing.T) {
	if _, err := New(Spec{Init: ""}); err == nil {
		t.Fatal("expected error for empty init")
	}
	if _, err := New(Spec{Init: "a", Transitions: []Transition{{Name: "x", From: "a", To: ""}}}); err == nil {
		t.Fatal("expected error for empty to")
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	var b [20]byte
	pos := len(b)
	for i > 0 {
		pos--
		b[pos] = byte('0' + i%10)
		i /= 10
	}
	return string(b[pos:])
}
