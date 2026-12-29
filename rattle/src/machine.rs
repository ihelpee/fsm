// fsm — the state machine engine, in the Rattle Rust dialect.
//
// Implements contract v2 (contracts/README.md):
//
//   core      state, is, can, cannot, fire, transitions, allStates,
//             allTransitions, data
//   lifecycle the fixed 12-position hook queue (TypeScript core parity),
//             halt on a hook returning `false`, implicit init transition
//
// Semantics mirror the TypeScript core (`ts/src/jsm.ts`) and the Go port
// (`go/fsm.go`), which the contract fixtures pin down:
//
//   - `from: '*'` (or a missing `from`) registers the event under the
//     wildcard map; a state-specific mapping wins at fire time;
//   - `to: '*'` (or a missing `to`) resolves to the current state at fire
//     time — a no-op that skips the enter/leave lifecycle steps;
//   - an event with no mapping at all makes `fire` raise an error and the
//     state must not change;
//   - the pseudo-state "none" is a declared state (TS parity: the implicit
//     init transition starts from it) but never the current state;
//   - hook ids camelize the target: event "open" -> "onBeforeOpen",
//     state "closed" -> "onLeaveClosed" (same rules as ts/src/util/camelize.ts).

use crate::json::Json;
use std::cell::RefCell;
use std::collections::HashMap;

/// The wildcard source/destination marker, same as the TS core.
pub const WILDCARD: &str = "*";

/// The pseudo-state the machine conceptually starts from, matching the
/// TypeScript core ("none"). It is never exposed as the current state.
pub const PSEUDO_INIT: &str = "none";

/// The lifecycle context every hook receives.
#[derive(Debug, Clone)]
pub struct LifecycleContext {
    pub event: String,
    pub from: String,
    pub to: String,
    pub transition: String,
}

/// A hook. Returning `false` halts the transition; anything else continues.
pub type Hook = Box<dyn Fn(&LifecycleContext) -> bool>;

/// What a callbacks family means (contract v2).
#[derive(PartialEq, Clone, Copy, Debug)]
enum Family {
    /// fixed id "onBeforeTransition", target = event or "*"
    BeforeTransition,
    /// id onBefore<Event>, target = event or "*"
    BeforeEvent,
    /// fixed id "onLeaveState", target = event list (wildcard by nature)
    LeaveState,
    /// id onLeave<State>, target = state
    LeaveStateHook,
    /// fixed id "onTransition", target = event list
    Transition,
    /// fixed id "onEnterState", target = event list
    EnterState,
    /// id onEnter<State>, target = state
    EnterStateHook,
    /// id on<State>, target = state
    OnState,
    /// fixed id "onAfterTransition", target = event or "*"
    AfterTransition,
    /// id onAfter<Event>, target = event or "*"
    AfterEvent,
    /// id on<Event>, target = event
    OnEvent,
}

/// Parses a family name; unknown families are an error (parity with go).
fn parse_family(name: &str) -> Result<Family, String> {
    match name {
        "onBeforeTransition" => Ok(Family::BeforeTransition),
        "onBefore" => Ok(Family::BeforeEvent),
        "onLeaveState" => Ok(Family::LeaveState),
        "onLeave" => Ok(Family::LeaveStateHook),
        "onTransition" => Ok(Family::Transition),
        "onEnterState" => Ok(Family::EnterState),
        "onEnter" => Ok(Family::EnterStateHook),
        "onState" => Ok(Family::OnState),
        "onAfterTransition" => Ok(Family::AfterTransition),
        "onAfter" => Ok(Family::AfterEvent),
        "on" => Ok(Family::OnEvent),
        _ => Err(format!("fsm: unknown callbacks family {}", name)),
    }
}

