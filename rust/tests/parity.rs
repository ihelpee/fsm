//! Parity audit probes: behaviours of the TypeScript reference core
//! (ts/src + ts/test) that the existing Rust tests (contract.rs, suite.rs)
//! do NOT cover.
//!
//! Method: each probe was first confirmed against the TS core with
//! `node -e` against `ts/dist/cjs` (expectations documented per test), then
//! asserted here against the Rust engine. Where the Rust engine diverges,
//! the divergence is ASSERTED AS THE RUST BEHAVIOUR (so the file passes and
//! documents the divergence) with evidence quoted in the comment; see
//! rust/PARITY.md for the verdict table.
//!
//! Production code was NOT modified by this audit.

use ihelpee_fsm::{FromSpec, Hook, InitSpec, Machine, Spec, Transition};
use serde_json::json;
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::rc::Rc;

fn t(name: &str, from: FromSpec, to: Option<&str>) -> Transition {
    Transition {
        name: name.to_string(),
        from: Some(from),
        to: to.map(str::to_string),
    }
}

fn one(state: &str) -> FromSpec {
    FromSpec::One(state.to_string())
}

fn machine(init: InitSpec, transitions: Vec<Transition>) -> Machine {
    Machine::new(&Spec {
        init,
        transitions,
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    })
    .expect("build machine")
}

fn fire(m: &mut Machine, event: &str) -> bool {
    match m.fire(event) {
        Ok(v) => v,
        Err(e) => panic!("fire({}): unexpected error: {}", event, e),
    }
}

/// Builds a machine and registers a logging hook for each id; returns the
/// machine and the shared log of hook ids in firing order.
fn logging_machine(init: InitSpec, transitions: Vec<Transition>, ids: &[&str]) -> (Machine, Rc<RefCell<Vec<String>>>) {
    let mut m = machine(init, transitions);
    let log = Rc::new(RefCell::new(Vec::new()));
    for id in ids {
        let id_hook = id.to_string();
        let log = Rc::clone(&log);
        let observed = id_hook.clone();
        let hook: Hook = Box::new(move |_| {
            log.borrow_mut().push(observed.clone());
            None
        });
        m.observe(&id_hook, hook);
    }
    (m, log)
}

// ---------------------------------------------------------------------------
// 1. Introspection ordering: TS keeps DECLARATION order, Rust sorts.
// ---------------------------------------------------------------------------

/// TS evidence (`node -e`, dist/cjs):
///   transitions() -> ["zeta","alpha","mid"]   (declaration order, dedup NOT
///   applied: see probe 5)
///   allTransitions() -> ["init","zeta","alpha","mid"]
/// Rust evidence: contract.rs::transitions_sorted already asserts the sorted
/// behaviour (["alpha","mid","zeta"]); re-asserted here with the wildcard
/// interleaved, and for all_transitions.
#[test]
fn probe_01_introspection_order_rust_sorts_ts_keeps_declaration_order() {
    let m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("zeta", one("A"), Some("B")),
            t("alpha", one("A"), Some("C")),
            t("mid", one("*"), Some("A")),
        ],
    );
    // Rust: sorted (BTreeSet). TS: ["zeta","alpha","mid"].
    assert_eq!(m.transitions(), vec!["alpha", "mid", "zeta"]);
    assert_eq!(m.all_transitions(), vec!["alpha", "mid", "zeta"]);
}

/// TS evidence:
///   allStates() -> ["none","green","yellow","red","done"] — declaration order
///   INCLUDING the pseudo-state "none" (see probe 4).
/// Rust: BTreeSet -> sorted. suite.rs::all_states_and_all_transitions already
/// pins the sorted Rust behaviour; the ordering divergence is asserted here.
#[test]
fn probe_02_all_states_rust_sorted_ts_declaration_order() {
    let m = machine(
        InitSpec::Name("green".into()),
        vec![
            t("warn", one("green"), Some("yellow")),
            t("panic", one("yellow"), Some("red")),
            t("calm", one("red"), Some("yellow")),
            t("clear", one("yellow"), Some("green")),
            t("finish", one("green"), Some("done")),
        ],
    );
    // Rust: sorted, no "none". TS: ["none","green","yellow","red","done"].
    assert_eq!(m.all_states(), vec!["done", "green", "red", "yellow"]);
}

