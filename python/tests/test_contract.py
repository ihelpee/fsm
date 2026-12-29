"""Contract v2 runner: reads spec/examples/*.json and asserts the shared
behaviour documented in contracts/README.md."""

import json
from pathlib import Path

import pytest

from ihelpee_fsm import InvalidTransition, Machine

EXAMPLES = Path(__file__).parent.parent.parent / "spec" / "examples"


def load_fixtures():
    fixtures = []
    for path in sorted(EXAMPLES.glob("*.json")):
        with open(path) as f:
            fixtures.append((path.stem, json.load(f)))
    assert fixtures, "no fixtures found"
    return fixtures


FIXTURES = load_fixtures()


def build(fixture):
    return Machine(fixture["spec"])


def setup(machine, events):
    for event in events:
        assert machine.fire(event), f"setup event {event} failed"


def all_hook_ids(fixture):
    ids = set()
    for case in fixture["expect"].get("lifecycle", []):
        ids.update(case["order"])
    for case in fixture["expect"].get("halted", []):
        ids.add(case["veto"])
        ids.update(case["notRun"])
    return sorted(ids)


@pytest.mark.parametrize("name,fixture", FIXTURES, ids=[n for n, _ in FIXTURES])
def test_contract(name, fixture):
    expect = fixture["expect"]

    # initial state
    machine = build(fixture)
    assert machine.state == expect["initialState"]

    # data
    if "data" in expect:
        machine = build(fixture)
        for key, value in expect["data"].items():
            assert machine.data[key] == value, f"{name}: data[{key}]"

    for i, case in enumerate(expect["cases"]):
        machine = build(fixture)
        setup(machine, case["setup"])
        assert machine.can(case["event"]), f"{name} case {i}: can({case['event']}) is False"
        assert machine.fire(case["event"])
        assert machine.state == case["to"], f"{name} case {i}: state"

    for i, case in enumerate(expect["invalid"]):
        machine = build(fixture)
        setup(machine, case["setup"])
        with pytest.raises(InvalidTransition):
            machine.fire(case["event"])
        assert machine.state == case["state"], f"{name} invalid {i}: state unchanged"
        if case["event"] == "nonexistent":
            assert machine.cannot(case["event"])

    lifecycle = expect.get("lifecycle", [])
    halted = expect.get("halted", [])
    if lifecycle or halted:
        ids = all_hook_ids(fixture)

        for i, case in enumerate(lifecycle):
            machine = build(fixture)
            fired = []

            def make_logger(hook_id):
                def logger(ctx):
                    fired.append(hook_id)

                return logger

            for hook_id in ids:
                machine.observe(hook_id, make_logger(hook_id))
            setup(machine, case["setup"])
            fired.clear()
            assert machine.fire(case["event"])
            assert fired == case["order"], f"{name} lifecycle {i}: {fired} != {case['order']}"

        for i, case in enumerate(halted):
            machine = build(fixture)
            fired = []

            def make_veto(hook_id, veto_id):
                def hook(ctx):
                    fired.append(hook_id)
                    if hook_id == veto_id:
                        return False

                return hook

            for hook_id in ids:
                machine.observe(hook_id, make_veto(hook_id, case["veto"]))
            setup(machine, case["setup"])
            fired.clear()
            assert machine.fire(case["event"]) is False, f"{name} halted {i}: fire returned True"
            assert machine.state == case["state"], f"{name} halted {i}: state"
            for hook_id in case["notRun"]:
                assert hook_id not in fired, f"{name} halted {i}: {hook_id} ran despite veto"

    # github issue #17: exceptions raised inside lifecycle hooks propagate
    # to the caller (not swallowed). Before the state-change step the state
    # is unchanged; after it, the state has already changed.
    for i, case in enumerate(expect.get("exceptions", [])):
        machine = build(fixture)

        def boom(ctx):
            raise RuntimeError("boom")

        machine.observe(case["hook"], boom)
        setup(machine, case["setup"])
        with pytest.raises(RuntimeError):
            machine.fire(case["event"])
        assert machine.state == case["state"], f"{name} exception {i}: state"

    # Introspection surface (contract v2). Each case builds the machine, runs
    # the setup events, then asserts can()/is()/transitions()/all_states()/
    # all_transitions().
    #
    # Ordering + content parity note (decided here, documented): the TS core
    # returns transitions()/all_states()/all_transitions() in DECLARATION
    # order and includes the 'none' pseudo-state plus the implicit 'init'
    # transition. These ports sort + dedup (see test_transitions_sorted below)
    # and, per the documented parity decisions (#20/#29 — shared with Go/Ruby),
    # never report 'none' or the implicit 'init'. So we compare as SETS
    # (order-insensitive) and drop those two implicit items from the expected
    # side before comparing all_states()/all_transitions().
    for i, case in enumerate(expect.get("introspection", [])):
        machine = build(fixture)
        setup(machine, case["setup"])

        # can(): exact bool per event; unknown events never raise (false).
        for event, expected in case["can"].items():
            assert machine.can(event) is expected, (
                f"{name} introspection {i}: can({event})"
            )

        # is(): a target prefixed with 'list-' is a membership check over the
        # states after the prefix (internal separator '-'); a plain target is
        # an equality check. is_state() accepts both str and list.
        for target, expected in case["is"].items():
            if target.startswith("list-"):
                result = machine.is_state(target[len("list-"):].split("-"))
            else:
                result = machine.is_state(target)
            assert result is expected, f"{name} introspection {i}: is({target})"

        assert set(machine.transitions()) == set(case["transitions"]), (
            f"{name} introspection {i}: transitions"
        )
        expected_states = set(case["allStates"]) - {"none"}
        assert set(machine.all_states()) == expected_states, (
            f"{name} introspection {i}: all_states"
        )
        expected_trans = set(case["allTransitions"]) - {"init"}
        assert set(machine.all_transitions()) == expected_trans, (
            f"{name} introspection {i}: all_transitions"
        )

    # github issue #19: two machines built from the same spec are independent
    # — firing an event on one must not change the other's state.
    if expect.get("independentInstances"):
        first = build(fixture)
        second = build(fixture)
        state_before = second.state
        fired = False
        for transition in fixture["spec"]["transitions"]:
            event = transition["name"]
            if first.can(event):
                first.fire(event)
                fired = True
                break
        assert fired, f"{name}: no fireable event found for independence check"
        assert second.state == state_before, (
            f"{name}: instances are not independent (issue #19)"
        )


def test_transitions_sorted():
    machine = Machine(
        {
            "init": "a",
            "transitions": [
                {"name": "zeta", "from": "a", "to": "b"},
                {"name": "alpha", "from": "a", "to": "c"},
                {"name": "mid", "from": "*", "to": "a"},
            ],
        }
    )
    assert machine.transitions() == ["alpha", "mid", "zeta"]


def test_invalid_spec():
    with pytest.raises(ValueError):
        Machine({"init": "", "transitions": []})
    with pytest.raises(ValueError):
        Machine(
            {
                "init": "a",
                "transitions": [{"name": "x", "from": "a", "to": ""}],
            }
        )
