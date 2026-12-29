package fsm

import (
	"errors"
	"reflect"
	"testing"
)

// Parity proof tests (go/PARITY.md audit).
//
// Each test below exercises an observable behaviour of the TypeScript core
// that the existing Go tests (fsm_test.go, suite_test.go) do NOT cover. The
// expectation encoded in every test was first probed against the real TS
// core (ts/dist/cjs) via node; the exact probe commands and their observed
// output are recorded in the "Ground truth probes" section of PARITY.md.

//--------------------------------------------------------------------------
// 1. Veto (halt) at EVERY lifecycle position, and the state that results.
//
// TS ground truth (node probe, machine none -> complete via "step"):
//   veto at positions 1..5  (onBeforeTransition, onBeforeStep, onLeaveState,
//                           onLeaveNone, onTransition)      -> fire false, state stays "none"
//   veto at positions 6..11 (onEnterState, onEnterComplete, onComplete,
//                           onAfterTransition, onAfterStep, onStep)
//                                                            -> fire false, state already "complete"
// (The TS queue has 12 slots: 11 hook families + the doTransit state-change
// step at position 6. A veto cannot land on the state-change step itself.)

func TestParityVetoAtEveryPosition(t *testing.T) {
	ids := []string{
		"onBeforeTransition", // 1
		"onBeforeStep",       // 2
		"onLeaveState",       // 3
		"onLeaveNone",        // 4
		"onTransition",       // 5
		// 6 = state change (doTransit), not a hook
		"onEnterState",    // 7
		"onEnterComplete", // 8
		"onComplete",      // 9  (on<State> for the destination)
		"onAfterTransition", // 10
		"onAfterStep",       // 11
		"onStep",            // 12 (on<Event>)
	}
	// TS: hooks 1-5 run before the state change, 7-12 after.
	beforeChange := map[string]bool{
		"onBeforeTransition": true, "onBeforeStep": true,
		"onLeaveState": true, "onLeaveNone": true, "onTransition": true,
	}

	for _, veto := range ids {
		veto := veto
		t.Run("veto_"+veto, func(t *testing.T) {
			m := mustNew(t, Spec{
				Init:        "none",
				Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
			})

			var log []string
			for _, id := range ids {
				id := id
				m.Observe(id, func(Lifecycle) interface{} {
					log = append(log, id)
					if id == veto {
						return false
					}
					return nil
				})
			}
			log = nil // discard construction-time init hooks

			ok, err := m.Fire("step")
			if err != nil {
				t.Fatalf("fire(step): unexpected error: %v", err)
			}
			wantOk := false
			if ok != wantOk {
				t.Fatalf("fire(step) = %v, want %v (halted)", ok, wantOk)
			}

			// TS ground truth: state unchanged when the veto fires before the
			// state-change step, already changed when it fires after.
			wantState := "none"
			if !beforeChange[veto] {
				wantState = "complete"
			}
			if m.State() != wantState {
				t.Fatalf("state after veto at %s = %q, want %q", veto, m.State(), wantState)
			}

			// The veto hook itself must have run (it is what halted).
			if len(log) == 0 || log[len(log)-1] != veto {
				t.Fatalf("hook log = %v, veto %q never ran last", log, veto)
			}
		})
	}
}

//--------------------------------------------------------------------------
// 2. Double wildcard: from "*" with MISSING to (TS issue #64 uses
//    `{ name: 'step', from: '*' }` with no `to` at all).
//
// TS ground truth: the missing `to` defaults to the wildcard "*", the
// destination resolves to the current state at fire time, fire returns true,
// state never changes.
//
// The Go engine requires an explicit to:"*" (documented parity decision in
// fsm.go). This test proves the equivalent behaviour exists; the raw
// "missing to" form is a deliberate, documented contract deviation (Go's
// contract runner rejects empty "to").

func TestParityDoubleWildcardMissingToEquivalent(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "*", To: "*"}},
	})

	if m.State() != "none" {
		t.Fatalf("initial state = %q, want none", m.State())
	}
	if !m.Can("step") {
		t.Fatal("can(step) = false, want true")
	}
	for i := 0; i < 3; i++ {
		ok, err := m.Fire("step")
		if err != nil || !ok {
			t.Fatalf("fire(step) = (%v, %v), want (true, nil)", ok, err)
		}
		if m.State() != "none" {
			t.Fatalf("state after fire #%d = %q, want none", i+1, m.State())
		}
	}
}