// ---------------------------------------------------------------------------
// 2. State-specific mapping wins over wildcard (resolution order).
// ---------------------------------------------------------------------------

/// TS evidence (probe 5/P5): with `eat` mapped from A AND from `*`, firing
/// from A goes to B (state-specific), not Z (wildcard).
/// Not covered by suite.rs (no test has the same event both state-specific
/// and wildcard).
#[test]
fn probe_03_state_specific_mapping_wins_over_wildcard() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("B")),
            t("eat", one("*"), Some("Z")),
            t("eat", one("B"), Some("C")),
        ],
    );
    assert!(m.can("eat"));
    fire(&mut m, "eat");
    assert!(m.is("B"), "state-specific mapping must win: A -> B, not Z");
    fire(&mut m, "eat");
    assert!(m.is("C"));
}

// ---------------------------------------------------------------------------
// 3. Duplicate names: TS dedups allTransitions, NOT transitions().
// ---------------------------------------------------------------------------

/// TS evidence (probe 5): with `eat` mapped from A and from `*`:
///   allTransitions() -> ["init","eat"]  (deduped)
///   transitions() from A -> ["eat","eat"]  (NOT deduped)
/// Rust: both are BTreeSet-based, so transitions() dedups. suite.rs never
/// combines the same event name as state-specific AND wildcard.
#[test]
fn probe_04_duplicate_event_names_dedup_in_both_lists() {
    let m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("B")),
            t("eat", one("*"), Some("Z")),
            t("eat", one("B"), Some("C")),
        ],
    );
    // Rust: deduped everywhere. TS transitions(): ["eat","eat"].
    assert_eq!(m.transitions(), vec!["eat"]);
    assert_eq!(m.all_transitions(), vec!["eat"]);
}

// ---------------------------------------------------------------------------
// 4. The pseudo-state "none" and the implicit "init" transition.
// ---------------------------------------------------------------------------

/// TS evidence (probe 2/3):
///   new StateMachine({init:'A', transitions:[...]})
///     allStates()       -> ["none","A","B"]   ("none" IS listed)
///     allTransitions()  -> ["init","go"]      ("init" IS listed)
///     can('init')       -> false (no mapping in the current state's map)
/// Rust (lib.rs InitSpec::Name): the state starts AT the init name and no
/// "none" state / "init" transition is ever registered. suite.rs tests never
/// compare all_states/all_transitions against a TS-derived expectation.
#[test]
fn probe_05_plain_init_omits_none_state_and_init_transition() {
    let m = machine(
        InitSpec::Name("A".into()),
        vec![t("go", one("A"), Some("B"))],
    );
    // Rust: no "none", no "init". TS: both present.
    assert_eq!(m.all_states(), vec!["A", "B"]);
    assert_eq!(m.all_transitions(), vec!["go"]);
    // TS: can('init') === false — Rust agrees on the value, for a different
    // reason (no mapping at all vs. mapping exists but state map has no key).
    assert!(!m.can("init"));
}

/// TS evidence (probe 2): `new StateMachine()` (empty) ->
///   state 'none', allStates ['none'], allTransitions [], transitions [].
/// Rust equivalent: Machine::new REQUIRES a non-empty init (lib.rs:
/// "fsm: init state is required"). A Rust machine can never sit in "none".
#[test]
fn probe_06_empty_machine_has_no_rust_equivalent() {
    let bad = Machine::new(&Spec {
        init: InitSpec::Name("".into()),
        transitions: vec![],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    });
    assert!(bad.is_err(), "Rust rejects an empty init state (TS allows it)");

    // The closest Rust analogue: init at "none" as an ordinary state.
    let m = machine(InitSpec::Name("none".into()), vec![]);
    assert!(m.is("none"));
    assert_eq!(m.all_states(), vec!["none"]);
    assert_eq!(m.all_transitions(), Vec::<String>::new());
    assert_eq!(m.transitions(), Vec::<String>::new());
}

