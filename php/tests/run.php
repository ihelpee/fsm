<?php

declare(strict_types=1);

// Minimal test runner that does not require PHPUnit or Composer installed.
// Run: php tests/run.php
// (CI uses `composer install && vendor/bin/phpunit`; this is a fallback.)

require __DIR__ . '/../src/InvalidTransition.php';
require __DIR__ . '/../src/Machine.php';

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;

$failures = 0;

function check(string $label, bool $ok): void
{
    global $failures;
    if ($ok) {
        echo "ok - {$label}\n";
    } else {
        fwrite(STDERR, "FAIL - {$label}\n");
        $failures++;
    }
}

function checkSame(string $label, mixed $expected, mixed $actual): void
{
    check($label, $expected === $actual);
}

// basic behaviour
$m = new Machine([
    'init' => 'green',
    'transitions' => [
        ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
        ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
    ],
]);
check('initial state', $m->state === 'green');
check('is(green)', $m->is('green'));
check('is(yellow) false', $m->is('yellow') === false);
check('can(warn)', $m->can('warn'));
check('fire(warn)', $m->fire('warn') === true && $m->state === 'yellow');

try {
    $m->fire('warn');
    check('invalid fire throws', false);
} catch (InvalidTransition) {
    check('invalid fire throws', true);
}
check('state unchanged after invalid fire', $m->state === 'yellow');

// wildcard
$w = new Machine([
    'init' => 'closed',
    'transitions' => [
        ['name' => 'open', 'from' => 'closed', 'to' => 'opened'],
        ['name' => 'break', 'from' => '*', 'to' => 'broken'],
    ],
]);
check('wildcard can(break) from init', $w->can('break'));
$w->fire('break');
check('wildcard fire(break)', $w->state === 'broken');

// sorted transitions / introspection
$s = new Machine([
    'init' => 'a',
    'transitions' => [
        ['name' => 'zeta', 'from' => 'a', 'to' => 'b'],
        ['name' => 'alpha', 'from' => 'a', 'to' => 'c'],
        ['name' => 'mid', 'from' => '*', 'to' => 'a'],
    ],
]);
checkSame('transitions sorted', ['alpha', 'mid', 'zeta'], $s->transitions());
checkSame('allStates sorted (wildcard included, parity with TS core)', ['*', 'a', 'b', 'c'], $s->allStates());
checkSame('allTransitions sorted', ['alpha', 'mid', 'zeta'], $s->allTransitions());

// data
$d = new Machine([
    'init' => 'closed',
    'transitions' => [['name' => 'open', 'from' => 'closed', 'to' => 'opened']],
    'data' => ['author' => 'fsm', 'version' => 2],
]);
checkSame('data.author', 'fsm', $d->data['author'] ?? null);
checkSame('data.version', 2, $d->data['version'] ?? null);

// lifecycle hook order (mirrors spec/examples/lifecycle.json)
$lifecycleSpec = [
    'init' => 'closed',
    'transitions' => [
        ['name' => 'open', 'from' => 'closed', 'to' => 'opened'],
        ['name' => 'close', 'from' => 'opened', 'to' => 'closed'],
    ],
    'callbacks' => [
        'onBeforeTransition' => ['*' => ['open', 'close']],
        'onBefore' => ['*' => ['open', 'close']],
        'onLeaveState' => ['*' => ['open', 'close']],
        'onLeave' => ['closed' => ['open'], 'opened' => ['close']],
        'onTransition' => ['*' => ['open', 'close']],
        'onEnterState' => ['*' => ['open', 'close']],
        'onEnter' => ['opened' => ['open'], 'closed' => ['close']],
        'onState' => ['opened' => ['open'], 'closed' => ['close']],
        'onAfterTransition' => ['*' => ['open', 'close']],
        'onAfter' => ['*' => ['open', 'close']],
        'on' => ['*' => ['open', 'close']],
    ],
];
$hookIds = [
    'onBeforeTransition', 'onBeforeOpen', 'onLeaveState', 'onLeaveClosed',
    'onTransition', 'onEnterState', 'onEnterOpened', 'onOpened',
    'onAfterTransition', 'onAfterOpen', 'onOpen',
];
$fired = [];
$l = new Machine($lifecycleSpec);
foreach ($hookIds as $id) {
    $l->observe($id, static function () use (&$fired, $id): void {
        $fired[] = $id;
    });
}
$fired = []; // construction fires the implicit init transition
$l->fire('open');
checkSame('lifecycle order', [
    'onBeforeTransition', 'onBeforeOpen', 'onLeaveState', 'onLeaveClosed',
    'onTransition', 'onEnterState', 'onEnterOpened', 'onOpened',
    'onAfterTransition', 'onAfterOpen', 'onOpen',
], $fired);
checkSame('lifecycle moved state', 'opened', $l->state);

// init transition: hooks are attached after construction, so the implicit
// init transition (fired during construction) never runs them — the same
// reset-the-log rule the TS runner applies after construction.
$initSpec = $lifecycleSpec;
$initSpec['callbacks']['onBeforeTransition'] = ['*' => ['init', 'open']];
$firedInit = [];
$i = new Machine($initSpec);
$i->observe('onBeforeTransition', static function () use (&$firedInit): void {
    $firedInit[] = 'onBeforeTransition';
});
checkSame('init hook not run at construction (attached after)', [], $firedInit);
$i->fire('open');
checkSame('init hook runs on listed event', ['onBeforeTransition'], $firedInit);

// halt before the state change: fire returns false, state unchanged
$firedHalt = [];
$h = new Machine($lifecycleSpec);
foreach ($hookIds as $id) {
    if ($id === 'onBeforeOpen') {
        $h->observe($id, static function () use (&$firedHalt, $id): bool {
            $firedHalt[] = $id;
            return false;
        });
    } else {
        $h->observe($id, static function () use (&$firedHalt, $id): void {
            $firedHalt[] = $id;
        });
    }
}
$firedHalt = [];
checkSame('halted fire returns false', false, $h->fire('open'));
checkSame('halted state unchanged', 'closed', $h->state);
checkSame('halted hooks after veto did not run', ['onBeforeTransition', 'onBeforeOpen'], $firedHalt);

// halt after the state change: state has already changed (parity with TS core)
$firedLate = [];
$h2 = new Machine($lifecycleSpec);
foreach ($hookIds as $id) {
    if ($id === 'onEnterOpened') {
        $h2->observe($id, static function () use (&$firedLate, $id): bool {
            $firedLate[] = $id;
            return false;
        });
    } else {
        $h2->observe($id, static function () use (&$firedLate, $id): void {
            $firedLate[] = $id;
        });
    }
}
$firedLate = [];
checkSame('late halt returns false', false, $h2->fire('open'));
checkSame('late halt: state already changed', 'opened', $h2->state);

// invalid spec
try {
    new Machine(['init' => '', 'transitions' => []]);
    check('empty init rejected', false);
} catch (InvalidArgumentException) {
    check('empty init rejected', true);
}

exit($failures > 0 ? 1 : 0);