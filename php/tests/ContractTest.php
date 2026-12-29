<?php

declare(strict_types=1);

namespace Ihelpee\Fsm\Tests;

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;
use PHPUnit\Framework\TestCase;

/**
 * Contract v2 runner: reads spec/examples/*.json and asserts the shared
 * behaviour documented in contracts/README.md — mirrors what the TypeScript
 * runner (ts/test/contract.test.ts) does.
 *
 * The TypeScript core drives the lifecycle through instance methods
 * (onBeforeOpen etc.); the PHP engine registers hooks natively from
 * spec.callbacks plus machine->observe(hookId, callable) for logging and
 * vetoing.
 */
final class ContractTest extends TestCase
{
    /**
     * @return array<string, array{0: string, 1: array}>
     */
    public static function fixtures(): array
    {
        $dir = dirname(__DIR__, 2) . '/spec/examples';
        $out = [];
        foreach (glob($dir . '/*.json') as $path) {
            $name = basename($path, '.json');
            $out[$name] = [$name, json_decode(file_get_contents($path), true, flags: JSON_THROW_ON_ERROR)];
        }
        self::assertNotEmpty($out, 'no fixtures found');
        return $out;
    }

    /** Camelizes a target: event 'open' -> 'Open', state 'closed' -> 'Closed'. */
    private static function cap(string $target): string
    {
        return ucfirst($target);
    }

    /**
     * Every hook id a fixture's callbacks register, mirroring the TypeScript
     * runner's callbacksToMethods.
     *
     * @param array $fixture
     * @return string[]
     */
    private static function callbackHookIds(array $fixture): array
    {
        $ids = [];
        foreach (($fixture['spec']['callbacks'] ?? []) as $family => $targets) {
            switch ($family) {
                case 'onBeforeTransition':
                    $ids[] = 'onBeforeTransition';
                    break;
                case 'onBefore':
                    foreach (self::eventsOf($targets) as $event) {
                        $ids[] = 'onBefore' . self::cap($event);
                    }
                    break;
                case 'onLeaveState':
                    $ids[] = 'onLeaveState';
                    break;
                case 'onLeave':
                    foreach (array_keys($targets) as $state) {
                        if ($state === '*') {
                            continue;
                        }
                        $ids[] = 'onLeave' . self::cap((string) $state);
                    }
                    break;
                case 'onTransition':
                    $ids[] = 'onTransition';
                    break;
                case 'onEnterState':
                    $ids[] = 'onEnterState';
                    break;
                case 'onEnter':
                    foreach (array_keys($targets) as $state) {
                        if ($state === '*') {
                            continue;
                        }
                        $ids[] = 'onEnter' . self::cap((string) $state);
                    }
                    break;
                case 'onState':
                    foreach (array_keys($targets) as $state) {
                        if ($state === '*') {
                            continue;
                        }
                        $ids[] = 'on' . self::cap((string) $state);
                    }
                    break;
                case 'onAfterTransition':
                    $ids[] = 'onAfterTransition';
                    break;
                case 'onAfter':
                    foreach (self::eventsOf($targets) as $event) {
                        $ids[] = 'onAfter' . self::cap($event);
                    }
                    break;
                case 'on':
                    foreach (self::eventsOf($targets) as $event) {
                        $ids[] = 'on' . self::cap($event);
                    }
                    break;
            }
        }
        return array_values(array_unique($ids));
    }

    /**
     * @param array $targets
     * @return string[]
     */
    private static function eventsOf(array $targets): array
    {
        $events = [];
        foreach ($targets as $list) {
            foreach (is_array($list) ? $list : [$list] as $event) {
                $events[] = (string) $event;
            }
        }
        return array_values(array_unique($events));
    }

    /**
     * Collects every hook id a fixture's lifecycle/halted entries mention
     * (plus the ones its callbacks register).
     *
     * @param array $fixture
     * @return string[]
     */
    private static function allHookIds(array $fixture): array
    {
        $ids = self::callbackHookIds($fixture);
        foreach (($fixture['expect']['lifecycle'] ?? []) as $case) {
            foreach ($case['order'] as $id) {
                $ids[] = $id;
            }
        }
        foreach (($fixture['expect']['halted'] ?? []) as $case) {
            $ids[] = $case['veto'];
            foreach ($case['notRun'] as $id) {
                $ids[] = $id;
            }
        }
        return array_values(array_unique($ids));
    }

    /**
     * @param array $fixture
     */
    private function build(array $fixture): Machine
    {
        return new Machine($fixture['spec']);
    }

    /**
     * @param array $fixture
     * @param string[] $events
     */
    private function setupMachine(array $fixture, array $events): Machine
    {
        $machine = $this->build($fixture);
        foreach ($events as $event) {
            $this->assertTrue($machine->fire($event), "setup event {$event} failed");
        }
        return $machine;
    }

    public function testThereAreFixturesToRun(): void
    {
        self::assertNotEmpty(self::fixtures());
    }

