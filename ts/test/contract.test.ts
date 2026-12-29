import { readFileSync, readdirSync } from 'fs';
import { join } from 'path';
import StateMachine from '../src/index';
import camelize from '../src/util/camelize';

/**
 * Contract runner v2: every fixture in spec/examples/ must pass the same
 * behaviour for every implementation. Contract v2 is documented in
 * contracts/README.md.
 *
 * The TypeScript core drives the lifecycle through instance methods
 * (onBeforeOpen etc.), so this runner translates the spec's `callbacks`
 * JSON into methods.
 */

interface Transition {
  name: string;
  from: string | string[];
  to: string;
}

interface Case {
  setup: string[];
  event: string;
  to?: string;
  state?: string;
}

interface LifecycleCase extends Case {
  order: string[];
}

interface HaltedCase extends Case {
  veto: string;
  notRun: string[];
}

interface ExceptionCase {
  setup: string[];
  event: string;
  hook: string;
  state: string;
}

interface IntrospectionCase {
  setup: string[];
  /** event -> expected can() result (state-scoped; unknown events are false, can never throws). */
  can: Record<string, boolean>;
  /** target -> expected is() result. Keys prefixed with `list-` are membership
   * checks over the `-`-separated states that follow (list-idle-active =
   * is(['idle','active'])); plain keys are single-state targets. */
  is: Record<string, boolean>;
  transitions: string[];
  allStates: string[];
  allTransitions: string[];
}

interface Expect {
  initialState: string;
  data?: Record<string, unknown>;
  cases: Case[];
  invalid: Case[];
  lifecycle?: LifecycleCase[];
  halted?: HaltedCase[];
  exceptions?: ExceptionCase[];
  introspection?: IntrospectionCase[];
  /** Issue #19: two machines built from the same spec are independent. */
  independentInstances?: boolean;
}

interface Fixture {
  name: string;
  spec: {
    init: string;
    transitions: Transition[];
    callbacks?: Record<string, Record<string, string | string[]>>;
    data?: Record<string, unknown>;
  };
  expect: Expect;
}

const examplesDir = join(__dirname, '..', '..', 'spec', 'examples');
const fixtures: Fixture[] = readdirSync(examplesDir)
  .filter((f) => f.endsWith('.json'))
  .map((f) => JSON.parse(readFileSync(join(examplesDir, f), 'utf-8')));

/**
 * Hook-id target for a family: camelize the target exactly like the TS
 * core (src/util/camelize.ts) and capitalize the first letter, matching
 * camelize.prepended. Event 'do-with-dash' -> 'DoWithDash' (hook id
 * 'onBeforeDoWithDash'); state 'has_underscore' -> 'HasUnderscore'.
 */
function cap(target: string): string {
  const camelized = camelize(target);
  return camelized.charAt(0).toUpperCase() + camelized.slice(1);
}

/**
 * The instance method an event maps to: the TS core camelizes the event
 * name into the method name (event 'do-with-dash' -> method 'doWithDash';
 * event 'go_back' -> method 'goBack'). Fixtures may use dashes or
 * underscores in event names, so every `fsm[event]()` call goes through
 * this helper.
 */
function methodFor(event: string): string {
  return camelize(event);
}

/**
 * Translates the callbacks JSON into TS-core methods.
 * Returns { methods, hookIds } where hookIds is every hook id the fixture
 * registers (used by the lifecycle runner to attach loggers).
 */
