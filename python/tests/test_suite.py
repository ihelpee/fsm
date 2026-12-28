"""Tier-1 portable behaviour suite (contracts/SUITE.md), ported from the
TypeScript origin suite (ts/test/). Written idiomatically for Python against
the spec-driven API: Machine(spec), machine.state, machine.fire(event).

Parity decisions vs the TS origin:
- TS exposes transitions as dynamic methods (fsm.step()); here events are
  strings passed to fire().
- The TS core falls back to the 'none' pseudo-state when no init is given and
  fires an implicit 'init' lifecycle at construction; the Python spec (like
  the Go/Ruby ports) requires an explicit init and runs no implicit init
  lifecycle, so tests that need it declare 'none' explicitly or use a custom
  init transition object ({name, from, to}).
- observe() hooks register by hook id (camelized like the TS core:
  'do-with-dash' -> onBeforeDoWithDash) and fire for every transition that
  reaches that queue step; the TS core matches generated method names by
  event/state instead. Hooks are registered after construction here, so
  construction-time lifecycles are asserted through the custom init
  transition and the contract fixtures instead.
- Async lifecycle, conditional destinations (to as function), observe()
  dynamic attachment, plugins and prototype-pollution guards are
  TypeScript-only (SUITE.md tier 3) and not ported.
- Issue #19 (this-binding when applying StateMachine to a custom class) has
  no equivalent in the spec-driven API; its intent — instances are
  independent — is covered by test_instances_are_independent.
"""

import pytest

from ihelpee_fsm import InvalidTransition, Machine

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------


def observe_all(machine, ids):
    """Registers a logging hook for every given hook id and returns the log.

    Hook ids are camelized (dash/underscore names become camelCase), matching
    the TypeScript core; the runner must pass camelized ids here.
    """
    log = []

    def make_logger(hook_id):
        def logger(ctx):
            log.append(hook_id)

        return logger

    for hook_id in ids:
        machine.observe(hook_id, make_logger(hook_id))
    return log


# ---------------------------------------------------------------------------
# wildcards (ts/test/wildcards.test.ts)
# ---------------------------------------------------------------------------


def test_wildcard_from_allows_transition_from_any_state():
    fsm = Machine(
        {
            "init": "stopped",
            "transitions": [
                {"name": "prepare", "from": "stopped", "to": "ready"},
                {"name": "start", "from": "ready", "to": "running"},
                {"name": "resume", "from": "paused", "to": "running"},
                {"name": "pause", "from": "running", "to": "paused"},
                {"name": "stop", "from": "*", "to": "stopped"},
            ],
        }
    )

    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("stop");    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("start");   assert fsm.state == "running"
    fsm.fire("stop");    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("start");   assert fsm.state == "running"
    fsm.fire("pause");   assert fsm.state == "paused"
    fsm.fire("stop");    assert fsm.state == "stopped"
    fsm.fire("stop");    assert fsm.state == "stopped"

    # the wildcard transition (stop) is always included in available transitions
    assert fsm.transitions() == ["prepare", "stop"]
    fsm.fire("prepare")
    assert fsm.transitions() == ["start", "stop"]
    fsm.fire("start")
    assert fsm.transitions() == ["pause", "stop"]
    fsm.fire("stop")
    assert fsm.transitions() == ["prepare", "stop"]


def test_missing_from_allows_transition_from_any_state():
    fsm = Machine(
        {
            "init": "stopped",
            "transitions": [
                {"name": "prepare", "from": "stopped", "to": "ready"},
                {"name": "start", "from": "ready", "to": "running"},
                {"name": "resume", "from": "paused", "to": "running"},
                {"name": "pause", "from": "running", "to": "paused"},
                {"name": "stop", "to": "stopped"},  # any from state
            ],
        }
    )

    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("stop");    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("start");   assert fsm.state == "running"
    fsm.fire("stop");    assert fsm.state == "stopped"

    fsm.fire("prepare"); assert fsm.state == "ready"
    fsm.fire("start");   assert fsm.state == "running"
    fsm.fire("pause");   assert fsm.state == "paused"
    fsm.fire("stop");    assert fsm.state == "stopped"

    assert fsm.transitions() == ["prepare", "stop"]
    fsm.fire("prepare")
    assert fsm.transitions() == ["start", "stop"]
    fsm.fire("start")
    assert fsm.transitions() == ["pause", "stop"]
    fsm.fire("stop")
    assert fsm.transitions() == ["prepare", "stop"]


