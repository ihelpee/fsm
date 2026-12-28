package fsm

import (
	"errors"
	"reflect"
	"testing"
)

// Portable suite (contracts/SUITE.md tier 1): the behaviour-driven tests
// ported from the TypeScript origin suite (ts/test/), written idiomatically
// for the Go engine. The contract runner (fsm_test.go) covers the fixture
// machinery; this file covers the generic semantics.

//-----------------------------------------------------------------------------
// helpers

func mustNew(t *testing.T, spec Spec) *Machine {
	t.Helper()
	m, err := New(spec)
	if err != nil {
		t.Fatalf("build machine: %v", err)
	}
	return m
}

func mustNewWithHooks(t *testing.T, spec Spec, hooks map[string][]Hook) *Machine {
	t.Helper()
	m, err := NewWithHooks(spec, hooks)
	if err != nil {
		t.Fatalf("build machine: %v", err)
	}
	return m
}

// logger appends the hook id to log every time the hook fires.
func logger(log *[]string, id string) Hook {
	return func(Lifecycle) interface{} {
		*log = append(*log, id)
		return nil
	}
}

func fire(t *testing.T, m *Machine, event string) bool {
	t.Helper()
	ok, err := m.Fire(event)
	if err != nil {
		t.Fatalf("fire(%q): unexpected error: %v", event, err)
	}
	return ok
}

func wantState(t *testing.T, m *Machine, want string) {
	t.Helper()
	if m.State() != want {
		t.Fatalf("state = %q, want %q", m.State(), want)
	}
}

func wantStrings(t *testing.T, got, want []string) {
	t.Helper()
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func wantBool(t *testing.T, got, want bool, what string) {
	t.Helper()
	if got != want {
		t.Fatalf("%s = %v, want %v", what, got, want)
	}
}

//-----------------------------------------------------------------------------
// wildcards (ts/test/wildcards.test.ts)

func TestWildcardFromAllowsTransitionFromAnyState(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "stopped",
		Transitions: []Transition{
			{Name: "prepare", From: "stopped", To: "ready"},
			{Name: "start", From: "ready", To: "running"},
			{Name: "resume", From: "paused", To: "running"},
			{Name: "pause", From: "running", To: "paused"},
			{Name: "stop", From: "*", To: "stopped"},
		},
	})

	wantState(t, m, "stopped")
	fire(t, m, "prepare")
	wantState(t, m, "ready")
	fire(t, m, "stop")
	wantState(t, m, "stopped")

	fire(t, m, "prepare")
	fire(t, m, "start")
	wantState(t, m, "running")
	fire(t, m, "stop")
	wantState(t, m, "stopped")

	fire(t, m, "prepare")
	fire(t, m, "start")
	fire(t, m, "pause")
	wantState(t, m, "paused")
	fire(t, m, "stop")
	wantState(t, m, "stopped")
	// stop is a no-op from stopped itself (to == from), still valid
	fire(t, m, "stop")
	wantState(t, m, "stopped")

	// the wildcard transition is always included in transitions()
	wantStrings(t, m.Transitions(), []string{"prepare", "stop"})
	fire(t, m, "prepare")
	wantStrings(t, m.Transitions(), []string{"start", "stop"})
	fire(t, m, "start")
	wantStrings(t, m.Transitions(), []string{"pause", "stop"})
}

func TestMissingFromAllowsTransitionFromAnyState(t *testing.T) {
	// Parity decision: in Go a transition with no From (nil) applies from
	// every state, mirroring the TS core's `from || wildcard`.
	m := mustNew(t, Spec{
		Init: "stopped",
		Transitions: []Transition{
			{Name: "prepare", From: "stopped", To: "ready"},
			{Name: "start", From: "ready", To: "running"},
			{Name: "resume", From: "paused", To: "running"},
			{Name: "pause", From: "running", To: "paused"},
			{Name: "stop", To: "stopped"}, // any from state
		},
	})

	wantState(t, m, "stopped")
	fire(t, m, "prepare")
	wantState(t, m, "ready")
	fire(t, m, "stop")
	wantState(t, m, "stopped")

	fire(t, m, "prepare")
	fire(t, m, "start")
	wantState(t, m, "running")
	fire(t, m, "pause")
	wantState(t, m, "paused")
	fire(t, m, "stop")
	wantState(t, m, "stopped")

	wantStrings(t, m.Transitions(), []string{"prepare", "stop"})
	fire(t, m, "prepare")
	wantStrings(t, m.Transitions(), []string{"start", "stop"})
}