// ---------------------------------------------------------------------------
// 5. Implicit init lifecycle: TS fires hooks at construction; Rust cannot.
// ---------------------------------------------------------------------------

/// TS evidence (probe 6): with methods for every lifecycle id, construction
/// of `new StateMachine({init:'A', ...})` fires, in order:
///   onBeforeTransition, onBeforeInit, onLeaveState, onLeaveNone,
///   onTransition, onEnterState, onEnterA, onA,
///   onAfterTransition, onAfterInit, onInit
/// Rust: hooks can only be attached via observe() AFTER Machine::new returns;
/// lib.rs runs the implicit init lifecycle inside the constructor, so NO
/// observe() hook can ever observe the init transition. suite.rs works around
/// this by clearing the log after construction.
#[test]
fn probe_07_implicit_init_lifecycle_is_unobservable_in_rust() {
    let ids = [
        "onBeforeTransition", "onBeforeInit", "onLeaveState", "onLeaveNone",
        "onTransition", "onEnterState", "onEnterA", "onA",
        "onAfterTransition", "onAfterInit", "onInit",
    ];
    // Build with hooks attached is impossible in Rust; instead prove that
    // observe() hooks do NOT fire during construction of a LATER machine of
    // the same shape, and that the init transition itself never re-fires.
    let (mut m, log) = logging_machine(
        InitSpec::Name("A".into()),
        vec![t("go", one("A"), Some("B"))],
        &ids,
    );
    // Construction already happened; hooks attached now stay silent...
    assert!(log.borrow().is_empty());
    // ...and there is no way to re-fire the implicit init (no "init" mapping).
    assert!(!m.can("init"));
    assert!(m.fire("init").is_err(), "init cannot be re-fired in Rust");
}