def test_wildcard_from_to_undeclared_destination_state():
    # 'mystery' is only ever declared as a :to, never as a :from; it still
    # becomes a known state and can be left through the wildcard event.
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step", "from": "none", "to": "mystery"},
                {"name": "other", "from": "*", "to": "complete"},
            ],
        }
    )

    assert fsm.state == "none"
    assert fsm.can("step")
    assert fsm.can("other")

    fsm.fire("step")

    assert fsm.state == "mystery"
    assert not fsm.can("step")
    assert fsm.can("other")


def test_wildcard_to_allows_noop_transitions():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "stayA", "from": "A", "to": "*"},
                {"name": "stayB", "from": "B", "to": "*"},
                {"name": "noop", "from": "*", "to": "*"},
                {"name": "step", "from": "A", "to": "B"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.can("noop")
    assert fsm.can("step")
    assert fsm.can("stayA")
    assert not fsm.can("stayB")

    fsm.fire("stayA"); assert fsm.state == "A"
    fsm.fire("noop");  assert fsm.state == "A"

    fsm.fire("step")

    assert fsm.state == "B"
    assert fsm.can("noop")
    assert not fsm.can("step")
    assert not fsm.can("stayA")
    assert fsm.can("stayB")

    fsm.fire("stayB"); assert fsm.state == "B"
    fsm.fire("noop");  assert fsm.state == "B"


def test_missing_to_allows_noop_transitions():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "stayA", "from": "A"},  # no-op
                {"name": "stayB", "from": "B"},  # no-op
                {"name": "noop", "from": "*"},   # no-op
                {"name": "step", "from": "A", "to": "B"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.can("noop")
    assert fsm.can("step")
    assert fsm.can("stayA")
    assert not fsm.can("stayB")

    fsm.fire("stayA"); assert fsm.state == "A"
    fsm.fire("noop");  assert fsm.state == "A"

    fsm.fire("step")

    assert fsm.state == "B"
    assert fsm.can("noop")
    assert not fsm.can("step")
    assert not fsm.can("stayA")
    assert fsm.can("stayB")

    fsm.fire("stayB"); assert fsm.state == "B"
    fsm.fire("noop");  assert fsm.state == "B"


def test_noop_transitions_with_multiple_from_states():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "step", "from": "A", "to": "B"},
                {"name": "noop1", "from": ["A", "B"]},  # no-op
                {"name": "noop2", "from": "*"},  # no-op
                {"name": "noop3", "from": ["A", "B"], "to": "*"},
                {"name": "noop4", "from": "*", "to": "*"},
            ],
        }
    )

    assert fsm.state == "A"
    for event in ("step", "noop1", "noop2", "noop3", "noop4"):
        assert fsm.can(event), event

    fsm.fire("noop1"); assert fsm.state == "A"
    fsm.fire("noop2"); assert fsm.state == "A"
    fsm.fire("noop3"); assert fsm.state == "A"
    fsm.fire("noop4"); assert fsm.state == "A"

    fsm.fire("step")
    assert fsm.state == "B"
    assert not fsm.can("step")
    for event in ("noop1", "noop2", "noop3", "noop4"):
        assert fsm.can(event), event

    fsm.fire("noop1"); assert fsm.state == "B"
    fsm.fire("noop2"); assert fsm.state == "B"
    fsm.fire("noop3"); assert fsm.state == "B"
    fsm.fire("noop4"); assert fsm.state == "B"


# ---------------------------------------------------------------------------
# transitions (ts/test/transitions.test.ts — synchronous part)
# ---------------------------------------------------------------------------


def test_basic_transition_from_state_to_state():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "step1", "from": "A", "to": "B"},
                {"name": "step2", "from": "B", "to": "C"},
                {"name": "step3", "from": "C", "to": "D"},
            ],
        }
    )

    assert fsm.state == "A"
    fsm.fire("step1"); assert fsm.state == "B"
    fsm.fire("step2"); assert fsm.state == "C"
    fsm.fire("step3"); assert fsm.state == "D"