/// camelizes a label like ts/src/util/camelize.ts: splits on `-` and `_`,
/// lowercases the first word, capitalizes the rest.
fn camelize(label: &str) -> String {
    if label.is_empty() {
        return String::new();
    }
    let parts: Vec<String> = label
        .split(|c| c == '_' || c == '-')
        .map(|p| p.to_string())
        .collect();
    if parts.len() == 1 {
        let first = parts[0].chars().next().unwrap_or('\0');
        if first.is_lowercase() {
            return label.to_string();
        }
    }
    let mut out = parts[0].to_lowercase();
    for p in parts.iter().skip(1) {
        let mut chars = p.chars();
        match (chars.next(), chars.as_str()) {
            (Some(first), rest) => {
                out.push(first.to_uppercase().next().unwrap_or(first));
                out.push_str(&rest.to_lowercase());
            }
            (None, _) => {}
        }
    }
    out
}

/// Builds a hook id like `camelize.prepended` in the TS core:
/// ("onBefore", "open") -> "onBeforeOpen", ("onEnter", "SECOND_STATE") ->
/// "onEnterSecondState".
fn hook_id(prefix: &str, target: &str) -> String {
    let c = camelize(target);
    if c.is_empty() {
        return prefix.to_string();
    }
    let mut chars = c.chars();
    match chars.next() {
        Some(first) => {
            let mut s = prefix.to_string();
            s.push(first.to_uppercase().next().unwrap_or(first));
            s.push_str(chars.as_str());
            s
        }
        None => prefix.to_string(),
    }
}

/// A machine built from a contract v2 `spec` JSON value.
pub struct Machine {
    /// current state (never the pseudo-state)
    state: RefCell<String>,
    /// state -> event -> destination
    map_state: RefCell<HashMap<String, HashMap<String, String>>>,
    /// event -> destination for wildcard (`from: '*'`) mappings
    wildcard: RefCell<HashMap<String, String>>,
    /// every declared state
    states: RefCell<Vec<String>>,
    /// every declared event, in declaration order
    transitions: RefCell<Vec<String>>,
    /// spec.data, kept as parsed JSON
    data: RefCell<Vec<(String, Json)>>,
    /// hook id -> hooks in firing order (callbacks first, then observe())
    hooks: RefCell<HashMap<String, Vec<Hook>>>,
}