func TestWildcardFromAllowsTransitionToUndeclaredState(t *testing.T) {
	// 'mystery' is only ever declared in :to, never in :from.
	m := mustNew(t, Spec{
		Init: "none",
		Transitions: []Transition{
			{Name: "step", From: "none", To: "mystery"},
			{Name: "other", From: "*", To: "complete"},
		},
	})

	wantState(t, m, "none")
	wantBool(t, m.Can("step"), true, "can(step)")
	wantBool(t, m.Can("other"), true, "can(other)")

	fire(t, m, "step")
	wantState(t, m, "mystery")
	wantBool(t, m.Can("step"), false, "can(step) after step")
	wantBool(t, m.Can("other"), true, "can(other) after step")
}

func TestWildcardToAllowsNoopTransitions(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "stayA", From: "A", To: "*"},
			{Name: "stayB", From: "B", To: "*"},
			{Name: "noop", From: "*", To: "*"},
			{Name: "step", From: "A", To: "B"},
		},
	})

	wantState(t, m, "A")
	wantBool(t, m.Can("noop"), true, "can(noop)")
	wantBool(t, m.Can("step"), true, "can(step)")
	wantBool(t, m.Can("stayA"), true, "can(stayA)")
	wantBool(t, m.Can("stayB"), false, "can(stayB)")

	fire(t, m, "stayA")
	wantState(t, m, "A")
	fire(t, m, "noop")
	wantState(t, m, "A")

	fire(t, m, "step")
	wantState(t, m, "B")
	wantBool(t, m.Can("noop"), true, "can(noop) at B")
	wantBool(t, m.Can("step"), false, "can(step) at B")
	wantBool(t, m.Can("stayA"), false, "can(stayA) at B")
	wantBool(t, m.Can("stayB"), true, "can(stayB) at B")

	fire(t, m, "stayB")
	wantState(t, m, "B")
	fire(t, m, "noop")
	wantState(t, m, "B")
}

func TestNoopTransitionsWithMultipleFromStates(t *testing.T) {
	// Parity decision: the TS core also accepts a missing :to as a no-op;
	// the Go contract runner requires an explicit error for to == "", so the
	// no-op form here is to: "*".
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "step", From: "A", To: "B"},
			{Name: "noop1", From: []interface{}{"A", "B"}, To: "*"},
			{Name: "noop2", From: "*", To: "*"},
			{Name: "noop3", From: []interface{}{"A", "B"}, To: "*"},
			{Name: "noop4", From: "*", To: "*"},
		},
	})

	wantState(t, m, "A")
	for _, ev := range []string{"step", "noop1", "noop2", "noop3", "noop4"} {
		wantBool(t, m.Can(ev), true, "can("+ev+")")
	}

	for _, ev := range []string{"noop1", "noop2", "noop3", "noop4"} {
		fire(t, m, ev)
		wantState(t, m, "A")
	}

	fire(t, m, "step")
	wantState(t, m, "B")
	wantBool(t, m.Can("step"), false, "can(step) at B")
	for _, ev := range []string{"noop1", "noop2", "noop3", "noop4"} {
		wantBool(t, m.Can(ev), true, "can("+ev+") at B")
		fire(t, m, ev)
		wantState(t, m, "B")
	}
}

//-----------------------------------------------------------------------------
// transitions (ts/test/transitions.test.ts, synchronous part)

