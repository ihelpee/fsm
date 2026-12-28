# fsm — Go

The Go implementation of [fsm](../README.md): a small, contract-tested finite
state machine.

`fsm` reads the language-neutral specification and implements the shared
[contract v2](../contracts/README.md) — state, `is`, `can`/`cannot`, `fire`,
introspection, `data`, and the full 12-step lifecycle with veto (halt)
semantics — with parity to the TypeScript core.

```go
import "github.com/ihelpee/fsm/go"
```

Requires Go 1.22+.

## Installation

```sh
go get github.com/ihelpee/fsm/go
```

## Quick start

```go
package main

import (
	"fmt"
	"log"

	"github.com/ihelpee/fsm/go"
)

func main() {
	trafficLight, err := fsm.New(fsm.Spec{
		Init: "green",
		Transitions: []fsm.Transition{
			{Name: "warn", From: "green", To: "yellow"},
			{Name: "panic", From: "yellow", To: "red"},
			{Name: "calm", From: "red", To: "yellow"},
		},
	})
	if err != nil {
		log.Fatal(err)
	}

	if trafficLight.Is("green") {
		ok, err := trafficLight.Fire("warn")
		if err != nil || !ok {
			log.Fatal(err)
		}
	}

	if !trafficLight.Can("panic") {
		fmt.Println("no panic from green") // not reached after warn
	}
	if trafficLight.Can("panic") {
		trafficLight.Fire("panic") // green -> yellow -> red
	}

	fmt.Println(trafficLight.State()) // red
}
```

`New` returns `(machine, error)`: the spec is validated at construction time
(unknown init forms, transitions with an empty `to`, malformed `from` lists).

## Transitions

A `Transition` has three fields: `Name` (the event), `From` and `To`.

`From` may be a single state name, a list of states, or omitted entirely —
an omitted (or `"*"`) `From` makes the transition apply from every state:

```go
// one source state
fsm.Transition{Name: "warn", From: "green", To: "yellow"}

// several source states
fsm.Transition{Name: "warn", From: []interface{}{"green", "red"}, To: "yellow"}

// wildcard: applies from every state (explicit "*" or nil From)
fsm.Transition{Name: "stop", From: "*", To: "stopped"}
fsm.Transition{Name: "stop", To: "stopped"} // same thing
```

`To: "*"` is the no-op form: the destination resolves to the current state at
fire time. (The TypeScript core also treats a missing `to` as a no-op; this
engine requires an explicit `to`, so an empty `to` is a construction error
and the no-op is written as `to: "*"`.)

Events may repeat across states — the same event name can move through a
chain of different transitions:

```go
fsm.Spec{
	Init: "hungry",
	Transitions: []fsm.Transition{
		{Name: "eat", From: "hungry", To: "satisfied"},
		{Name: "eat", From: "satisfied", To: "full"},
		{Name: "eat", From: "full", To: "sick"},
	},
}
```

## can / cannot / is

- `Can(event)` — whether `event` is available from the current state (state
  mapping first, then wildcard; unknown events are never available);
- `Cannot(event)` — the negation of `Can`;
- `Is(target)` — whether the current state equals `target` (single string).

```go
m.Is("green")     // false after Fire("warn")
m.Can("panic")    // true at yellow
m.Cannot("calm")  // true at yellow
```

Introspection:

```go
m.Transitions()      // events available from the current state, sorted
m.AllStates()        // every state known to the machine, sorted
m.AllTransitions()   // every event declared, sorted
```

## Fire

`Fire(event)` returns `(ok bool, err error)`:

- `(true, nil)` — the transition ran;
- `(false, nil)` — a hook vetoed the transition (see [Lifecycle](#lifecycle));
- `(false, ErrInvalid)` — the event is not available from the current state;
  the state is unchanged.

```go
ok, err := m.Fire("step2")
if errors.Is(err, fsm.ErrInvalid) {
	// event not available here
}
```

## Lifecycle

Every fire runs the fixed 12-step hook queue of contract v2. Hook ids are
camelized from the event or state name (`open` → `onBeforeOpen`,
`SECOND_STATE` → `onEnterSecondState`):

| #  | Hook id            | Fires when                  |
|----|--------------------|-----------------------------|
| 1  | `onBeforeTransition` | always                    |
| 2  | `onBefore<Event>`  | always                      |
| 3  | `onLeaveState`     | from ≠ to                   |
| 4  | `onLeave<State>`   | from ≠ to, state = from     |
| 5  | `onTransition`     | always                      |
| 6  | — state change —   | from ≠ to                   |
| 7  | `onEnterState`     | from ≠ to                   |
| 8  | `onEnter<State>`   | from ≠ to, state = to       |
| 9  | `on<State>`        | from ≠ to, state = to       |
| 10 | `onAfterTransition`| always                      |
| 11 | `onAfter<Event>`   | always                      |
| 12 | `on<Event>`        | always                      |

Every hook receives a `Lifecycle` context:

```go
type fsm.Lifecycle struct {
	Event      string
	From       string
	To         string
	Transition string
}
```

**Halt**: a hook returning the boolean `false` stops the transition —
remaining hooks do not run and `Fire` returns `false`. A veto before the
state-change step (6) leaves the state unchanged; a veto after it keeps the
new state, mirroring the TypeScript core. Hooks returning anything else
(including `true`) let the transition continue.

```go
m.Observe("onBeforeStep", func(lc fsm.Lifecycle) interface{} {
	if !allowed {
		return false // veto: Fire returns (false, nil)
	}
	return nil
})
```

Note: construction itself fires an implicit `init` transition (from the
pseudo-state `"none"`), so hooks listed there may run during `New`. Reset
any log after construction if you only care about explicit fires.

## Data

`Spec.Data` seeds a key/value store readable at any time. `Data()` returns a
copy — mutating it does not affect the machine — and data survives
transitions:

```go
m, _ := fsm.New(fsm.Spec{
	Init: "A",
	Transitions: []fsm.Transition{
		{Name: "step1", From: "A", To: "B"},
	},
	Data: map[string]interface{}{
		"value":   42,
		"enabled": true,
	},
})

data := m.Data()
if v, ok := data["value"].(int); ok && v == 42 {
	// ...
}
```

## Observe

`Observe(hookID, hook)` attaches an extra hook at runtime — the Go idiom for
dynamic observers. Hook ids are camelized the same way the TypeScript core
camelizes generated method names: event `do-with-dash` → hook id
`onBeforeDoWithDash`; state `SECOND_STATE` → `onEnterSecondState`.

```go
m.Observe("onTransition", func(lc fsm.Lifecycle) interface{} {
	log.Printf("%s: %s -> %s", lc.Event, lc.From, lc.To)
	return nil
})
```

## NewWithHooks

`NewWithHooks(spec, hooks)` registers hooks **before the init transition
runs**, so hooks fire during construction:

```go
var log []string
m, err := fsm.NewWithHooks(fsm.Spec{
	Init: fsm.InitConfig{Name: "boot", From: "booting", To: "complete"},
	Transitions: []fsm.Transition{
		{Name: "step1", From: "A", To: "B"},
		{Name: "step2", From: "B", To: "C"},
	},
}, map[string][]fsm.Hook{
	"onBeforeBoot": []fsm.Hook{
		func(lc fsm.Lifecycle) interface{} { log = append(log, "booting"); return nil },
	},
	"onEnterComplete": []fsm.Hook{
		func(lc fsm.Lifecycle) interface{} { log = append(log, "complete"); return nil },
	},
})
```

Hooks fire in registration order when several share one id; the first
returning `false` vetoes.

## Init: state name or custom transition

`Spec.Init` takes two forms:

```go
// string form: the machine starts at this state,
// via an implicit init transition from the pseudo-state "none"
fsm.Spec{Init: "closed", /* ... */}

// InitConfig: a real, named transition runs during construction,
// so its enter/leave lifecycle hooks fire exactly like any other transition
fsm.Spec{
	Init: fsm.InitConfig{Name: "boot", From: "booting", To: "closed"},
	/* ... */
}
```

The raw JSON shape (`Init: map[string]interface{}{"name": ..., "from": ...,
"to": ...}`) is also accepted — convenient when building specs from decoded
contract fixtures. An empty or missing `Init` starts the machine at the
pseudo-state `"none"`.

## Tests

```sh
go test ./...
```

Or, without a local Go toolchain, from the repo root:

```sh
docker compose -f go/docker-compose.yml up --build --abort-on-container-exit
```

The suite includes the [contract v2 runner](../contracts/README.md)
(`spec/examples/*.json`) and the ported behaviour suite from the TypeScript
origin.

## Part of fsm

This is the Go implementation of the multi-language [fsm](../README.md)
project. The machine specification (`spec/`) and the contract tests
(`contracts/`) are shared across every language; this package passes the
same fixtures as the TypeScript, Rust, Python, Ruby, PHP, Kotlin, and Swift
implementations.

## License

Apache-2.0. See [LICENSE](../LICENSE).