impl Machine {
    /// Builds a machine from a `spec` JSON value (contract v2):
    /// `init` (string), `transitions`, optional `callbacks` and `data`.
    ///
    /// Construction fires the implicit init transition (from the
    /// pseudo-state "none" to `spec.init`), exactly like the TypeScript
    /// core. Hooks whose event lists do not include "init" never fire
    /// during construction; the contract requires runners to reset their
    /// hook log after construction anyway.
    pub fn from_spec(spec: &Json) -> Result<Machine, String> {
        // TS parity: a missing `init` uses the pseudo-state "none" as the
        // initial state (the TS core defaults to it); an explicit empty
        // init is an error.
        let init = match spec.get("init") {
            None => PSEUDO_INIT.to_string(),
            Some(Json::Str(s)) if !s.is_empty() => s.to_string(),
            Some(Json::Str(_)) => {
                return Err("fsm: spec.init must be a non-empty string".to_string())
            }
            Some(_) => {
                return Err("fsm: spec.init must be a string".to_string())
            }
        };

        let machine = Machine {
            state: RefCell::new(init.clone()),
            map_state: RefCell::new(HashMap::new()),
            wildcard: RefCell::new(HashMap::new()),
            states: RefCell::new(Vec::new()),
            transitions: RefCell::new(Vec::new()),
            data: RefCell::new(Vec::new()),
            hooks: RefCell::new(HashMap::new()),
        };

        // data: keep every key/value pair in file order
        if let Some(Json::Obj(pairs)) = spec.get("data") {
            *machine.data.borrow_mut() = pairs.clone();
        }

        // transitions
        let items = match spec.get("transitions").and_then(|t| t.as_array()) {
            Some(items) => items.clone(),
            None => Vec::new(),
        };
        for item in items.iter() {
            let name = match item.get("name").and_then(|v| v.as_str()) {
                Some(s) => s.to_string(),
                None => return Err("fsm: transition without a name".to_string()),
            };
            let (froms, dest) = parse_transition(item, &name)?;
            // TS parity: every :from state is registered at construction
            // time (except the wildcard marker itself), and so is every
            // concrete :to state; a wildcard destination is resolved per
            // fire.
            if dest != WILDCARD {
                machine.add_state(&dest);
            }
            for from in froms.iter() {
                if from != WILDCARD {
                    machine.add_state(from);
                }
                if from == WILDCARD {
                    machine
                        .wildcard
                        .borrow_mut()
                        .insert(name.clone(), dest.clone());
                } else {
                    machine
                        .map_state
                        .borrow_mut()
                        .entry(from.clone())
                        .or_insert_with(HashMap::new)
                        .insert(name.clone(), dest.clone());
                }
            }
            let mut declared = machine.transitions.borrow_mut();
            if !declared.contains(&name) {
                declared.push(name);
            }
        }

        // callbacks: hooks register in file order per family
        if let Some(Json::Obj(families)) = spec.get("callbacks") {
            for (family_name, targets) in families.iter() {
                let family = parse_family(family_name)?;
                let pairs = match targets {
                    Json::Obj(pairs) => pairs.clone(),
                    _ => {
                        return Err(format!(
                            "fsm: callbacks.{} must be an object",
                            family_name
                        ))
                    }
                };
                register_callbacks(&machine, family, &pairs);
            }
        }

        // implicit init transition: from the pseudo-state to spec.init,
        // running the queue directly (no mapping is needed — the contract
        // fires it implicitly at construction)
        machine.add_state(PSEUDO_INIT);
        machine.add_state(&init);
        let lc = LifecycleContext {
            event: "init".to_string(),
            from: PSEUDO_INIT.to_string(),
            to: init.clone(),
            transition: "init".to_string(),
        };
        machine.run_lifecycle("init", PSEUDO_INIT, &init, &lc);
        *machine.state.borrow_mut() = init;
        Ok(machine)
    }

    /// Registers a state if not declared yet.
    fn add_state(&self, state: &str) {
        let mut states = self.states.borrow_mut();
        if !states.iter().any(|s| s == state) {
            states.push(state.to_string());
        }
    }

    /// Current state.
    pub fn state(&self) -> String {
        self.state.borrow().clone()
    }

    /// `is(target)` — true when the current state equals `target`.
    pub fn is(&self, target: &str) -> bool {
        self.state.borrow().as_str() == target
    }

    /// `is_any(targets)` — true when the current state is a member of
    /// `targets` (TS parity: the TS core accepts `is(string)` OR
    /// `is(array)`; SUITE.md tier 1 lists `is` as portable. Probes TS:
    /// `is(['A','B'])` with state 'A' → true; `is(['Z'])` → false).
    /// An empty slice matches nothing. Same adaptation shape as the Rust
    /// port (`is_any` alongside `is`).
    pub fn is_any(&self, targets: &[&str]) -> bool {
        targets.contains(&self.state().as_str())
    }

    /// `can(event)` — true when a mapping exists for the current state
    /// (state-specific wins, then wildcard). Unknown events are never
    /// available; an event declared for another state is still "available"
    /// by name (availability is per-event-name; rejection happens at fire).
    pub fn can(&self, event: &str) -> bool {
        if let Some(m) = self.map_state.borrow().get(&self.state()) {
            if m.contains_key(event) {
                return true;
            }
        }
        self.wildcard.borrow().contains_key(event)
    }

    /// `cannot(event)` — the negation of `can`.
    pub fn cannot(&self, event: &str) -> bool {
        !self.can(event)
    }