def test_multiple_transitions_with_same_name():
    fsm = Machine(
        {
            "init": "hungry",
            "transitions": [
                {"name": "eat", "from": "hungry", "to": "satisfied"},
                {"name": "eat", "from": "satisfied", "to": "full"},
                {"name": "eat", "from": "full", "to": "sick"},
                {"name": "rest", "from": "*", "to": "hungry"},
            ],
        }
    )

    assert fsm.state == "hungry"
    assert fsm.can("eat")
    assert fsm.can("rest")

    fsm.fire("eat")
    assert fsm.state == "satisfied"
    assert fsm.can("eat")
    assert fsm.can("rest")

    fsm.fire("eat")
    assert fsm.state == "full"
    assert fsm.can("eat")
    assert fsm.can("rest")

    fsm.fire("eat")
    assert fsm.state == "sick"
    assert not fsm.can("eat")
    assert fsm.can("rest")

    fsm.fire("rest")
    assert fsm.state == "hungry"
    assert fsm.can("eat")
    assert fsm.can("rest")


def test_transitions_with_multiple_from_states():
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "start", "from": "none", "to": "green"},
                {"name": "warn", "from": ["green", "red"], "to": "yellow"},
                {"name": "panic", "from": ["green", "yellow"], "to": "red"},
                {"name": "clear", "from": ["red", "yellow"], "to": "green"},
            ],
        }
    )

    assert fsm.all_states() == ["green", "none", "red", "yellow"]
    assert fsm.all_transitions() == ["clear", "panic", "start", "warn"]

    assert fsm.state == "none"
    assert fsm.can("start")
    assert not fsm.can("warn")
    assert not fsm.can("panic")
    assert not fsm.can("clear")
    assert fsm.transitions() == ["start"]

    fsm.fire("start")
    assert fsm.state == "green"
    assert not fsm.can("start")
    assert fsm.can("warn")
    assert fsm.can("panic")
    assert not fsm.can("clear")
    assert fsm.transitions() == ["panic", "warn"]

    fsm.fire("warn")
    assert fsm.state == "yellow"
    assert not fsm.can("start")
    assert not fsm.can("warn")
    assert fsm.can("panic")
    assert fsm.can("clear")
    assert fsm.transitions() == ["clear", "panic"]

    fsm.fire("panic")
    assert fsm.state == "red"
    assert not fsm.can("start")
    assert fsm.can("warn")
    assert not fsm.can("panic")
    assert fsm.can("clear")
    assert fsm.transitions() == ["clear", "warn"]

    fsm.fire("clear")
    assert fsm.state == "green"
    assert not fsm.can("start")
    assert fsm.can("warn")
    assert fsm.can("panic")
    assert not fsm.can("clear")
    assert fsm.transitions() == ["panic", "warn"]


def test_noop_transitions_skip_enter_leave_lifecycle():
    # from == to: only the "always" hooks run; enter/leave hooks do not.
    fsm = Machine({"init": "none", "transitions": [{"name": "noop", "from": "none", "to": "none"}]})
    log = observe_all(
        fsm,
        [
            "onBeforeTransition", "onBeforeNoop",
            "onLeaveState", "onLeaveNone",
            "onTransition",
            "onEnterState", "onEnterNone",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ],
    )

    assert fsm.state == "none"
    assert log == []

    assert fsm.fire("noop")

    assert fsm.state == "none"
    assert log == [
        "onBeforeTransition",
        "onBeforeNoop",
        "onTransition",
        "onAfterTransition",
        "onAfterNoop",
        "onNoop",
    ]


# ---------------------------------------------------------------------------
# lifecycle (ts/test/lifecycle.test.ts — synchronous part)
# ---------------------------------------------------------------------------


def test_lifecycle_events_occur_in_correct_order():
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    log = observe_all(
        fsm,
        [
            "onBeforeTransition", "onBeforeStep",
            "onLeaveState", "onLeaveNone", "onLeaveComplete",
            "onTransition",
            "onEnterState", "onEnterNone", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        ],
    )

    assert fsm.state == "none"

    assert fsm.fire("step")

    assert fsm.state == "complete"
    assert log == [
        "onBeforeTransition",
        "onBeforeStep",
        "onLeaveState",
        "onLeaveNone",
        "onTransition",
        "onEnterState",
        "onEnterComplete",
        "onAfterTransition",
        "onAfterStep",
    ]


def test_lifecycle_hooks_receive_context():
    # each hook receives {event, from, to, transition}
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    contexts = []
    fsm.observe("onTransition", lambda ctx: contexts.append(dict(ctx)))

    assert fsm.fire("step")

    assert contexts == [{"event": "step", "from": "none", "to": "complete", "transition": "step"}]