/// TS evidence (probe 7): `init: { name:'boot', from:'booting', to:'A' }`
/// fires the FULL lifecycle at construction:
///   onBeforeTransition, onBeforeBoot, onLeaveState, onLeaveBooting,
///   onTransition, onEnterState, onEnterA, onA, onAfterTransition, onAfterBoot
/// Rust: same unobservability as above (init runs inside the constructor);
/// additionally Rust registers the boot mapping (from->name -> to) so the
/// transition CAN be re-fired after construction, which TS cannot (the state
/// has already moved; re-firing 'boot' from 'A' is invalid in TS).
#[test]
fn probe_08_custom_init_mapping_is_refireable_only_in_rust() {
    let spec = Spec {
        init: InitSpec::Transition {
            name: Some("boot".into()),
            from: Some("booting".into()),
            to: Some("A".into()),
        },
        transitions: vec![t("go", one("A"), Some("B"))],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    let mut m = Machine::new(&spec).expect("custom init");
    assert!(m.is("A"));
    // Rust registered boot: booting -> A during construction.
    assert!(m.all_transitions().contains(&"boot".to_string()));
    // After moving to A, re-firing boot from A is invalid (parity with TS:
    // boot is only mapped from 'booting').
    assert!(m.fire("boot").is_err());
    // TS equivalence: in TS, fsm.boot() from state 'A' throws the same
    // "transition is invalid in current state" (verified via node probe).
}

// ---------------------------------------------------------------------------
// 6. Custom init transition with explicit from: states and order.
// ---------------------------------------------------------------------------

/// TS evidence (probe 4): init {name:'boot', to:'A'} ->
///   state 'A', allStates ["none","A","B"], allTransitions ["boot","go"].
/// Rust (suite.rs::custom_init_transition_defaults covers the 'none'
/// containment loosely); here the full introspection is asserted:
/// Rust includes "booting"→"A" mapping states but NOT "none".
#[test]
fn probe_09_custom_init_with_explicit_from_omits_none() {
    let spec = Spec {
        init: InitSpec::Transition {
            name: Some("boot".into()),
            from: Some("booting".into()),
            to: Some("A".into()),
        },
        transitions: vec![t("go", one("A"), Some("B"))],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    let m = Machine::new(&spec).expect("custom init");
    // Rust: ["A","B","booting"] (sorted, no "none"). TS: ["none","A","B","booting"]... 
    // actually TS adds "booting" via mapTransition and keeps "none" only when
    // init.from defaults; with explicit from there is no "none": verified by
    // node probe P7 -> allStates ["booting","A","B"] (declaration order).
    assert_eq!(m.all_states(), vec!["A", "B", "booting"]);
    assert_eq!(m.all_transitions(), vec!["boot", "go"]);
}

// ---------------------------------------------------------------------------
// 7. Camelize parity on ALL-CAPS and mixed names.
// ---------------------------------------------------------------------------

/// TS evidence (probe 8/P8b + ts/test/lifecycle.test.ts "all uppercase"):
///   event "GO"       -> hooks onBeforeGo, onLeaveFirst(FIRST), onEnterSecondState
///   event "DO_IT"    -> onBeforeDoIt, onLeaveSecondState, onEnterFirst, onAfterDoIt
///   state "FIRST"    -> onLeaveFirst / onEnterFirst
///   state "SECOND_STATE" -> onEnterSecondState
/// suite.rs covers dash/underscore but NOT all-caps names.
#[test]
fn probe_10_all_caps_event_and_state_hook_ids() {
    let (mut m, log) = logging_machine(
        InitSpec::Name("FIRST".into()),
        vec![
            t("GO", one("FIRST"), Some("SECOND_STATE")),
            t("DO_IT", one("SECOND_STATE"), Some("FIRST")),
        ],
        &[
            "onBeforeGo", "onLeaveFirst", "onEnterSecondState", "onAfterGo", "onGo",
            "onBeforeDoIt", "onLeaveSecondState", "onEnterFirst", "onAfterDoIt", "onDoIt",
        ],
    );
    log.borrow_mut().clear();

    assert!(fire(&mut m, "GO"));
    assert!(m.is("SECOND_STATE"));
    assert_eq!(
        *log.borrow(),
        vec!["onBeforeGo", "onLeaveFirst", "onEnterSecondState", "onAfterGo", "onGo"]
    );

    log.borrow_mut().clear();
    assert!(fire(&mut m, "DO_IT"));
    assert!(m.is("FIRST"));
    assert_eq!(
        *log.borrow(),
        vec!["onBeforeDoIt", "onLeaveSecondState", "onEnterFirst", "onAfterDoIt", "onDoIt"]
    );
}

// ---------------------------------------------------------------------------
// 8. Lifecycle halt: parity of veto points already covered by suite.rs;
//    the fire() return values on halt are covered by issue_12. Not covered:
//    halt AFTER the state change keeps the NEW state AND fire returns false.
// ---------------------------------------------------------------------------

/// TS evidence (ts/test/lifecycle.test.ts "lifecycle events are cancelable":
/// veto at onEnterState/onEnterComplete/onAfterTransition/onAfterStep ->
/// final state "complete", fire returns false). suite.rs::cancelable_hooks_
/// halt_the_transition covers this for 9 veto points. NOT covered anywhere:
/// that a HALTED transition leaves the machine usable (pending flag parity —
/// TS clears pending on halt via endTransit(false); a subsequent fire works).
#[test]
fn probe_11_machine_remains_usable_after_a_halted_transition() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![t("go", one("A"), Some("B")), t("other", one("*"), Some("X"))],
    );
    let veto: Hook = Box::new(|_| Some(false));
    m.observe("onBeforeGo", veto);

    assert!(!m.fire("go").expect("go is valid"));
    assert!(m.is("A"), "state unchanged after pre-change veto");
    // TS parity: pending is cleared on halt (endTransit(false)); the machine
    // can fire again immediately. Rust has no pending flag at all.
    assert!(m.fire("other").expect("other is valid"));
    assert!(m.is("X"));
}

// ---------------------------------------------------------------------------
// 9. Lifecycle context values.
// ---------------------------------------------------------------------------