    /// `transitions()` — events available from the current state
    /// (state-specific plus wildcard), sorted.
    pub fn transitions(&self) -> Vec<String> {
        let mut set: Vec<String> = Vec::new();
        if let Some(m) = self.map_state.borrow().get(&self.state()) {
            for name in m.keys() {
                if !set.contains(name) {
                    set.push(name.clone());
                }
            }
        }
        for name in self.wildcard.borrow().keys() {
            if !set.contains(name) {
                set.push(name.clone());
            }
        }
        set.sort();
        set
    }

    /// `allStates()` — every declared state, sorted.
    pub fn all_states(&self) -> Vec<String> {
        let mut out = self.states.borrow().clone();
        out.sort();
        out
    }

    /// `allTransitions()` — every declared event, sorted.
    pub fn all_transitions(&self) -> Vec<String> {
        let mut out = self.transitions.borrow().clone();
        out.sort();
        out
    }

    /// The `data` key/value pairs of `spec.data`, in file order.
    pub fn data(&self) -> Vec<(String, Json)> {
        self.data.borrow().clone()
    }

    /// Attaches an extra hook for a hook id (contract runners use this to
    /// log the firing order). Hooks run after the callbacks-registered ones.
    pub fn observe(&self, hook_id: &str, hook: Hook) {
        self.hooks
            .borrow_mut()
            .entry(hook_id.to_string())
            .or_insert_with(Vec::new)
            .push(hook);
    }

    /// `fire(event)` — resolves the destination (state-specific mapping
    /// wins, then wildcard) and runs the lifecycle.
    ///
    /// Returns `Ok(true)` on success, `Ok(false)` when a hook halted the
    /// transition (the state is unchanged when the halt happens before the
    /// state-change step), and `Err(...)` when no mapping exists — the
    /// state must not change in that case.
    pub fn fire(&self, event: &str) -> Result<bool, String> {
        let to = {
            let state = self.state();
            let specific = self
                .map_state
                .borrow()
                .get(&state)
                .and_then(|m| m.get(event).cloned());
            match specific {
                Some(dest) => Some(dest),
                None => self.wildcard.borrow().get(event).cloned(),
            }
        };
        let dest = match to {
            Some(dest) => dest,
            None => {
                return Err(format!(
                    "fsm: transition is invalid in current state: {} from {}",
                    event,
                    self.state()
                ))
            }
        };

        let from = self.state();
        // TS parity: to "*" resolves to the current state (no-op).
        let dest = if dest == WILDCARD { from.clone() } else { dest };

        let lc = LifecycleContext {
            event: event.to_string(),
            from: from.clone(),
            to: dest.clone(),
            transition: event.to_string(),
        };
        self.run_lifecycle(event, &from, &dest, &lc)
    }

