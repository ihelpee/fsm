import StateMachine from '../src/index';

const SM: any = (StateMachine as any).default || StateMachine;

/**
 * Parity probes: ground-truth facts confirmed by the core audit (see ts/PARITY.md).
 * Each test pins one behaviour other language implementations must match.
 * These tests document current core behaviour — including spots where the
 * contract prose diverges from the code (see PARITY.md §3).
 */
describe('parity probes (ground truth)', () => {
  const positions = [
    'onBeforeTransition', 'onBeforeOpen', 'onLeaveState', 'onLeaveClosed',
    'onTransition', 'onEnterState', 'onEnterOpened', 'onOpened',
    'onAfterTransition', 'onAfterOpen', 'onOpen',
  ];

  function lifecycleMachine(vetoAt: string | null) {
    // hooks are armed AFTER construction: the implicit init transition
    // (none -> closed) fires them during the constructor (GT-1)
    const log: string[] = [];
    const armed = { armed: false };
    const hooks: Record<string, (...args: any[]) => any> = {};
    for (const id of positions) {
      hooks[id] = () => {
        if (!armed.armed) return undefined;
        log.push(id);
        return vetoAt === id ? false : undefined;
      };
    }
    const m = new SM({
      init: 'closed',
      transitions: [
        { name: 'open', from: 'closed', to: 'opened' },
        { name: 'close', from: 'opened', to: 'closed' },
      ],
      methods: hooks,
    });
    armed.armed = true;
    return { m, log };
  }

  test('GT-6: halt at each lifecycle position — fire false, state changed only after step 6', () => {
    // positions 1-5: state unchanged; 7-11 (after doTransit at 6): state already changed
    const unchanged = ['onBeforeTransition', 'onBeforeOpen', 'onLeaveState', 'onLeaveClosed', 'onTransition'];
    const changed = ['onEnterState', 'onEnterOpened', 'onOpened', 'onAfterTransition', 'onAfterOpen', 'onOpen'];
    for (const veto of [...unchanged, ...changed]) {
      const { m, log } = lifecycleMachine(veto);
      expect(m.open()).toBe(false);
      expect(m.state).toBe(unchanged.includes(veto) ? 'closed' : 'opened');
      // no hook after the veto ran
      expect(log[log.length - 1]).toBe(veto);
    }
  });

  test('GT-6b: only boolean false vetoes; other values continue', () => {
    for (const v of [undefined, true, null, 0, '']) {
      const log: string[] = [];
      const hooks: Record<string, (...args: any[]) => any> = {};
      const armed = { armed: false };
      for (const id of positions) hooks[id] = () => { if (!armed.armed) return undefined; log.push(id); return id === 'onBeforeOpen' ? v : undefined; };
      const m = new SM({ init: 'closed', transitions: [{ name: 'open', from: 'closed', to: 'opened' }], methods: hooks });
      armed.armed = true;
      expect(m.open()).not.toBe(false);
      expect(m.state).toBe('opened');
      expect(log).toHaveLength(11);
    }
  });

  test('GT-1: implicit init transition runs the full queue during construction', () => {
    const ran: string[] = [];
    new SM({
      init: 'ready', transitions: [],
      methods: {
        onBeforeInit: () => { ran.push('onBeforeInit'); },
        onInit: () => { ran.push('onInit'); },
        onBeforeTransition: () => { ran.push('onBeforeTransition'); },
        onLeaveState: () => { ran.push('onLeaveState'); },
        onTransition: () => { ran.push('onTransition'); },
        onEnterState: () => { ran.push('onEnterState'); },
        onEnterReady: () => { ran.push('onEnterReady'); },
        onReady: () => { ran.push('onReady'); },
        onAfterTransition: () => { ran.push('onAfterTransition'); },
      },
    });
    expect(ran).toEqual([
      'onBeforeTransition', 'onBeforeInit', 'onLeaveState', 'onTransition',
      'onEnterState', 'onEnterReady', 'onReady', 'onAfterTransition', 'onInit',
    ]);
  });

  test('GT-1b: a hook returning false during init does not throw from the constructor', () => {
    expect(() => new SM({ init: 'ready', transitions: [], methods: { onBeforeInit: () => false } })).not.toThrow();
  });

  test('GT-2: no init means state "none" and allStates includes it', () => {
    const m: any = new SM({ transitions: [{ name: 'go', from: 'none', to: 'a' }] });
    expect(m.state).toBe('none');
    expect(m.allStates()).toContain('none');
    expect(m.go()).toBe(true);
    expect(m.state).toBe('a');
  });

  test('GT-3: transition methods and hook ids are camelized', () => {
    const ran: string[] = [];
    const m: any = new SM({
      init: 'dark_mode',
      transitions: [
        { name: 'toggle-x', from: 'dark_mode', to: 'light_mode' },
        { name: 'open-door', from: 'light_mode', to: 'dark_mode' },
      ],
      methods: {
        onBeforeToggleX: () => { ran.push('beforeToggleX'); },
        onEnterLightMode: () => { ran.push('enterLightMode'); },
        onLightMode: () => { ran.push('lightMode'); },
      },
    });
    expect(typeof m['toggle-x']).toBe('undefined');
    expect(typeof m.toggleX).toBe('function');
    m.toggleX();
    expect(m.state).toBe('light_mode');
    expect(ran).toEqual(['beforeToggleX', 'enterLightMode', 'lightMode']);
  });

  test('GT-4: fire without a mapping throws before any hook and leaves state untouched', () => {
    const ran: string[] = [];
    const m: any = new SM({
      init: 'a', transitions: [{ name: 'go', from: 'a', to: 'b' }],
      methods: { onBeforeTransition: () => { ran.push('before'); } },
    });
    ran.length = 0;
    // undeclared events have no generated method; fire() through the internal API
    expect(() => m._fsm.fire('nonexistent', [])).toThrow(/transition is invalid in current state/);
    expect(m.state).toBe('a');
    expect(ran).toHaveLength(0);
  });

  test('GT-5: lifecycle.event is the running hook id, not the fired event name', () => {
    let seen: any = null;
    const m: any = new SM({
      init: 'a', transitions: [{ name: 'open', from: 'a', to: 'b' }],
      methods: { onBeforeOpen: (lc: any) => { seen = { transition: lc.transition, from: lc.from, to: lc.to, event: lc.event, hasFsm: !!lc.fsm }; } },
    });
    m.open();
    expect(seen).toEqual({ transition: 'open', from: 'a', to: 'b', event: 'onBeforeOpen', hasFsm: true });
  });

  test('GT-7: to absent (or "*") is a full no-op — enter/leave hooks skipped', () => {
    const ran: string[] = [];
    const armed = { armed: false };
    const m: any = new SM({
      init: 'a', transitions: [{ name: 'noop', from: 'a' }, { name: 'noop2', from: 'a', to: '*' }],
      methods: {
        onBeforeNoop: () => { if (armed.armed) ran.push('beforeNoop'); },
        onLeaveState: () => { if (armed.armed) ran.push('leaveState'); },
        onEnterState: () => { if (armed.armed) ran.push('enterState'); },
        onAfterNoop: () => { if (armed.armed) ran.push('afterNoop'); },
        onNoop: () => { if (armed.armed) ran.push('noop'); },
      },
    });
    armed.armed = true;
    ran.length = 0;
    expect(m.noop()).not.toBe(false);
    expect(m.noop2()).not.toBe(false);
    expect(m.state).toBe('a');
    expect(ran).not.toContain('leaveState');
    expect(ran).not.toContain('enterState');
    expect(ran).toContain('noop');
  });

  test('GT-8: from "*" registers in the wildcard map — available from every state', () => {
    const m: any = new SM({ init: 'a', transitions: [{ name: 'any', to: 'b' }] });
    expect(m.can('any')).toBe(true);
    expect(m.transitions()).toContain('any');
    expect(m.any()).toBe(true);
    expect(m.state).toBe('b');
  });

  test('GT-9/GT-10: can() is false while pending and never throws (conditional to probed)', () => {
    const seen: string[] = [];
    let mRef: any = null;
    mRef = new SM({
      init: 'a',
      transitions: [
        { name: 'go', from: 'a', to: 'b' },
        { name: 'other', from: 'a', to: 'c' },
      ],
      methods: {
        onBeforeTransition: () => {
          if (mRef) seen.push('can(other)=' + mRef.can('other') + ' pending=' + mRef._fsm.isPending());
        },
      },
    });
    mRef.go();
    expect(seen).toEqual(['can(other)=false pending=true']);
    // machine is now at 'b': 'go' is only mapped from 'a'
    expect(mRef.can('go')).toBe(false);

    // conditional destinations are probed by can() without throwing
    const m2: any = new SM({
      init: 'a',
      transitions: [
        { name: 'boom', from: 'a', to: () => { throw new Error('nope'); } },
        { name: 'undef', from: 'a', to: () => undefined },
        { name: 'ok', from: 'a', to: () => 'z' },
      ],
    });
    expect(m2.can('boom')).toBe(false);
    expect(m2.can('undef')).toBe(false);
    expect(m2.can('ok')).toBe(true);
    // firing a throwing conditional propagates the error
    expect(() => m2.boom()).toThrow('nope');
    expect(m2.state).toBe('a');
    // firing a conditional resolving undefined is an invalid transition
    expect(() => m2.undef()).toThrow(/transition is invalid in current state/);
  });

  test('GT-12: reserved transition names are rejected via camelize', () => {
    for (const name of ['state', 'is', 'can', 'cannot', 'observe', 'transitions', 'allStates', 'allTransitions', 'toString', 'hasOwnProperty', 'constructor', 'prototype', 'valueOf', 'onInvalidTransition', 'onPendingTransition']) {
      expect(() => { try { new SM({ init: 'a', transitions: [{ name, from: 'a', to: 'b' }] }); } catch (e: any) { throw new Error(name + ': ' + e.message); } }).toThrow(/reserved/);
    }
    // PARITY.md D3/finding: '_fsm' is in RESERVED_NAMES but the check compares
    // camelize(name) — camelize('_fsm') is 'Fsm', so '_fsm' is NOT rejected.
    // The transition becomes method 'Fsm'.
    const mFsm: any = new SM({ init: 'a', transitions: [{ name: '_fsm', from: 'a', to: 'b' }] });
    expect(typeof mFsm.Fsm).toBe('function');
    expect(mFsm.Fsm()).toBe(true);
    expect(mFsm.state).toBe('b');
    // and 'isPending' / 'init' are not reserved either
    expect(() => new SM({ init: 'a', transitions: [{ name: 'isPending', from: 'a', to: 'b' }] })).not.toThrow();
    expect(() => new SM({ init: 'a', transitions: [{ name: 'init', from: 'b', to: 'c' }] })).not.toThrow();
    // transition named __proto__ becomes method "Proto" without prototype pollution
    const m: any = new SM({ init: 'a', transitions: [{ name: '__proto__', from: 'a', to: 'b' }] });
    expect(typeof m.Proto).toBe('function');
    expect(m.Proto()).toBe(true);
    expect(m.state).toBe('b');
    expect(({} as any).polluted).toBeUndefined();
  });

  test('GT-13: data with __proto__ key does not pollute', () => {
    const bad = JSON.parse('{"init":"a","data":{"__proto__":{"polluted":true},"ok":1},"transitions":[]}');
    const m: any = new SM(bad);
    expect(m.ok).toBe(1);
    expect(({} as any).polluted).toBeUndefined();
    expect(m.polluted).toBeUndefined();
  });

  test('GT-14: fire returns the last observer result, true when undefined', () => {
    const m14: any = new SM({ init: 'a', transitions: [{ name: 'go', from: 'a', to: 'b' }], methods: { onGo: () => 42 } });
    expect(m14.go()).toBe(42);
    const m14b: any = new SM({ init: 'a', transitions: [{ name: 'go', from: 'a', to: 'b' }] });
    expect(m14b.go()).toBe(true);
  });

  test('GT-15: throwing observer propagates and clears pending', () => {
    const m: any = new SM({
      init: 'a', transitions: [{ name: 'go', from: 'a', to: 'b' }],
      methods: { onGo: () => { throw new Error('boom'); } },
    });
    expect(() => m.go()).toThrow('boom');
    expect(m._fsm.isPending()).toBe(false);
  });

  test('GT-16: data function receives constructor args', () => {
    class Door { public wasOpen: boolean; constructor(open: boolean) { this.wasOpen = open; } }
    const Ctor: any = SM.factory(Door, {
      init: 'closed', transitions: [{ name: 'open', from: 'closed', to: 'opened' }],
      data: (arg: any) => ({ gotArg: JSON.stringify(arg) }),
    });
    const d: any = new Ctor(true);
    // config.data.apply(context, args) — the constructor args are SPREAD, not passed as an array
    expect(d.gotArg).toBe('true');
    expect(d.wasOpen).toBe(true);
  });

  test('GT-18: default self-loop skips enter/leave steps', () => {
    const ran: string[] = [];
    const armed = { armed: false };
    const m: any = new SM({
      init: 'a', transitions: [{ name: 'self', from: 'a', to: 'a' }],
      methods: {
        onBeforeSelf: () => { if (armed.armed) ran.push('beforeSelf'); },
        onLeaveState: () => { if (armed.armed) ran.push('leaveState'); },
        onEnterState: () => { if (armed.armed) ran.push('enterState'); },
        onAfterSelf: () => { if (armed.armed) ran.push('afterSelf'); },
        onSelf: () => { if (armed.armed) ran.push('onSelf'); },
      },
    });
    armed.armed = true;
    ran.length = 0;
    expect(m.self()).not.toBe(false);
    expect(m.state).toBe('a');
    expect(ran).toEqual(['beforeSelf', 'afterSelf', 'onSelf']);
  });

  test('GT-19: state setter always throws', () => {
    const m: any = new SM({ init: 'a', transitions: [] });
    expect(() => { m.state = 'zzz'; }).toThrow('use transitions to change state');
  });

  test('D1 (prose-vs-code): can() is per-state — event declared for another state is NOT available', () => {
    // contracts/README.md prose says such events are "still available" in can();
    // the code and the traffic-light fixture say false. This test pins the CODE.
    const m: any = new SM({ init: 'green', transitions: [{ name: 'panic', from: 'yellow', to: 'red' }] });
    expect(m.can('panic')).toBe(false);
    expect(m.cannot('panic')).toBe(true);
  });

  test('D2 (prose-vs-code): transitions()/allStates() are NOT sorted (insertion order)', () => {
    const m: any = new SM({
      init: 'z',
      transitions: [
        { name: 'zebra', from: 'z', to: 'b' },
        { name: 'apple', from: 'z', to: 'c' },
      ],
    });
    // insertion order, not sorted — contract README says "sorted"
    expect(m.transitions()).toEqual(['init', 'zebra', 'apple'].filter((x) => x !== 'init'));
    expect(m.allTransitions()[0]).toBe('init');
  });
});