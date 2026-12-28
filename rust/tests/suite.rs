//! Portable behaviour suite (tier 1 of contracts/SUITE.md): the same
//! semantics the TypeScript origin suite covers, written idiomatically in
//! Rust against the v2 contract API.
//!
//! Origins: ts/test/wildcards.test.ts, transitions.test.ts (sync part),
//! lifecycle.test.ts (sync part), introspection.test.ts, errors.test.ts
//! (except apply), issues.test.ts (#12, #17, #19, #64), construction.test.ts
//! (non-factory part).
//!
//! Rust parity decisions (documented per contracts/SUITE.md rules):
//! - `fire` is string-based (no dynamic methods); event names keep their
//!   original form, hook ids are camelized like the TypeScript core;
//! - `is` takes a single state (the multi-state array form is TS-specific);
//! - `data` is a readable map (`data()`); mutation helpers are TS API;
//! - issue #19 (lifecycle `this` binding under apply) is prototype-specific:
//!   the Rust equivalent is per-machine hook closures, covered by
//!   `machines_are_independent`.

use ihelpee_fsm::{FromSpec, Hook, InitSpec, Machine, Spec, Transition};
use serde_json::json;
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::panic;
use std::rc::Rc;

// ---------------------------------------------------------------------------
// spec builders
// ---------------------------------------------------------------------------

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

fn many(states: &[&str]) -> FromSpec {
    FromSpec::Many(states.iter().map(|s| s.to_string()).collect())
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

fn fire(m: &mut Machine, event: &str) -> bool {
    match m.fire(event) {
        Ok(v) => v,
        Err(e) => panic!("fire({}): unexpected error: {}", event, e),
    }
}

// ---------------------------------------------------------------------------
// wildcards (ts/test/wildcards.test.ts)
// ---------------------------------------------------------------------------

#[test]
fn wildcard_from_allows_transition_from_any_state() {
    let mut m = machine(
        InitSpec::Name("stopped".into()),
        vec![
            t("prepare", one("stopped"), Some("ready")),
            t("start", one("ready"), Some("running")),
            t("resume", one("paused"), Some("running")),
            t("pause", one("running"), Some("paused")),
            t("stop", one("*"), Some("stopped")),
        ],
    );
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    assert!(m.is("ready"));
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    fire(&mut m, "start");
    assert!(m.is("running"));
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    fire(&mut m, "start");
    fire(&mut m, "pause");
    assert!(m.is("paused"));
    fire(&mut m, "stop");
    assert!(m.is("stopped"));
    // stop from stopped is a no-op that still succeeds
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    // the wildcard event shows up in transitions() from every state
    assert_eq!(m.transitions(), vec!["prepare", "stop"]);
    fire(&mut m, "prepare");
    assert_eq!(m.transitions(), vec!["start", "stop"]);
    fire(&mut m, "start");
    assert_eq!(m.transitions(), vec!["pause", "stop"]);
    fire(&mut m, "stop");
    assert_eq!(m.transitions(), vec!["prepare", "stop"]);
}

#[test]
fn missing_from_allows_transition_from_any_state() {
    // a transition without `from` is a wildcard (TypeScript parity)
    let mut m = machine(
        InitSpec::Name("stopped".into()),
        vec![
            t("prepare", one("stopped"), Some("ready")),
            t("start", one("ready"), Some("running")),
            t("resume", one("paused"), Some("running")),
            t("pause", one("running"), Some("paused")),
            Transition {
                name: "stop".to_string(),
                from: None,
                to: Some("stopped".to_string()),
            },
        ],
    );
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    fire(&mut m, "start");
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    fire(&mut m, "prepare");
    fire(&mut m, "start");
    fire(&mut m, "pause");
    fire(&mut m, "stop");
    assert!(m.is("stopped"));
    fire(&mut m, "stop");
    assert!(m.is("stopped"));

    assert_eq!(m.transitions(), vec!["prepare", "stop"]);
    fire(&mut m, "prepare");
    assert_eq!(m.transitions(), vec!["start", "stop"]);
    fire(&mut m, "start");
    assert_eq!(m.transitions(), vec!["pause", "stop"]);
    fire(&mut m, "stop");
    assert_eq!(m.transitions(), vec!["prepare", "stop"]);
}

#[test]
fn wildcard_from_reaches_undeclared_destination_state() {
    // 'mystery' is only ever declared as a :to, never as a :from
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![
            t("step", one("none"), Some("mystery")),
            t("other", one("*"), Some("complete")),
        ],
    );

    assert!(m.is("none"));
    assert!(m.can("step"));
    assert!(m.can("other"));

    fire(&mut m, "step");

    assert!(m.is("mystery"));
    assert!(m.cannot("step"));
    assert!(m.can("other"));
}

