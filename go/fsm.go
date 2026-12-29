// Package fsm is the Go implementation of the fsm state machine.
//
// It reads the language-neutral specification (spec/) and passes the
// contract tests (contracts/). Contract v2 is documented in contracts/README.md.
package fsm

import (
	"errors"
	"fmt"
	"sort"
	"strings"
	"unicode"
)

// Transition is one entry of the machine specification.
type Transition struct {
	Name string      `json:"name"`
	From interface{} `json:"from"` // string or []string
	To   string      `json:"to"`
}

// Spec is the machine specification.
//
// Init is either the initial state name ("init": "closed") or a custom init
// transition object ("init": {"name": "boot", "from": "booting", "to": "closed"}).
// The custom form runs a real transition named by Name (from From — or the
// pseudo-state "none" when empty — to To) during construction, so the
// enter/leave lifecycle hooks of that transition fire, exactly like the
// TypeScript core.
type Spec struct {
	Init        interface{}                       `json:"init"` // string or InitConfig
	Transitions []Transition                      `json:"transitions"`
	Callbacks   map[string]map[string]interface{} `json:"callbacks"`
	Data        map[string]interface{}            `json:"data"`
}

// InitConfig is the object form of Spec.Init: a custom init transition.
type InitConfig struct {
	Name string `json:"name"`
	From string `json:"from"`
	To   string `json:"to"`
}

// Lifecycle is the context handed to every hook.
type Lifecycle struct {
	Event      string
	From       string
	To         string
	Transition string
}

// Hook is a lifecycle callback. Returning false halts the transition.
type Hook func(lc Lifecycle) interface{}

// ErrInvalid is raised when firing an event unavailable in the current state.
var ErrInvalid = errors.New("transition is invalid in current state")

// Machine is a finite state machine.
type Machine struct {
	state  string
	data   map[string]interface{}
	hooks  map[string][]Hook // hook id -> hooks, in registration order
	states map[string]bool
	// map[state][event] = destination
	mapState map[string]map[string]string
	// wildcard event -> destination
	wildcard map[string]string
}

const wild = "*"

// pseudoInit is the state the machine conceptually starts from, matching the
// TypeScript core ("none"). It is never exposed as the current state.
const pseudoInit = "none"

// New builds a Machine from a specification.
//
// Parity with the TypeScript core:
//   - Spec.Init may be a state name or an InitConfig (custom init transition);
//     when omitted or empty, the implicit init transition runs from the
//     pseudo-state "none" (which becomes a known state) to the init state;
//   - a transition with no "from" applies from every state (wildcard);
//   - a transition with to "*" is a no-op: the destination resolves to the
//     current state at fire time. (The TS core also treats a missing "to" as
//     a no-op; the Go contract runner requires an explicit error for an empty
//     "to", so the no-op form here is to: "*".)
func New(spec Spec) (*Machine, error) {
	return NewWithHooks(spec, nil)
}