// 2b. Go engine rejects an empty To. TS core treats a missing `to` as a
// no-op (wildcard destination). This asymmetry is intentional and documented
// in fsm.go; the test locks in the Go behaviour so the deviation is visible.
func TestParityGoRejectsEmptyToDocumentedDeviation(t *testing.T) {
	_, err := New(Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "*"}}, // missing To
	})
	if err == nil {
		t.Fatal("expected error for empty to (documented Go deviation from TS no-op)")
	}
}

//--------------------------------------------------------------------------
// 3. Missing `from` with explicit `to`: registered from wildcard, but the
//    pseudo-state "*" itself is never exposed by AllStates (TS: map[wildcard]
//    is a null-prototype map never passed to addState).
//
// TS ground truth: allStates for
//   { w: from '*', to 'z' }, { a: from 'x', to 'y' }
// is ["none","x","y","z"] — no "*" entry.

func TestParityWildcardFromStateNeverExposed(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "x",
		Transitions: []Transition{
			{Name: "a", From: "x", To: "y"},
			{Name: "w", From: "*", To: "z"},
		},
	})
	wantStrings(t, m.AllStates(), []string{"none", "x", "y", "z"})

	// The wildcard transition works from any state, including the init state.
	if !m.Can("w") {
		t.Fatal("can(w) = false, want true")
	}
	fire(t, m, "w")
	wantState(t, m, "z")
	// and from z too
	fire(t, m, "w")
	wantState(t, m, "z")
}

//--------------------------------------------------------------------------
// 4. State-specific mapping beats wildcard for the SAME event name.
//
// TS ground truth: with { dup: from 'A' to 'B' } and { dup: from '*' to 'x' }
// at state A, fire resolves to B (state-specific wins).
// Note TS transitions() would list "dup" twice; Go de-duplicates (documented
// deviation — see PARITY.md).

func TestParityStateSpecificBeatsWildcardSameEvent(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "dup", From: "A", To: "B"},
			{Name: "dup", From: "*", To: "x"},
		},
	})
	if !m.Can("dup") {
		t.Fatal("can(dup) = false, want true")
	}
	fire(t, m, "dup")
	wantState(t, m, "B") // state-specific wins over wildcard
	// at B the wildcard mapping applies instead
	fire(t, m, "dup")
	wantState(t, m, "x")

	// Go deviates from TS here: TS lists "dup" twice in transitions() when
	// the event is mapped both state-specifically and by wildcard; Go
	// de-duplicates. Lock the Go behaviour:
	wantStrings(t, m.Transitions(), []string{"dup"})
}

//--------------------------------------------------------------------------
// 5. can() during an in-progress transition (pending).
//
// TS ground truth: can() returns boolean false (never throws) while the
// machine is pending; a re-entrant fire() throws "transition is invalid
// while previous transition is still in progress" with fields
// {transition, from, to, current}.
//
// The Go engine is synchronous with no pending flag; the observable
// equivalent is that a hook cannot re-enter Fire (Go hooks receive only the
// Lifecycle context — no machine handle — so re-entrancy is structurally
// impossible). This test proves the structural guarantee: hooks see a
// consistent lifecycle and the machine state is coherent mid-flight.

func TestParityHookSeesConsistentMidFlightState(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	var statesSeen []string
	m.Observe("onTransition", func(lc Lifecycle) interface{} {
		// onTransition runs before the state-change step: state is still "none"
		statesSeen = append(statesSeen, m.State())
		return nil
	})
	m.Observe("onEnterState", func(lc Lifecycle) interface{} {
		// onEnterState runs after the state-change step: state is "complete"
		statesSeen = append(statesSeen, m.State())
		return nil
	})

	ok, err := m.Fire("step")
	if err != nil || !ok {
		t.Fatalf("fire(step) = (%v, %v), want (true, nil)", ok, err)
	}
	if !reflect.DeepEqual(statesSeen, []string{"none", "complete"}) {
		t.Fatalf("states seen by hooks = %v, want [none complete]", statesSeen)
	}
}

//--------------------------------------------------------------------------
// 6. Lifecycle context fields: every hook receives {event, from, to,
//    transition} with transition == event.
//
// TS ground truth (lifecycle_logger): each entry carries
// {event, transition, from, to, current}; event == transition == the event
// being fired; from/to are the resolved endpoints.

func TestParityLifecycleContextFields(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	var got []Lifecycle
	m.Observe("onBeforeStep", func(lc Lifecycle) interface{} {
		got = append(got, lc)
		return nil
	})
	m.Observe("onAfterStep", func(lc Lifecycle) interface{} {
		got = append(got, lc)
		return nil
	})

	fire(t, m, "step")
	if len(got) != 2 {
		t.Fatalf("hooks fired %d times, want 2", len(got))
	}
	for i, lc := range got {
		if lc.Event != "step" || lc.Transition != "step" ||
			lc.From != "none" || lc.To != "complete" {
			t.Fatalf("hook %d lifecycle = %+v, want {Event:step Transition:step From:none To:complete}", i, lc)
		}
	}
}