#[test]
fn wildcard_to_allows_noop_transitions() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("stayA", one("A"), Some("*")),
            t("stayB", one("B"), Some("*")),
            t("noop", one("*"), Some("*")),
            t("step", one("A"), Some("B")),
        ],
    );

    assert!(m.is("A"));
    assert!(m.can("noop"));
    assert!(m.can("step"));
    assert!(m.can("stayA"));
    assert!(m.cannot("stayB"));

    fire(&mut m, "stayA");
    assert!(m.is("A"));
    fire(&mut m, "noop");
    assert!(m.is("A"));

    fire(&mut m, "step");

    assert!(m.is("B"));
    assert!(m.can("noop"));
    assert!(m.cannot("step"));
    assert!(m.cannot("stayA"));
    assert!(m.can("stayB"));

    fire(&mut m, "stayB");
    assert!(m.is("B"));
    fire(&mut m, "noop");
    assert!(m.is("B"));
}

#[test]
fn missing_to_allows_noop_transitions() {
    // a transition without `to` is a no-op (TypeScript parity)
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            Transition { name: "stayA".to_string(), from: Some(one("A")), to: None },
            Transition { name: "stayB".to_string(), from: Some(one("B")), to: None },
            Transition { name: "noop".to_string(), from: Some(one("*")), to: None },
            t("step", one("A"), Some("B")),
        ],
    );

    assert!(m.is("A"));
    assert!(m.can("noop"));
    assert!(m.can("step"));
    assert!(m.can("stayA"));
    assert!(m.cannot("stayB"));

    fire(&mut m, "stayA");
    assert!(m.is("A"));
    fire(&mut m, "noop");
    assert!(m.is("A"));

    fire(&mut m, "step");

    assert!(m.is("B"));
    assert!(m.can("noop"));
    assert!(m.cannot("step"));
    assert!(m.cannot("stayA"));
    assert!(m.can("stayB"));

    fire(&mut m, "stayB");
    assert!(m.is("B"));
    fire(&mut m, "noop");
    assert!(m.is("B"));
}

#[test]
fn noop_transitions_with_multiple_from_states() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("step", one("A"), Some("B")),
            Transition { name: "noop1".to_string(), from: Some(many(&["A", "B"])), to: None },
            Transition { name: "noop2".to_string(), from: Some(one("*")), to: None },
            Transition { name: "noop3".to_string(), from: Some(many(&["A", "B"])), to: Some("*".to_string()) },
            Transition { name: "noop4".to_string(), from: Some(one("*")), to: Some("*".to_string()) },
        ],
    );

    assert!(m.is("A"));
    for e in ["step", "noop1", "noop2", "noop3", "noop4"] {
        assert!(m.can(e), "can({})", e);
    }

    fire(&mut m, "noop1");
    assert!(m.is("A"));
    fire(&mut m, "noop2");
    assert!(m.is("A"));
    fire(&mut m, "noop3");
    assert!(m.is("A"));
    fire(&mut m, "noop4");
    assert!(m.is("A"));

    fire(&mut m, "step");
    assert!(m.is("B"));
    assert!(m.cannot("step"));
    for e in ["noop1", "noop2", "noop3", "noop4"] {
        assert!(m.can(e), "can({})", e);
    }

    fire(&mut m, "noop1");
    assert!(m.is("B"));
    fire(&mut m, "noop2");
    assert!(m.is("B"));
    fire(&mut m, "noop3");
    assert!(m.is("B"));
    fire(&mut m, "noop4");
    assert!(m.is("B"));
}

