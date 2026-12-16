import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { existsSync } from 'node:fs';
import { type Incoming, type Outgoing, encode, decode } from '@open-flow/shared';
import { sidecarBinaryPath } from './paths.js';

const RESTART_DELAY_MS = 1000;
const MAX_RESTART_DELAY_MS = 30_000;

export class Sidecar extends EventEmitter {
  private child: ChildProcessWithoutNullStreams | null = null;
  private stdoutBuf = '';
  private stderrBuf = '';
  private shuttingDown = false;
  private ready = false;
  private restartDelay = RESTART_DELAY_MS;

  start(): void {
    if (this.child || this.shuttingDown) return;
    const binary = sidecarBinaryPath();
    if (!existsSync(binary)) {
      this.emit('fatal', new Error(`Sidecar binary missing at ${binary}. Run \`pnpm build:sidecar\`.`));
      return;
    }
    this.stdoutBuf = '';
    this.stderrBuf = '';
    const startedAt = Date.now();
    const child = spawn(binary, [], { stdio: ['pipe', 'pipe', 'pipe'] });
    this.child = child;

    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => this.handleStdout(chunk));
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk: string) => this.handleStderr(chunk));

    child.on('close', (code, signal) => {
      this.child = null;
      this.ready = false;
      this.emit('exit', { code, signal });
      if (Date.now() - startedAt >= MAX_RESTART_DELAY_MS) this.restartDelay = RESTART_DELAY_MS;
      if (!this.shuttingDown) this.scheduleRestart();
    });

    child.on('error', (err) => this.emit('childError', err));
    child.stdin.on('error', (err) => this.emit('childError', err));
  }

  send(msg: Outgoing): boolean {
    if (!this.ready || !this.child?.stdin.writable) return false;
    this.child.stdin.write(encode(msg));
    return true;
  }

  shutdown(): void {
    this.shuttingDown = true;
    if (this.child) {
      try {
        this.send({ type: 'shutdown' });
        this.child.stdin.end();
      } catch {
        // ignore
      }
      const child = this.child;
      setTimeout(() => {
        if (this.child === child) child.kill('SIGTERM');
      }, 1000).unref();
    }
  }

  private handleStdout(chunk: string): void {
    this.stdoutBuf += chunk;
    let idx: number;
    while ((idx = this.stdoutBuf.indexOf('\n')) >= 0) {
      const line = this.stdoutBuf.slice(0, idx);
      this.stdoutBuf = this.stdoutBuf.slice(idx + 1);
      const msg = decode(line) as Incoming | null;
      if (!msg) continue;
      if (msg.type === 'ready') this.ready = true;
      this.emit('message', msg);
    }
  }

  private handleStderr(chunk: string): void {
    this.stderrBuf += chunk;
    let idx: number;
    while ((idx = this.stderrBuf.indexOf('\n')) >= 0) {
      const line = this.stderrBuf.slice(0, idx);
      this.stderrBuf = this.stderrBuf.slice(idx + 1);
      if (line) this.emit('log', line);
    }
  }

  private scheduleRestart(): void {
    const delay = this.restartDelay;
    this.restartDelay = Math.min(this.restartDelay * 2, MAX_RESTART_DELAY_MS);
    setTimeout(() => {
      if (!this.shuttingDown) this.start();
    }, delay);
  }
}
