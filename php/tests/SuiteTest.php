<?php

declare(strict_types=1);

namespace Ihelpee\Fsm\Tests;

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * Portable suite (tier 1 of contracts/SUITE.md): the behaviour tests that
 * every language implementation must pass, ported from the TypeScript origin
 * suite (ts/test/wildcards.test.ts, transitions.test.ts, lifecycle.test.ts,
 * introspection.test.ts, errors.test.ts, issues.test.ts).
 *
 * Parity notes (documented per SUITE.md "Adding a behaviour test"):
 *
 * - the TypeScript core injects a 'none' pseudo-state and an 'init' entry in
 *   allTransitions(); the PHP engine exposes only spec-declared states and
 *   events, so tests here declare 'none' explicitly in the spec when the
 *   origin test relied on it;
 * - methods (fsm.step()) become fire('step'): PHP has no dynamic dispatch;
 * - factory/data-function semantics (issues #19) are TypeScript-only and are
 *   not ported; async/promise lifecycle tests are out of contract scope;
 * - camelization: hook ids camelize their target like the TypeScript core
 *   (dash/underscore names), so 'do-with-dash' observes as onBeforeDoWithDash.
 */
final class SuiteTest extends TestCase
{
    /**
     * Registers a logging observer for every hook id in $hookIds, appending
     * the id to $fired.
     *
     * @param string[] $hookIds
     * @param string[] $fired
     */
    private static function logHooks(Machine $machine, array $hookIds, array &$fired): void
    {
        foreach ($hookIds as $id) {
            $machine->observe($id, static function () use (&$fired, $id): void {
                $fired[] = $id;
            });
        }
    }

    // -------------------------------------------------------------------------
    // wildcards (ts/test/wildcards.test.ts)
    // -------------------------------------------------------------------------

    public function testWildcardFromAllowsTransitionFromAnyState(): void
    {
        $machine = new Machine([
            'init' => 'stopped',
            'transitions' => [
                ['name' => 'prepare', 'from' => 'stopped', 'to' => 'ready'],
                ['name' => 'start', 'from' => 'ready', 'to' => 'running'],
                ['name' => 'resume', 'from' => 'paused', 'to' => 'running'],
                ['name' => 'pause', 'from' => 'running', 'to' => 'paused'],
                ['name' => 'stop', 'from' => '*', 'to' => 'stopped'],
            ],
        ]);

        $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('start');   $this->assertSame('running', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('start');   $this->assertSame('running', $machine->state);
        $machine->fire('pause');   $this->assertSame('paused', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);
        // stopping from the stopped state is still allowed (wildcard)
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);

        // the wildcard transition is always available
        $this->assertSame(['prepare', 'stop'], $machine->transitions());
        $machine->fire('prepare');
        $this->assertSame(['start', 'stop'], $machine->transitions());
        $machine->fire('start');
        $this->assertSame(['pause', 'stop'], $machine->transitions());
        $machine->fire('stop');
        $this->assertSame(['prepare', 'stop'], $machine->transitions());
    }

    public function testMissingFromAllowsTransitionFromAnyState(): void
    {
        $machine = new Machine([
            'init' => 'stopped',
            'transitions' => [
                ['name' => 'prepare', 'from' => 'stopped', 'to' => 'ready'],
                ['name' => 'start', 'from' => 'ready', 'to' => 'running'],
                ['name' => 'resume', 'from' => 'paused', 'to' => 'running'],
                ['name' => 'pause', 'from' => 'running', 'to' => 'paused'],
                // 'from' omitted entirely: behaves as the wildcard '*'
                ['name' => 'stop', 'to' => 'stopped'],
            ],
        ]);

        $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('start');   $this->assertSame('running', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);

        $machine->fire('prepare'); $this->assertSame('ready', $machine->state);
        $machine->fire('start');   $this->assertSame('running', $machine->state);
        $machine->fire('pause');   $this->assertSame('paused', $machine->state);
        $machine->fire('stop');    $this->assertSame('stopped', $machine->state);
    }

    public function testWildcardFromAllowsTransitionToStateNeverDeclaredAsFrom(): void
    {
        // 'mystery' is only ever declared in :to, never in :from
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'mystery'],
                ['name' => 'other', 'from' => '*', 'to' => 'complete'],
            ],
        ]);

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->can('step'));
        $this->assertTrue($machine->can('other'));

        $machine->fire('step');

        $this->assertSame('mystery', $machine->state);
        $this->assertFalse($machine->can('step'));
        $this->assertTrue($machine->can('other'));
        // the unknown destination is a declared state now
        $this->assertContains('mystery', $machine->allStates());
    }

    public function testWildcardToAllowsNoOpTransitions(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'stayA', 'from' => 'A', 'to' => '*'],
                ['name' => 'stayB', 'from' => 'B', 'to' => '*'],
                ['name' => 'noop', 'from' => '*', 'to' => '*'],
                ['name' => 'step', 'from' => 'A', 'to' => 'B'],
            ],
        ]);

        $this->assertSame('A', $machine->state);
        $this->assertTrue($machine->can('noop'));
        $this->assertTrue($machine->can('step'));
        $this->assertTrue($machine->can('stayA'));
        $this->assertFalse($machine->can('stayB'));

        $machine->fire('stayA'); $this->assertSame('A', $machine->state);
        $machine->fire('noop');  $this->assertSame('A', $machine->state);

        $machine->fire('step');

        $this->assertSame('B', $machine->state);
        $this->assertTrue($machine->can('noop'));
        $this->assertFalse($machine->can('step'));
        $this->assertFalse($machine->can('stayA'));
        $this->assertTrue($machine->can('stayB'));

        $machine->fire('stayB'); $this->assertSame('B', $machine->state);
        $machine->fire('noop');  $this->assertSame('B', $machine->state);
    }

    public function testMissingToAllowsNoOpTransitions(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'stayA', 'from' => 'A'],
                ['name' => 'stayB', 'from' => 'B'],
                ['name' => 'noop', 'from' => '*'],
                ['name' => 'step', 'from' => 'A', 'to' => 'B'],
            ],
        ]);

        $this->assertSame('A', $machine->state);
        $this->assertTrue($machine->can('noop'));
        $this->assertTrue($machine->can('step'));
        $this->assertTrue($machine->can('stayA'));
        $this->assertFalse($machine->can('stayB'));

        $machine->fire('stayA'); $this->assertSame('A', $machine->state);
        $machine->fire('noop');  $this->assertSame('A', $machine->state);

        $machine->fire('step');

        $this->assertSame('B', $machine->state);
        $this->assertTrue($machine->can('noop'));
        $this->assertFalse($machine->can('step'));
        $this->assertFalse($machine->can('stayA'));
        $this->assertTrue($machine->can('stayB'));

        $machine->fire('stayB'); $this->assertSame('B', $machine->state);
        $machine->fire('noop');  $this->assertSame('B', $machine->state);
    }

    public function testNoOpTransitionsWithMultipleFromStates(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'step', 'from' => 'A', 'to' => 'B'],
                ['name' => 'noop1', 'from' => ['A', 'B']],
                ['name' => 'noop2', 'from' => '*'],
                ['name' => 'noop3', 'from' => ['A', 'B'], 'to' => '*'],
                ['name' => 'noop4', 'from' => '*', 'to' => '*'],
            ],
        ]);

        $this->assertSame('A', $machine->state);
        $this->assertTrue($machine->can('step'));
        $this->assertTrue($machine->can('noop1'));
        $this->assertTrue($machine->can('noop2'));
        $this->assertTrue($machine->can('noop3'));
        $this->assertTrue($machine->can('noop4'));

        $machine->fire('noop1'); $this->assertSame('A', $machine->state);
        $machine->fire('noop2'); $this->assertSame('A', $machine->state);
        $machine->fire('noop3'); $this->assertSame('A', $machine->state);
        $machine->fire('noop4'); $this->assertSame('A', $machine->state);

        $machine->fire('step');
        $this->assertSame('B', $machine->state);
        $this->assertFalse($machine->can('step'));
        $this->assertTrue($machine->can('noop1'));
        $this->assertTrue($machine->can('noop2'));
        $this->assertTrue($machine->can('noop3'));
        $this->assertTrue($machine->can('noop4'));

        $machine->fire('noop1'); $this->assertSame('B', $machine->state);
        $machine->fire('noop2'); $this->assertSame('B', $machine->state);
        $machine->fire('noop3'); $this->assertSame('B', $machine->state);
        $machine->fire('noop4'); $this->assertSame('B', $machine->state);
    }

    // -------------------------------------------------------------------------
    // transitions (ts/test/transitions.test.ts, synchronous parts)
    // -------------------------------------------------------------------------

    public function testBasicTransitionFromStateToState(): void
    {
        $machine = new Machine([
            'init' => 'A',
            'transitions' => [
                ['name' => 'step1', 'from' => 'A', 'to' => 'B'],
                ['name' => 'step2', 'from' => 'B', 'to' => 'C'],
                ['name' => 'step3', 'from' => 'C', 'to' => 'D'],
            ],
        ]);

        $this->assertSame('A', $machine->state);
        $machine->fire('step1'); $this->assertSame('B', $machine->state);
        $machine->fire('step2'); $this->assertSame('C', $machine->state);
        $machine->fire('step3'); $this->assertSame('D', $machine->state);
    }

    public function testMultipleTransitionsWithSameName(): void
    {
        $machine = new Machine([
            'init' => 'hungry',
            'transitions' => [
                ['name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied'],
                ['name' => 'eat', 'from' => 'satisfied', 'to' => 'full'],
                ['name' => 'eat', 'from' => 'full', 'to' => 'sick'],
                ['name' => 'rest', 'from' => '*', 'to' => 'hungry'],
            ],
        ]);

        $this->assertSame('hungry', $machine->state);
        $this->assertTrue($machine->can('eat'));
        $this->assertTrue($machine->can('rest'));

        $machine->fire('eat');
        $this->assertSame('satisfied', $machine->state);
        $this->assertTrue($machine->can('eat'));

        $machine->fire('eat');
        $this->assertSame('full', $machine->state);
        $this->assertTrue($machine->can('eat'));

        $machine->fire('eat');
        $this->assertSame('sick', $machine->state);
        $this->assertFalse($machine->can('eat'));
        $this->assertTrue($machine->can('rest'));

        $machine->fire('rest');
        $this->assertSame('hungry', $machine->state);
        $this->assertTrue($machine->can('eat'));
        $this->assertTrue($machine->can('rest'));
    }

    public function testTransitionsWithMultipleFromStates(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'start', 'from' => 'none', 'to' => 'green'],
                ['name' => 'warn', 'from' => ['green', 'red'], 'to' => 'yellow'],
                ['name' => 'panic', 'from' => ['green', 'yellow'], 'to' => 'red'],
                ['name' => 'clear', 'from' => ['red', 'yellow'], 'to' => 'green'],
            ],
        ]);

        $this->assertSame(['green', 'none', 'red', 'yellow'], $machine->allStates());
        $this->assertSame(['clear', 'panic', 'start', 'warn'], $machine->allTransitions());

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->can('start'));
        $this->assertFalse($machine->can('warn'));
        $this->assertFalse($machine->can('panic'));
        $this->assertFalse($machine->can('clear'));
        $this->assertSame(['start'], $machine->transitions());

        $machine->fire('start');
        $this->assertSame('green', $machine->state);
        $this->assertFalse($machine->can('start'));
        $this->assertTrue($machine->can('warn'));
        $this->assertTrue($machine->can('panic'));
        $this->assertFalse($machine->can('clear'));
        $this->assertSame(['panic', 'warn'], $machine->transitions());

        $machine->fire('warn');
        $this->assertSame('yellow', $machine->state);
        $this->assertFalse($machine->can('warn'));
        $this->assertTrue($machine->can('panic'));
        $this->assertTrue($machine->can('clear'));
        $this->assertSame(['clear', 'panic'], $machine->transitions());

        $machine->fire('panic');
        $this->assertSame('red', $machine->state);
        $this->assertTrue($machine->can('warn'));
        $this->assertFalse($machine->can('panic'));
        $this->assertTrue($machine->can('clear'));
        $this->assertSame(['clear', 'warn'], $machine->transitions());

        $machine->fire('clear');
        $this->assertSame('green', $machine->state);
        $this->assertTrue($machine->can('warn'));
        $this->assertTrue($machine->can('panic'));
        $this->assertFalse($machine->can('clear'));
        $this->assertSame(['panic', 'warn'], $machine->transitions());
    }

    public function testNoOpTransitionDoesNotTriggerEnterLeaveLifecycle(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'noop', 'from' => 'none', 'to' => 'none'],
            ],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['noop']],
                'onBefore' => ['*' => ['noop']],
                'onLeaveState' => ['*' => ['noop']],
                'onLeave' => ['none' => ['noop']],
                'onTransition' => ['*' => ['noop']],
                'onEnterState' => ['*' => ['noop']],
                'onEnter' => ['none' => ['noop']],
                'onState' => ['none' => ['noop']],
                'onAfterTransition' => ['*' => ['noop']],
                'onAfter' => ['*' => ['noop']],
                'on' => ['*' => ['noop']],
            ],
        ]);

        /** @var string[] $fired */
        $fired = [];
        self::logHooks($machine, [
            'onBeforeTransition', 'onBeforeNoop',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'onEnterState', 'onEnterNone', 'onNone',
            'onAfterTransition', 'onAfterNoop', 'onNoop',
        ], $fired);
        // construction fires the implicit init transition; reset the log
        $fired = [];

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->fire('noop'));
        $this->assertSame('none', $machine->state);

        $this->assertSame([
            'onBeforeTransition',
            'onBeforeNoop',
            'onTransition',
            'onAfterTransition',
            'onAfterNoop',
            'onNoop',
        ], $fired);
    }

    public function testLifecycleHooksCamelizeDashAndUnderscoreNames(): void
    {
        $machine = new Machine([
            'init' => 'has-dash',
            'transitions' => [
                ['name' => 'do-with-dash', 'from' => 'has-dash', 'to' => 'has_underscore'],
                ['name' => 'doAlreadyCamelized', 'from' => 'has_underscore', 'to' => 'done'],
            ],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['do-with-dash']],
                'onBefore' => ['*' => ['do-with-dash']],
                'onLeaveState' => ['*' => ['do-with-dash']],
                'onLeave' => ['has-dash' => ['do-with-dash']],
                'onTransition' => ['*' => ['do-with-dash']],
                'onEnterState' => ['*' => ['do-with-dash']],
                'onEnter' => ['has_underscore' => ['do-with-dash']],
                'onState' => ['has_underscore' => ['do-with-dash']],
                'onAfterTransition' => ['*' => ['do-with-dash']],
                'onAfter' => ['*' => ['do-with-dash']],
                'on' => ['*' => ['do-with-dash']],
            ],
        ]);

        /** @var string[] $fired */
        $fired = [];
        self::logHooks($machine, [
            'onBeforeTransition',
            'onBeforeDoWithDash',
            'onLeaveState', 'onLeaveHasDash',
            'onTransition',
            'onEnterState', 'onEnterHasUnderscore', 'onHasUnderscore',
            'onAfterTransition', 'onAfterDoWithDash', 'onDoWithDash',
        ], $fired);
        $fired = [];

        $this->assertTrue($machine->fire('do-with-dash'));
        $this->assertSame('has_underscore', $machine->state);
        $this->assertSame([
            'onBeforeTransition',
            'onBeforeDoWithDash',
            'onLeaveState',
            'onLeaveHasDash',
            'onTransition',
            'onEnterState',
            'onEnterHasUnderscore',
            'onHasUnderscore',
            'onAfterTransition',
            'onAfterDoWithDash',
            'onDoWithDash',
        ], $fired);
    }

    // -------------------------------------------------------------------------
    // lifecycle (ts/test/lifecycle.test.ts, synchronous parts)
    // -------------------------------------------------------------------------

    public function testLifecycleEventsOccurInCorrectOrder(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'complete'],
            ],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['step']],
                'onBefore' => ['*' => ['step']],
                'onLeaveState' => ['*' => ['step']],
                'onLeave' => ['none' => ['step'], 'complete' => ['step']],
                'onTransition' => ['*' => ['step']],
                'onEnterState' => ['*' => ['step']],
                'onEnter' => ['none' => ['step'], 'complete' => ['step']],
                'onState' => ['none' => ['step'], 'complete' => ['step']],
                'onAfterTransition' => ['*' => ['step']],
                'onAfter' => ['*' => ['step']],
                'on' => ['*' => ['step']],
            ],
        ]);

        /** @var string[] $fired */
        $fired = [];
        self::logHooks($machine, [
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone', 'onLeaveComplete',
            'onTransition',
            'onEnterState', 'onEnterNone', 'onEnterComplete', 'onComplete',
            'onAfterTransition', 'onAfterStep', 'onStep',
        ], $fired);
        $fired = [];

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->fire('step'));
        $this->assertSame('complete', $machine->state);

        $this->assertSame([
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'onEnterState', 'onEnterComplete', 'onComplete',
            'onAfterTransition', 'onAfterStep', 'onStep',
        ], $fired);
    }

    /**
     * The lifecycle context handed to every hook: {event, from, to,
     * transition}.
     */
    public function testHooksReceiveTheLifecycleContext(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'complete'],
            ],
            'callbacks' => [
                'onBefore' => ['*' => ['step']],
            ],
        ]);

        $contexts = [];
        $machine->observe('onBeforeStep', static function (array $context) use (&$contexts): bool {
            $contexts[] = $context;
            return true;
        });

        $machine->fire('step');

        $this->assertSame([
            ['event' => 'step', 'from' => 'none', 'to' => 'complete', 'transition' => 'step'],
        ], $contexts);
    }

    /**
     * A hook is cancelable: returning the boolean false halts the transition.
     * The data provider mirrors ts/test/lifecycle.test.ts 'lifecycle events
     * are cancelable' for every queue position; halting after the state
     * change leaves the state already changed (parity with the TS core).
     */
    #[DataProvider('cancellations')]
    public function testLifecycleEventsAreCancelable(
        string $veto,
        array $expectedFired,
        string $expectedState,
    ): void {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'complete'],
            ],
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

        /** @var string[] $fired */
        $fired = [];
        // two hooks on the veto id: the first runs, the second cancels
        // (cancelable with multiple hooks registered on the same hook id)
        $machine->observe($veto, static function () use (&$fired, $veto): void {
            $fired[] = 'first:' . $veto;
        });
        $machine->observe($veto, static function () use (&$fired, $veto): bool {
            $fired[] = $veto;
            return false;
        });
        self::logHooks($machine, [
            'onBeforeTransition', 'onBeforeStep',
            'onLeaveState', 'onLeaveNone',
            'onTransition',
            'onEnterState', 'onEnterComplete', 'onComplete',
            'onAfterTransition', 'onAfterStep', 'onStep',
        ], $fired);
        $fired = [];

        $this->assertFalse($machine->fire('step'));
        $this->assertSame($expectedState, $machine->state);
        $this->assertSame($expectedFired, $fired);
    }

    /**
     * @return array<string, array{0: string, 1: string[], 2: string}>
     */
    public static function cancellations(): array
    {
        return [
            'before transition' => [
                'onBeforeTransition',
                ['first:onBeforeTransition', 'onBeforeTransition'],
                'none',
            ],
            'before step' => [
                'onBeforeStep',
                ['onBeforeTransition',
                 'first:onBeforeStep', 'onBeforeStep'],
                'none',
            ],
            'leave state' => [
                'onLeaveState',
                ['onBeforeTransition', 'onBeforeStep',
                 'first:onLeaveState', 'onLeaveState'],
                'none',
            ],
            'leave none' => [
                'onLeaveNone',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState',
                 'first:onLeaveNone', 'onLeaveNone'],
                'none',
            ],
            'transition' => [
                'onTransition',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'first:onTransition', 'onTransition'],
                'none',
            ],
            'enter state (after state change)' => [
                'onEnterState',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'onTransition', 'first:onEnterState', 'onEnterState'],
                'complete',
            ],
            'enter complete (after state change)' => [
                'onEnterComplete',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'onTransition', 'onEnterState',
                 'first:onEnterComplete', 'onEnterComplete'],
                'complete',
            ],
            'after transition (after state change)' => [
                'onAfterTransition',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'onTransition', 'onEnterState', 'onEnterComplete', 'onComplete',
                 'first:onAfterTransition', 'onAfterTransition'],
                'complete',
            ],
            'after step (after state change)' => [
                'onAfterStep',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'onTransition', 'onEnterState', 'onEnterComplete', 'onComplete',
                 'onAfterTransition', 'first:onAfterStep', 'onAfterStep'],
                'complete',
            ],
            'step (last, after state change)' => [
                'onStep',
                ['onBeforeTransition', 'onBeforeStep', 'onLeaveState', 'onLeaveNone',
                 'onTransition', 'onEnterState', 'onEnterComplete', 'onComplete',
                 'onAfterTransition', 'onAfterStep',
                 'first:onStep', 'onStep'],
                'complete',
            ],
        ];
    }

    public function testLifecycleEventsForTransitionsWithMultipleFromOrToStates(): void
    {
        $eat1 = $this->multiFromMachine();
        $log1 = $this->fireAndLog($eat1, 'eat');
        $this->assertSame('satisfied', $eat1->state);
        $this->assertSame([
            'onBeforeTransition', 'onBeforeEat',
            'onLeaveState', 'onLeaveHungry',
            'onTransition',
            'onEnterState', 'onEnterSatisfied', 'onSatisfied',
            'onAfterTransition', 'onAfterEat', 'onEat',
        ], $log1);

        $eat2 = $this->multiFromMachine();
        $this->assertTrue($eat2->fire('eat'));
        $log2 = $this->fireAndLog($eat2, 'eat');
        $this->assertSame('full', $eat2->state);
        $this->assertSame([
            'onBeforeTransition', 'onBeforeEat',
            'onLeaveState', 'onLeaveSatisfied',
            'onTransition',
            'onEnterState', 'onEnterFull', 'onFull',
            'onAfterTransition', 'onAfterEat', 'onEat',
        ], $log2);

        // rest fires from multiple :from states (full)
        $rest = $this->multiFromMachine();
        $this->assertTrue($rest->fire('eat'));
        $this->assertTrue($rest->fire('eat'));
        $log3 = $this->fireAndLog($rest, 'rest');
        $this->assertSame('hungry', $rest->state);
        $this->assertSame([
            'onBeforeTransition', 'onBeforeRest',
            'onLeaveState', 'onLeaveFull',
            'onTransition',
            'onEnterState', 'onEnterHungry', 'onHungry',
            'onAfterTransition', 'onAfterRest', 'onRest',
        ], $log3);
    }

    private function multiFromMachine(): Machine
    {
        return new Machine([
            'init' => 'hungry',
            'transitions' => [
                ['name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied'],
                ['name' => 'eat', 'from' => 'satisfied', 'to' => 'full'],
                ['name' => 'rest', 'from' => ['satisfied', 'full'], 'to' => 'hungry'],
            ],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['eat', 'rest']],
                'onBefore' => ['*' => ['eat', 'rest']],
                'onLeaveState' => ['*' => ['eat', 'rest']],
                'onLeave' => [
                    'hungry' => ['eat', 'rest'],
                    'satisfied' => ['eat', 'rest'],
                    'full' => ['eat', 'rest'],
                ],
                'onTransition' => ['*' => ['eat', 'rest']],
                'onEnterState' => ['*' => ['eat', 'rest']],
                'onEnter' => [
                    'hungry' => ['eat', 'rest'],
                    'satisfied' => ['eat', 'rest'],
                    'full' => ['eat', 'rest'],
                ],
                'onState' => [
                    'hungry' => ['eat', 'rest'],
                    'satisfied' => ['eat', 'rest'],
                    'full' => ['eat', 'rest'],
                ],
                'onAfterTransition' => ['*' => ['eat', 'rest']],
                'onAfter' => ['*' => ['eat', 'rest']],
                'on' => ['*' => ['eat', 'rest']],
            ],
        ]);
    }

    /**
     * Registers logging observers on a fresh machine and returns the log.
     *
     * @return string[]
     */
    private function fireAndLog(Machine $machine, string $event): array
    {
        /** @var string[] $fired */
        $fired = [];
        self::logHooks($machine, [
            'onBeforeTransition',
            'onLeaveState',
            'onTransition',
            'onEnterState',
            'onAfterTransition',
            'onBeforeEat', 'onBeforeRest',
            'onLeaveHungry', 'onLeaveSatisfied', 'onLeaveFull',
            'onEnterHungry', 'onEnterSatisfied', 'onEnterFull',
            'onHungry', 'onSatisfied', 'onFull',
            'onAfterEat', 'onAfterRest', 'onEat', 'onRest',
        ], $fired);

        $this->assertTrue($machine->fire($event));
        return $fired;
    }

    public function testLifecycleEventsForCustomInitTransition(): void
    {
        $machine = new Machine([
            'init' => ['name' => 'boot', 'from' => 'booting', 'to' => 'complete'],
            'transitions' => [],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['boot']],
                'onBefore' => ['*' => ['boot']],
                'onLeaveState' => ['*' => ['boot']],
                'onLeave' => ['booting' => ['boot']],
                'onTransition' => ['*' => ['boot']],
                'onEnterState' => ['*' => ['boot']],
                'onEnter' => ['complete' => ['boot']],
                'onState' => ['complete' => ['boot']],
                'onAfterTransition' => ['*' => ['boot']],
                'onAfter' => ['*' => ['boot']],
                'on' => ['*' => ['boot']],
            ],
        ]);

        $this->assertSame('complete', $machine->state);
        $this->assertSame(['booting', 'complete'], $machine->allStates());
        $this->assertSame(['boot'], $machine->allTransitions());
        $this->assertSame([], $machine->transitions());
    }

    // -------------------------------------------------------------------------
    // introspection (ts/test/introspection.test.ts)
    // -------------------------------------------------------------------------

    public function testIs(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
                ['name' => 'calm', 'from' => 'red', 'to' => 'yellow'],
                ['name' => 'clear', 'from' => 'yellow', 'to' => 'green'],
            ],
        ]);

        $this->assertSame('green', $machine->state);
        $this->assertTrue($machine->is('green'));
        $this->assertFalse($machine->is('yellow'));
        // parity with the TS core: is() also accepts a list of states
        $this->assertTrue($machine->is(['green', 'red']));
        $this->assertFalse($machine->is(['yellow', 'red']));

        $machine->fire('warn');
        $this->assertSame('yellow', $machine->state);
        $this->assertFalse($machine->is('green'));
        $this->assertTrue($machine->is('yellow'));
        $this->assertFalse($machine->is(['green', 'red']));
        $this->assertTrue($machine->is(['yellow', 'red']));
    }

    public function testCanAndCannot(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
                ['name' => 'calm', 'from' => 'red', 'to' => 'yellow'],
            ],
        ]);

        $this->assertSame('green', $machine->state);
        $this->assertTrue($machine->can('warn'));
        $this->assertFalse($machine->can('panic'));
        $this->assertFalse($machine->can('calm'));
        $this->assertFalse($machine->cannot('warn'));
        $this->assertTrue($machine->cannot('panic'));
        $this->assertTrue($machine->cannot('calm'));

        $machine->fire('warn');
        $this->assertSame('yellow', $machine->state);
        $this->assertFalse($machine->can('warn'));
        $this->assertTrue($machine->can('panic'));
        $this->assertFalse($machine->can('calm'));
        $this->assertTrue($machine->cannot('warn'));
        $this->assertFalse($machine->cannot('panic'));
        $this->assertTrue($machine->cannot('calm'));

        $machine->fire('panic');
        $this->assertSame('red', $machine->state);
        $this->assertFalse($machine->can('warn'));
        $this->assertFalse($machine->can('panic'));
        $this->assertTrue($machine->can('calm'));
        $this->assertTrue($machine->cannot('warn'));
        $this->assertTrue($machine->cannot('panic'));
        $this->assertFalse($machine->cannot('calm'));

        // unknown events never crash the queries
        $this->assertFalse($machine->can('jibber'));
        $this->assertTrue($machine->cannot('jabber'));
    }

    public function testAllStates(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
                ['name' => 'calm', 'from' => 'red', 'to' => 'yellow'],
                ['name' => 'clear', 'from' => 'yellow', 'to' => 'green'],
                ['name' => 'finish', 'from' => 'green', 'to' => 'done'],
            ],
        ]);

        // parity note: the PHP engine lists only spec-declared states
        // (the TS core adds its 'none' pseudo-state)
        $this->assertSame(['done', 'green', 'red', 'yellow'], $machine->allStates());
    }

    public function testAllTransitions(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
                ['name' => 'calm', 'from' => 'red', 'to' => 'yellow'],
                ['name' => 'clear', 'from' => 'yellow', 'to' => 'green'],
                ['name' => 'finish', 'from' => 'green', 'to' => 'done'],
            ],
        ]);

        $this->assertSame(['calm', 'clear', 'finish', 'panic', 'warn'], $machine->allTransitions());
    }

    public function testValidTransitions(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
                ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
                ['name' => 'calm', 'from' => 'red', 'to' => 'yellow'],
                ['name' => 'clear', 'from' => 'yellow', 'to' => 'green'],
                ['name' => 'finish', 'from' => 'green', 'to' => 'done'],
            ],
        ]);

        $this->assertSame('green', $machine->state);
        $this->assertSame(['finish', 'warn'], $machine->transitions());

        $machine->fire('warn');
        $this->assertSame('yellow', $machine->state);
        $this->assertSame(['clear', 'panic'], $machine->transitions());

        $machine->fire('panic');
        $this->assertSame('red', $machine->state);
        $this->assertSame(['calm'], $machine->transitions());

        $machine->fire('calm');
        $this->assertSame('yellow', $machine->state);
        $this->assertSame(['clear', 'panic'], $machine->transitions());

        $machine->fire('clear');
        $this->assertSame('green', $machine->state);
        $this->assertSame(['finish', 'warn'], $machine->transitions());

        $machine->fire('finish');
        $this->assertSame('done', $machine->state);
        $this->assertSame([], $machine->transitions());
    }

    // -------------------------------------------------------------------------
    // errors (ts/test/errors.test.ts, portable parts)
    // -------------------------------------------------------------------------

    public function testInvalidTransitionRaisesAndLeavesStateUnchanged(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step1', 'from' => 'none', 'to' => 'A'],
                ['name' => 'step2', 'from' => 'A', 'to' => 'B'],
            ],
        ]);

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->can('step1'));
        $this->assertFalse($machine->can('step2'));

        try {
            $machine->fire('step2');
            $this->fail('fire(step2) should throw InvalidTransition');
        } catch (InvalidTransition $e) {
            $this->assertSame('step2', $e->event);
            $this->assertSame('none', $e->fromState);
        }
        $this->assertSame('none', $machine->state);

        // the machine remains usable after the failed fire
        $this->assertTrue($machine->fire('step1'));
        $this->assertSame('A', $machine->state);
    }

    public function testExceptionsInHooksAreNotSwallowed(): void
    {
        // ts/test/issues.test.ts github issue #17
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'step', 'from' => 'none', 'to' => 'complete'],
            ],
            'callbacks' => [
                'onBeforeTransition' => ['*' => ['step']],
            ],
        ]);

        $machine->observe('onBeforeTransition', static function (): void {
            throw new RuntimeException('oops');
        });

        $this->assertSame('none', $machine->state);
        try {
            $machine->fire('step');
            $this->fail('the hook exception must propagate');
        } catch (RuntimeException $e) {
            $this->assertSame('oops', $e->getMessage());
        }
        // the halt happened before the state change: state unchanged
        $this->assertSame('none', $machine->state);
    }

    // -------------------------------------------------------------------------
    // data (ts/test/construction.test.ts data parts)
    // -------------------------------------------------------------------------

    public function testDataIsMixedIntoTheMachine(): void
    {
        $machine = new Machine([
            'init' => 'green',
            'transitions' => [
                ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
            ],
            'data' => ['author' => 'fsm', 'version' => 2, 'tags' => ['a', 'b']],
        ]);

        $this->assertSame('fsm', $machine->data['author']);
        $this->assertSame(2, $machine->data['version']);
        $this->assertSame(['a', 'b'], $machine->data['tags']);
    }

    public function testDataIsEmptyWhenNotDeclared(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [['name' => 'go', 'from' => 'a', 'to' => 'b']],
        ]);

        $this->assertSame([], $machine->data);
    }

    // -------------------------------------------------------------------------
    // issues (ts/test/issues.test.ts)
    // -------------------------------------------------------------------------

    public function testGithubIssue12TransitionReturnValues(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                ['name' => 'init', 'from' => 'none', 'to' => 'A'],
                ['name' => 'cancelled', 'from' => 'A', 'to' => 'X'],
            ],
            'callbacks' => [
                'onBefore' => ['*' => ['init', 'cancelled']],
            ],
        ]);

        $machine->observe('onBeforeCancelled', static function (): bool {
            return false;
        });

        // successful (synchronous) transition returns true
        $this->assertTrue($machine->fire('init'));
        $this->assertSame('A', $machine->state);

        // cancelled (synchronous) transition returns false
        $this->assertFalse($machine->fire('cancelled'));
        $this->assertSame('A', $machine->state);
    }

    public function testGithubIssue64DoubleWildcardDoesNotChangeState(): void
    {
        $machine = new Machine([
            'init' => 'none',
            'transitions' => [
                // wildcard from, wildcard (missing) to: pure no-op
                ['name' => 'step', 'from' => '*'],
            ],
        ]);

        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->fire('step'));
        $this->assertSame('none', $machine->state);
        $this->assertTrue($machine->fire('step'));
        $this->assertSame('none', $machine->state);
    }
}