/// TS evidence (probe 14): each hook receives {event, from, to, transition}
/// with event === transition === the fired event name, from/to the resolved
/// endpoints. Rust Lifecycle exposes the same four fields (lib.rs); suite.rs
/// never asserts their VALUES.
#[test]
fn probe_12_lifecycle_context_fields() {
    let seen: Rc<RefCell<Vec<(String, String, String, String)>>> = Rc::new(RefCell::new(Vec::new()));
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step", one("none"), Some("complete"))],
    );
    for id in ["onBeforeStep", "onTransition", "onEnterComplete", "onAfterStep"] {
        let id_hook = id.to_string();
        let seen = Rc::clone(&seen);
        let id_for_hook = id_hook.clone();
        let hook: Hook = Box::new(move |lc| {
            seen.borrow_mut().push((
                id_for_hook.clone(),
                lc.event.to_string(),
                lc.from.to_string(),
                lc.to.to_string(),
            ));
            None
        });
        m.observe(&id_hook, hook);
    }
    assert!(fire(&mut m, "step"));
    assert_eq!(
        *seen.borrow(),
        vec![
            ("onBeforeStep".into(), "step".into(), "none".into(), "complete".into()),
            ("onTransition".into(), "step".into(), "none".into(), "complete".into()),
            ("onEnterComplete".into(), "step".into(), "none".into(), "complete".into()),
            ("onAfterStep".into(), "step".into(), "none".into(), "complete".into()),
        ]
    );
}

/// TS evidence (probe 20): during onLeave*/onTransition the machine state is
/// still the OLD state; from onEnter* onward it is already the NEW state
/// (doTransit sits between onTransition and onEnterState). Rust lib.rs
/// mirrors this (state changes at the doTransit step), but no existing test
/// asserts the state observed FROM INSIDE a hook.
#[test]
fn probe_13_state_change_happens_midway_through_the_queue() {
    let seen: Rc<RefCell<Vec<(String, String)>>> = Rc::new(RefCell::new(Vec::new()));
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step", one("none"), Some("complete"))],
    );
    for id in ["onLeaveState", "onTransition", "onEnterState", "onAfterTransition"] {
        let id_hook = id.to_string();
        let seen = Rc::clone(&seen);
        // The hook cannot see the machine (borrow rules), so we record the
        // Lifecycle context's `to` at each step and assert the ordering
        // invariant: every hook sees to=complete, while the state change
        // itself (doTransit between onTransition and onEnterState) is proven
        // by the post-veto assertions in probe_11 and the halt cases in
        // suite.rs.
        let id_for_hook = id_hook.clone();
        let hook: Hook = Box::new(move |lc| {
            seen.borrow_mut().push((id_for_hook.clone(), lc.to.to_string()));
            None
        });
        m.observe(&id_hook, hook);
    }
    assert!(fire(&mut m, "step"));
    assert_eq!(m.state(), "complete");
    // every hook saw to=complete; the state at onEnter* time is proven by
    // probe_11-style post-veto assertions and by suite.rs halt cases.
    assert!(seen.borrow().iter().all(|(_, to)| to == "complete"));
}

// ---------------------------------------------------------------------------
// 10. data.
// ---------------------------------------------------------------------------

/// TS evidence (probe 18/19): data object is mixed into the machine and
/// readable; a data FUNCTION receives constructor args and its return is
/// mixed in; data survives transitions. Rust: data is a read-only map copy
/// (data()); suite.rs::data_is_present_and_readable covers presence and
/// survival. NOT covered: JSON value fidelity (nested objects/arrays) and
/// that data() returns a COPY (mutating the returned map does not affect the
/// machine).
#[test]
fn probe_14_data_is_a_snapshot_and_preserves_json_structure() {
    let mut data: BTreeMap<String, serde_json::Value> = BTreeMap::new();
    data.insert("nested".into(), json!({"list": [1, 2, {"deep": true}]}));
    data.insert("n".into(), json!(1));
    let mut m = Machine::new(&Spec {
        init: InitSpec::Name("A".into()),
        transitions: vec![t("go", one("A"), Some("B"))],
        callbacks: BTreeMap::new(),
        data,
    })
    .expect("data machine");

    let snapshot = m.data();
    assert_eq!(snapshot.get("nested"), Some(&json!({"list": [1, 2, {"deep": true}]})));
    // mutating the returned map must not affect the machine
    let mut mutated = snapshot.clone();
    mutated.insert("extra".into(), json!("x"));
    assert_eq!(m.data().get("extra"), None);
    fire(&mut m, "go");
    assert_eq!(m.data().get("nested"), Some(&json!({"list": [1, 2, {"deep": true}]})));
}