// ---------------------------------------------------------------------------
// transitions (ts/test/transitions.test.ts, synchronous part)
// ---------------------------------------------------------------------------

#[test]
fn basic_transition_from_state_to_state() {
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![
            t("step1", one("A"), Some("B")),
            t("step2", one("B"), Some("C")),
            t("step3", one("C"), Some("D")),
        ],
    );
    assert!(m.is("A"));
    fire(&mut m, "step1");
    assert!(m.is("B"));
    fire(&mut m, "step2");
    assert!(m.is("C"));
    fire(&mut m, "step3");
    assert!(m.is("D"));
}

#[test]
fn multiple_transitions_with_same_name() {
    let mut m = machine(
        InitSpec::Name("hungry".into()),
        vec![
            t("eat", one("hungry"), Some("satisfied")),
            t("eat", one("satisfied"), Some("full")),
            t("eat", one("full"), Some("sick")),
            t("rest", one("*"), Some("hungry")),
        ],
    );

    assert!(m.is("hungry"));
    assert!(m.can("eat"));
    assert!(m.can("rest"));

    fire(&mut m, "eat");
    assert!(m.is("satisfied"));
    assert!(m.can("eat"));

    fire(&mut m, "eat");
    assert!(m.is("full"));
    assert!(m.can("eat"));

    fire(&mut m, "eat");
    assert!(m.is("sick"));
    assert!(m.cannot("eat"));
    assert!(m.can("rest"));

    fire(&mut m, "rest");
    assert!(m.is("hungry"));
    assert!(m.can("eat"));
}

#[test]
fn transitions_with_multiple_from_states() {
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![
            t("start", one("none"), Some("green")),
            t("warn", many(&["green", "red"]), Some("yellow")),
            t("panic", many(&["green", "yellow"]), Some("red")),
            t("clear", many(&["red", "yellow"]), Some("green")),
        ],
    );

    assert!(m.is("none"));
    assert!(m.can("start"));
    assert!(m.cannot("warn"));
    assert!(m.cannot("panic"));
    assert!(m.cannot("clear"));
    assert_eq!(m.transitions(), vec!["start"]);

    fire(&mut m, "start");
    assert!(m.is("green"));
    assert!(m.can("warn"));
    assert!(m.can("panic"));
    assert!(m.cannot("clear"));
    assert_eq!(m.transitions(), vec!["panic", "warn"]);

    fire(&mut m, "warn");
    assert!(m.is("yellow"));
    assert!(m.cannot("warn"));
    assert!(m.can("panic"));
    assert!(m.can("clear"));
    assert_eq!(m.transitions(), vec!["clear", "panic"]);

    fire(&mut m, "panic");
    assert!(m.is("red"));
    assert!(m.can("warn"));
    assert!(m.cannot("panic"));
    assert!(m.can("clear"));
    assert_eq!(m.transitions(), vec!["clear", "warn"]);

    fire(&mut m, "clear");
    assert!(m.is("green"));
    assert!(m.can("warn"));
    assert!(m.can("panic"));
    assert!(m.cannot("clear"));
}