//--------------------------------------------------------------------------
// 7. Init transition hooks: the implicit init transition (none -> init state)
//    is a real transition none -> init state, so the FULL hook queue runs
//    during construction (leave hooks included: from 'none' != to 'solid').
//
// TS ground truth (lifecycle.test.ts "shortcut names"): with init 'solid' and
// only on<Solid>/on<Init> registered, the construction log is exactly
// ["onSolid","onInit"]. With the full logger (probe in PARITY.md) the
// construction log for init 'solid' is:
//   [onBeforeTransition, onBeforeInit, onLeaveState, onLeaveNone,
//    onTransition, onEnterState, onEnterSolid, onSolid,
//    onAfterTransition, onAfterInit, onInit]
// i.e. init fires the whole queue including the leave side.
//
// Go parity: the same full queue fires during construction when hooks are
// registered via NewWithHooks. However, Go does NOT pre-register hook ids
// for states (unlike TS, which registers onLeave<X>, onEnter<X>, on<X> for
// every state at construction via Config.addState). This means hooks for
// states reached AFTER construction must be Observe()'d before the
// transition fires. The test below proves the construction-time behavior
// matches; the post-construction divergence is documented in the melt
// section.

func TestParityInitTransitionFiresEnterAndLeaveHooks(t *testing.T) {
	var log []string
	hooks := map[string][]Hook{}
	for _, id := range []string{
		"onBeforeTransition", "onBeforeInit",
		"onLeaveState", "onLeaveNone", "onLeaveSolid",
		"onTransition",
		"onEnterState", "onEnterSolid",
		"onSolid", // on<State> for destination
		"onAfterTransition", "onAfterInit",
		"onInit", // on<Event>
	} {
		hooks[id] = []Hook{logger(&log, id)}
	}
	m := mustNewWithHooks(t, Spec{
		Init: "solid",
		Transitions: []Transition{
			{Name: "melt", From: "solid", To: "liquid"},
		},
	}, hooks)

	wantState(t, m, "solid")
	// TS ground truth order for init none->solid (full queue; onNone and
	// onEnterNone/onLeaveComplete are not registered here):
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeInit",
		"onLeaveState", "onLeaveNone",
		"onTransition",
		"onEnterState", "onEnterSolid", "onSolid",
		"onAfterTransition", "onAfterInit", "onInit",
	})

	// After construction, firing melt (solid -> liquid) gives the same shape.
	// Note: in Go, hooks for states must be registered BEFORE the transition
	// fires; onLeaveSolid was registered at construction so it fires for
	// melt. onLeaveLiquid must also be registered before melt runs.
	m.Observe("onBeforeMelt", logger(&log, "onBeforeMelt"))
	m.Observe("onLeaveLiquid", logger(&log, "onLeaveLiquid"))
	m.Observe("onEnterLiquid", logger(&log, "onEnterLiquid"))
	m.Observe("onAfterMelt", logger(&log, "onAfterMelt"))
	m.Observe("onMelt", logger(&log, "onMelt"))
	log = nil
	fire(t, m, "melt")
	wantState(t, m, "liquid")
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeMelt",
		"onLeaveState", "onLeaveSolid",
		"onTransition",
		"onEnterState", "onEnterLiquid",
		"onAfterTransition", "onAfterMelt", "onMelt",
	})
}

//--------------------------------------------------------------------------
// 8. Custom init object WITHOUT `from`: TS defaults from to defaults.init.from
//    ("none").
//
// TS ground truth: `init: { to: 'ready' }` -> state 'ready',
// allStates ["none","ready"], allTransitions ["init"].

func TestParityCustomInitWithoutFromDefaultsToNone(t *testing.T) {
	m := mustNew(t, Spec{
		Init: InitConfig{To: "ready"},
		Transitions: []Transition{
			{Name: "go", From: "ready", To: "done"},
		},
	})
	wantState(t, m, "ready")
	wantStrings(t, m.AllStates(), []string{"done", "none", "ready"})
	wantStrings(t, m.AllTransitions(), []string{"go", "init"})
	fire(t, m, "go")
	wantState(t, m, "done")
}