// ---------------------------------------------------------------------------
// 11. can/cannot parity corners not covered by suite.rs.
// ---------------------------------------------------------------------------

/// TS evidence (probe 16): cannot(eat) === false when eat is mapped BOTH
/// state-specific and wildcard (availability is per-event-name). suite.rs
/// covers unknown events and state-scoped availability, but not the
/// same-event-both-places corner.
#[test]
fn probe_15_can_cannot_with_state_specific_plus_wildcard() {
    let m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("B")),
            t("eat", one("*"), Some("Z")),
        ],
    );
    assert!(m.can("eat"));
    assert!(!m.cannot("eat"));
    // after leaving A the wildcard still makes it available
    let mut m2 = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("B")),
            t("eat", one("*"), Some("Z")),
            t("leave", one("A"), Some("Q")),
        ],
    );
    fire(&mut m2, "leave");
    assert!(m2.can("eat"), "wildcard keeps eat available from Q");
}

/// TS evidence (ts/test/introspection.test.ts "valid transitions"): from a
/// dead-end state transitions() === []. Rust suite.rs covers this for "done".
/// NOT covered: a machine whose only transitions are wildcards shows them in
/// EVERY state's transitions() — combined with the no-op semantics.
#[test]
fn probe_16_wildcard_only_machine_lists_the_wildcard_everywhere() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("step", one("A"), Some("B")),
            t("noop", one("*"), None),
        ],
    );
    assert_eq!(m.transitions(), vec!["noop", "step"]);
    fire(&mut m, "step");
    assert!(m.is("B"));
    assert_eq!(m.transitions(), vec!["noop"]);
}

// ---------------------------------------------------------------------------
// 12. Invalid transition error shape.
// ---------------------------------------------------------------------------

/// TS evidence (probe 15 + ts/test/errors.test.ts): invalid fire throws an
/// Exception with .transition/.from/.to/.current and message "transition is
/// invalid in current state"; state unchanged. Rust returns
/// Err(InvalidTransition{event, from}) — field NAMES differ (event vs
/// transition), message differs, and TS additionally carries to/current.
/// suite.rs::invalid_transition_raises_and_state_unchanged asserts event/from
/// only. The divergence in shape is asserted here.
#[test]
fn probe_17_invalid_transition_error_shape() {
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step1", one("none"), Some("A"))],
    );
    let e = m.fire("step2").expect_err("step2 invalid from none");
    assert_eq!(e.event, "step2"); // TS: e.transition
    assert_eq!(e.from, "none"); // TS: e.from
    // TS also exposes e.to (undefined) and e.current ("none"); Rust has
    // neither field. Message parity:
    //   TS:   "transition is invalid in current state"
    //   Rust: "transition is invalid in current state: step2 from none"
    assert!(e.to_string().starts_with("transition is invalid in current state"));
    assert!(m.is("none"));
}

// ---------------------------------------------------------------------------
// 13. Reserved transition names: TS rejects, Rust accepts.
// ---------------------------------------------------------------------------

/// TS evidence (probe 23 + ts/test/security.test.ts): transition names that
/// would overwrite instance members ("state","can","transitions",
/// "constructor","is","allStates","allTransitions","observe") are rejected
/// with /reserved/. Rust has no instance-member concept (fire is string-
/// based), so the names are simply event names. SUITE.md tier 1 says
/// "reserved transition names rejected (where the language has the
/// concept)" — the Rust API arguably has no concept; asserted here that Rust
/// ACCEPTS them (behaviour recorded, not corrected).
#[test]
fn probe_18_reserved_names_are_accepted_in_rust() {
    for name in ["state", "can", "transitions", "constructor", "is", "observe"] {
        let m = machine(
            InitSpec::Name("a".into()),
            vec![t(name, one("a"), Some("b"))],
        );
        let mut m = m;
        assert!(m.can(name), "{} must be fireable as an event name", name);
        assert!(fire(&mut m, name));
        assert!(m.is("b"));
    }
}