#[test]
fn noop_transition_does_not_trigger_enter_leave_lifecycle() {
    // from == to: only the always-on hooks fire (contract v2 families
    // 1, 2, 5, 10, 11, 12); enter/leave/state families are skipped.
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
    log.borrow_mut().clear(); // construction ran the implicit init lifecycle

    assert!(fire(&mut m, "noop"));
    assert!(m.is("none"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeNoop", "onTransition",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ]
    );
}

// ---------------------------------------------------------------------------
// lifecycle (ts/test/lifecycle.test.ts, synchronous part)
// ---------------------------------------------------------------------------

#[test]
fn lifecycle_events_occur_in_correct_order() {
    let ids = [
        "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
        "onLeaveComplete", "onTransition", "onEnterState", "onEnterComplete",
        "onAfterTransition", "onAfterStep",
    ];
    let (mut m, log) = logging_machine(
        InitSpec::Name("none".into()),
        vec![t("step", one("none"), Some("complete"))],
        &ids,
    );
    log.borrow_mut().clear();

    assert!(fire(&mut m, "step"));
    assert!(m.is("complete"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            "onTransition", "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        ]
    );
}

#[test]
fn lifecycle_events_for_transitions_with_multiple_from_or_to_states() {
    let ids = [
        "onBeforeTransition", "onBeforeEat", "onBeforeRest", "onLeaveState",
        "onLeaveHungry", "onLeaveSatisfied", "onLeaveFull", "onTransition",
        "onEnterState", "onEnterHungry", "onEnterSatisfied", "onEnterFull",
        "onAfterTransition", "onAfterEat", "onAfterRest",
    ];
    let (mut m, log) = logging_machine(
        InitSpec::Name("hungry".into()),
        vec![
            t("eat", one("hungry"), Some("satisfied")),
            t("eat", one("satisfied"), Some("full")),
            t("rest", many(&["satisfied", "full"]), Some("hungry")),
        ],
        &ids,
    );
    log.borrow_mut().clear();

    fire(&mut m, "eat");
    assert!(m.is("satisfied"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeEat", "onLeaveState", "onLeaveHungry",
            "onTransition", "onEnterState", "onEnterSatisfied",
            "onAfterTransition", "onAfterEat",
        ]
    );

    log.borrow_mut().clear();
    fire(&mut m, "eat");
    assert!(m.is("full"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeEat", "onLeaveState", "onLeaveSatisfied",
            "onTransition", "onEnterState", "onEnterFull",
            "onAfterTransition", "onAfterEat",
        ]
    );

    log.borrow_mut().clear();
    fire(&mut m, "rest");
    assert!(m.is("hungry"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeTransition", "onBeforeRest", "onLeaveState", "onLeaveFull",
            "onTransition", "onEnterState", "onEnterHungry",
            "onAfterTransition", "onAfterRest",
        ]
    );
}

/// Halt semantics (contract v2): when a hook returns false the transition
/// stops. Halts before the state-change step leave the state unchanged;
/// halts after it mean the state has already changed (TS parity).
#[test]
fn cancelable_hooks_halt_the_transition() {
    // (veto id, expected final state, hooks that must not have run)
    let cases: Vec<(&str, &str, Vec<&str>)> = vec![
        ("onBeforeTransition", "none", vec!["onBeforeStep", "onLeaveState", "onTransition"]),
        ("onBeforeStep", "none", vec!["onLeaveState", "onTransition"]),
        ("onLeaveState", "none", vec!["onLeaveNone", "onTransition"]),
        ("onLeaveNone", "none", vec!["onTransition"]),
        ("onTransition", "none", vec!["onEnterState", "onEnterComplete"]),
        ("onEnterState", "complete", vec!["onEnterComplete", "onAfterTransition"]),
        ("onEnterComplete", "complete", vec!["onAfterTransition"]),
        ("onAfterTransition", "complete", vec!["onAfterStep"]),
        ("onAfterStep", "complete", vec![]),
    ];
    let ids = [
        "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
        "onTransition", "onEnterState", "onEnterComplete",
        "onAfterTransition", "onAfterStep",
    ];
    for (veto, expected_state, not_run) in cases {
        let mut m = machine(
            InitSpec::Name("none".into()),
            vec![t("step", one("none"), Some("complete"))],
        );
        let log = Rc::new(RefCell::new(Vec::new()));
        for id in ids {
            let id_hook = id.to_string();
            let veto_id = veto.to_string();
            let log = Rc::clone(&log);
            let hook: Hook = Box::new(move |_| {
                log.borrow_mut().push(id_hook.clone());
                if id_hook == veto_id {
                    Some(false)
                } else {
                    None
                }
            });
            m.observe(id, hook);
        }
        log.borrow_mut().clear();

        let result = m.fire("step").expect("step is valid");
        assert!(!result, "veto {} must halt the transition", veto);
        assert_eq!(m.state(), expected_state, "state after veto {}", veto);
        for id in not_run {
            assert!(
                !log.borrow().iter().any(|h| h == id),
                "hook {} ran despite veto {}",
                id,
                veto
            );
        }
        assert!(
            log.borrow().iter().any(|h| h == veto),
            "veto hook {} itself must have run",
            veto
        );
    }
}

#[test]
fn halt_with_multiple_hooks_on_the_same_id_stops_at_the_veto() {
    // Several hooks can share one id; a false return stops the whole queue.
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step", one("none"), Some("complete"))],
    );
    let ran = Rc::new(RefCell::new(Vec::new()));
    for n in 0..3 {
        let tag = format!("hook{}", n);
        let ran = Rc::clone(&ran);
        let hook: Hook = Box::new(move |_| {
            ran.borrow_mut().push(tag.clone());
            if tag == "hook1" {
                Some(false)
            } else {
                None
            }
        });
        m.observe("onTransition", hook);
    }
    ran.borrow_mut().clear();

    assert!(!m.fire("step").expect("step is valid"));
    assert_eq!(*ran.borrow(), vec!["hook0", "hook1"]);
    assert!(m.is("none"));
}

fn custom_init_spec(name: Option<&str>, from: Option<&str>, to: &str) -> Spec {
    Spec {
        init: InitSpec::Transition {
            name: name.map(str::to_string),
            from: from.map(str::to_string),
            to: Some(to.to_string()),
        },
        transitions: vec![],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    }
}

#[test]
fn custom_init_transition_sets_initial_state() {
    // TypeScript parity: init: { name: 'boot', from: 'booting', to: 'complete' }
    let m = Machine::new(&custom_init_spec(Some("boot"), Some("booting"), "complete")).expect("custom init");

    assert!(m.is("complete"));
    assert_eq!(m.all_states(), vec!["booting", "complete"]);
    assert_eq!(m.all_transitions(), vec!["boot"]);
    assert_eq!(m.transitions(), Vec::<String>::new());
}

#[test]
fn custom_init_transition_defaults() {
    // init: { to: 'A' } — defaults: name 'init', from 'none'.
    let m = Machine::new(&custom_init_spec(None, None, "A")).expect("default custom init");

    assert!(m.is("A"));
    assert!(m.all_states().contains(&"none".to_string()));
    assert!(m.all_transitions().contains(&"init".to_string()));
}

#[test]
fn custom_init_transition_lifecycle_hooks() {
    // The custom init fires the full lifecycle at construction, exactly like
    // an ordinary transition named "boot". observe() hooks attach after
    // construction, so the init itself cannot be logged directly; instead we
    // re-fire the equivalent transition and assert the queue. Here the init
    // machine has no further transitions, so we verify the observable result
    // of construction (state + known states/events) and, on a parallel
    // machine where the same event can be fired again, the hook order.
    let m = Machine::new(&custom_init_spec(Some("boot"), Some("booting"), "complete")).expect("custom init");
    assert!(m.is("complete"));

    // parallel machine: same custom init plus an explicit no-op re-fire of
    // a boot-shaped transition to observe the lifecycle queue in action
    let (mut m2, log) = logging_machine(
        InitSpec::Transition {
            name: Some("boot".into()),
            from: Some("booting".into()),
            to: Some("complete".into()),
        },
        vec![t("reboot", one("complete"), Some("complete"))],
        &[
            "onBeforeTransition", "onBeforeReboot", "onLeaveState",
            "onLeaveComplete", "onTransition", "onEnterState",
            "onEnterComplete", "onAfterTransition", "onAfterReboot",
        ],
    );
    log.borrow_mut().clear();
    assert!(fire(&mut m2, "reboot"));
    // reboot is complete -> complete (no-op): only always-on families fire
    assert_eq!(
        *log.borrow(),
        vec!["onBeforeTransition", "onBeforeReboot", "onTransition", "onAfterTransition", "onAfterReboot"]
    );
}

// ---------------------------------------------------------------------------
// introspection (ts/test/introspection.test.ts)
// ---------------------------------------------------------------------------

#[test]
fn is() {
    let mut m = machine(
        InitSpec::Name("green".into()),
        vec![
            t("warn", one("green"), Some("yellow")),
            t("panic", one("yellow"), Some("red")),
            t("calm", one("red"), Some("yellow")),
            t("clear", one("yellow"), Some("green")),
        ],
    );

    assert!(m.is("green"));
    assert!(!m.is("yellow"));

    fire(&mut m, "warn");
    assert!(m.is("yellow"));
    assert!(!m.is("green"));
}

#[test]
fn can_and_cannot() {
    let mut m = machine(
        InitSpec::Name("green".into()),
        vec![
            t("warn", one("green"), Some("yellow")),
            t("panic", one("yellow"), Some("red")),
            t("calm", one("red"), Some("yellow")),
        ],
    );

    assert!(m.can("warn"));
    assert!(!m.can("panic"));
    assert!(!m.can("calm"));
    assert!(!m.cannot("warn"));
    assert!(m.cannot("panic"));
    assert!(m.cannot("calm"));

    fire(&mut m, "warn");
    assert!(!m.can("warn"));
    assert!(m.can("panic"));
    assert!(m.cannot("warn"));
    assert!(!m.cannot("panic"));

    // unknown events never crash
    assert!(!m.can("jibber"));
    assert!(m.cannot("jabber"));
}

#[test]
fn all_states_and_all_transitions() {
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

    assert_eq!(m.all_states(), vec!["done", "green", "red", "yellow"]);
    assert_eq!(m.all_transitions(), vec!["calm", "clear", "finish", "panic", "warn"]);
}

#[test]
fn transitions_are_sorted_and_state_scoped() {
    let mut m = machine(
        InitSpec::Name("green".into()),
        vec![
            t("warn", one("green"), Some("yellow")),
            t("panic", one("yellow"), Some("red")),
            t("calm", one("red"), Some("yellow")),
            t("clear", one("yellow"), Some("green")),
            t("finish", one("green"), Some("done")),
        ],
    );

    assert_eq!(m.transitions(), vec!["finish", "warn"]);
    fire(&mut m, "warn");
    assert_eq!(m.transitions(), vec!["clear", "panic"]);
    fire(&mut m, "panic");
    assert_eq!(m.transitions(), vec!["calm"]);
    fire(&mut m, "calm");
    assert_eq!(m.transitions(), vec!["clear", "panic"]);
    fire(&mut m, "clear");
    assert_eq!(m.transitions(), vec!["finish", "warn"]);
    fire(&mut m, "finish");
    assert!(m.is("done"));
    assert_eq!(m.transitions(), Vec::<String>::new());
}

// ---------------------------------------------------------------------------
// errors (ts/test/errors.test.ts, except apply)
// ---------------------------------------------------------------------------

#[test]
fn invalid_transition_raises_and_state_unchanged() {
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step1", one("none"), Some("A")), t("step2", one("A"), Some("B"))],
    );

    assert!(m.can("step1"));
    assert!(!m.can("step2"));

    let e = m.fire("step2").expect_err("step2 is invalid from none");
    assert_eq!(e.event, "step2");
    assert_eq!(e.from, "none");
    assert!(m.is("none"), "state must not change on an invalid fire");

    // unknown events are also invalid
    let e = m.fire("nonexistent").expect_err("unknown event");
    assert_eq!(e.event, "nonexistent");
    assert!(m.is("none"));
}