func TestBasicTransitionFromStateToState(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "step1", From: "A", To: "B"},
			{Name: "step2", From: "B", To: "C"},
			{Name: "step3", From: "C", To: "D"},
		},
	})
	wantState(t, m, "A")
	fire(t, m, "step1")
	wantState(t, m, "B")
	fire(t, m, "step2")
	wantState(t, m, "C")
	fire(t, m, "step3")
	wantState(t, m, "D")
}

func TestMultipleTransitionsWithSameName(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "hungry",
		Transitions: []Transition{
			{Name: "eat", From: "hungry", To: "satisfied"},
			{Name: "eat", From: "satisfied", To: "full"},
			{Name: "eat", From: "full", To: "sick"},
			{Name: "rest", From: "*", To: "hungry"},
		},
	})

	wantState(t, m, "hungry")
	wantBool(t, m.Can("eat"), true, "can(eat)")
	wantBool(t, m.Can("rest"), true, "can(rest)")

	fire(t, m, "eat")
	wantState(t, m, "satisfied")
	wantBool(t, m.Can("eat"), true, "can(eat) at satisfied")

	fire(t, m, "eat")
	wantState(t, m, "full")
	wantBool(t, m.Can("eat"), true, "can(eat) at full")

	fire(t, m, "eat")
	wantState(t, m, "sick")
	wantBool(t, m.Can("eat"), false, "can(eat) at sick")
	wantBool(t, m.Can("rest"), true, "can(rest) at sick")

	fire(t, m, "rest")
	wantState(t, m, "hungry")
	wantBool(t, m.Can("eat"), true, "can(eat) back at hungry")
}

func TestTransitionsWithMultipleFromStates(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "none",
		Transitions: []Transition{
			{Name: "start", From: "none", To: "green"},
			{Name: "warn", From: []interface{}{"green", "red"}, To: "yellow"},
			{Name: "panic", From: []interface{}{"green", "yellow"}, To: "red"},
			{Name: "clear", From: []interface{}{"red", "yellow"}, To: "green"},
		},
	})

	// sorted, and the wildcard pseudo-state is never exposed
	wantStrings(t, m.AllStates(), []string{"green", "none", "red", "yellow"})
	wantStrings(t, m.AllTransitions(), []string{"clear", "panic", "start", "warn"})

	wantState(t, m, "none")
	wantBool(t, m.Can("start"), true, "can(start)")
	wantBool(t, m.Can("warn"), false, "can(warn)")
	wantBool(t, m.Can("panic"), false, "can(panic)")
	wantBool(t, m.Can("clear"), false, "can(clear)")
	wantStrings(t, m.Transitions(), []string{"start"})

	fire(t, m, "start")
	wantState(t, m, "green")
	wantStrings(t, m.Transitions(), []string{"panic", "warn"})

	fire(t, m, "warn")
	wantState(t, m, "yellow")
	wantStrings(t, m.Transitions(), []string{"clear", "panic"})

	fire(t, m, "panic")
	wantState(t, m, "red")
	wantStrings(t, m.Transitions(), []string{"clear", "warn"})

	fire(t, m, "clear")
	wantState(t, m, "green")
	wantStrings(t, m.Transitions(), []string{"panic", "warn"})
}

func TestNoopTransitionDoesNotTriggerEnterLeaveLifecycle(t *testing.T) {
	// from == to: the enter/leave families never fire, only the
	// transition-event families do.
	var log []string
	ids := []string{
		"onBeforeTransition", "onBeforeNoop",
		"onLeaveState", "onLeaveNone",
		"onTransition",
		"onEnterState", "onEnterNone", "onNone",
		"onAfterTransition", "onAfterNoop", "onNoop",
	}
	hooks := map[string][]Hook{}
	for _, id := range ids {
		hooks[id] = []Hook{logger(&log, id)}
	}
	m := mustNewWithHooks(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "noop", From: "none", To: "none"}},
	}, hooks)

	wantState(t, m, "none")
	log = nil // reset after construction (init does not fire noop hooks)

	fire(t, m, "noop")
	wantState(t, m, "none")
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeNoop", "onTransition",
		"onAfterTransition", "onAfterNoop", "onNoop",
	})
}