def test_lifecycle_events_using_shortcut_names():
    # the on<Event> family (e.g. onMelt) and on<State> family (e.g. onLiquid).
    # Python parity: hooks are registered after construction (observe()), so
    # the construction-time init lifecycle is not observable — the TS origin
    # registers methods before construction and logs 'onSolid'/'onInit' there.
    fsm = Machine(
        {
            "init": "solid",
            "transitions": [
                {"name": "melt", "from": "solid", "to": "liquid"},
                {"name": "freeze", "from": "liquid", "to": "solid"},
                {"name": "vaporize", "from": "liquid", "to": "gas"},
                {"name": "condense", "from": "gas", "to": "liquid"},
            ],
        }
    )
    log = observe_all(
        fsm,
        ["onNone", "onSolid", "onLiquid", "onGas", "onInit", "onMelt",
         "onFreeze", "onVaporize", "onCondense"],
    )

    assert fsm.state == "solid"
    assert fsm.fire("melt")
    assert fsm.state == "liquid"
    assert log == ["onLiquid", "onMelt"]


def test_lifecycle_event_names_with_dash_or_underscore_are_camelized():
    fsm = Machine(
        {
            "init": "has-dash",
            "transitions": [
                {"name": "do-with-dash", "from": "has-dash", "to": "has_underscore"},
                {"name": "do_with_underscore", "from": "has_underscore", "to": "alreadyCamelized"},
                {"name": "doAlreadyCamelized", "from": "alreadyCamelized", "to": "has-dash"},
            ],
        }
    )
    # hook ids are camelized: do-with-dash -> onBeforeDoWithDash
    log = observe_all(
        fsm,
        ["onBeforeTransition", "onBeforeInit", "onBeforeDoWithDash",
         "onBeforeDoWithUnderscore", "onBeforeDoAlreadyCamelized",
         "onLeaveState", "onLeaveNone", "onLeaveHasDash",
         "onLeaveHasUnderscore", "onLeaveAlreadyCamelized",
         "onTransition", "onEnterState", "onEnterNone",
         "onEnterHasDash", "onEnterHasUnderscore", "onEnterAlreadyCamelized",
         "onAfterTransition", "onAfterInit", "onAfterDoWithDash",
         "onAfterDoWithUnderscore", "onAfterDoAlreadyCamelized"],
    )

    assert fsm.state == "has-dash"
    # observe() hooks are registered after construction, so the implicit
    # init lifecycle (TS origin logs onBeforeInit etc. here) is not logged.
    assert fsm.fire("do-with-dash")
    assert fsm.state == "has_underscore"
    assert log == [
        "onBeforeTransition",
        "onBeforeDoWithDash",
        "onLeaveState",
        "onLeaveHasDash",
        "onTransition",
        "onEnterState",
        "onEnterHasUnderscore",
        "onAfterTransition",
        "onAfterDoWithDash",
    ]

    log.clear()
    assert fsm.fire("do_with_underscore")
    assert fsm.state == "alreadyCamelized"
    assert log == [
        "onBeforeTransition",
        "onBeforeDoWithUnderscore",
        "onLeaveState",
        "onLeaveHasUnderscore",
        "onTransition",
        "onEnterState",
        "onEnterAlreadyCamelized",
        "onAfterTransition",
        "onAfterDoWithUnderscore",
    ]

    log.clear()
    assert fsm.fire("doAlreadyCamelized")
    assert fsm.state == "has-dash"
    assert log == [
        "onBeforeTransition",
        "onBeforeDoAlreadyCamelized",
        "onLeaveState",
        "onLeaveAlreadyCamelized",
        "onTransition",
        "onEnterState",
        "onEnterHasDash",
        "onAfterTransition",
        "onAfterDoAlreadyCamelized",
    ]