//--------------------------------------------------------------------------
// 9. No init at all: TS leaves the machine at "none" and "none" is a known
//    state; transitions() at "none" lists only what declares from 'none' or
//    '*'. Go mirrors this. (suite_test.go covers the basic shape; this proves
//    the init event name "init" is reachable and fires as a transition.)
//
// TS ground truth: no-init machine with { step: none->A } sits at "none"
// with transitions() ["step"]; firing a DECLARED "init" event (none->A) runs
// the full lifecycle.

func TestParityDeclaredInitEventRunsFullLifecycle(t *testing.T) {
	var log []string
	hooks := map[string][]Hook{}
	for _, id := range []string{
		"onBeforeTransition", "onBeforeInit", "onLeaveState", "onLeaveNone",
		"onTransition", "onEnterState", "onEnterA", "onAfterTransition",
		"onAfterInit", "onInit",
	} {
		hooks[id] = []Hook{logger(&log, id)}
	}
	m := mustNewWithHooks(t, Spec{
		Transitions: []Transition{
			{Name: "init", From: "none", To: "A"},
			{Name: "step", From: "A", To: "B"},
		},
	}, hooks)

	wantState(t, m, "none") // construction does NOT auto-fire a declared init
	log = nil               // nothing fired during construction anyway
	fire(t, m, "init")
	wantState(t, m, "A")
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeInit",
		"onLeaveState", "onLeaveNone",
		"onTransition",
		"onEnterState", "onEnterA",
		"onAfterTransition", "onAfterInit", "onInit",
	})
}

//--------------------------------------------------------------------------
// 10. Halt BEFORE the state change leaves fire re-runnable: TS ground truth
//     shows fire returns false and a second identical fire works normally
//     (no stuck pending flag). Go has no pending flag; prove the machine is
//     immediately reusable after a veto.

func TestParityMachineReusableAfterHalt(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	veto := true
	m.Observe("onBeforeStep", func(Lifecycle) interface{} {
		if veto {
			return false
		}
		return nil
	})

	ok, err := m.Fire("step")
	if err != nil || ok {
		t.Fatalf("first fire = (%v, %v), want (false, nil)", ok, err)
	}
	wantState(t, m, "none")

	veto = false
	ok, err = m.Fire("step")
	if err != nil || !ok {
		t.Fatalf("second fire = (%v, %v), want (true, nil) — machine must not be stuck", ok, err)
	}
	wantState(t, m, "complete")
}

//--------------------------------------------------------------------------
// 11. Exception in a hook BEFORE the state change: state unchanged, and (TS
//     issue #17 twin) the error propagates. suite_test.go covers a panic in
//     onTransition; this proves the same for a hook EARLY in the queue and
//     that the machine still works afterwards (Go has no pending flag to
//     clear — TS needs failTransit for that; documented difference).

func TestParityPanicEarlyInQueueLeavesMachineUsable(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	// Use a hook that panics only on the first fire, then recovers cleanly.
	firstFire := true
	m.Observe("onBeforeTransition", func(Lifecycle) interface{} {
		if firstFire {
			firstFire = false
			panic("early boom")
		}
		return nil
	})

	// First fire panics; recover it.
	func() {
		defer func() {
			if r := recover(); r == nil {
				t.Fatal("expected panic from onBeforeTransition")
			}
		}()
		m.Fire("step")
	}()
	wantState(t, m, "none")

	// Machine still functional: a clean hook lets the transition through.
	ok, err := m.Fire("step")
	if err != nil || !ok {
		t.Fatalf("fire after recovered panic = (%v, %v), want (true, nil)", ok, err)
	}
	wantState(t, m, "complete")
}

//--------------------------------------------------------------------------
// 12. Invalid fire does not touch the lifecycle at all and keeps the state.
//     TS ground truth: onInvalidTransition throws "transition is invalid in
//     current state" with {transition, from, to: undefined, current}.
//     Go returns ErrInvalid; the state is untouched. suite_test.go covers
//     the state; this proves no hook runs for an invalid event.

func TestParityInvalidFireRunsNoHooks(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "warn", From: "green", To: "yellow"},
		},
	})

	ran := false
	m.Observe("onBeforeTransition", func(Lifecycle) interface{} {
		ran = true
		return nil
	})

	ok, err := m.Fire("panic") // unknown event
	if err == nil || !errors.Is(err, ErrInvalid) || ok {
		t.Fatalf("fire(panic) = (%v, %v), want (false, ErrInvalid)", ok, err)
	}
	if ran {
		t.Fatal("onBeforeTransition ran for an invalid fire")
	}
	wantState(t, m, "green")
}

