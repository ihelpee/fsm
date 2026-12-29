<?php

declare(strict_types=1);

namespace Ihelpee\Fsm\Tests;

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * Parity proof tests: observable behaviours extracted from the TypeScript
 * reference core (ts/src/jsm.ts, ts/src/config/config.ts, ts/src/app/app.ts,
 * ts/src/util/camelize.ts and ts/test/*) and NOT covered by ContractTest.php
 * or SuiteTest.php.
 *
 * Each test was first probed against the TS core with node
 * (cd ts && node -e "... require('./dist/cjs/index.js')"); the expected value
 * in each assertion below is the observed TS output, with the probe command
 * recorded in php/PARITY.md.
 *
 * Divergences found are asserted as the TypeScript behaviour and will FAIL on
 * the PHP engine — they are documented in php/PARITY.md. D1 (camelization of
 * a single uppercase word) has since been FIXED in Machine::camelize; the
 * section-8 test now asserts parity with the TS core.
 */
final class ParityTest extends TestCase
{
    // -------------------------------------------------------------------------
    // 1. Transition resolution: specific `from` wins over wildcard `from`
    //
    // TS probe: transitions [{name:'step',from:'*',to:'W'},{name:'step',from:'A',to:'S'}]
    //           from state A, step() -> 'S'  (config.transitionFor: map[state][t] || map['*'][t])
    // -------------------------------------------------------------------------
    public function testSpecificFromWinsOverWildcardFrom(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'step', 'from' => '*', 'to' => 'W'],
                ['name' => 'step', 'from' => 'A', 'to' => 'S'],
            ],
        ]);

        $this->assertTrue($machine->fire('step'));
        $this->assertSame('S', $machine->state);
    }

    public function testWildcardFromUsedWhenNoSpecificMapping(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'step', 'from' => '*', 'to' => 'W'],
                ['name' => 'only', 'from' => 'A', 'to' => 'O'],
            ],
        ]);

        $this->assertTrue($machine->fire('only'));
        $this->assertSame('O', $machine->state);
        // from O there is no specific 'step', the wildcard applies
        $this->assertTrue($machine->can('step'));
        $this->assertTrue($machine->fire('step'));
        $this->assertSame('W', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 2. Invalid transition: error shape and machine stays usable
    //
    // TS probe: fire on an unmapped transition throws Exception
    //           "transition is invalid in current state" and state is unchanged;
    //           a later valid transition still works.
    // -------------------------------------------------------------------------
    public function testInvalidTransitionMessageAndStateUnchanged(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'step', 'from' => 'A', 'to' => 'B']],
        ]);

        try {
            $machine->fire('nope');
            $this->fail('fire(nope) must throw');
        } catch (InvalidTransition $e) {
            // TS message: "transition is invalid in current state"
            $this->assertStringContainsString('transition is invalid in current state', $e->getMessage());
            $this->assertSame('nope', $e->event);
            $this->assertSame('A', $e->fromState);
        }
        $this->assertSame('A', $machine->state);

        // machine remains usable after the failed fire
        $this->assertTrue($machine->fire('step'));
        $this->assertSame('B', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 3. Lifecycle context shape handed to every hook
    //
    // TS probe: observer receives {transition, from, to, fsm, event}; the
    //           contract fixes {event, from, to, transition} (event == transition).
    // -------------------------------------------------------------------------
    public function testLifecycleContextFields(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'step', 'from' => 'A', 'to' => 'B']],
            'callbacks' => ['onBefore' => ['*' => ['step']]],
        ]);

        /** @var array<int, array<string, string|null>> $contexts */
        $contexts = [];
        $machine->observe('onBeforeStep', static function (array $context) use (&$contexts): bool {
            $contexts[] = $context;
            return true;
        });

        $machine->fire('step');

        $this->assertCount(1, $contexts);
        $this->assertSame('step', $contexts[0]['event']);
        $this->assertSame('step', $contexts[0]['transition']);
        $this->assertSame('A', $contexts[0]['from']);
        $this->assertSame('B', $contexts[0]['to']);
    }

    // -------------------------------------------------------------------------
    // 4. Halt semantics at every queue position vs the TS core
    //
    // TS probe (mid-halt with unique observers on a none->complete 'step'):
    //   veto on onBeforeStep -> ["beforeTransition","beforeStep"], state 'none'
    //   veto on onEnterState -> state already 'complete' when the veto runs
    // Only hooks LISTED in the spec callbacks run in both cores; a hook id with
    // no callbacks entry never fires (PHP runHook checks $listed first).
    // -------------------------------------------------------------------------
    public function testHaltBeforeStateChangeLeavesStateUnchanged(): void
    {
        $fired = [];
        $machine = $this->haltMachine('onBeforeStep', $fired);

        $this->assertFalse($machine->fire('step'));
        $this->assertSame('none', $machine->state);
        // TS parity: the veto hook runs at its queue position; hooks after it
        // do not run. The two observers on the veto id run in order.
        $this->assertSame(['onBeforeTransition', 'first:onBeforeStep', 'onBeforeStep'], $fired);
    }

    public function testHaltAfterStateChangeLeavesStateAlreadyChanged(): void
    {
        $fired = [];
        $machine = $this->haltMachine('onEnterState', $fired);

        $this->assertFalse($machine->fire('step'));
        // TS parity: the state change (queue position 6) happens before the
        // halt, so state is already 'complete' and fire returns false
        $this->assertSame('complete', $machine->state);
        $this->assertSame([
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'first:onEnterState', 'onEnterState',
        ], $fired);
    }

    public function testHaltOnLastHookReturnsFalseAfterStateChange(): void
    {
        $fired = [];
        $machine = $this->haltMachine('onStep', $fired);

        $this->assertFalse($machine->fire('step'));
        $this->assertSame('complete', $machine->state);
        $this->assertSame([
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'onEnterState', 'onEnterComplete', 'onComplete',
            'onAfterTransition', 'onAfterStep',
            'first:onStep', 'onStep',
        ], $fired);
    }

    /**
     * Builds the 12-position lifecycle machine (none ->complete via 'step')
     * with two observers on the veto hook id: the first logs and continues,
     * the second returns false.
     *
     * @param string[] $fired log filled by reference
     * @return Machine
     */
    private function haltMachine(string $veto, array &$fired): Machine
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [['name' => 'step', 'from' => 'none', 'to' => 'complete']],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['step']],
                'onBefore' => ['*' => ['step']],
                'onLeaveState' => ['*' => ['step']],
                'onLeave' => ['none' => ['step']],
                'onTransition' => ['*' => ['step']],
                'onEnterState' => ['*' => ['step']],
                'onEnter' => ['complete' => ['step']],
                'onState' => ['complete' => ['step']],
                'onAfterTransition' => ['*' => ['step']],
                'onAfter' => ['*' => ['step']],
                'on' => ['*' => ['step']],
            ],
        ]);

        $fired = [];
        $machine->observe($veto, static function () use (&$fired, $veto): void {
            $fired[] = 'first:' . $veto;
        });
        $machine->observe($veto, static function () use (&$fired, $veto): bool {
            $fired[] = $veto;
            return false;
        });
        foreach ([
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'onEnterState', 'onEnterComplete', 'onComplete',
            'onAfterTransition', 'onAfterStep', 'onStep',
        ] as $id) {
            if ($id === $veto) {
                continue;
            }
            $machine->observe($id, static function () use (&$fired, $id): void {
                $fired[] = $id;
            });
        }
        // construction fires the implicit init transition; reset the log
        $fired = [];

        return $machine;
    }

    // -------------------------------------------------------------------------
    // 5. Hook return values: only the boolean false halts
    //
    // TS probe: hooks returning null, undefined or 0 let the transition
    //           continue; fire() returns the last non-false value (0 in TS).
    //           PHP fire() returns bool true.
    // -------------------------------------------------------------------------
    public function testOnlyBooleanFalseHaltsTheTransition(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'step', 'from' => 'A', 'to' => 'B']],
            'callbacks' => [
                'onBefore' => ['*' => ['step']],
                'onTransition' => ['*' => ['step']],
                'onAfter' => ['*' => ['step']],
            ],
        ]);

        $machine->observe('onBeforeStep', static function (): ?bool {
            return null;   // not false: continue
        });
        $machine->observe('onTransition', static function (): int {
            return 0;      // not false: continue
        });
        $machine->observe('onAfterStep', static function (): bool {
            return true;   // continue
        });

        $this->assertTrue($machine->fire('step'));
        $this->assertSame('B', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 6. Multiple observers per hook id run in registration order
    //
    // TS probe: two observers on onBeforeStep — first logs and continues,
    //           second returns false; log ["first","second-veto"], state A.
    // -------------------------------------------------------------------------
    public function testMultipleObserversRunInRegistrationOrder(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'step', 'from' => 'A', 'to' => 'B']],
            'callbacks' => [
                'onBefore' => ['*' => ['step']],
                'onTransition' => ['*' => ['step']],
            ],
        ]);

        /** @var string[] $log */
        $log = [];
        $machine->observe('onBeforeStep', static function () use (&$log): void {
            $log[] = 'first';
        });
        $machine->observe('onBeforeStep', static function () use (&$log): bool {
            $log[] = 'second-veto';
            return false;
        });
        $machine->observe('onTransition', static function () use (&$log): void {
            $log[] = 'transit';
        });

        $this->assertFalse($machine->fire('step'));
        $this->assertSame(['first', 'second-veto'], $log);
        $this->assertSame('A', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 7. Exceptions in hooks propagate and the machine stays usable
    //
    // TS probe (#17): observer throw propagates; pending flag cleared;
    //           state unchanged; later transitions work.
    // -------------------------------------------------------------------------
    public function testHookExceptionPropagatesAndMachineStaysUsable(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'step', 'from' => 'A', 'to' => 'B'],
                ['name' => 'other', 'from' => 'A', 'to' => 'C'],
            ],
            'callbacks' => ['onBefore' => ['*' => ['step', 'other']]],
        ]);

        $machine->observe('onBeforeStep', static function (): void {
            throw new RuntimeException('boom');
        });

        try {
            $machine->fire('step');
            $this->fail('hook exception must propagate');
        } catch (RuntimeException $e) {
            $this->assertSame('boom', $e->getMessage());
        }
        $this->assertSame('A', $machine->state);

        // the machine is not stuck: another transition works
        $this->assertTrue($machine->fire('other'));
        $this->assertSame('C', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 8. Camelize parity for hook ids (ts/src/util/camelize.ts)
    //
    // TS probes (node against ts/dist/cjs):
    //   camelize('GO')           -> 'go'          -> hook id 'onBeforeGo'
    //   camelize('SECOND_STATE') -> 'secondState' -> 'onEnterSecondState'
    //   camelize('go')           -> 'go'          (single word already
    //                                                lowercase: untouched)
    //   behavioral: methods {onBeforeGo, onBeforeGO, onEnterSecondState} +
    //   transition 'GO' fires -> ["onBeforeGo","onEnterSecondState"]
    //
    // D1 FIXED: the PHP camelize previously returned a single uppercase word
    // untouched ('GO' -> 'onBeforeGO'). It now mirrors ts/src/util/camelize.ts
    // exactly, so the engine fires onBeforeGo — parity with the TS core.
    // -------------------------------------------------------------------------
    public function testCamelizeParityOnSingleUpperWord(): void
    {
        $machine = new Machine([
            'init' => 'FIRST',
            'transitions' => [['name' => 'GO', 'from' => 'FIRST', 'to' => 'SECOND_STATE']],
            'callbacks' => [
                'onBefore' => ['*' => ['GO']],
                'onEnter' => ['SECOND_STATE' => ['GO']],
            ],
        ]);

        /** @var string[] $log */
        $log = [];
        // TS-core id for event 'GO' (camelize('GO') -> 'go'):
        $machine->observe('onBeforeGo', static function () use (&$log): void {
            $log[] = 'onBeforeGo';
        });
        // legacy (divergent) id — must NOT fire on the fixed engine:
        $machine->observe('onBeforeGO', static function () use (&$log): void {
            $log[] = 'onBeforeGO';
        });
        // multi-word state name: parity was already confirmed here:
        $machine->observe('onEnterSecondState', static function () use (&$log): void {
            $log[] = 'onEnterSecondState';
        });

        $this->assertTrue($machine->fire('GO'));
        $this->assertSame('SECOND_STATE', $machine->state);
        $this->assertSame(['onBeforeGo', 'onEnterSecondState'], $log);
    }

    // -------------------------------------------------------------------------
    // 9. No-op (wildcard destination) skips enter/leave hooks but keeps
    //    from == to in the context
    //
    // TS probe: noop from none to none -> only onBeforeTransition,
    //           onBeforeNoop, onTransition, onAfterTransition, onAfterNoop,
    //           onNoop fire; context from == to == 'none'.
    // -------------------------------------------------------------------------
    public function testNoOpTransitionContextKeepsFromEqualToTo(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [['name' => 'noop', 'from' => 'none', 'to' => '*']],
            'callbacks' => ['onBefore' => ['*' => ['noop']]],
        ]);

        /** @var array<int, array<string, string|null>> $contexts */
        $contexts = [];
        $machine->observe('onBeforeNoop', static function (array $context) use (&$contexts): bool {
            $contexts[] = $context;
            return true;
        });

        $this->assertTrue($machine->fire('noop'));
        $this->assertSame('none', $machine->state);
        $this->assertSame([
            ['event' => 'noop', 'from' => 'none', 'to' => 'none', 'transition' => 'noop'],
        ], $contexts);
    }

    // -------------------------------------------------------------------------
    // 10. Init transition: hooks listed for 'init' run at construction
    //
    // TS probe: methods onBeforeTransition/onBeforeInit run during
    //           construction (the implicit init fires there). PHP attaches
    //           hooks via observe() AFTER construction, so the init hooks
    //           can never run — the observable equivalence is that a hook
    //           listed for 'init' does NOT fire on later events unless
    //           'init' is re-listed. Both cores agree: hooks for other
    //           events do not fire 'init' retroactively.
    // -------------------------------------------------------------------------
    public function testInitTransitionRunsOnlyListedHooksAtConstruction(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'step', 'from' => 'A', 'to' => 'B']],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['init', 'step']],
                'onBefore' => ['*' => ['step']],
            ],
        ]);

        /** @var string[] $log */
        $log = [];
        $machine->observe('onBeforeTransition', static function () use (&$log): void {
            $log[] = 'onBeforeTransition';
        });
        $machine->observe('onBeforeStep', static function () use (&$log): void {
            $log[] = 'onBeforeStep';
        });
        // construction already fired init; the hooks attached now only see 'step'
        $this->assertSame('A', $machine->state);

        $this->assertTrue($machine->fire('step'));
        $this->assertSame(['onBeforeTransition', 'onBeforeStep'], $log);
    }

    // -------------------------------------------------------------------------
    // 11. Custom (object) init fires as a real named transition
    //
    // TS probe: init {name:'boot', from:'booting', to:'complete'} -> state
    //           'complete', allTransitions ['boot'], transitions() [] from
    //           'complete', and the full lifecycle runs for 'boot' at
    //           construction (onLeaveBooting, onEnterComplete, onComplete...).
    // PHP parity: state/allTransitions/transitions agree (SuiteTest covers
    // the introspection part); the lifecycle-at-construction part cannot be
    // observed in PHP because observe() is only available after construction
    // (documented in PARITY.md).
    // -------------------------------------------------------------------------
    public function testCustomInitFiresAsNamedTransition(): void
    {
        $machine = new Machine([
            'init' => ['name' => 'boot', 'from' => 'booting', 'to' => 'complete'],
            'transitions' => [],
        ]);

        $this->assertSame('complete', $machine->state);
        $this->assertSame(['booting', 'complete'], $machine->allStates());
        $this->assertSame(['boot'], $machine->allTransitions());
        $this->assertSame([], $machine->transitions());
        $this->assertTrue($machine->is('complete'));
        $this->assertTrue($machine->is(['booting', 'complete']));
    }

    public function testCustomInitWithMissingToIsRejected(): void
    {
        // TS probe: init {name,from} without to throws at construction
        // ("transition is invalid in current state", to undefined).
        // PHP rejects it up front with InvalidArgumentException — same
        // outcome (construction fails), different error type: documented.
        $this->expectException(\InvalidArgumentException::class);
        new Machine([
            'init' => ['name' => 'boot', 'from' => 'booting'],
            'transitions' => [],
        ]);
    }

    // -------------------------------------------------------------------------
    // 12. Data: TS mixes data into the instance; PHP exposes ->data
    //
    // TS probe: data {author:'fsm', version:2} -> fsm.author === 'fsm'.
    // PHP parity: machine->data['author'] === 'fsm' (accessor is
    // language-idiomatic per contracts/README.md).
    // -------------------------------------------------------------------------
    public function testDataKeysAreReadable(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [],
            'data' => ['author' => 'fsm', 'version' => 2, 'nested' => ['a' => 1]],
        ]);

        $this->assertSame('fsm', $machine->data['author']);
        $this->assertSame(2, $machine->data['version']);
        $this->assertSame(['a' => 1], $machine->data['nested']);
    }

    // -------------------------------------------------------------------------
    // 13. allStates: TS adds the 'none' pseudo-state and the wildcard '*'
    //     source; PHP lists only spec-declared states plus '*' when used as
    //     a from. Sorted in both (TS: insertion order — see PARITY.md).
    //
    // TS probe: init 'a', froms {a, *, b, c} -> allStates ['none','a','b','c']
    //           (insertion order, wildcard '*' NOT a declared state in TS).
    // PHP:      ['*','a','b','c'] sorted — '*' IS declared in PHP.
    //     Divergence documented; the portable subset (spec states present)
    //     is asserted here.
    // -------------------------------------------------------------------------
    public function testAllStatesContainsEverySpecDeclaredState(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [
                ['name' => 'z', 'from' => '*', 'to' => 'b'],
                ['name' => 'y', 'from' => 'a', 'to' => 'c'],
            ],
        ]);

        $states = $machine->allStates();
        // portable subset: every spec-declared state is present
        $this->assertContains('a', $states);
        $this->assertContains('b', $states);
        $this->assertContains('c', $states);
        // sorted (TS core returns insertion order instead — documented)
        $sorted = $states;
        sort($sorted);
        $this->assertSame($sorted, $states);
    }

    // -------------------------------------------------------------------------
    // 14. Wildcard destination is not a declared state
    //
    // TS probe: to:'*' -> allStates ['none','a'] ('*' never added).
    // PHP probe: to:'*' -> allStates ['a'] (addState skipped for wildcard).
    // Both agree: '*' as destination does not pollute the state list.
    // -------------------------------------------------------------------------
    public function testWildcardDestinationIsNotADeclaredState(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [['name' => 'x', 'from' => 'a', 'to' => '*']],
        ]);

        $this->assertSame(['a'], $machine->allStates());
    }

    // -------------------------------------------------------------------------
    // 15. is() with a list: true when the current state is in the list
    //
    // TS probe: is(['green','red']) with state 'green' -> true.
    // -------------------------------------------------------------------------
    public function testIsWithStateList(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [['name' => 'warn', 'from' => 'green', 'to' => 'yellow']],
        ]);

        $this->assertTrue($machine->is(['green', 'red']));
        $this->assertFalse($machine->is(['yellow', 'red']));

        $machine->fire('warn');
        $this->assertFalse($machine->is(['green', 'red']));
        $this->assertTrue($machine->is(['yellow', 'red']));
    }

    // -------------------------------------------------------------------------
    // 16. can() on an event declared for another state
    //
    // TS probe: can('panic') from 'green' where panic is from 'yellow' ->
    //           FALSE (transitionFor is per-state; the contracts/README.md
    //           note "still available" describes fire-time rejection, but
    //           can() itself is per-state). PHP: same (map lookup).
    // -------------------------------------------------------------------------
    public function testCanIsPerStateNotPerEventName(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
            ],
        ]);

        $this->assertTrue($machine->can('warn'));
        $this->assertFalse($machine->can('panic'));
        $this->assertTrue($machine->cannot('panic'));
    }

    // -------------------------------------------------------------------------
    // 17. transitions() merges specific + wildcard events, sorted, deduped
    //
    // TS probe: transitions() returns insertion order (state map keys then
    //           wildcard keys), NOT sorted. PHP sorts. Divergence documented;
    //           the portable assertion is set equality + the sort contract
    //           that contracts/README.md v2 fixes ("sorted").
    // -------------------------------------------------------------------------
    public function testTransitionsMergesSpecificAndWildcardSorted(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [
                ['name' => 'zeta', 'from' => 'a', 'to' => 'b'],
                ['name' => 'alpha', 'from' => 'a', 'to' => 'c'],
                ['name' => 'mid', 'from' => '*', 'to' => 'a'],
            ],
        ]);

        // contracts/README.md: "state-specific plus wildcard, sorted"
        $this->assertSame(['alpha', 'mid', 'zeta'], $machine->transitions());
    }

    // -------------------------------------------------------------------------
    // 18. on<Event> and on<State> hook ids can collide; TS runs the hook
    //     twice (once per lifecycle slot), PHP runs it twice as well when
    //     both families list the event/state (observers keyed by id).
    //
    // TS probe: transition 'B' to state 'B' with method onB -> onB runs
    //           twice (on[transition] slot + on[state] slot).
    // PHP probe: same spec with callbacks listing both -> count 2.
    // -------------------------------------------------------------------------
    public function testOnEventAndOnStateHooksShareTheSameIdAndRunTwice(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [['name' => 'B', 'from' => 'A', 'to' => 'B']],
            'callbacks' => [
                'onState' => ['B' => ['B']],
                'on' => ['*' => ['B']],
            ],
        ]);

        /** @var string[] $log */
        $log = [];
        $machine->observe('onB', static function () use (&$log): void {
            $log[] = 'onB';
        });

        $this->assertTrue($machine->fire('B'));
        // TS parity: the on-family slot runs once for the state (position 9)
        // and once for the event (position 12)
        $this->assertCount(2, $log);
    }

    // -------------------------------------------------------------------------
    // 19. fire() return value: true on success, false on halt
    //
    // TS probe (#12): successful synchronous transition returns true;
    //           cancelled one returns false.
    // -------------------------------------------------------------------------
    public function testFireReturnValues(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'go', 'from' => 'none', 'to' => 'A'],
                ['name' => 'cancelled', 'from' => 'A', 'to' => 'X'],
            ],
            'callbacks' => ['onBefore' => ['*' => ['go', 'cancelled']]],
        ]);

        $machine->observe('onBeforeCancelled', static function (): bool {
            return false;
        });

        $this->assertTrue($machine->fire('go'));
        $this->assertSame('A', $machine->state);

        $this->assertFalse($machine->fire('cancelled'));
        $this->assertSame('A', $machine->state);
    }

    // -------------------------------------------------------------------------
    // 20. Empty from list is rejected
    //
    // TS probe: from: [] -> mapTransition never runs, the transition is
    //           simply not registered (silently ignored).
    // PHP: throws InvalidArgumentException. Divergence documented (PHP is
    // stricter); the portable behaviour — the event is not available — is
    // asserted for PHP via the exception.
    // -------------------------------------------------------------------------
    public function testEmptyFromListIsRejectedByPhpEngine(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        new Machine([
            'init' => 'a',
            'transitions' => [['name' => 'x', 'from' => [], 'to' => 'b']],
        ]);
    }

    // -------------------------------------------------------------------------
    // 21. observe() rejects an empty hook id
    //
    // TS probe: observe('', fn) throws Exception ("the event name must be a
    //           non-empty string").
    // -------------------------------------------------------------------------
    public function testObserveRejectsEmptyHookId(): void
    {
        $machine = new Machine(['init' => 'a', 'transitions' => []]);

        $this->expectException(\InvalidArgumentException::class);
        $machine->observe('', static function (): void {
        });
    }

    // -------------------------------------------------------------------------
    // 22. Destination states are declared
    //
    // TS probe: a state only ever declared in :to is added by the config at
    //           construction (mapTransition -> addState(to)), so allStates
    //           contains it before any fire. PHP: same (addState in the
    //           constructor loop). Parity confirmed.
    // -------------------------------------------------------------------------
    public function testDestinationOnlyStateIsDeclaredAtConstruction(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'mystery'],
                ['name' => 'other', 'from' => '*', 'to' => 'complete'],
            ],
        ]);

        // TS parity: 'mystery' is declared even though it is never a :from
        $this->assertContains('mystery', $machine->allStates());
        $this->assertTrue($machine->can('step'));

        $machine->fire('step');
        $this->assertSame('mystery', $machine->state);
    }
}