#[test]
fn hook_panic_propagates_and_leaves_state_untouched() {
    // Exceptions in lifecycle hooks are NOT swallowed (TS issue #17): in
    // Rust a panicking hook unwinds through fire(). The unwind aborts the
    // transition before any state change (the panicking hook sits before the
    // state-change step), so the machine stays in its previous state.
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![t("step", one("none"), Some("complete"))],
    );
    let hook: Hook = Box::new(|_| panic!("oops"));
    m.observe("onTransition", hook);

    let result = panic::catch_unwind(panic::AssertUnwindSafe(|| m.fire("step")));
    assert!(result.is_err(), "the panic must propagate out of fire()");
    let payload = result.unwrap_err();
    let msg = payload
        .downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_default();
    assert_eq!(msg, "oops");
    assert!(m.is("none"), "state must be unchanged after the hook panic");
}

// ---------------------------------------------------------------------------
// data (contract v2: spec.data mixed into the machine)
// ---------------------------------------------------------------------------

#[test]
fn data_is_present_and_readable() {
    let spec = Spec {
        init: InitSpec::Name("A".into()),
        transitions: vec![t("step1", one("A"), Some("B"))],
        callbacks: BTreeMap::new(),
        data: [("author".to_string(), json!("fsm")), ("version".to_string(), json!(2))]
            .into_iter()
            .collect(),
    };
    let mut m = Machine::new(&spec).unwrap();
    let data = m.data();
    assert_eq!(data.get("author"), Some(&json!("fsm")));
    assert_eq!(data.get("version"), Some(&json!(2)));

    // data survives transitions
    fire(&mut m, "step1");
    assert!(m.is("B"));
    assert_eq!(m.data().get("author"), Some(&json!("fsm")));
}