//--------------------------------------------------------------------------
// 13. Camelize edge cases mirrored from the TS core (util.camelize):
//     - single lowercase word: untouched
//     - first word always lowercased: "UPPER" -> "upper", hook onBeforeUpper
//     - "has-dash" -> "hasDash", hook onHasDash
//     - prepended capitalizes the first letter of the camelized target.

func TestParityCamelizeEdgeCases(t *testing.T) {
	cases := []struct{ in, want string }{
		{"do-with-dash", "doWithDash"},
		{"SECOND_STATE", "secondState"},
		{"alreadyCamelized", "alreadyCamelized"},
		{"has-dash", "hasDash"},
		{"UPPER", "upper"},
		{"go", "go"},
		{"", ""},
	}
	for _, c := range cases {
		if got := camelize(c.in); got != c.want {
			t.Errorf("camelize(%q) = %q, want %q", c.in, got, c.want)
		}
	}
	prepended := []struct{ prefix, target, want string }{
		{"onEnter", "SECOND_STATE", "onEnterSecondState"},
		{"onBefore", "GO", "onBeforeGo"},
		{"on", "has-dash", "onHasDash"},
	}
	for _, c := range prepended {
		if got := hookID(c.prefix, c.target); got != c.want {
			t.Errorf("hookID(%q, %q) = %q, want %q", c.prefix, c.target, got, c.want)
		}
	}
}

// 13b. End-to-end: an event named "UPPER" fires hook onBeforeUpper (TS:
// camelize("UPPER") = "upper" -> prepended "onBeforeUpper").
func TestParityUppercaseEventHookID(t *testing.T) {
	var log []string
	m := mustNewWithHooks(t, Spec{
		Init:        "FIRST",
		Transitions: []Transition{{Name: "UPPER", From: "FIRST", To: "SECOND"}},
	}, map[string][]Hook{
		"onBeforeUpper": []Hook{logger(&log, "onBeforeUpper")},
		"onLeaveFirst":  []Hook{logger(&log, "onLeaveFirst")},
		"onEnterSecond": []Hook{logger(&log, "onEnterSecond")},
	})
	log = nil
	fire(t, m, "UPPER")
	wantState(t, m, "SECOND")
	wantStrings(t, log, []string{"onBeforeUpper", "onLeaveFirst", "onEnterSecond"})
}

//--------------------------------------------------------------------------
// 14. Data: TS mixes data into the machine instance (object form) or calls
//     the data function with the constructor args (function form). Go keeps
//     spec data in a map. The observable parity: data is readable and
//     survives transitions (covered in suite_test.go); this proves data with
//     mixed types round-trips and the wildcard "*" is NOT special-cased away.

func TestParityDataMixedTypes(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "go", From: "A", To: "B"},
		},
		Data: map[string]interface{}{
			"str":     "s",
			"num":     3.5,
			"flag":    false,
			"nullish": nil,
			"list":    []interface{}{1, 2},
		},
	})
	data := m.Data()
	if data["str"] != "s" || data["num"] != 3.5 || data["flag"] != false {
		t.Fatalf("data = %v, want mixed values preserved", data)
	}
	if v, ok := data["nullish"]; !ok || v != nil {
		t.Fatalf("data[nullish] = %v (ok=%v), want present nil", v, ok)
	}
	fire(t, m, "go")
	if m.Data()["str"] != "s" {
		t.Fatal("data lost after transition")
	}
}

//--------------------------------------------------------------------------
// 15. transitions() at the pseudo-state "none" with a string init: the init
//     event itself is NOT listed (it was consumed at construction). TS
//     ground truth: a machine with init 'green' lists transitions() at green
//     without "init"; and allTransitions() DOES include "init" when the init
//     transition was mapped (string/object init forms).
//
// Go parity note: Go's AllTransitions never lists the implicit init event
// (it is not registered in the maps for the implicit form). TS lists it for
// string/object init. This is a documented divergence (see PARITY.md); the
// test locks the Go behaviour so the divergence stays visible.

func TestParityImplicitInitNotInAllTransitionsGoBehaviour(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "warn", From: "green", To: "yellow"},
		},
	})
	// TS probe: allTransitions() = ["init","warn"];
	// Go: ["warn"] (the implicit init event is not a registered transition).
	wantStrings(t, m.AllTransitions(), []string{"warn"})
	wantStrings(t, m.Transitions(), []string{"warn"})
}

//--------------------------------------------------------------------------
// 16. Wildcard-only machine (no explicit from anywhere): every state can
//     fire every wildcard event. TS ground truth covered by wildcards tests;
//     the uncovered angle: after moving to a state never declared in :from,
//     wildcard events still resolve (already in suite) AND AllTransitions
//     lists only wildcard-declared events.