//-----------------------------------------------------------------------------
// lifecycle (ts/test/lifecycle.test.ts, synchronous part)

func TestHaltWithMultipleHooksOnSameId(t *testing.T) {
	// Two hooks share one id; the first returning false halts the
	// transition, so the second hook and every later queue step are skipped.
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	var log []string
	m.Observe("onBeforeTransition", logger(&log, "onBeforeTransition"))
	m.Observe("onBeforeStep", func(Lifecycle) interface{} {
		log = append(log, "veto-a")
		return false
	})
	m.Observe("onBeforeStep", func(Lifecycle) interface{} {
		log = append(log, "veto-b")
		return nil
	})
	m.Observe("onTransition", logger(&log, "onTransition"))

	ok, err := m.Fire("step")
	if err != nil {
		t.Fatalf("fire: unexpected error: %v", err)
	}
	wantBool(t, ok, false, "fire result (halted)")
	wantStrings(t, log, []string{"onBeforeTransition", "veto-a"})
	wantState(t, m, "none")
}

func TestHaltAfterStateChangeKeepsNewState(t *testing.T) {
	// Parity with the TypeScript core: a veto at onEnterState happens after
	// the state-change step, so fire returns false but the state has already
	// changed.
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	m.Observe("onEnterState", func(Lifecycle) interface{} { return false })
	m.Observe("onEnterComplete", logger(new([]string), "onEnterComplete"))

	ok, err := m.Fire("step")
	if err != nil {
		t.Fatalf("fire: unexpected error: %v", err)
	}
	wantBool(t, ok, false, "fire result (halted)")
	wantState(t, m, "complete")
}

func TestCustomInitTransition(t *testing.T) {
	// init as an object: a real transition runs during construction, so the
	// enter/leave lifecycle hooks of that transition fire.
	// TS parity: AllStates lists every state registered at construction —
	// the custom init transition's from/to states plus every state named in
	// the transitions list (the TS core registers from/to of all transitions
	// up front).
	spec := Spec{
		Init: InitConfig{Name: "boot", From: "booting", To: "complete"},
		Transitions: []Transition{
			{Name: "step1", From: "A", To: "B"},
			{Name: "step2", From: "B", To: "C"},
		},
	}

	var log []string
	hooks := map[string][]Hook{}
	for _, id := range []string{
		"onBeforeTransition", "onBeforeBoot",
		"onLeaveState", "onLeaveBooting",
		"onTransition",
		"onEnterState", "onEnterComplete",
		"onAfterTransition", "onAfterBoot",
	} {
		hooks[id] = []Hook{logger(&log, id)}
	}
	m := mustNewWithHooks(t, spec, hooks)

	wantState(t, m, "complete")
	wantStrings(t, m.AllStates(), []string{"A", "B", "C", "booting", "complete"})
	wantStrings(t, m.AllTransitions(), []string{"boot", "step1", "step2"})
	// the machine rests in "complete", which declares no transitions
	wantStrings(t, m.Transitions(), []string{})
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeBoot",
		"onLeaveState", "onLeaveBooting",
		"onTransition",
		"onEnterState", "onEnterComplete",
		"onAfterTransition", "onAfterBoot",
	})

	// the same init also works in the raw JSON shape (map[string]interface{})
	m2, err := New(Spec{
		Init:        map[string]interface{}{"name": "boot", "from": "booting", "to": "complete"},
		Transitions: spec.Transitions,
	})
	if err != nil {
		t.Fatalf("build machine with map init: %v", err)
	}
	wantState(t, m2, "complete")
	wantStrings(t, m2.AllTransitions(), []string{"boot", "step1", "step2"})
}

//-----------------------------------------------------------------------------
// introspection (ts/test/introspection.test.ts)

func trafficLight(t *testing.T) *Machine {
	t.Helper()
	return mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "warn", From: "green", To: "yellow"},
			{Name: "panic", From: "yellow", To: "red"},
			{Name: "calm", From: "red", To: "yellow"},
		},
	})
}

