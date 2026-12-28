<?php

declare(strict_types=1);

namespace Ihelpee\Fsm\Tests;

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;
use PHPUnit\Framework\TestCase;

/**
 * Contract v1 runner: reads spec/examples/*.json and asserts the shared
 * behaviour documented in contracts/README.md.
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
            $out[$name] = [$name, json_decode(file_get_contents($path), true)];
        }
        self::assertNotEmpty($out, 'no fixtures found');
        return $out;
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

    public function testInitialState(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            $machine = $this->build($fixture);
            $this->assertSame(
                $fixture['expect']['initialState'],
                $machine->state,
                "{$name}: initial state",
            );
        }
    }

    public function testCases(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            foreach ($fixture['expect']['cases'] as $i => $case) {
                $machine = $this->setupMachine($fixture, $case['setup']);
                $this->assertTrue(
                    $machine->can($case['event']),
                    "{$name} case {$i}: can({$case['event']}) is false",
                );
                $this->assertTrue($machine->fire($case['event']));
                $this->assertSame($case['to'], $machine->state, "{$name} case {$i}: state");
            }
        }
    }

    public function testInvalid(): void
    {
        foreach (self::fixtures() as [$name, $fixture]) {
            foreach ($fixture['expect']['invalid'] as $i => $case) {
                $machine = $this->setupMachine($fixture, $case['setup']);
                try {
                    $machine->fire($case['event']);
                    $this->fail("{$name} invalid {$i}: fire({$case['event']}) succeeded");
                } catch (InvalidTransition) {
                    // expected
                }
                $this->assertSame($case['state'], $machine->state, "{$name} invalid {$i}: state unchanged");
                if ($case['event'] === 'nonexistent') {
                    $this->assertTrue($machine->cannot($case['event']));
                }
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

    public function testInvalidSpec(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        new Machine(['init' => '', 'transitions' => []]);
    }
}