@pytest.mark.parametrize(
    "veto",
    [
        "onBeforeTransition",
        "onBeforeStep",
        "onLeaveState",
        "onLeaveNone",
        "onTransition",
        "onEnterState",
        "onEnterComplete",
        "onAfterTransition",
        "onAfterStep",
    ],
)
def test_lifecycle_events_are_cancelable(veto):
    # A hook returning False halts the transition: fire returns False, later
    # hooks do not run, and the state only changes if the halt happened after
    # the state-change step (parity with the TypeScript core).
    halted_before_change = veto in {
        "onBeforeTransition", "onBeforeStep", "onLeaveState",
        "onLeaveNone", "onTransition",
    }
    expected_state = "none" if halted_before_change else "complete"

    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    log = []

    def make_hook(hook_id):
        def hook(ctx):
            log.append(hook_id)
            if hook_id == veto:
                return False

        return hook

    # queue order per contract v2 (onEnterNone is skipped: only onEnter<to>
    # and on<to> fire for the destination state)
    all_ids = [
        "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
        "onTransition", "onEnterState", "onEnterComplete",
        "onAfterTransition", "onAfterStep",
    ]
    for hook_id in all_ids:
        fsm.observe(hook_id, make_hook(hook_id))

    assert fsm.state == "none"

    assert fsm.fire("step") is False
    assert fsm.state == expected_state

    queue = all_ids.index(veto)
    assert log == all_ids[: queue + 1]


def test_lifecycle_events_for_transitions_with_multiple_from_states():
    fsm = Machine(
        {
            "init": "hungry",
            "transitions": [
                {"name": "eat", "from": "hungry", "to": "satisfied"},
                {"name": "eat", "from": "satisfied", "to": "full"},
                {"name": "rest", "from": ["satisfied", "full"], "to": "hungry"},
            ],
        }
    )
    log = observe_all(
        fsm,
        ["onBeforeTransition", "onBeforeEat", "onBeforeRest",
         "onLeaveState", "onLeaveHungry", "onLeaveSatisfied", "onLeaveFull",
         "onTransition", "onEnterState", "onEnterHungry", "onEnterSatisfied",
         "onEnterFull", "onAfterTransition", "onAfterEat", "onAfterRest"],
    )

    assert fsm.state == "hungry"
    log.clear()

    assert fsm.fire("eat")
    assert fsm.state == "satisfied"
    assert log == [
        "onBeforeTransition", "onBeforeEat", "onLeaveState", "onLeaveHungry",
        "onTransition", "onEnterState", "onEnterSatisfied",
        "onAfterTransition", "onAfterEat",
    ]

    log.clear()
    assert fsm.fire("eat")
    assert fsm.state == "full"
    assert log == [
        "onBeforeTransition", "onBeforeEat", "onLeaveState", "onLeaveSatisfied",
        "onTransition", "onEnterState", "onEnterFull",
        "onAfterTransition", "onAfterEat",
    ]

    log.clear()
    assert fsm.fire("rest")
    assert fsm.state == "hungry"
    assert log == [
        "onBeforeTransition", "onBeforeRest", "onLeaveState", "onLeaveFull",
        "onTransition", "onEnterState", "onEnterHungry",
        "onAfterTransition", "onAfterRest",
    ]


def test_lifecycle_events_for_custom_init_transition():
    # init as an object {name, from, to}: construction fires the full
    # lifecycle of the custom init transition (from 'none' when unspecified).
    fsm = Machine(
        {
            "init": {"name": "boot", "from": "booting", "to": "complete"},
            "transitions": [],
        }
    )
    assert fsm.state == "complete"
    assert fsm.all_states() == ["booting", "complete"]
    assert fsm.all_transitions() == ["boot"]
    assert fsm.transitions() == []


def test_lifecycle_hooks_for_custom_init_transition():
    # hooks registered via the constructor `hooks=` argument run during the
    # custom init transition fired at construction.
    order = []

    def hook(name):
        def run(ctx):
            order.append((name, ctx["event"], ctx["from"], ctx["to"]))

        return run

    Machine(
        {"init": {"name": "boot", "from": "booting", "to": "complete"}},
        hooks={
            "onBeforeTransition": hook("onBeforeTransition"),
            "onBeforeBoot": hook("onBeforeBoot"),
            "onLeaveState": hook("onLeaveState"),
            "onLeaveBooting": hook("onLeaveBooting"),
            "onTransition": hook("onTransition"),
            "onEnterState": hook("onEnterState"),
            "onEnterComplete": hook("onEnterComplete"),
            "onAfterTransition": hook("onAfterTransition"),
            "onAfterBoot": hook("onAfterBoot"),
        },
    )

    assert order == [
        ("onBeforeTransition", "boot", "booting", "complete"),
        ("onBeforeBoot", "boot", "booting", "complete"),
        ("onLeaveState", "boot", "booting", "complete"),
        ("onLeaveBooting", "boot", "booting", "complete"),
        ("onTransition", "boot", "booting", "complete"),
        ("onEnterState", "boot", "booting", "complete"),
        ("onEnterComplete", "boot", "booting", "complete"),
        ("onAfterTransition", "boot", "booting", "complete"),
        ("onAfterBoot", "boot", "booting", "complete"),
    ]