function callbacksToMethods(
  callbacks: Record<string, Record<string, string | string[]>> | undefined,
): { methods: Record<string, (...args: any[]) => any>; hookIds: Set<string> } {
  const methods: Record<string, (...args: any[]) => any> = {};
  const hookIds = new Set<string>();
  if (!callbacks) return { methods, hookIds };

  const eventsOf = (targets: Record<string, string | string[]>): Set<string> => {
    const events = new Set<string>();
    for (const list of Object.values(targets)) {
      (Array.isArray(list) ? list : [list]).forEach((e) => events.add(e));
    }
    return events;
  };

  for (const [family, targets] of Object.entries(callbacks)) {
    const events = eventsOf(targets);
    for (const event of events) {
      switch (family) {
        case 'onBeforeTransition':
          if (targets['*'] || events.has(event)) {
            hookIds.add('onBeforeTransition');
            methods.onBeforeTransition ??= () => undefined;
          }
          break;
        case 'onBefore':
          // onBefore targets are events (onBefore[transition])
          hookIds.add(`onBefore${cap(event)}`);
          methods[`onBefore${cap(event)}`] ??= () => undefined;
          break;
        case 'onLeaveState':
          hookIds.add('onLeaveState');
          methods.onLeaveState ??= () => undefined;
          break;
        case 'onLeave':
          // onLeave targets are states: onLeave[from]
          for (const state of Object.keys(targets)) {
            if (state === '*') continue;
            hookIds.add(`onLeave${cap(state)}`);
            methods[`onLeave${cap(state)}`] ??= () => undefined;
          }
          break;
        case 'onTransition':
          hookIds.add('onTransition');
          methods.onTransition ??= () => undefined;
          break;
        case 'onEnterState':
          hookIds.add('onEnterState');
          methods.onEnterState ??= () => undefined;
          break;
        case 'onEnter':
          for (const state of Object.keys(targets)) {
            if (state === '*') continue;
            hookIds.add(`onEnter${cap(state)}`);
            methods[`onEnter${cap(state)}`] ??= () => undefined;
          }
          break;
        case 'onState':
          for (const state of Object.keys(targets)) {
            if (state === '*') continue;
            hookIds.add(`on${cap(state)}`);
            methods[`on${cap(state)}`] ??= () => undefined;
          }
          break;
        case 'onAfterTransition':
          hookIds.add('onAfterTransition');
          methods.onAfterTransition ??= () => undefined;
          break;
        case 'onAfter':
          hookIds.add(`onAfter${cap(event)}`);
          methods[`onAfter${cap(event)}`] ??= () => undefined;
          break;
        case 'on':
          hookIds.add(`on${cap(event)}`);
          methods[`on${cap(event)}`] ??= () => undefined;
          break;
      }
    }
  }
  return { methods, hookIds };
}

function buildMachine(
  spec: Fixture['spec'],
  overrides: Record<string, (...args: any[]) => any> = {},
): any {
  const { methods } = callbacksToMethods(spec.callbacks);
  return new (StateMachine as any)({
    init: spec.init,
    transitions: spec.transitions.map((t) => ({ name: t.name, from: t.from, to: t.to })),
    ...(spec.data ? { data: spec.data } : {}),
    methods: { ...methods, ...overrides },
  });
}

/** Collects every hook id a fixture's lifecycle/halted entries mention. */
function allHookIds(fixture: Fixture): Set<string> {
  const ids = new Set<string>(callbacksToMethods(fixture.spec.callbacks).hookIds);
  (fixture.expect.lifecycle ?? []).forEach((c) => c.order.forEach((id) => ids.add(id)));
  (fixture.expect.halted ?? []).forEach((c) => {
    ids.add(c.veto);
    c.notRun.forEach((id) => ids.add(id));
  });
  return ids;
}