func TestIs(t *testing.T) {
	// Parity note: the TS is() also accepts an array of states; the Go
	// engine takes a single target string.
	m := trafficLight(t)
	wantState(t, m, "green")
	wantBool(t, m.Is("green"), true, "is(green)")
	wantBool(t, m.Is("yellow"), false, "is(yellow)")

	fire(t, m, "warn")
	wantState(t, m, "yellow")
	wantBool(t, m.Is("green"), false, "is(green) at yellow")
	wantBool(t, m.Is("yellow"), true, "is(yellow)")
}

func TestCanAndCannot(t *testing.T) {
	m := trafficLight(t)

	wantState(t, m, "green")
	wantBool(t, m.Can("warn"), true, "can(warn)")
	wantBool(t, m.Can("panic"), false, "can(panic)")
	wantBool(t, m.Can("calm"), false, "can(calm)")
	wantBool(t, m.Cannot("warn"), false, "cannot(warn)")
	wantBool(t, m.Cannot("panic"), true, "cannot(panic)")
	wantBool(t, m.Cannot("calm"), true, "cannot(calm)")

	fire(t, m, "warn")
	wantState(t, m, "yellow")
	wantBool(t, m.Can("warn"), false, "can(warn) at yellow")
	wantBool(t, m.Can("panic"), true, "can(panic) at yellow")
	wantBool(t, m.Cannot("panic"), false, "cannot(panic) at yellow")

	fire(t, m, "panic")
	wantState(t, m, "red")
	wantBool(t, m.Can("calm"), true, "can(calm) at red")
	wantBool(t, m.Cannot("calm"), false, "cannot(calm) at red")

	// unknown events never crash
	wantBool(t, m.Can("jibber"), false, "can(jibber)")
	wantBool(t, m.Cannot("jabber"), true, "cannot(jabber)")
}

func TestAllStatesAndAllTransitionsAndTransitions(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "warn", From: "green", To: "yellow"},
			{Name: "panic", From: "yellow", To: "red"},
			{Name: "calm", From: "red", To: "yellow"},
			{Name: "clear", From: "yellow", To: "green"},
			{Name: "finish", From: "green", To: "done"},
		},
	})

	// every declared state (plus the "none" pseudo-state), sorted
	wantStrings(t, m.AllStates(), []string{"done", "green", "none", "red", "yellow"})
	wantStrings(t, m.AllTransitions(), []string{"calm", "clear", "finish", "panic", "warn"})

	// transitions available from the current state, sorted
	wantState(t, m, "green")
	wantStrings(t, m.Transitions(), []string{"finish", "warn"})

	fire(t, m, "warn")
	wantStrings(t, m.Transitions(), []string{"clear", "panic"})

	fire(t, m, "panic")
	wantStrings(t, m.Transitions(), []string{"calm"})

	fire(t, m, "calm")
	wantStrings(t, m.Transitions(), []string{"clear", "panic"})

	fire(t, m, "clear")
	wantStrings(t, m.Transitions(), []string{"finish", "warn"})

	fire(t, m, "finish")
	wantState(t, m, "done")
	wantStrings(t, m.Transitions(), []string{})
}

//-----------------------------------------------------------------------------
// errors (ts/test/errors.test.ts, except apply)

func TestInvalidTransitionRaisesAndLeavesStateUnchanged(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "none",
		Transitions: []Transition{
			{Name: "step1", From: "none", To: "A"},
			{Name: "step2", From: "A", To: "B"},
		},
	})

	wantState(t, m, "none")
	wantBool(t, m.Can("step1"), true, "can(step1)")
	wantBool(t, m.Can("step2"), false, "can(step2)")

	ok, err := m.Fire("step2")
	if err == nil {
		t.Fatal("fire(step2) succeeded, want error")
	}
	if !errors.Is(err, ErrInvalid) {
		t.Fatalf("fire(step2) error = %v, want ErrInvalid", err)
	}
	wantBool(t, ok, false, "fire result")
	wantState(t, m, "none")
}