# (Python parity: the init-implicit transition does not exist — see the
# module docstring; the "init hooks only" behaviour is covered by the
# contract fixtures instead.)


# ---------------------------------------------------------------------------
# introspection (ts/test/introspection.test.ts)
# ---------------------------------------------------------------------------


def test_is():
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
                {"name": "calm", "from": "red", "to": "yellow"},
                {"name": "clear", "from": "yellow", "to": "green"},
            ],
        }
    )

    assert fsm.state == "green"
    assert fsm.is_state("green")
    assert not fsm.is_state("yellow")

    fsm.fire("warn")

    assert fsm.state == "yellow"
    assert not fsm.is_state("green")
    assert fsm.is_state("yellow")


def test_can_and_cannot():
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
                {"name": "calm", "from": "red", "to": "yellow"},
            ],
        }
    )

    assert fsm.state == "green"
    assert fsm.can("warn")
    assert not fsm.can("panic")
    assert not fsm.can("calm")
    assert not fsm.cannot("warn")
    assert fsm.cannot("panic")
    assert fsm.cannot("calm")

    fsm.fire("warn")
    assert fsm.state == "yellow"
    assert not fsm.can("warn")
    assert fsm.can("panic")
    assert not fsm.can("calm")
    assert fsm.cannot("warn")
    assert not fsm.cannot("panic")
    assert fsm.cannot("calm")

    fsm.fire("panic")
    assert fsm.state == "red"
    assert not fsm.can("warn")
    assert not fsm.can("panic")
    assert fsm.can("calm")
    assert fsm.cannot("warn")
    assert fsm.cannot("panic")
    assert not fsm.cannot("calm")

    # unknown events never crash and are never available
    assert not fsm.can("jibber")
    assert fsm.cannot("jabber")


def test_all_states():
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
                {"name": "calm", "from": "red", "to": "yellow"},
                {"name": "clear", "from": "yellow", "to": "green"},
                {"name": "finish", "from": "green", "to": "done"},
            ],
        }
    )

    assert fsm.all_states() == ["done", "green", "red", "yellow"]


def test_all_transitions():
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
                {"name": "calm", "from": "red", "to": "yellow"},
                {"name": "clear", "from": "yellow", "to": "green"},
                {"name": "finish", "from": "green", "to": "done"},
            ],
        }
    )

    assert fsm.all_transitions() == ["calm", "clear", "finish", "panic", "warn"]


def test_valid_transitions_sorted():
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
                {"name": "calm", "from": "red", "to": "yellow"},
                {"name": "clear", "from": "yellow", "to": "green"},
                {"name": "finish", "from": "green", "to": "done"},
            ],
        }
    )

    assert fsm.state == "green"
    assert fsm.transitions() == ["finish", "warn"]

    fsm.fire("warn")
    assert fsm.state == "yellow"
    assert fsm.transitions() == ["clear", "panic"]

    fsm.fire("panic")
    assert fsm.state == "red"
    assert fsm.transitions() == ["calm"]

    fsm.fire("calm")
    assert fsm.state == "yellow"
    assert fsm.transitions() == ["clear", "panic"]

    fsm.fire("clear")
    assert fsm.state == "green"
    assert fsm.transitions() == ["finish", "warn"]

    fsm.fire("finish")
    assert fsm.state == "done"
    assert fsm.transitions() == []


# ---------------------------------------------------------------------------
# errors (ts/test/errors.test.ts — except apply)
# ---------------------------------------------------------------------------


def test_invalid_transition_raises_and_state_unchanged():
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step1", "from": "none", "to": "A"},
                {"name": "step2", "from": "A", "to": "B"},
            ],
        }
    )

    assert fsm.state == "none"
    assert fsm.can("step1")
    assert not fsm.can("step2")

    with pytest.raises(InvalidTransition) as excinfo:
        fsm.fire("step2")

    assert excinfo.value.event == "step2"
    assert excinfo.value.from_state == "none"
    assert fsm.state == "none"


def test_unknown_event_raises():
    fsm = Machine({"init": "none", "transitions": []})

    with pytest.raises(InvalidTransition):
        fsm.fire("nonexistent")

    assert fsm.state == "none"