// NewWithHooks is like New but registers extra hooks before the init
// transition runs, so hooks registered for "init" (or any event) are
// observable during construction. hooks maps hook ids to hooks in the order
// they should fire; see Observe.
func NewWithHooks(spec Spec, hooks map[string][]Hook) (*Machine, error) {
	m := &Machine{
		data:     map[string]interface{}{},
		hooks:    map[string][]Hook{},
		states:   map[string]bool{},
		mapState: map[string]map[string]string{},
		wildcard: map[string]string{},
	}
	for k, v := range spec.Data {
		m.data[k] = v
	}

	initName, initFrom, initState, customInit, err := parseInit(spec.Init)
	if err != nil {
		return nil, err
	}

	for _, t := range spec.Transitions {
		froms, err := fromList(t.From)
		if err != nil {
			return nil, fmt.Errorf("fsm: transition %q: %w", t.Name, err)
		}
		if t.To == "" {
			return nil, fmt.Errorf("fsm: transition %q: to state is required", t.Name)
		}
		// TS parity: to "*" resolves to the current state at fire time (no-op).
		// Note: the TS core also treats a missing "to" as a no-op; the Go
		// contract runner requires an explicit error for an empty "to", so the
		// no-op form here is to: "*".
		to := t.To
		// TS parity: every :from state is registered at construction time,
		// and so is every concrete :to state (the wildcard destination is
		// resolved per fire, see Fire).
		if to != wild {
			m.addState(to)
		}
		for _, from := range froms {
			if from != wild {
				// TS parity: the wildcard pseudo-state itself is never
				// exposed by AllStates.
				m.addState(from)
			}
			if from == wild {
				m.wildcard[t.Name] = to
			} else {
				if m.mapState[from] == nil {
					m.mapState[from] = map[string]string{}
				}
				m.mapState[from][t.Name] = to
			}
		}
	}
	if err := m.registerCallbacks(spec.Callbacks); err != nil {
		return nil, err
	}
	for id, hs := range hooks {
		m.hooks[id] = append(m.hooks[id], hs...)
	}

	if customInit {
		// custom init transition: a real transition named initName, registered
		// from initFrom (pseudo-state "none" when empty) to initState.
		// Parity with the TS core: the from/to states are registered in the
		// map (so AllStates lists them) but the init event itself is not
		// reachable afterwards — Transitions() of the init state is empty
		// unless other transitions declare it.
		from := initFrom
		if from == "" {
			from = pseudoInit
		}
		if from != wild {
			m.addState(from)
		}
		m.addState(initState)
		if from == wild {
			m.wildcard[initName] = initState
		} else {
			if m.mapState[from] == nil {
				m.mapState[from] = map[string]string{}
			}
			m.mapState[from][initName] = initState
		}
		m.state = initState
		m.runLifecycle(initName, from, initState)
		return m, nil
	}

	// implicit init transition: from the pseudo-state "none" to the init
	// state. Hooks whose event lists do not include "init" never fire.
	m.addState(pseudoInit)
	m.addState(initState)
	m.state = initState
	m.runLifecycle(initName, pseudoInit, initState)
	return m, nil
}

// parseInit interprets Spec.Init and returns (name, from, to, custom, error).
func parseInit(init interface{}) (name, from, to string, custom bool, err error) {
	switch v := init.(type) {
	case nil:
		return "init", "", pseudoInit, false, nil
	case string:
		if v == "" {
			return "", "", "", false, errors.New("fsm: init state is required")
		}
		return "init", "", v, false, nil
	case InitConfig:
		if v.To == "" {
			return "", "", "", false, errors.New("fsm: init transition requires a to state")
		}
		name := v.Name
		if name == "" {
			name = "init"
		}
		return name, v.From, v.To, true, nil
	case map[string]interface{}:
		name, _ := v["name"].(string)
		if name == "" {
			name = "init"
		}
		from, _ := v["from"].(string)
		to, _ := v["to"].(string)
		if to == "" {
			return "", "", "", false, errors.New("fsm: init transition requires a to state")
		}
		return name, from, to, true, nil
	default:
		return "", "", "", false, errors.New("fsm: init must be a state name or an object")
	}
}