func TestHookPanicIsNotSwallowed(t *testing.T) {
	// Issue #17: exceptions raised inside hooks propagate to the caller.
	// In Go the idiom is panic; the panic escapes Fire untouched.
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})
	m.Observe("onTransition", func(Lifecycle) interface{} { panic("oops") })

	var recovered interface{}
	func() {
		defer func() { recovered = recover() }()
		m.Fire("step")
	}()
	if recovered != "oops" {
		t.Fatalf("recovered = %v, want \"oops\"", recovered)
	}
	// onTransition runs before the state-change step: state unchanged
	wantState(t, m, "none")
}

//-----------------------------------------------------------------------------
// data (ts/test/construction.test.ts, data part)

func TestDataIsReadable(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "step1", From: "A", To: "B"},
		},
		Data: map[string]interface{}{
			"value":   42,
			"enabled": true,
			"name":    "fsm",
		},
	})

	data := m.Data()
	if v, ok := data["value"].(int); !ok || v != 42 {
		t.Fatalf("data[value] = %v, want 42", data["value"])
	}
	if v, ok := data["enabled"].(bool); !ok || !v {
		t.Fatalf("data[enabled] = %v, want true", data["enabled"])
	}
	if v, ok := data["name"].(string); !ok || v != "fsm" {
		t.Fatalf("data[name] = %v, want fsm", data["name"])
	}

	// Data() returns a copy: mutating it does not affect the machine
	data["value"] = 99
	if v, _ := m.Data()["value"].(int); v != 42 {
		t.Fatalf("data[value] = %v after copy mutation, want 42", v)
	}

	// data survives transitions
	fire(t, m, "step1")
	wantState(t, m, "B")
	if v, _ := m.Data()["value"].(int); v != 42 {
		t.Fatalf("data[value] = %v after transition, want 42", v)
	}
}

//-----------------------------------------------------------------------------
// camelization (ts/test/transitions.test.ts)

func TestDashedAndUnderscoreEventNames(t *testing.T) {
	// Parity decision: the TypeScript core camelizes generated method and
	// hook names (do-with-dash -> doWithDash, method; DoWithDash, hook id
	// segment). Go has no dynamic method dispatch, so events fire by their
	// exact name; the engine camelizes hook ids the same way the TS core
	// does (contract v2: "Hook ids camelize the target"), so the hook for
	// "do-with-dash" is "onBeforeDoWithDash". This test locks that in.
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "do-with-dash", From: "A", To: "B"},
			{Name: "do_with_underscore", From: "B", To: "C"},
			{Name: "doAlreadyCamelized", From: "C", To: "D"},
		},
	})

	// event names are kept verbatim
	wantStrings(t, m.AllTransitions(),
		[]string{"do-with-dash", "doAlreadyCamelized", "do_with_underscore"})

	var log []string
	m.Observe("onBeforeDoWithDash", logger(&log, "onBeforeDoWithDash"))
	m.Observe("onBeforeDoWithUnderscore", logger(&log, "onBeforeDoWithUnderscore"))
	m.Observe("onBeforeDoAlreadyCamelized", logger(&log, "onBeforeDoAlreadyCamelized"))

	wantState(t, m, "A")
	fire(t, m, "do-with-dash")
	wantState(t, m, "B")
	fire(t, m, "do_with_underscore")
	wantState(t, m, "C")
	fire(t, m, "doAlreadyCamelized")
	wantState(t, m, "D")

	wantStrings(t, log, []string{
		"onBeforeDoWithDash",
		"onBeforeDoWithUnderscore",
		"onBeforeDoAlreadyCamelized",
	})
}