def test_exceptions_in_hooks_are_not_swallowed():
    # github issue #17
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )

    def boom(ctx):
        raise RuntimeError("oops")

    fsm.observe("onTransition", boom)

    assert fsm.state == "none"
    with pytest.raises(RuntimeError, match="oops"):
        fsm.fire("step")


# ---------------------------------------------------------------------------
# data
# ---------------------------------------------------------------------------


def test_data_mixed_into_the_machine():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [{"name": "step1", "from": "A", "to": "B"}],
            "data": {"value": 42, "name": "fsm"},
        }
    )

    assert fsm.state == "A"
    assert fsm.data["value"] == 42
    assert fsm.data["name"] == "fsm"

    fsm.fire("step1")

    assert fsm.data["value"] == 42

    fsm.data["value"] = 99
    assert fsm.data["value"] == 99


# ---------------------------------------------------------------------------
# construction (ts/test/construction.test.ts — non-factory part)
# ---------------------------------------------------------------------------


def test_singleton_construction():
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "init", "from": "none", "to": "A"},
                {"name": "step1", "from": "A", "to": "B"},
                {"name": "step2", "from": "B", "to": "C"},
            ],
        }
    )

    assert fsm.state == "none"
    assert fsm.all_states() == ["A", "B", "C", "none"]
    assert fsm.all_transitions() == ["init", "step1", "step2"]
    assert fsm.transitions() == ["init"]


def test_construction_with_init_state():
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "step1", "from": "A", "to": "B"},
                {"name": "step2", "from": "B", "to": "C"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.all_states() == ["A", "B", "C"]
    assert fsm.all_transitions() == ["step1", "step2"]
    assert fsm.transitions() == ["step1"]


def test_construction_with_init_transition_without_from():
    # init {name, to}: from defaults to the 'none' pseudo-state
    fsm = Machine(
        {
            "init": {"name": "boot", "to": "A"},
            "transitions": [
                {"name": "step1", "from": "A", "to": "B"},
                {"name": "step2", "from": "B", "to": "C"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.all_states() == ["A", "B", "C", "none"]
    assert fsm.all_transitions() == ["boot", "step1", "step2"]
    assert fsm.transitions() == ["step1"]


def test_construction_with_init_transition_and_from():
    fsm = Machine(
        {
            "init": {"name": "boot", "from": "booting", "to": "A"},
            "transitions": [
                {"name": "step1", "from": "A", "to": "B"},
                {"name": "step2", "from": "B", "to": "C"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.all_states() == ["A", "B", "C", "booting"]
    assert fsm.all_transitions() == ["boot", "step1", "step2"]
    assert fsm.transitions() == ["step1"]


def test_instances_are_independent():
    # intent of github issue #19: state and data are per-instance
    spec = {"init": "A", "transitions": [{"name": "step1", "from": "A", "to": "B"}]}
    m1, m2, m3 = (Machine(spec) for _ in range(3))

    assert m1.state == "A"
    assert m2.state == "A"
    assert m3.state == "A"

    m2.fire("step1")

    assert m1.state == "A"
    assert m2.state == "B"
    assert m3.state == "A"

    assert m3.fire("step1")
    assert m3.state == "B"

    assert m1.transitions() == ["step1"]
    assert m2.transitions() == []
    assert m3.transitions() == []


# ---------------------------------------------------------------------------
# issues (ts/test/issues.test.ts)
# ---------------------------------------------------------------------------


def test_issue_12_transition_return_values():
    # successful transition returns True; halted transition returns False
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "plain", "from": "A", "to": "B"},
                {"name": "cancelled", "from": "A", "to": "X"},
            ],
        }
    )

    assert fsm.state == "A"
    assert fsm.fire("plain") is True
    assert fsm.state == "B"

    # fresh machine: fire "cancelled" with a halting hook
    fsm2 = Machine(
        {"init": "A", "transitions": [{"name": "cancelled", "from": "A", "to": "X"}]}
    )
    fsm2.observe("onBeforeCancelled", lambda ctx: False)
    assert fsm2.fire("cancelled") is False
    assert fsm2.state == "A"


def test_issue_64_double_wildcard_transition_does_not_change_state():
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step", "from": "*"},  # no to, no-op
            ],
        }
    )

    assert fsm.state == "none"
    assert fsm.fire("step") is True
    assert fsm.state == "none"
    assert fsm.fire("step") is True
    assert fsm.state == "none"