    public function testInitialState(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            $machine = $this->build($fixture);
            $this->assertSame(
                $fixture['expect']['initialState'],
                $machine->state,
                "{$name}: initial state",
            );
            $this->assertTrue(
                $machine->is($fixture['expect']['initialState']),
                "{$name}: is(initialState)",
            );
        }
    }

    public function testDataIsReadable(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            if (!isset($fixture['expect']['data'])) {
                continue;
            }
            $machine = $this->build($fixture);
            foreach ($fixture['expect']['data'] as $key => $value) {
                $this->assertSame($value, $machine->data[$key] ?? null, "{$name}: data.{$key}");
            }
        }
    }

    public function testCases(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            foreach ($fixture['expect']['cases'] ?? [] as $i => $case) {
                $machine = $this->setupMachine($fixture, $case['setup']);
                $this->assertTrue(
                    $machine->can($case['event']),
                    "{$name} case {$i}: can({$case['event']}) is false",
                );
                $this->assertTrue($machine->fire($case['event']));
                $this->assertSame($case['to'], $machine->state, "{$name} case {$i}: state");
                $this->assertTrue($machine->is($case['to']), "{$name} case {$i}: is({$case['to']})");
            }
        }
    }

    public function testInvalid(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            foreach ($fixture['expect']['invalid'] ?? [] as $i => $case) {
                $machine = $this->setupMachine($fixture, $case['setup']);
                $this->assertFalse($machine->can($case['event']), "{$name} invalid {$i}: can({$case['event']})");
                $this->assertTrue($machine->cannot($case['event']), "{$name} invalid {$i}: cannot({$case['event']})");
                try {
                    $machine->fire($case['event']);
                    $this->fail("{$name} invalid {$i}: fire({$case['event']}) succeeded");
                } catch (InvalidTransition) {
                    // expected
                }
                $this->assertSame($case['state'], $machine->state, "{$name} invalid {$i}: state unchanged");
            }
        }
    }

    public function testLifecycleOrder(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            $entries = $fixture['expect']['lifecycle'] ?? [];
            if ($entries === []) {
                continue;
            }
            $hookIds = self::allHookIds($fixture);

            foreach ($entries as $i => $case) {
                /** @var string[] $fired */
                $fired = [];
                $machine = $this->build($fixture);
                foreach ($hookIds as $id) {
                    $machine->observe($id, static function () use (&$fired, $id): void {
                        $fired[] = $id;
                    });
                }
                // construction fires the implicit init transition; reset the log
                $fired = [];
                foreach ($case['setup'] as $event) {
                    $this->assertTrue($machine->fire($event), "{$name} lifecycle {$i}: setup event {$event}");
                }
                $fired = [];
                $this->assertTrue($machine->fire($case['event']), "{$name} lifecycle {$i}: fire({$case['event']})");
                $this->assertSame($case['order'], $fired, "{$name} lifecycle {$i}: hook order");
            }
        }
    }

    public function testHalted(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            $entries = $fixture['expect']['halted'] ?? [];
            if ($entries === []) {
                continue;
            }
            $hookIds = self::allHookIds($fixture);

            foreach ($entries as $i => $case) {
                /** @var string[] $fired */
                $fired = [];
                $machine = $this->build($fixture);
                foreach ($hookIds as $id) {
                    if ($id === $case['veto']) {
                        $machine->observe($id, static function () use (&$fired, $id): bool {
                            $fired[] = $id;
                            return false;
                        });
                    } else {
                        $machine->observe($id, static function () use (&$fired, $id): void {
                            $fired[] = $id;
                        });
                    }
                }
                // construction fires the implicit init transition; reset the log
                $fired = [];
                foreach ($case['setup'] as $event) {
                    $this->assertTrue($machine->fire($event), "{$name} halted {$i}: setup event {$event}");
                }
                $fired = [];
                $this->assertFalse(
                    $machine->fire($case['event']),
                    "{$name} halted {$i}: fire({$case['event']}) should return false",
                );
                $this->assertSame($case['state'], $machine->state, "{$name} halted {$i}: state");
                foreach ($case['notRun'] as $id) {
                    $this->assertNotContains($id, $fired, "{$name} halted {$i}: {$id} must not run");
                }
            }
        }
    }

    /**
     * github issue #17: exceptions raised inside lifecycle hooks propagate
     * to the caller (not swallowed). Before the state-change step the state
     * is unchanged; after it, the state has already changed.
     */
    public function testHookExceptionsPropagate(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            foreach ($fixture['expect']['exceptions'] ?? [] as $i => $case) {
                $machine = $this->setupMachine($fixture, $case['setup']);
                $machine->observe($case['hook'], static function (): void {
                    throw new \RuntimeException('boom');
                });
                $thrown = null;
                try {
                    $machine->fire($case['event']);
                } catch (\RuntimeException $e) {
                    $thrown = $e;
                }
                // PHPUnit's AssertionFailedError extends RuntimeException, so
                // keep the propagation check outside the catch: only the hook
                // exception counts.
                $this->assertInstanceOf(
                    \RuntimeException::class,
                    $thrown,
                    "{$name} exception {$i}: the hook exception must propagate",
                );
                $this->assertSame('boom', $thrown->getMessage());
                $this->assertSame($case['state'], $machine->state, "{$name} exception {$i}: state");
            }
        }
    }

    public function testTransitionsSorted(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [
                ['name' => 'zeta', 'from' => 'a', 'to' => 'b'],
                ['name' => 'alpha', 'from' => 'a', 'to' => 'c'],
                ['name' => 'mid', 'from' => '*', 'to' => 'a'],
            ],
        ]);
        $this->assertSame(['alpha', 'mid', 'zeta'], $machine->transitions());
    }

    public function testAllStatesAndAllTransitionsSorted(): void
    {
        $machine = new Machine([
            'init' => 'a',
            'transitions' => [
                ['name' => 'zeta', 'from' => 'a', 'to' => 'b'],
                ['name' => 'alpha', 'from' => 'b', 'to' => 'c'],
                ['name' => 'mid', 'from' => '*', 'to' => 'a'],
            ],
        ]);
        // parity with the TypeScript core: the wildcard source is a declared state
        $this->assertSame(['*', 'a', 'b', 'c'], $machine->allStates());
        $this->assertSame(['alpha', 'mid', 'zeta'], $machine->allTransitions());
    }

    public function testInvalidSpec(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        new Machine(['init' => '', 'transitions' => []]);
    }
}