func TestCamelizedStateHookIds(t *testing.T) {
	// State names with dashes/underscores camelize into hook ids too,
	// matching the TS core's camelize.prepended. Note the TS rule also
	// lowercases the first word: SECOND_STATE -> secondState (hook
	// onEnterSecondState), FIRST -> first (onLeaveFirst), GO -> go
	// (onBeforeGo), DO_IT -> doIt (onBeforeDoIt).
	var log []string
	hooks := map[string][]Hook{
		"onEnterSecondState": []Hook{logger(&log, "onEnterSecondState")},
		"onLeaveFirst":       []Hook{logger(&log, "onLeaveFirst")},
		"onBeforeGo":         []Hook{logger(&log, "onBeforeGo")},
	}
	m := mustNewWithHooks(t, Spec{
		Init: "FIRST",
		Transitions: []Transition{
			{Name: "GO", From: "FIRST", To: "SECOND_STATE"},
		},
	}, hooks)

	wantState(t, m, "FIRST")
	log = nil
	fire(t, m, "GO")
	wantState(t, m, "SECOND_STATE")
	wantStrings(t, log, []string{"onBeforeGo", "onLeaveFirst", "onEnterSecondState"})
}

//-----------------------------------------------------------------------------
// issues (ts/test/issues.test.ts)

func TestIssue12FireReturnValues(t *testing.T) {
	// fire returns (true, nil) on success, (false, nil) when a hook halts
	// the transition, and (false, ErrInvalid) on an invalid event.
	// (The TS suite also asserts a Promise for async hooks; the async
	// lifecycle is TypeScript-only per contracts/SUITE.md tier 3.)
	m := mustNew(t, Spec{
		Init: "none",
		Transitions: []Transition{
			{Name: "go", From: "none", To: "A"},
			{Name: "cancelled", From: "A", To: "X"},
		},
	})

	ok, err := m.Fire("go")
	if err != nil || ok != true {
		t.Fatalf("fire(go) = (%v, %v), want (true, nil)", ok, err)
	}

	m.Observe("onBeforeCancelled", func(Lifecycle) interface{} { return false })
	ok, err = m.Fire("cancelled")
	if err != nil || ok != false {
		t.Fatalf("fire(cancelled) = (%v, %v), want (false, nil)", ok, err)
	}

	ok, err = m.Fire("nope")
	if err == nil || !errors.Is(err, ErrInvalid) || ok != false {
		t.Fatalf("fire(nope) = (%v, %v), want (false, ErrInvalid)", ok, err)
	}
}

func TestIssue64DoubleWildcardDoesNotChangeState(t *testing.T) {
	// from '*' and to '*': the destination resolves to the current state,
	// so firing never changes the state.
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "*", To: "*"}},
	})

	wantState(t, m, "none")
	wantBool(t, m.Can("step"), true, "can(step)")

	fire(t, m, "step")
	wantState(t, m, "none")
	fire(t, m, "step")
	wantState(t, m, "none")
}

//-----------------------------------------------------------------------------
// construction (ts/test/construction.test.ts, non-factory part)

func TestConstructionWithInitState(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "step1", From: "A", To: "B"},
			{Name: "step2", From: "B", To: "C"},
		},
	})

	wantState(t, m, "A")
	wantStrings(t, m.AllStates(), []string{"A", "B", "C", "none"})
	wantStrings(t, m.AllTransitions(), []string{"step1", "step2"})
	wantStrings(t, m.Transitions(), []string{"step1"})
}

func TestConstructionWithoutInitStartsAtNone(t *testing.T) {
	// The TS core defaults init to { name: 'init', from: 'none' }; the Go
	// engine mirrors that with the "none" pseudo-state.
	m := mustNew(t, Spec{
		Transitions: []Transition{
			{Name: "init", From: "none", To: "A"},
			{Name: "step1", From: "A", To: "B"},
			{Name: "step2", From: "B", To: "C"},
		},
	})

	wantState(t, m, "none")
	wantStrings(t, m.AllStates(), []string{"A", "B", "C", "none"})
	wantStrings(t, m.Transitions(), []string{"init"})
}

// Note: ts/test/defaults.test.ts is not ported — it mutates the TS core's
// global StateMachine.defaults object, a JavaScript-specific mechanism with
// no equivalent in the Go engine (no global mutable defaults).
// ts/test/errors.test.ts "StateMachine.apply" tests are also not ported:
// apply is a JS mixin mechanism; the Go idiom (builder/spec) is covered by
// the construction tests above.