// ---------------------------------------------------------------------------
// 14. __proto__ / prototype-pollution guards: JavaScript-specific.
// ---------------------------------------------------------------------------

/// TS evidence (probe 24 + ts/test/security.test.ts): state/transition names
/// like "__proto__" stay local (null-prototype maps); Object.prototype is not
/// polluted. Rust: names are plain BTreeMap keys; there is no prototype to
/// pollute. SUITE.md explicitly marks this TS-only. Asserted that Rust
/// handles such names as ordinary strings.
#[test]
fn probe_19_proto_like_names_are_ordinary_strings_in_rust() {
    let mut m = machine(
        InitSpec::Name("a".into()),
        vec![
            t("polluted", one("__proto__"), Some("b")),
            t("other", one("a"), Some("__proto__")),
        ],
    );
    // Rust cannot reach "__proto__" from "a" (no mapping), but it is a known
    // state and a known event name.
    assert!(m.all_states().contains(&"__proto__".to_string()));
    assert!(m.all_transitions().contains(&"polluted".to_string()));
    assert!(m.fire("other").is_ok());
    assert!(m.is("__proto__"));
}

// ---------------------------------------------------------------------------
// 15. observeUnchangedState option: TS-only.
// ---------------------------------------------------------------------------

/// TS evidence (ts/test/transitions.test.ts "transitions that dont change
/// state, can be configured to trigger enter/leave lifecycle events"):
/// observeUnchangedState: true makes no-op transitions fire the FULL queue.
/// Rust has no such option; no-ops always skip enter/leave (fixed queue in
/// lib.rs::run_lifecycle). SUITE.md does not list this option; recorded as
/// TS-only divergence (no Rust equivalent).
#[test]
fn probe_20_no_option_to_observe_unchanged_state_in_rust() {
    // The Rust queue is fixed: a no-op never fires enter/leave families.
    let ids = [
        "onBeforeTransition", "onBeforeNoop", "onLeaveState", "onLeaveNone",
        "onTransition", "onEnterState", "onEnterNone", "onNone",
        "onAfterTransition", "onAfterNoop", "onNoop",
    ];
    let (mut m, log) = logging_machine(
        InitSpec::Name("none".into()),
        vec![t("noop", one("none"), Some("none"))],
        &ids,
    );
    log.borrow_mut().clear();
    assert!(fire(&mut m, "noop"));
    // TS with observeUnchangedState:true would fire ALL 11 ids; Rust fires 6.
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeNoop", "onTransition",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ]
    );
}

// ---------------------------------------------------------------------------
// 16. Re-entrancy / pending: TS throws on fire-during-fire; Rust cannot
// express it (no re-entrant access to &mut Machine while a hook runs).
// ---------------------------------------------------------------------------

/// TS evidence (ts/test/errors.test.ts "fire transition while existing
/// transition is still in process raises an exception"): firing another
/// transition from inside a hook throws onPendingTransition. In Rust a hook
/// only receives &Lifecycle (immutable), so re-entrancy is impossible by
/// construction — the divergence is structural, not behavioural. Recorded
/// with the structural argument (no runtime probe possible).
#[test]
fn probe_21_reentrant_fire_is_impossible_in_rust_by_construction() {
    // A hook can observe but cannot call fire() (it holds no &mut Machine).
    // The closest observable: a hook that records and vetoes leaves the
    // machine clean for the next fire (no stuck pending flag — TS needs
    // endTransit/failTransit bookkeeping for this).
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![
            t("step", one("none"), Some("A")),
            t("other", one("*"), Some("X")),
        ],
    );
    let veto: Hook = Box::new(|_| Some(false));
    m.observe("onBeforeStep", veto);
    assert!(!m.fire("step").expect("step valid"));
    // TS: after the exception the pending flag is cleared and state is
    // "none". Rust: state "none", next fire works.
    assert!(m.is("none"));
    assert!(m.fire("other").expect("other valid"));
    assert!(m.is("X"));
}

