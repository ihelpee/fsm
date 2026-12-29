"""Parity proof tests: Python engine (ihelpee_fsm) vs the TypeScript
reference core (ts/src), observed through ts/dist/cjs with node.

Method
------
Every behaviour below was FIRST probed against the TS core with
`node -e "... require('./dist/cjs/index.js')"` (probes labelled P1..P59
in the comments and in PARITY.md), then asserted on the Python engine.

Verdict legend
--------------
- Plain passing test ................. parity proven (both sides agree);
- @pytest.mark.xfail .................. real divergence: the test asserts
  the TS-observed behaviour, which Python does NOT exhibit. The test is
  expected to fail (xfail); if the engine is ever fixed it flips to xpass
  and the marker should be removed. Divergences are documented in
  PARITY.md, never silently corrected here;
- Comments citing "contract" ......... where the TS core and the shared
  contract (contracts/README.md) disagree, Python follows the contract;
  the TS evidence is recorded so the divergence is visible on both sides.

These tests never modify production code or the existing test files.
"""

import pytest

from ihelpee_fsm import InvalidTransition, Machine


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------


def observe_all(machine, hook_ids):
    """Registers a logging hook per id and returns the log list."""
    log = []

    def make(hook_id):
        def hook(ctx):
            log.append(hook_id)

        return hook

    for hook_id in hook_ids:
        machine.observe(hook_id, make(hook_id))
    return log


# The full 12-position lifecycle queue of the TS core (ts/src/jsm.ts transit()
# lines 232-245: 11 hook steps + doTransit at position 6), observed by probe
# P4/P9/P10/P23 with node against dist/cjs.
FULL_QUEUE = [
    "onBeforeTransition",
    "onBeforeStep",
    "onLeaveState",
    "onLeaveNone",
    "onTransition",
    # doTransit (state change) happens here, between onTransition and
    # onEnterState — TS probe P5: veto on onEnterState leaves state=complete
    "onEnterState",
    "onEnterComplete",
    "onComplete",
    "onAfterTransition",
    "onAfterStep",
    "onStep",
]


# ---------------------------------------------------------------------------
# 1. transition resolution
# ---------------------------------------------------------------------------


def test_state_specific_mapping_wins_over_wildcard():
    # TS probe P58 (node): map[state] beats map[wildcard] — from state 'a'
    # with both eat:a->b and eat:*->a declared, firing eat lands on 'b'.
    fsm = Machine(
        {
            "init": "a",
            "transitions": [
                {"name": "eat", "from": "a", "to": "b"},
                {"name": "eat", "from": "*", "to": "a"},
            ],
        }
    )
    assert fsm.fire("eat") is True
    assert fsm.state == "b"


def test_wildcard_from_resolves_from_every_state():
    # TS probe (wildcards.test.ts origin, re-probed P27): from '*' (or a
    # missing from) registers the event for every state.
    fsm = Machine(
        {
            "init": "stopped",
            "transitions": [
                {"name": "prepare", "from": "stopped", "to": "ready"},
                {"name": "start", "from": "ready", "to": "running"},
                {"name": "stop", "from": "*", "to": "stopped"},
            ],
        }
    )
    fsm.fire("prepare")
    assert fsm.can("stop")
    fsm.fire("stop")
    assert fsm.state == "stopped"
    fsm.fire("prepare")
    fsm.fire("start")
    assert fsm.can("stop")  # wildcard available from 'running' too


def test_missing_from_is_wildcard():
    # TS config.ts configureTransitions: from defaults to wildcard when
    # absent (probe P27: {name:'s',to:'B'} available from init state 'A').
    fsm = Machine({"init": "A", "transitions": [{"name": "s", "to": "B"}]})
    assert fsm.can("s")
    assert fsm.fire("s") is True
    assert fsm.state == "B"


def test_missing_to_is_noop_wildcard_destination():
    # TS probe P28: {name:'noop'} with no to → to = wildcard sentinel →
    # seek() returns the current state; can()=true, fire()=true, state kept.
    fsm = Machine({"init": "A", "transitions": [{"name": "noop"}]})
    assert fsm.can("noop")
    assert fsm.fire("noop") is True
    assert fsm.state == "A"


def test_to_wildcard_string_is_noop():
    # TS probe P55: to:'*' resolves via the wildcard sentinel to the current
    # state (jsm.ts seek(): to === wildcard → this.state).
    fsm = Machine({"init": "A", "transitions": [{"name": "stay", "from": "A", "to": "*"}]})
    assert fsm.can("stay")
    assert fsm.fire("stay") is True
    assert fsm.state == "A"