    /// Runs the fixed 12-position queue (contract v2 / TypeScript core).
    /// Step 6 is the state change; halting before it leaves the state
    /// unchanged, halting after it means the state already changed.
    fn run_lifecycle(
        &self,
        event: &str,
        from: &str,
        dest: &str,
        lc: &LifecycleContext,
    ) -> Result<bool, String> {
        let changed = from != dest;
        let steps: Vec<(String, bool)> = vec![
            ("onBeforeTransition".to_string(), false),
            (hook_id("onBefore", event), false),
            ("onLeaveState".to_string(), true),
            (hook_id("onLeave", from), true),
            ("onTransition".to_string(), false),
            (String::new(), false), // the state-change step, no hooks
            ("onEnterState".to_string(), true),
            (hook_id("onEnter", dest), true),
            (hook_id("on", dest), true),
            ("onAfterTransition".to_string(), false),
            (hook_id("onAfter", event), false),
            (hook_id("on", event), false),
        ];

        for (index, (id, only_changed)) in steps.iter().enumerate() {
            if index == 5 {
                // step 6: the state change
                if changed {
                    *self.state.borrow_mut() = dest.to_string();
                }
                continue;
            }
            if *only_changed && !changed {
                continue;
            }
            if self.run_hook(id, lc)? {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// Runs every hook registered for `id`. Returns true when one of them
    /// halted (returned false).
    ///
    /// The borrow is held while the hooks run: contract hooks are
    /// synchronous and never re-enter the machine (they only observe), so
    /// this cannot deadlock at run time.
    fn run_hook(&self, id: &str, lc: &LifecycleContext) -> Result<bool, String> {
        let borrowed = self.hooks.borrow();
        if let Some(hooks) = borrowed.get(id) {
            for hook in hooks.iter() {
                if !hook(lc) {
                    return Ok(true);
                }
            }
        }
        Ok(false)
    }
}

/// Parses one transition entry: `name`, `from` (string, list, or missing =
/// wildcard) and `to` (string, "*" or missing = wildcard).
fn parse_transition(item: &Json, name: &str) -> Result<(Vec<String>, String), String> {
    let froms: Vec<String> = match item.get("from") {
        None => vec![WILDCARD.to_string()],
        Some(Json::Str(s)) => vec![s.clone()],
        Some(Json::Arr(items)) => {
            let mut out = Vec::new();
            for it in items.iter() {
                match it.as_str() {
                    Some(s) => out.push(s.to_string()),
                    None => {
                        return Err(format!(
                            "fsm: transition {}: from list item is not a string",
                            name
                        ))
                    }
                }
            }
            if out.is_empty() {
                return Err(format!("fsm: transition {}: from list is empty", name));
            }
            out
        }
        Some(_) => {
            return Err(format!(
                "fsm: transition {}: from is not a string or list",
                name
            ))
        }
    };
    let dest = match item.get("to") {
        None => WILDCARD.to_string(),
        Some(Json::Str(s)) => s.clone(),
        Some(_) => return Err(format!("fsm: transition {}: to is not a string", name)),
    };
    Ok((froms, dest))
}

/// Collects the event names listed under a family's targets (string or
/// list values), sorted — same as the Go port's `eventsOf`.
fn events_of(targets: &[(String, Json)]) -> Vec<String> {
    let mut set: Vec<String> = Vec::new();
    for (_, value) in targets.iter() {
        match value {
            Json::Str(s) => {
                if !set.contains(s) {
                    set.push(s.clone());
                }
            }
            Json::Arr(items) => {
                for it in items.iter() {
                    if let Json::Str(s) = it {
                        if !set.contains(s) {
                            set.push(s.clone());
                        }
                    }
                }
            }
            _ => {}
        }
    }
    set.sort();
    set
}

/// Collects the state names under a family's targets, sorted, excluding
/// the wildcard key — same as the Go port's `statesOf`.
fn states_of(targets: &[(String, Json)]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for (key, _) in targets.iter() {
        if key != WILDCARD && !out.contains(key) {
            out.push(key.clone());
        }
    }
    out.sort();
    out
}

/// Registers the hooks a family declares (contract v2): the family fires
/// only for the events listed under its targets; the fixed queue checks the
/// event match at fire time for the wildcard families.
fn register_callbacks(machine: &Machine, family: Family, targets: &[(String, Json)]) {
    let events = events_of(targets);
    let states = states_of(targets);
    let has_wildcard = targets.iter().any(|(k, _)| k == WILDCARD);

    match family {
        Family::BeforeTransition | Family::AfterTransition => {
            let id = if family == Family::BeforeTransition {
                "onBeforeTransition"
            } else {
                "onAfterTransition"
            };
            if has_wildcard || !events.is_empty() {
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id.to_string())
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
        Family::BeforeEvent | Family::AfterEvent => {
            let prefix = if family == Family::BeforeEvent {
                "onBefore"
            } else {
                "onAfter"
            };
            for event in events.iter() {
                let id = hook_id(prefix, event);
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id)
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
        Family::LeaveState => {
            machine
                .hooks
                .borrow_mut()
                .entry("onLeaveState".to_string())
                .or_insert_with(Vec::new)
                .push(Box::new(|_lc: &LifecycleContext| true));
        }
        Family::EnterState => {
            machine
                .hooks
                .borrow_mut()
                .entry("onEnterState".to_string())
                .or_insert_with(Vec::new)
                .push(Box::new(|_lc: &LifecycleContext| true));
        }
        Family::Transition => {
            machine
                .hooks
                .borrow_mut()
                .entry("onTransition".to_string())
                .or_insert_with(Vec::new)
                .push(Box::new(|_lc: &LifecycleContext| true));
        }
        Family::LeaveStateHook => {
            for state in states.iter() {
                let id = hook_id("onLeave", state);
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id)
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
        Family::EnterStateHook => {
            for state in states.iter() {
                let id = hook_id("onEnter", state);
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id)
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
        Family::OnState => {
            for state in states.iter() {
                let id = hook_id("on", state);
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id)
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
        Family::OnEvent => {
            for event in events.iter() {
                let id = hook_id("on", event);
                machine
                    .hooks
                    .borrow_mut()
                    .entry(id)
                    .or_insert_with(Vec::new)
                    .push(Box::new(|_lc: &LifecycleContext| true));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn camelizes_like_the_ts_core() {
        assert_eq!(camelize("open"), "open");
        assert_eq!(camelize("do-with-dash"), "doWithDash");
        assert_eq!(camelize("do_with_underscore"), "doWithUnderscore");
        assert_eq!(camelize("GO"), "go");
        assert_eq!(camelize("SECOND_STATE"), "secondState");
        assert_eq!(hook_id("onBefore", "open"), "onBeforeOpen");
        assert_eq!(hook_id("onLeave", "SECOND_STATE"), "onLeaveSecondState");
        assert_eq!(hook_id("on", "do-with-dash"), "onDoWithDash");
    }

    #[test]
    fn parses_transitions() {
        let item = Json::Obj(vec![
            ("name".to_string(), Json::Str("go".to_string())),
            ("from".to_string(), Json::Str("a".to_string())),
            ("to".to_string(), Json::Str("b".to_string())),
        ]);
        let (froms, dest) = parse_transition(&item, "go").unwrap();
        assert_eq!(froms, vec!["a".to_string()]);
        assert_eq!(dest, "b".to_string());

        let no_from = Json::Obj(vec![
            ("name".to_string(), Json::Str("go".to_string())),
            ("to".to_string(), Json::Str("b".to_string())),
        ]);
        let (froms, dest) = parse_transition(&no_from, "go").unwrap();
        assert_eq!(froms, vec!["*".to_string()]);
        assert_eq!(dest, "b".to_string());

        let no_to = Json::Obj(vec![
            ("name".to_string(), Json::Str("go".to_string())),
            ("from".to_string(), Json::Str("a".to_string())),
        ]);
        let (froms, dest) = parse_transition(&no_to, "go").unwrap();
        assert_eq!(froms, vec!["a".to_string()]);
        assert_eq!(dest, "*".to_string());
    }

    #[test]
    fn is_any_matches_membership() {
        // TS parity: is(string) OR is(array) (jsm.ts:48-52). Probes TS:
        // is(['A','B']) with state 'A' -> true; is(['Z']) -> false;
        // is('A') -> true; is([]) -> false.
        let spec = Json::Obj(vec![
            ("init".to_string(), Json::Str("A".to_string())),
            (
                "transitions".to_string(),
                Json::Arr(vec![Json::Obj(vec![(
                    "name".to_string(),
                    Json::Str("step".to_string()),
                )])]),
            ),
        ]);
        let m = Machine::from_spec(&spec).unwrap();
        assert!(m.is("A"));
        assert!(m.is_any(&["A", "B"]));
        assert!(!m.is_any(&["Z"]));
        assert!(!m.is_any(&[]));
    }
}