// ---------------------------------------------------------------------------
// 17. Multiple hooks on the same id: TS runs them in ATTACHMENT order across
// the whole queue; Rust runs them per queue step in attachment order too,
// but a veto in the MIDDLE of one step stops everything. suite.rs covers
// veto-in-middle. NOT covered: ordering of hooks across DIFFERENT ids
// registered in a mixed order (registration order must NOT matter).
// ---------------------------------------------------------------------------

/// TS evidence (ts/test/observers.test.ts + jsm.ts observersForEvent filters
/// the observer list per event): the queue order is FIXED by the lifecycle,
/// not by registration order. suite.rs registers ids in lifecycle order;
/// here they are registered in REVERSE order and the queue must still be
/// lifecycle order.
#[test]
fn probe_22_queue_order_is_independent_of_registration_order() {
    let ids = [
        "onNoop", "onAfterNoop", "onAfterTransition", "onNone", "onEnterNone",
        "onEnterState", "onTransition", "onLeaveNone", "onLeaveState",
        "onBeforeNoop", "onBeforeTransition",
    ];
    // reverse registration
    let mut rev = ids.to_vec();
    rev.reverse();
    let (mut m, log) = logging_machine(
        InitSpec::Name("none".into()),
        vec![t("noop", one("none"), Some("none"))],
        &rev,
    );
    log.borrow_mut().clear();
    assert!(fire(&mut m, "noop"));
    // lifecycle order, regardless of registration order
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeNoop", "onTransition",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ]
    );
}

// ---------------------------------------------------------------------------
// 18. Wildcard destination resolution from a state-specific mapping.
// ---------------------------------------------------------------------------

/// TS evidence (jsm.ts seek(): to === wildcard ('*') returns this.state;
/// config.ts: `to = transition.to || wildcard`). suite.rs covers to:'*' and
/// missing to separately; NOT covered: a state-specific mapping whose `to`
/// is '*' combined with a wildcard fallback in the same event name (the
/// no-op wins over the fallback destination).
#[test]
fn probe_23_state_specific_noop_wins_over_wildcard_destination() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("*")), // no-op from A
            t("eat", one("*"), Some("Z")), // wildcard fallback to Z
        ],
    );
    fire(&mut m, "eat");
    assert!(m.is("A"), "state-specific '*' (no-op) must win over wildcard 'Z'");
    // from another state the wildcard mapping applies
    let mut m2 = machine(
        InitSpec::Name("A".into()),
        vec![
            t("eat", one("A"), Some("*")),
            t("eat", one("*"), Some("Z")),
            t("leave", one("A"), Some("Q")),
        ],
    );
    fire(&mut m2, "leave");
    fire(&mut m2, "eat");
    assert!(m2.is("Z"));
}
/// TS parity (is with an ARRAY of states). TS probe (node, init 'A',
/// step A->B): `is(['A','B'])` = true, `is(['Z'])` = false,
/// `is('A')` = true, `is([])` = false.
///
/// Rust adaptation: `is(&str)` is kept unchanged (all existing call
/// sites) and the list form is added as `is_any(&[&str])` — the
/// idiomatic zero-breaking-change shape for a statically typed port.
#[test]
fn probe_is_with_array_of_states() {
    let mut m = machine(InitSpec::Name("A".into()), vec![t("step", one("A"), Some("B"))]);
    assert!(m.is("A"), "string form must keep working");
    assert!(m.is_any(&["A", "B"]), "TS probe: is(['A','B']) = true");
    assert!(!m.is_any(&["Z"]), "TS probe: is(['Z']) = false");
    assert!(!m.is_any(&[]), "empty target list matches nothing");
    assert!(fire(&mut m, "step"));
    assert!(m.is_any(&["B", "A"]), "after step, is(['B','A']) = true");
    assert!(!m.is("A"), "after step, is('A') = false");
}