def test_destination_state_is_registered_even_if_never_a_from():
    # TS transit() line 219: config.addState(to) runs before the lifecycle,
    # so a state that only appears as :to becomes known (probe P27: 'B' in
    # allStates after declaration; TS also adds it at fire time).
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step", "from": "none", "to": "mystery"},
                {"name": "other", "from": "*", "to": "complete"},
            ],
        }
    )
    assert "mystery" in fsm.all_states()
    fsm.fire("step")
    assert fsm.state == "mystery"
    assert "complete" in fsm.all_states()


# ---------------------------------------------------------------------------
# 2. can / cannot
# ---------------------------------------------------------------------------


def test_can_is_true_for_noop_transitions():
    # TS probe P38: can('stay') is true even though the transition is a no-op.
    fsm = Machine({"init": "A", "transitions": [{"name": "stay", "from": "A"}]})
    assert fsm.can("stay") is True
    assert fsm.cannot("stay") is False


def test_can_is_false_for_unknown_and_other_state_events():
    # TS probe P39/P40: unknown event → false; event declared only for
    # another state → false from the current state (contract v2: availability
    # is per current-state mapping + wildcard).
    fsm = Machine(
        {
            "init": "A",
            "transitions": [
                {"name": "s", "from": "A", "to": "B"},
                {"name": "t", "from": "B", "to": "C"},
            ],
        }
    )
    assert fsm.can("s") is True
    assert fsm.can("t") is False
    assert fsm.can("unknown") is False
    assert fsm.cannot("t") is True
    assert fsm.cannot("unknown") is True


# ---------------------------------------------------------------------------
# 3. fire: invalid transitions
# ---------------------------------------------------------------------------


def test_invalid_transition_raises_and_state_unchanged():
    # TS errors.test.ts / probe: firing an event with no mapping throws
    # Exception("transition is invalid in current state") and the state does
    # not change. Python raises InvalidTransition with event/from_state.
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step1", "from": "none", "to": "A"},
                {"name": "step2", "from": "A", "to": "B"},
            ],
        }
    )
    with pytest.raises(InvalidTransition) as exc:
        fsm.fire("step2")
    assert exc.value.event == "step2"
    assert exc.value.from_state == "none"
    assert fsm.state == "none"


def test_fire_after_invalid_transition_still_works():
    # TS: a rejected fire leaves no pending/stuck flag (transit() checks
    # `!to` before beginTransit). Python: same — no flag is set on rejection.
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step1", "from": "none", "to": "A"},
                {"name": "step2", "from": "A", "to": "B"},
            ],
        }
    )
    with pytest.raises(InvalidTransition):
        fsm.fire("step2")
    assert fsm.fire("step1") is True
    assert fsm.state == "A"


# ---------------------------------------------------------------------------
# 4. lifecycle: the 12-position queue
# ---------------------------------------------------------------------------


def test_full_lifecycle_queue_order_matches_ts():
    # TS probes P5/P9/P10/P23 (node, dist/cjs): for step none->complete the
    # full order is the 11 hook ids below with doTransit between
    # onTransition and onEnterState.
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    log = observe_all(fsm, FULL_QUEUE)
    assert fsm.fire("step") is True
    # every registered hook fires, in queue order (onStep is the last step)
    assert log == FULL_QUEUE