describe('fsm contract v2', () => {
  test('there are fixtures to run', () => {
    expect(fixtures.length).toBeGreaterThan(0);
  });

  fixtures.forEach((fixture) => {
    describe(fixture.name, () => {
      test('initial state', () => {
        const fsm = buildMachine(fixture.spec);
        expect(fsm.state).toBe(fixture.expect.initialState);
      });

      if (fixture.expect.data) {
        test('data is readable', () => {
          const fsm = buildMachine(fixture.spec);
          for (const [key, value] of Object.entries(fixture.expect.data)) {
            expect(fsm[key]).toEqual(value);
          }
        });
      }

      fixture.expect.cases.forEach((c, i) => {
        test(`case ${i}: ${c.setup.join(' → ')} + ${c.event} → ${c.to}`, () => {
          const fsm = buildMachine(fixture.spec);
          c.setup.forEach((event) => {
            expect(fsm[methodFor(event)]()).toBe(true);
          });
          expect(fsm.can(c.event)).toBe(true);
          expect(fsm[methodFor(c.event)]()).toBe(true);
          expect(fsm.state).toBe(c.to);
        });
      });

      fixture.expect.invalid.forEach((c, i) => {
        test(`invalid ${i}: ${c.setup.join(' → ')} + ${c.event} rejected`, () => {
          const fsm = buildMachine(fixture.spec);
          c.setup.forEach((event) => {
            expect(fsm[methodFor(event)]()).toBe(true);
          });
          expect(fsm.can(c.event)).toBe(false);
          expect(fsm.cannot(c.event)).toBe(true);
          expect(() => fsm[methodFor(c.event)]()).toThrow();
          expect(fsm.state).toBe(c.state);
        });
      });

      // Introspection surface (spec/examples/introspection.json): can() is
      // state-scoped and reports false for unknown events (it never throws);
      // is() accepts a string or an array — fixture keys prefixed with
      // `list-` are membership checks over the `-`-separated states that
      // follow. Ordering decision: the TS core returns
      // transitions()/allStates()/allTransitions() in DECLARATION order,
      // including the pseudo-state 'none' in allStates and the implicit
      // 'init' in allTransitions (verified against dist/cjs), so these
      // three lists are compared EXACTLY (order and content) — the core is
      // the reference and no sorting is applied here.
      (fixture.expect.introspection ?? []).forEach((c, i) => {
        test(`introspection ${i}: setup [${c.setup.join(' → ') || 'initial'}]`, () => {
          const fsm = buildMachine(fixture.spec);
          c.setup.forEach((event) => {
            expect(fsm[methodFor(event)]()).toBe(true);
          });
          for (const [event, expected] of Object.entries(c.can)) {
            expect(fsm.can(event)).toBe(expected);
          }
          for (const [target, expected] of Object.entries(c.is)) {
            if (target.startsWith('list-')) {
              expect(fsm.is(target.slice('list-'.length).split('-'))).toBe(expected);
            } else {
              expect(fsm.is(target)).toBe(expected);
            }
          }
          expect(fsm.transitions()).toEqual(c.transitions);
          expect(fsm.allStates()).toEqual(c.allStates);
          expect(fsm.allTransitions()).toEqual(c.allTransitions);
        });
      });

      // Issue #19: instances built from the same spec are independent —
      // firing an event on one machine must not touch another machine
      // built from the same spec.
      if (fixture.expect.independentInstances) {
        test('independent instances: firing on one does not change the other', () => {
          const a = buildMachine(fixture.spec);
          const b = buildMachine(fixture.spec);
          const available = a.transitions();
          expect(available.length).toBeGreaterThan(0);
          expect(a[methodFor(available[0])]()).toBe(true);
          expect(b.state).toBe(fixture.expect.initialState);
          expect(b.transitions()).toEqual(available);
        });
      }

      // Issue #17: exceptions raised inside lifecycle hooks propagate to the
      // caller (not swallowed). Before the state-change step the state is
      // unchanged; after it, the state has already changed. The throwing
      // hook is attached with observe(hookId, fn) AFTER construction: the
      // constructor fires the implicit init transition, and generic hook ids
      // (onTransition, onEnterState) fire there too, so a throwing override
      // registered at build time would abort construction before the event
      // under test ever runs. observe() invalidates the observer cache and
      // the appended observer runs alongside the instance methods.
      (fixture.expect.exceptions ?? []).forEach((c, i) => {
        test(`exception ${i}: ${c.hook} throws on ${c.event} → state ${c.state}`, () => {
          const fsm = buildMachine(fixture.spec);
          let threw = false;
          fsm.observe(c.hook, () => {
            threw = true;
            throw new Error('boom');
          });
          c.setup.forEach((event) => {
            expect(fsm[methodFor(event)]()).toBe(true);
          });
          expect(() => fsm[methodFor(c.event)]()).toThrow('boom');
          expect(threw).toBe(true);
          expect(fsm.state).toBe(c.state);
        });
      });

      const lifecycle = fixture.expect.lifecycle ?? [];
      const halted = fixture.expect.halted ?? [];
      if (lifecycle.length > 0 || halted.length > 0) {
        const hookIds = [...allHookIds(fixture)];

        lifecycle.forEach((c, i) => {
          test(`lifecycle ${i}: ${c.setup.join(' → ')} + ${c.event} order`, () => {
            const fired: string[] = [];
            const loggers: Record<string, (...args: any[]) => any> = {};
            hookIds.forEach((id) => {
              loggers[id] = () => {
                fired.push(id);
              };
            });
            const fsm = buildMachine(fixture.spec, loggers);
            // construction fires the implicit init transition; reset the log
            fired.length = 0;
            c.setup.forEach((event) => {
              expect(fsm[methodFor(event)]()).toBe(true);
            });
            fired.length = 0;
            expect(fsm[methodFor(c.event)]()).toBe(true);
            expect(fired).toEqual(c.order);
          });
        });

        halted.forEach((c, i) => {
          test(`halted ${i}: veto at ${c.veto}`, () => {
            const fired: string[] = [];
            const loggers: Record<string, (...args: any[]) => any> = {};
            hookIds.forEach((id) => {
              loggers[id] = () => {
                fired.push(id);
              };
            });
            const fsm = buildMachine(fixture.spec, loggers);
            // The veto is attached AFTER construction (observe), exactly like
            // the exceptions block: the constructor fires the implicit init
            // transition, and generic hook ids (onBeforeTransition,
            // onTransition, ...) fire there too — a veto registered at build
            // time would veto the init itself and leave the machine in the
            // pseudo-state. observe() appends the veto runner after the
            // logging one, so the queue still runs the full position order.
            fsm.observe(c.veto, () => {
              fired.push(c.veto);
              return false;
            });
            fired.length = 0;
            c.setup.forEach((event) => {
              expect(fsm[methodFor(event)]()).toBe(true);
            });
            fired.length = 0;
            expect(fsm[methodFor(c.event)]()).toBe(false);
            expect(fsm.state).toBe(c.state);
            c.notRun.forEach((id) => {
              expect(fired).not.toContain(id);
            });
          });
        });
      }
    });
  });
});