func fromList(from interface{}) ([]string, error) {
	switch v := from.(type) {
	case nil:
		// TS parity: a missing from applies from every state (wildcard).
		return []string{wild}, nil
	case string:
		if v == "" {
			return []string{wild}, nil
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

// hookID builds a lifecycle hook id: the TS core's camelize.prepended —
// camelize the target, then prepend the prefix with the first letter of the
// camelize result capitalized: ("onBefore", "do-with-dash") ->
// "onBeforeDoWithDash"; ("onEnter", "SECOND_STATE") -> "onEnterSecondState".
func hookID(prefix, target string) string {
	c := camelize(target)
	if c == "" {
		return prefix
	}
	r := []rune(c)
	return prefix + string(unicode.ToUpper(r[0])) + string(r[1:])
}

// capFirst capitalizes the first rune of s.
func capFirst(s string) string {
	if s == "" {
		return s
	}
	r := []rune(s)
	return string(unicode.ToUpper(r[0])) + string(r[1:])
}

// camelize mirrors the TS core's camelize for hook id targets: splits on
// "-" and "_"; a single word starting lowercase is returned untouched;
// otherwise the first word is lowercased and every following word is
// capitalized with its tail lowercased. "do-with-dash" -> "doWithDash",
// "SECOND_STATE" -> "secondState", "alreadyCamelized" -> "alreadyCamelized".
// The hook id then capitalizes the first letter: "onBeforeDoWithDash".
func camelize(s string) string {
	if s == "" {
		return s
	}
	parts := strings.FieldsFunc(s, func(r rune) bool { return r == '-' || r == '_' })
	if len(parts) == 0 {
		return s
	}
	lower := func(word string) string {
		return strings.ToLower(word)
	}
	if len(parts) == 1 && unicode.IsLower([]rune(parts[0])[0]) {
		return s
	}
	var out strings.Builder
	out.WriteString(lower(parts[0]))
	for _, p := range parts[1:] {
		r := []rune(p)
		out.WriteRune(unicode.ToUpper(r[0]))
		out.WriteString(strings.ToLower(string(r[1:])))
	}
	return out.String()
}

// registerCallbacks translates the callbacks JSON into the fixed lifecycle
// queue. Families (contract v2):
//
//	onBeforeTransition (event|*)  -> "onBeforeTransition"
//	onBefore         (event|*)    -> "onBefore<Event>"
//	onLeaveState     (event list) -> "onLeaveState"      (from != to)
//	onLeave          (state)      -> "onLeave<State>"    (from != to)
//	onTransition     (event list) -> "onTransition"
//	onEnterState     (event list) -> "onEnterState"      (from != to)
//	onEnter          (state)      -> "onEnter<State>"    (from != to)
//	onState          (state)      -> "on<State>"         (from != to)
//	onAfterTransition(event|*)    -> "onAfterTransition"
//	onAfter          (event|*)    -> "onAfter<Event>"
//	on               (event)      -> "on<Event>"
func (m *Machine) registerCallbacks(callbacks map[string]map[string]interface{}) error {
	if callbacks == nil {
		return nil
	}
	eventsOf := func(targets map[string]interface{}) []string {
		set := map[string]bool{}
		for _, list := range targets {
			switch v := list.(type) {
			case string:
				set[v] = true
			case []interface{}:
				for _, item := range v {
					if s, ok := item.(string); ok {
						set[s] = true
					}
				}
			}
		}
		out := make([]string, 0, len(set))
		for e := range set {
			out = append(out, e)
		}
		sort.Strings(out)
		return out
	}
	statesOf := func(targets map[string]interface{}) []string {
		out := make([]string, 0, len(targets))
		for s := range targets {
			if s != wild {
				out = append(out, s)
			}
		}
		sort.Strings(out)
		return out
	}
	hasWildcard := func(targets map[string]interface{}) bool {
		_, ok := targets[wild]
		return ok
	}

	for family, targets := range callbacks {
		events := eventsOf(targets)
		switch family {
		case "onBeforeTransition":
			if hasWildcard(targets) {
				m.hooks["onBeforeTransition"] = append(m.hooks["onBeforeTransition"], noopHook())
			}
			if len(events) > 0 {
				m.hooks["onBeforeTransition"] = append(m.hooks["onBeforeTransition"], noopHook())
			}
		case "onBefore":
			for _, e := range events {
				id := hookID("onBefore", e)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		case "onLeaveState":
			m.hooks["onLeaveState"] = append(m.hooks["onLeaveState"], noopHook())
		case "onLeave":
			for _, s := range statesOf(targets) {
				id := hookID("onLeave", s)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		case "onTransition":
			m.hooks["onTransition"] = append(m.hooks["onTransition"], noopHook())
		case "onEnterState":
			m.hooks["onEnterState"] = append(m.hooks["onEnterState"], noopHook())
		case "onEnter":
			for _, s := range statesOf(targets) {
				id := hookID("onEnter", s)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		case "onState":
			for _, s := range statesOf(targets) {
				id := hookID("on", s)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		case "onAfterTransition":
			m.hooks["onAfterTransition"] = append(m.hooks["onAfterTransition"], noopHook())
		case "onAfter":
			for _, e := range events {
				id := hookID("onAfter", e)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		case "on":
			for _, e := range events {
				id := hookID("on", e)
				m.hooks[id] = append(m.hooks[id], noopHook())
			}
		default:
			return fmt.Errorf("fsm: unknown callbacks family %q", family)
		}
	}
	return nil
}

func noopHook() Hook { return func(Lifecycle) interface{} { return nil } }

// Observe registers an extra hook for a hook id (used by contract runners
// to log hook firing order). Hook ids are camelized: "onBeforeOpen".
func (m *Machine) Observe(hookID string, hook Hook) {
	m.hooks[hookID] = append(m.hooks[hookID], hook)
}

// Data returns a copy of the machine data.
func (m *Machine) Data() map[string]interface{} {
	out := make(map[string]interface{}, len(m.data))
	for k, v := range m.data {
		out[k] = v
	}
	return out
}

// State returns the current state.
func (m *Machine) State() string { return m.state }

// Is reports whether the current state equals the target. With more than
// one target it reports membership: the current state matches when it
// equals any of them (TS parity: the TS core accepts is(string) OR
// is(array); the variadic form keeps Is("x") call sites unchanged).
func (m *Machine) Is(targets ...string) bool {
	for _, t := range targets {
		if m.state == t {
			return true
		}
	}
	return false
}

// Can reports whether the event is available from the current state.
func (m *Machine) Can(event string) bool {
	if _, ok := m.mapState[m.state][event]; ok {
		return true
	}
	_, ok := m.wildcard[event]
	return ok
}

// Cannot is the negation of Can.
func (m *Machine) Cannot(event string) bool { return !m.Can(event) }

// Fire runs the event. It returns (true, nil) on success, (false, nil) when
// a hook halted the transition, and (false, ErrInvalid) when the event is
// not available (state unchanged).
func (m *Machine) Fire(event string) (bool, error) {
	to, ok := m.mapState[m.state][event]
	if !ok {
		to, ok = m.wildcard[event]
	}
	if !ok {
		return false, fmt.Errorf("%w: %s from %s", ErrInvalid, event, m.state)
	}
	from := m.state
	// TS parity: to "*" resolves to the current state (no-op).
	if to == wild {
		to = from
	}
	halted := m.runLifecycle(event, from, to)
	if halted {
		return false, nil
	}
	// state change happens inside runLifecycle only when not halted;
	// replicate the TS core: doTransit runs between onTransition and
	// onEnterState, so we set the state there. See runLifecycle.
	return true, nil
}

// runLifecycle executes the fixed hook queue. It returns true when a hook
// halted the transition. The state is changed by the doTransit step, in
// the middle of the queue, exactly like the TypeScript core.
func (m *Machine) runLifecycle(event, from, to string) bool {
	changed := from != to
	lc := Lifecycle{Event: event, From: from, To: to, Transition: event}

	steps := []struct {
		id      string
		changed bool // only runs when the state changes
		transit bool // the doTransit step
	}{
		{id: "onBeforeTransition"},
		{id: hookID("onBefore", event)},
		{id: "onLeaveState", changed: true},
		{id: hookID("onLeave", from), changed: true},
		{id: "onTransition"},
		{transit: true},
		{id: "onEnterState", changed: true},
		{id: hookID("onEnter", to), changed: true},
		{id: hookID("on", to), changed: true},
		{id: "onAfterTransition"},
		{id: hookID("onAfter", event)},
		{id: hookID("on", event)},
	}

	for _, step := range steps {
		if step.transit {
			if changed {
				m.state = to
				m.addState(to)
			}
			continue
		}
		if step.changed && !changed {
			continue
		}
		for _, hook := range m.hooks[step.id] {
			if hook(lc) == false {
				return true
			}
		}
	}
	return false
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
