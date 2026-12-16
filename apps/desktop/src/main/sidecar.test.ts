import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Sidecar } from './sidecar.js';

const { spawn } = vi.hoisted(() => ({ spawn: vi.fn() }));
vi.mock('node:child_process', () => ({ spawn }));
vi.mock('node:fs', () => ({ existsSync: () => true }));
vi.mock('./paths.js', () => ({ sidecarBinaryPath: () => '/open-flow-sidecar' }));

function fakeChild() {
  return Object.assign(new EventEmitter(), {
    stdin: new PassThrough(),
    stdout: new PassThrough(),
    stderr: new PassThrough(),
    kill: vi.fn(),
  });
}

describe('Swift helper lifecycle', () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => {
    vi.useRealTimers();
    spawn.mockReset();
  });

  it('sends commands only after each process reports ready and discards partial messages after a restart', () => {
    const first = fakeChild();
    const second = fakeChild();
    spawn.mockReturnValueOnce(first).mockReturnValueOnce(second);
    const sidecar = new Sidecar();
    const messages = vi.fn();
    sidecar.on('message', messages);

    sidecar.start();
    expect(sidecar.send({ type: 'setPaused', paused: true })).toBe(false);
    first.stdout.write('{"type":"ready"}\n{"type":"model');
    expect(sidecar.send({ type: 'setPaused', paused: true })).toBe(true);
    expect(first.stdin.read().toString()).toBe('{"type":"setPaused","paused":true}\n');

    first.emit('close', 1, null);
    vi.advanceTimersByTime(1000);
    expect(spawn).toHaveBeenCalledTimes(2);
    expect(sidecar.send({ type: 'permissions.check' })).toBe(false);
    second.stdout.write('{"type":"ready"}\n');
    expect(messages.mock.calls).toEqual([[{ type: 'ready' }], [{ type: 'ready' }]]);
    expect(sidecar.send({ type: 'permissions.check' })).toBe(true);
  });

  it('backs off on repeated failures and cancels a scheduled restart on shutdown', () => {
    const first = fakeChild();
    const second = fakeChild();
    spawn.mockReturnValueOnce(first).mockReturnValueOnce(second);
    const sidecar = new Sidecar();
    sidecar.start();
    first.emit('close', 1, null);
    vi.advanceTimersByTime(1000);
    second.emit('close', 1, null);
    vi.advanceTimersByTime(1999);
    expect(spawn).toHaveBeenCalledTimes(2);
    sidecar.shutdown();
    vi.runAllTimers();
    expect(spawn).toHaveBeenCalledTimes(2);
  });
});