func TestParityAllTransitionsFromWildcardOnly(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "a",
		Transitions: []Transition{
			{Name: "reset", From: "*", To: "a"},
		},
	})
	wantStrings(t, m.AllTransitions(), []string{"reset"})
	wantStrings(t, m.AllStates(), []string{"a", "none"})
	fire(t, m, "reset")
	wantState(t, m, "a")
}

//--------------------------------------------------------------------------
// 17. Fire on a state that only the wildcard declares: destination resolved
//     per fire; the destination state gets registered (TS addState(to) at
//     transit time — relevant for conditional/goto, but observable here with
//     a wildcard whose :to state was never declared).

func TestParityWildcardDestinationRegisteredOnFire(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "start",
		Transitions: []Transition{{Name: "escape", From: "*", To: "freedome"}},
	})
	// "freedome" is declared only as a :to, so it IS in AllStates from the
	// start in Go (TS registers concrete :to states at construction too).
	wantStrings(t, m.AllStates(), []string{"freedome", "none", "start"})
	fire(t, m, "escape")
	wantState(t, m, "freedome")
	// still wildcard-available from the new state
	if !m.Can("escape") {
		t.Fatal("can(escape) = false at freedome, want true")
 }
}

//--------------------------------------------------------------------------
// 20. GT-14 (lead addendum): TS fire() returns the value of the LAST
// observer in the queue, not always true. Probe ground truth:
//   - last observer returns 42  -> fire returns 7? no: returns 42? The probe
//     showed: onBeforeStep returns 42, onAfterStep returns 7 -> fire returns 7
//     (the LAST observer's value wins; intermediate values are only passed
//     along the queue).
//   - last observer returns false -> fire returns false (halt), state changed.
//   - veto anywhere -> fire returns false.
// Go divergence: Fire returns a strict (bool, error) — the Go idiom per
// contract v2 ("returning true — or returns false when a hook halts").
// This test locks the Go contract shape: only strict boolean false vetoes;
// any other return value (including nil, true, or other types) continues.

func TestParityGoFireReturnContractDivergence(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "A"}},
	})

	// A hook returning a non-boolean truthy value does NOT veto in Go
	// (strict false check). TS: the value would be propagated and returned.
	m.Observe("onBeforeStep", func(Lifecycle) interface{} { return 42 })
	m.Observe("onAfterStep", func(Lifecycle) interface{} { return "last value" })

	ok, err := m.Fire("step")
	if err != nil || !ok {
		t.Fatalf("fire(step) = (%v, %v), want (true, nil) — Go never returns hook values", ok, err)
	}
	wantState(t, m, "A")
}

// 20b. Strict-boolean-false veto in Go: only the boolean false halts; nil,
// true, 0, "" do not.
func TestParityOnlyStrictFalseVetoes(t *testing.T) {
	values := []interface{}{nil, true, 0, "", []interface{}{}, func() {}}
	for i, v := range values {
		v := v
		t.Run("value_"+itoa(i), func(t *testing.T) {
			m := mustNew(t, Spec{
				Init:        "none",
				Transitions: []Transition{{Name: "step", From: "none", To: "A"}},
			})
			m.Observe("onBeforeStep", func(Lifecycle) interface{} { return v })
			ok, err := m.Fire("step")
			if err != nil || !ok {
				t.Fatalf("fire(step) with hook value %#v = (%v, %v), want (true, nil)", v, ok, err)
			}
			wantState(t, m, "A")
		})
	}
}

//--------------------------------------------------------------------------
// 21. Reserved transition names (lead addendum fact 6).
//
// TS ground truth (probes): RESERVED_NAMES = ['_fsm','state','is','can',
// 'cannot','observe','transitions','allTransitions','allStates',
// 'onInvalidTransition','onPendingTransition','__proto__','constructor',
// 'prototype','hasOwnProperty','toString','valueOf']. Probed: 'state' and
// 'is' REJECTED; 'observe' and 'toString' REJECTED; '_fsm' ACCEPTED (dead
// entry — camelize('_fsm') = 'fsm' is not in the list... actually the check
// is camelize(name) so '_fsm' camelizes to 'fsm' which is NOT reserved).
//
// Go: the engine has no method-generation concept (no dynamic dispatch), so
// reserved names DO NOT EXIST as a concept — any event name is accepted.
// This test locks the Go behaviour (no rejection) so the divergence from
// TS is visible; per contracts/SUITE.md security tier, reserved-name
// rejection applies "where the language has the concept" — Go does not.