def test_halt_before_state_change_keeps_state():
    # TS probe P5: veto at onLeaveNone / onTransition → fire returns false,
    # state stays 'none' (doTransit has not run yet).
    for veto in ("onLeaveNone", "onTransition"):
        fsm = Machine(
            {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
        )
        log = []

        def make_veto(hook_id, veto=veto):
            def hook(ctx):
                log.append(hook_id)
                if hook_id == veto:
                    return False

            return hook

        for hook_id in FULL_QUEUE:
            fsm.observe(hook_id, make_veto(hook_id))

        assert fsm.fire("step") is False
        assert fsm.state == "none"
        assert log == FULL_QUEUE[: FULL_QUEUE.index(veto) + 1]


def test_halt_after_state_change_state_already_changed():
    # TS probe P5: doTransit runs BEFORE onEnterState, so a veto at
    # onEnterState / onEnterComplete / onComplete / onAfterTransition leaves
    # state='complete' while fire returns false.
    for veto in ("onEnterState", "onEnterComplete", "onComplete", "onAfterTransition"):
        fsm = Machine(
            {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
        )
        log = []

        def make_veto(hook_id, veto=veto):
            def hook(ctx):
                log.append(hook_id)
                if hook_id == veto:
                    return False

            return hook

        for hook_id in FULL_QUEUE:
            fsm.observe(hook_id, make_veto(hook_id))

        assert fsm.fire("step") is False, veto
        assert fsm.state == "complete", veto
        assert log == FULL_QUEUE[: FULL_QUEUE.index(veto) + 1], veto


def test_halt_returns_false_not_the_hook_value():
    # TS probe P33: veto at onBeforeTransition → fire returns exactly false.
    # Python: fire returns False (bool) whenever any hook halts.
    fsm = Machine({"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]})
    fsm.observe("onBeforeTransition", lambda ctx: False)
    result = fsm.fire("step")
    assert result is False
    assert fsm.state == "none"


def test_noop_transition_skips_enter_leave_steps():
    # TS probe P9: from == to → only the always-steps run:
    # onBeforeTransition, onBeforeNoop, onTransition, onAfterTransition,
    # onAfterNoop, onNoop. No onLeave*/onEnter*/on<state>.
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
    assert fsm.fire("noop") is True
    assert fsm.state == "none"
    assert log == [
        "onBeforeTransition", "onBeforeNoop", "onTransition",
        "onAfterTransition", "onAfterNoop", "onNoop",
    ]


def test_exceptions_in_hooks_propagate_and_do_not_stick():
    # TS issue #17 + jsm.ts failTransit: a throwing observer propagates and
    # the pending flag is cleared, so the machine is not stuck. Python: the
    # exception propagates and a subsequent fire works normally.
    fsm = Machine(
        {
            "init": "none",
            "transitions": [
                {"name": "step", "from": "none", "to": "complete"},
                {"name": "other", "from": "none", "to": "other"},
            ],
        }
    )

    def boom(ctx):
        raise RuntimeError("oops")

    fsm.observe("onTransition", boom)
    with pytest.raises(RuntimeError, match="oops"):
        fsm.fire("step")
    assert fsm.state == "none"

    # machine still usable: remove the throwing hook by rebuilding the log
    fsm._hooks["onTransition"] = []
    assert fsm.fire("other") is True
    assert fsm.state == "other"


# ---------------------------------------------------------------------------
# 5. camelization of hook ids
# ---------------------------------------------------------------------------


def test_hook_ids_camelized_like_ts_core():
    # TS probes P7/P19/P47: 'SECOND_STATE' → onBeforeSecondState;
    # 'has-dash' → onLeaveHasDash; 'UNDER_score' → onEnterUnderScore.
    # camelize(): split on [_-], lowercase first word, capitalize+lowercase
    # the rest.
    fsm = Machine(
        {
            "init": "has-dash",
            "transitions": [
                {"name": "SECOND_STATE", "from": "has-dash", "to": "UNDER_score"},
            ],
        }
    )
    log = observe_all(
        fsm,
        [
            "onBeforeTransition", "onBeforeSecondState",
            "onLeaveState", "onLeaveHasDash",
            "onTransition",
            "onEnterState", "onEnterUnderScore",
            "onAfterTransition",
        ],
    )
    assert fsm.fire("SECOND_STATE") is True
    assert fsm.state == "UNDER_score"
    assert log == [
        "onBeforeTransition", "onBeforeSecondState",
        "onLeaveState", "onLeaveHasDash",
        "onTransition",
        "onEnterState", "onEnterUnderScore",
        "onAfterTransition",
    ]


# ---------------------------------------------------------------------------
# 6. data
# ---------------------------------------------------------------------------


def test_data_readable_and_mutable():
    # TS probe P8/P21: spec data is mixed into the instance and mutations
    # persist. Python idiom: machine.data dict (contract v2 allows
    # language-idiomatic accessors).
    fsm = Machine(
        {
            "init": "A",
            "transitions": [{"name": "s", "from": "A", "to": "B"}],
            "data": {"value": 42, "name": "fsm"},
        }
    )
    assert fsm.data["value"] == 42
    assert fsm.data["name"] == "fsm"
    fsm.data["value"] = 99
    assert fsm.data["value"] == 99
    fsm.fire("s")
    assert fsm.data["value"] == 99


# ---------------------------------------------------------------------------
# 7. custom init transition (construction-time lifecycle)
# ---------------------------------------------------------------------------


def test_custom_init_transition_runs_full_lifecycle_in_order():
    # TS probe P51: init {name:'do-boot', from:'booting', to:'ready'} fires
    # the full camelized lifecycle at construction, in queue order.
    order = []

    def hook(name):
        def run(ctx):
            order.append(name)

        return run

    Machine(
        {"init": {"name": "do-boot", "from": "booting", "to": "ready"}},
        hooks={
            "onBeforeTransition": hook("onBeforeTransition"),
            "onBeforeDoBoot": hook("onBeforeDoBoot"),
            "onLeaveState": hook("onLeaveState"),
            "onLeaveBooting": hook("onLeaveBooting"),
            "onTransition": hook("onTransition"),
            "onEnterState": hook("onEnterState"),
            "onEnterReady": hook("onEnterReady"),
            "onReady": hook("onReady"),
            "onAfterTransition": hook("onAfterTransition"),
            "onAfterDoBoot": hook("onAfterDoBoot"),
            "onDoBoot": hook("onDoBoot"),
        },
    )
    assert order == [
        "onBeforeTransition", "onBeforeDoBoot",
        "onLeaveState", "onLeaveBooting",
        "onTransition",
        "onEnterState", "onEnterReady", "onReady",
        "onAfterTransition", "onAfterDoBoot", "onDoBoot",
    ]


# ---------------------------------------------------------------------------
# 8. documented divergences and known gaps (xfail = TS-observed behaviour)
# ---------------------------------------------------------------------------


@pytest.mark.xfail(
    reason=(
        "DOCUMENTED DIVERGENCE (ihelpee_fsm __init__ docstring + SUITE.md): the TS "
        "core always fires an implicit init transition none-><init> at construction "
        "(probe P2/P29: construction lifecycle onBeforeTransition...onInit runs, "
        "'none' joins allStates, 'init' joins allTransitions). The Python port "
        "requires an explicit init and runs no implicit lifecycle — a deliberate "
        "parity decision shared with the Go/Ruby ports."
    )
)
def test_ts_implicit_init_lifecycle_at_construction():
    # TS probe P2 (node): with init:'A' the construction already fires
    # none->A with the full lifecycle. Python does not (documented).
    order = []

    def hook(name):
        def run(ctx):
            order.append(name)

        return run

    Machine(
        {"init": "A", "transitions": [{"name": "s", "from": "A", "to": "B"}]},
        hooks={
            "onBeforeTransition": hook("onBeforeTransition"),
            "onBeforeInit": hook("onBeforeInit"),
            "onLeaveState": hook("onLeaveState"),
            "onLeaveNone": hook("onLeaveNone"),
            "onTransition": hook("onTransition"),
            "onEnterState": hook("onEnterState"),
            "onEnterA": hook("onEnterA"),
            "onAfterTransition": hook("onAfterTransition"),
            "onAfterInit": hook("onAfterInit"),
        },
    )
    # TS-observed: the implicit init lifecycle fired during construction.
    assert order == [
        "onBeforeTransition", "onBeforeInit",
        "onLeaveState", "onLeaveNone",
        "onTransition",
        "onEnterState", "onEnterA",
        "onAfterTransition", "onAfterInit",
    ]


def test_all_states_includes_init_state_even_when_never_a_from():
    # Formerly an xfail recording real divergence D1 (PARITY.md #21); the
    # engine was fixed, so this is now a positive parity test (kept in this
    # section for history).
    # TS probe P27 (node, dist/cjs): allStates() = ['none', 'A', 'B'] for
    # init:'A', transitions:[{name:'s',to:'B'}] — the implicit init
    # transition none->A registers 'A' (config.ts mapTransition -> addState(to)).
    # PARITY FIX (D1): Python now registers the plain-string init state at
    # construction, so 'A' is always declared. The 'none' entry is the
    # documented implicit-init exclusion (divergence #20): Python has no
    # implicit 'none' pseudo-state, so the expected list is ['A', 'B'].
    fsm = Machine({"init": "A", "transitions": [{"name": "s", "to": "B"}]})
    assert fsm.state == "A"
    assert fsm.all_states() == ["A", "B"]

    # P27c (node): init-only machine, no transitions — TS allStates
    # ['none', 'A']; Python parity: ['A'].
    fsm = Machine({"init": "A"})
    assert fsm.all_states() == ["A"]

    # P27d (node): dict init {name, to} without from — TS allStates
    # ['none', 'A', 'B']; Python parity: destination 'A' declared, 'none'
    # kept only because the dict-init path defaults from to 'none'
    # (existing documented behaviour, test_construction_with_init_transition_without_from).
    fsm = Machine(
        {"init": {"name": "boot", "to": "A"}, "transitions": [{"name": "s", "to": "B"}]}
    )
    assert fsm.all_states() == ["A", "B", "none"]


@pytest.mark.xfail(
    reason=(
        "MINOR DIVERGENCE: TS transitions() returns the raw concat of "
        "map[state] keys + map[wildcard] keys, so an event declared for both the "
        "current state and '*' appears twice (probe P58 (node): ['eat','eat']). "
        "Python deduplicates via a set (['eat']). The contract does not mandate "
        "either shape; Python's dedup is the safer reading. Evidence on both "
        "sides recorded here and in PARITY.md; not corrected."
    )
)
def test_ts_transitions_lists_wildcard_duplicate():
    # TS probe P58: new SM({init:'a', transitions:[{name:'eat',from:'a',to:'b'},
    # {name:'eat',from:'*',to:'a'}]}).transitions() === ['eat','eat'].
    fsm = Machine(
        {
            "init": "a",
            "transitions": [
                {"name": "eat", "from": "a", "to": "b"},
                {"name": "eat", "from": "*", "to": "a"},
            ],
        }
    )
    assert fsm.transitions() == ["eat", "eat"]


# ---------------------------------------------------------------------------
# 9. intentional contract-following divergences (TS evidence recorded)
# ---------------------------------------------------------------------------


def test_transitions_are_sorted_per_contract():
    # TS probe P30 (node): transitions() returns DECLARATION order
    # (['zeta','alpha','mid']), not sorted — the TS core does not follow its
    # own contract README ("sorted"). Python follows the contract: sorted.
    # Verdict recorded in PARITY.md; Python behaviour asserted here.
    fsm = Machine(
        {
            "init": "a",
            "transitions": [
                {"name": "zeta", "from": "a", "to": "b"},
                {"name": "alpha", "from": "a", "to": "c"},
                {"name": "mid", "from": "*", "to": "a"},
            ],
        }
    )
    assert fsm.transitions() == ["alpha", "mid", "zeta"]
    assert fsm.all_transitions() == ["alpha", "mid", "zeta"]
    assert fsm.all_states() == ["a", "b", "c"]


def test_fire_returns_bool_not_last_observer_value():
    # TS probe P31b/P34 (node): fire() propagates the LAST observer's return
    # value (onStep returning 42 → fire() === 42; returning 0 → fire() === 0).
    # The contract README says fire returns true/false; Python follows the
    # contract: always a bool. TS evidence recorded in PARITY.md.
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    fsm.observe("onStep", lambda ctx: 42)
    assert fsm.fire("step") is True

    fsm2 = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    fsm2.observe("onStep", lambda ctx: 0)
    assert fsm2.fire("step") is True  # 0 is falsy but is not False → no halt


def test_lifecycle_context_matches_contract_shape():
    # TS probe P22/P53 (node): ctx has keys {transition, from, to, fsm, event}
    # and ctx.event MUTATES to the queue step name per hook (onTransition saw
    # event='onTransition'), while ctx.transition stays the event fired.
    # The contract README says {event, from, to, transition} with
    # event/transition = the event fired. Python follows the contract exactly
    # (no fsm key, constant event). TS evidence recorded in PARITY.md.
    fsm = Machine(
        {"init": "none", "transitions": [{"name": "step", "from": "none", "to": "complete"}]}
    )
    seen = []
    for hook_id in ("onBeforeTransition", "onBeforeStep", "onTransition", "onAfterTransition", "onStep"):
        fsm.observe(hook_id, (lambda h: lambda ctx: seen.append((h, dict(ctx))))(hook_id))

    assert fsm.fire("step") is True
    for hook_id, ctx in seen:
        assert ctx == {
            "event": "step",
            "from": "none",
            "to": "complete",
            "transition": "step",
        }, hook_id


def test_is_state_accepts_string_and_list():
    # TS is() accepts a string OR an array (jsm.ts line 49). Probes
    # (node, init 'green'): is(['green','yellow'])=True, is(['red'])=False,
    # is('green')=True, is([])=False. Python adaptation: Union[str,
    # Iterable[str]] with membership semantics (same style as Ruby).
    fsm = Machine(
        {
            "init": "green",
            "transitions": [
                {"name": "warn", "from": "green", "to": "yellow"},
                {"name": "panic", "from": "yellow", "to": "red"},
            ],
        }
    )
    assert fsm.is_state("green") is True
    assert fsm.is_state("yellow") is False
    assert fsm.is_state(["green", "yellow"]) is True
    assert fsm.is_state(["red"]) is False
    assert fsm.is_state([]) is False
    fsm.fire("warn")
    assert fsm.is_state("yellow") is True
    assert fsm.is_state(["yellow", "green"]) is True
    assert fsm.is_state(["green"]) is False