// ---------------------------------------------------------------------------
// construction (ts/test/construction.test.ts, non-factory part)
// ---------------------------------------------------------------------------

#[test]
fn construction_initial_state_and_introspection() {
    let m = machine(
        InitSpec::Name("A".into()),
        vec![t("step1", one("A"), Some("B")), t("step2", one("B"), Some("C"))],
    );
    assert!(m.is("A"));
    assert_eq!(m.all_states(), vec!["A", "B", "C"]);
    assert_eq!(m.all_transitions(), vec!["step1", "step2"]);
    assert_eq!(m.transitions(), vec!["step1"]);
}

#[test]
fn construction_with_custom_init_transition_object() {
    // init: { name: 'boot', from: 'booting', to: 'A' } — TypeScript parity.
    let spec = Spec {
        init: InitSpec::Transition {
            name: Some("boot".into()),
            from: Some("booting".into()),
            to: Some("A".into()),
        },
        transitions: vec![t("step1", one("A"), Some("B")), t("step2", one("B"), Some("C"))],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    let m = Machine::new(&spec).unwrap();
    assert!(m.is("A"));
    assert_eq!(m.all_states(), vec!["A", "B", "C", "booting"]);
    assert_eq!(m.all_transitions(), vec!["boot", "step1", "step2"]);
    assert_eq!(m.transitions(), vec!["step1"]);
}

// ---------------------------------------------------------------------------
// camelization (ts/test: dashes/underscores in event names)
// ---------------------------------------------------------------------------

#[test]
fn camelized_hook_ids_for_dashed_and_underscored_names() {
    // The Rust API fires string event names as-is; hook ids are camelized
    // like the TypeScript core (camelize.prepended).
    let (mut m, log) = logging_machine(
        InitSpec::Name("has-dash".into()),
        vec![
            t("do-with-dash", one("has-dash"), Some("has_underscore")),
            t("do_with_underscore", one("has_underscore"), Some("alreadyCamelized")),
        ],
        &[
            "onBeforeDoWithDash", "onLeaveHasDash", "onEnterHasUnderscore",
            "onAfterDoWithDash", "onDoWithDash",
            "onBeforeDoWithUnderscore", "onLeaveHasUnderscore",
            "onEnterAlreadyCamelized", "onAfterDoWithUnderscore", "onDoWithUnderscore",
        ],
    );
    log.borrow_mut().clear();

    fire(&mut m, "do-with-dash");
    assert!(m.is("has_underscore"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeDoWithDash", "onLeaveHasDash",
            "onEnterHasUnderscore", "onAfterDoWithDash", "onDoWithDash",
        ]
    );

    log.borrow_mut().clear();
    fire(&mut m, "do_with_underscore");
    assert!(m.is("alreadyCamelized"));
    assert_eq!(
        *log.borrow(),
        vec![
            "onBeforeDoWithUnderscore", "onLeaveHasUnderscore",
            "onEnterAlreadyCamelized", "onAfterDoWithUnderscore", "onDoWithUnderscore",
        ]
    );
}

// ---------------------------------------------------------------------------
// issues (ts/test/issues.test.ts)
// ---------------------------------------------------------------------------

#[test]
fn issue_12_fire_return_values() {
    // A successful synchronous fire returns true...
    let mut m = machine(
        InitSpec::Name("A".into()),
        vec![t("go", one("A"), Some("X")), t("cancelled", one("A"), Some("Y"))],
    );
    assert!(fire(&mut m, "go"));
    assert!(m.is("X"));

    // ...while a transition halted by a hook returns false.
    let mut m2 = machine(
        InitSpec::Name("A".into()),
        vec![t("cancelled", one("A"), Some("Y"))],
    );
    let veto: Hook = Box::new(|_| Some(false));
    m2.observe("onBeforeCancelled", veto);
    assert!(!fire(&mut m2, "cancelled"));
    assert!(m2.is("A"));
}

#[test]
fn issue_19_machines_are_independent() {
    // TS issue #19: two instances built from one template keep separate
    // state and per-instance hooks. The Rust equivalent: two machines built
    // from the same spec, with a state-mutating hook on one of them.
    let build = || {
        machine(
            InitSpec::Name("none".into()),
            vec![t("step", one("none"), Some("complete"))],
        )
    };
    let mut a = build();
    let mut b = build();
    let flagged = Rc::new(RefCell::new(false));
    let flag = Rc::clone(&flagged);
    let hook: Hook = Box::new(move |_| {
        *flag.borrow_mut() = true;
        None
    });
    a.observe("onComplete", hook);

    assert!(a.is("none") && b.is("none"));
    assert!(!*flagged.borrow());

    fire(&mut a, "step");
    assert!(a.is("complete"));
    assert!(b.is("none"));
    assert!(*flagged.borrow(), "the hook belongs to machine a only");

    fire(&mut b, "step");
    assert!(b.is("complete"));
}

#[test]
fn issue_64_double_wildcard_does_not_change_state() {
    // from '*', no to: a no-op from every state, repeatedly.
    let mut m = machine(
        InitSpec::Name("none".into()),
        vec![Transition {
            name: "step".to_string(),
            from: Some(one("*")),
            to: None,
        }],
    );

    assert!(m.is("none"));
    assert!(fire(&mut m, "step"));
    assert!(m.is("none"));
    assert!(fire(&mut m, "step"));
    assert!(m.is("none"));

    // and even from a different state
    let mut m2 = machine(
        InitSpec::Name("A".into()),
        vec![
            t("step2", one("A"), Some("B")),
            Transition { name: "step".to_string(), from: Some(one("*")), to: None },
        ],
    );
    fire(&mut m2, "step2");
    assert!(m2.is("B"));
    fire(&mut m2, "step");
    assert!(m2.is("B"));
}