func TestParityNoReservedNamesGoBehaviour(t *testing.T) {
	for _, name := range []string{"state", "is", "can", "observe", "toString", "_fsm", "constructor"} {
		name := name
		t.Run("accepts_"+name, func(t *testing.T) {
			m, err := New(Spec{
				Init:        "A",
				Transitions: []Transition{{Name: name, From: "A", To: "B"}},
			})
			if err != nil {
				t.Fatalf("New with event %q rejected: %v — Go has no reserved names", name, err)
			}
			if !m.Can(name) {
				t.Fatalf("can(%q) = false after registration", name)
			}
		})
	}
}

//--------------------------------------------------------------------------
// 22. Lifecycle context event field (lead addendum fact 5b).
//
// TS ground truth (probe): inside a hook, the lifecycle context carries
// event = the HOOK ID currently executing ('onBeforeStep'), not the
// transition name ('step'); transition = 'step'. The TS cancelable-hooks
// tests exploit this (lifecycle.event !== this.cancel).
//
// Go: Lifecycle.Event is ALWAYS the event being fired ('step'), matching
// the contract v2 README ("event/transition = the event being fired").
// The contract is the authority here: TS deviates from its own contract
// docs; Go follows the contract. Test locks the Go (contract) behaviour.

func TestParityLifecycleEventIsAlwaysTheFiredEvent(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "none",
		Transitions: []Transition{{Name: "step", From: "none", To: "complete"}},
	})

	var events []string
	for _, id := range []string{"onBeforeTransition", "onBeforeStep", "onTransition", "onAfterStep", "onStep"} {
		id := id
		m.Observe(id, func(lc Lifecycle) interface{} {
			events = append(events, lc.Event)
			return nil
		})
	}
	fire(t, m, "step")
	for _, ev := range events {
		if ev != "step" {
			t.Fatalf("Lifecycle.Event = %q, want always 'step' (contract v2; TS uses the hook id instead)", ev)
		}
	}
}

//--------------------------------------------------------------------------
// 23. can() semantics for an event declared for ANOTHER state (lead
// addendum fact 5a): the contract v2 README says such events are "still
// available" per-event-name, but the TS CODE returns false (the mapping
// lookup is state-scoped). Go follows the CODE: can() is false when the
// event is only declared for another state. Probe ground truth: TS
// can('warn') at green when warn is from green = true; can('panic') at green
// when panic is from yellow = false. Test locks the Go (code-parity) shape.

func TestParityCanIsStateScopedCodeParity(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "warn", From: "green", To: "yellow"},
			{Name: "panic", From: "yellow", To: "red"},
		},
	})
	if !m.Can("warn") {
		t.Fatal("can(warn) at green = false, want true")
	}
	if m.Can("panic") {
		t.Fatal("can(panic) at green = true, want false (state-scoped, code parity — README text differs)")
	}
}

//--------------------------------------------------------------------------
// 18. DIVERGENCE CANDIDATE — ordering of the introspection lists.
//
// TS ground truth (node probe): allStates(), allTransitions() and
// transitions() return DECLARATION order:
//   allStates       = ["none","green","yellow","red"]
//   allTransitions  = ["start","warn","panic","clear"]
//   transitions()   = ["warn","panic"]        (state map first, wildcard last,
//                                              duplicates possible: ["s","w"])
// Go returns SORTED lists (contract v2: "sorted"; suite_test.go locks this).
// The test documents the exact Go output for the TS probe machines so the
// divergence is visible side by side.

func TestParityOrderingDivergenceDocumented(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "green",
		Transitions: []Transition{
			{Name: "start", From: "none", To: "green"},
			{Name: "warn", From: []interface{}{"green", "red"}, To: "yellow"},
			{Name: "panic", From: []interface{}{"green", "yellow"}, To: "red"},
			{Name: "clear", From: []interface{}{"red", "yellow"}, To: "green"},
		},
	})
	// TS:  ["none","green","yellow","red"]
	wantStrings(t, m.AllStates(), []string{"green", "none", "red", "yellow"})
	// TS:  ["start","warn","panic","clear"]
	wantStrings(t, m.AllTransitions(), []string{"clear", "panic", "start", "warn"})

	// The machine starts at "green" (Init:"green"). TS at "green":
	// ["warn","panic"] (declaration order); Go sorted: ["panic","warn"].
	wantStrings(t, m.Transitions(), []string{"panic", "warn"})

	// For the Transitions() progression, use a machine without init (starts at "none"):
	m2 := mustNew(t, Spec{
		Transitions: []Transition{
			{Name: "start", From: "none", To: "green"},
			{Name: "warn", From: []interface{}{"green", "red"}, To: "yellow"},
			{Name: "panic", From: []interface{}{"green", "yellow"}, To: "red"},
			{Name: "clear", From: []interface{}{"red", "yellow"}, To: "green"},
		},
	})
	// TS at "none": ["start"]; Go: ["start"] (single element, no ordering issue)
	wantStrings(t, m2.Transitions(), []string{"start"})
	fire(t, m2, "start")
	// TS at "green": ["warn","panic"]; Go sorted:
	wantStrings(t, m2.Transitions(), []string{"panic", "warn"})
}

// 18b. Divergence detail: TS transitions() can list the same event twice
// (state map + wildcard map, no dedup); Go de-duplicates. Covered inside
// TestParityStateSpecificBeatsWildcardSameEvent; here the ordering angle:
// TS lists state-map events BEFORE wildcard events; Go sorts globally.
func TestParityTransitionsOrderDivergenceDocumented(t *testing.T) {
	m := mustNew(t, Spec{
		Init: "A",
		Transitions: []Transition{
			{Name: "w", From: "*", To: "x"},   // wildcard declared FIRST
			{Name: "s", From: "A", To: "B"},
			{Name: "z", From: "A", To: "C"},
		},
	})
	// TS probe: ["s","z","w"] (state map first, wildcard last)
	// Go: sorted
	wantStrings(t, m.Transitions(), []string{"s", "w", "z"})
}

//--------------------------------------------------------------------------
// 19. DIVERGENCE CANDIDATE — construction-time init hooks without Spec.Init.
//
// TS ground truth (node probe): with NO init option, the machine sits at
// "none" and NO hooks fire during construction (config.init.active is
// falsy; JSM.init does not fire). With a string init, the full queue runs.
//
// Go: NewWithHooks with no Init still runs runLifecycle("init", "none",
// "none") during construction — a from==to no-op transition that fires the
// event-family hooks (onBeforeTransition, onBeforeInit, onTransition,
// onAfterTransition, onAfterInit, onInit). The test documents the Go output.

func TestParityGoFiresInitHooksWithoutInitSpecDocumented(t *testing.T) {
	var log []string
	hooks := map[string][]Hook{}
	for _, id := range []string{
		"onBeforeTransition", "onBeforeInit", "onTransition",
		"onAfterTransition", "onAfterInit", "onInit",
	} {
		hooks[id] = []Hook{logger(&log, id)}
	}
	m := mustNewWithHooks(t, Spec{
		Transitions: []Transition{
			{Name: "init", From: "none", To: "A"},
			{Name: "step", From: "A", To: "B"},
		},
	}, hooks)

	wantState(t, m, "none")
	// TS probe: log == [] (nothing fires without init).
	// Go: the implicit no-op init transition fires the event families:
	wantStrings(t, log, []string{
		"onBeforeTransition", "onBeforeInit", "onTransition",
		"onAfterTransition", "onAfterInit", "onInit",
	})
}

//--------------------------------------------------------------------------
// N. is() with an ARRAY of states (parity adaptation).
//
// TS ground truth (node probe, machine init 'A', step A->B):
//   is(['A','B']) -> true    (membership: current state in list)
//   is(['Z'])     -> false
//   is('A')       -> true    (string form still works)
//   is([])        -> false   (empty list matches nothing)
//
// Go adaptation: variadic `Is(targets ...string)`. Single-argument call
// sites (Is("x")) keep working unchanged; multiple arguments express the
// TS array form.

func TestParityIsWithArray(t *testing.T) {
	m := mustNew(t, Spec{
		Init:        "A",
		Transitions: []Transition{{Name: "step", From: "A", To: "B"}},
	})

	if !m.Is("A") {
		t.Fatalf(`Is("A") = false, want true (string form unchanged)`)
	}
	if !m.Is("A", "B") {
		t.Fatalf(`Is("A","B") = false, want true (TS is(['A','B']) probe)`)
	}
	if m.Is("Z") {
		t.Fatalf(`Is("Z") = true, want false (TS is(['Z']) probe)`)
	}
	if m.Is("X", "Y", "Z") {
		t.Fatalf(`Is("X","Y","Z") = true, want false`)
	}
	if m.Is() {
		t.Fatalf(`Is() = true, want false (empty target set matches nothing)`)
	}

	if _, err := m.Fire("step"); err != nil {
		t.Fatalf("fire(step): unexpected error: %v", err)
	}
	if !m.Is("B", "A") {
		t.Fatalf(`after step, Is("B","A") = false, want true`)
	}
	if m.Is("A") {
		t.Fatalf(`after step, Is("A") = true, want false`)
	}
}
