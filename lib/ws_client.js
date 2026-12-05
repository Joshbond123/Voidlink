#!/usr/bin/env node
'use strict';
/**
 * VOIDLINK v3 — Node >=22 WebSocket <-> stdio binary pipe (websocat -b -E -q equivalent).
 * Usage: VL_WS_BASIC=<base64 user:pass> node ws_client.js <wss://host/path>
 * Secrets are read ONLY from environment variables — never from argv or disk.
 * Only binary WS frames are written to stdout; control/diagnostic text goes nowhere
 * unless VL_WS_DEBUG=1 (then stderr). Close frames end stdio cleanly.
 *
 * Important: stdin stays paused until the WS handshake completes; early bytes (such as
 * OpenSSH's immediate client identification banner) are queued and never dropped.
 */
const url = process.argv[2];
if (!url || typeof WebSocket !== 'function') {
  process.stderr.write('ws_client: wss:// URL argument and Node >=22 global WebSocket required\n');
  process.exit(2);
}
const debug = process.env.VL_WS_DEBUG === '1';
// Tunnel mode (default): stdin EOF does not kill the read side immediately.
// Set VL_WS_CLOSE_ON_EOF=1 when peer close on stdin EOF is desired.
const closeOnEof = process.env.VL_WS_CLOSE_ON_EOF === '1';
// Interactive PTY detach: Ctrl-] (0x1d) closes local stream with exit 130; remote PTY stays alive.
const detachKey = process.env.VL_WS_DETACH_KEY === '1' ? 0x1d : -1;
let detachRequested = false;

const headers = {};
if (process.env.VL_WS_BASIC) {
  headers.Authorization = 'Basic ' + process.env.VL_WS_BASIC;
} else if (process.env.VL_WS_SESSION_KEY) {
  headers['X-Session-API-Key'] = process.env.VL_WS_SESSION_KEY;
}

process.stdin.pause();

let ws;
try {
  ws = new WebSocket(url, { headers });
} catch (err) {
  process.stderr.write('ws_client: ' + (err && err.message ? err.message : String(err)) + '\n');
  process.exit(1);
}
ws.binaryType = 'arraybuffer';

let opened = false;
let stdinEnded = false;
let closing = false;
let closeSent = false;
let pingTimer = null;
let drainTimer = null;
let lingerTimer = null;
const preOpen = [];
let preOpenBytes = 0;
const HIGH_WATER = 256 * 1024;
const MAX_PREOPEN = 4 * 1024 * 1024;

function finish(code) {
  if (closing) return;
  closing = true;
  if (pingTimer) clearInterval(pingTimer);
  if (drainTimer) clearInterval(drainTimer);
  if (lingerTimer) clearTimeout(lingerTimer);
  try { process.stdin.pause(); } catch (_) {}
  setImmediate(() => process.exit(code));
}

function maybeCloseOnEof() {
  if (!stdinEnded || !opened || closeSent || closing) return;
  if (ws.bufferedAmount > 0) return; // wait for drainTimer to flush queued bytes first
  closeSent = true;
  try { ws.close(1000, 'stdin-eof'); } catch (_) {}
  lingerTimer = setTimeout(() => finish(0), closeOnEof ? 5000 : 15000);
  lingerTimer.unref();
}

function sendChunk(chunk) {
  // Copy into a standalone Uint8Array so Node Buffer pooling can never mutate queued data.
  const out = new Uint8Array(chunk.byteLength);
  out.set(chunk);
  ws.send(out);
}

process.stdin.on('data', (rawChunk) => {
  if (closing) return;
  let chunk = rawChunk;
  if (detachKey >= 0) {
    const idx = chunk.indexOf(detachKey);
    if (idx !== -1) {
      detachRequested = true;
      const before = chunk.subarray(0, idx);
      if (opened && before.length) {
        try { sendChunk(before); } catch (_) {}
      }
      // Give the WS a brief moment to flush preceding keystrokes, then close locally.
      const doDetach = () => {
        closeSent = true;
        try { ws.close(1000, 'user-detach'); } catch (_) {}
        setTimeout(() => finish(130), 60);
      };
      if (opened && ws.bufferedAmount > 0) setTimeout(doDetach, 40);
      else doDetach();
      return;
    }
  }
  if (!opened) {
    preOpenBytes += chunk.length;
    if (preOpenBytes > MAX_PREOPEN) {
      process.stderr.write('ws_client: handshake too slow (pre-open buffer exceeded)\n');
      finish(1);
      return;
    }
    preOpen.push(Buffer.from(chunk));
    process.stdin.pause();
    return;
  }
  try {
    sendChunk(chunk);
    if (ws.bufferedAmount > HIGH_WATER) process.stdin.pause();
  } catch (err) {
    if (debug) process.stderr.write('ws_client send: ' + err.message + '\n');
    finish(1);
  }
});

process.stdin.on('end', () => {
  stdinEnded = true;
  maybeCloseOnEof();
});

process.stdin.on('error', () => {
  stdinEnded = true;
  maybeCloseOnEof();
});

ws.addEventListener('open', () => {
  opened = true;
  try {
    for (const c of preOpen) sendChunk(c);
  } catch (err) {
    if (debug) process.stderr.write('ws_client flush: ' + err.message + '\n');
    finish(1);
    return;
  }
  preOpen.length = 0;
  preOpenBytes = 0;

  drainTimer = setInterval(() => {
    if (closing) return;
    if (ws.bufferedAmount <= HIGH_WATER / 2 && !stdinEnded) {
      process.stdin.resume();
    }
    maybeCloseOnEof();
  }, 25);

  pingTimer = setInterval(() => {
    try { ws.ping(); } catch (_) {}
  }, 20000);

  if (!stdinEnded) process.stdin.resume();
  maybeCloseOnEof();
});

ws.addEventListener('message', (ev) => {
  if (closing) return;
  if (typeof ev.data === 'string') {
    if (debug) process.stderr.write('ws_client text: ' + ev.data.slice(0, 200) + '\n');
    return;
  }
  const buf = Buffer.from(ev.data);
  if (buf.length) process.stdout.write(buf);
});

ws.addEventListener('error', (ev) => {
  if (debug) process.stderr.write('ws_client error: ' + (ev.message || 'websocket error') + '\n');
});

ws.addEventListener('close', (ev) => {
  if (debug) process.stderr.write(`ws_client close code=${ev.code} reason=${ev.reason || ''}\n`);
  if (detachRequested) { finish(130); return; }
  const abnormal = !opened || (ev.code !== 1000 && ev.code !== 1001 && ev.code !== 1005);
  finish(abnormal ? 1 : 0);
});

for (const sig of ['SIGTERM', 'SIGHUP']) {
  process.on(sig, () => {
    try { ws.close(1000, 'signal'); } catch (_) {}
    finish(0);
  });
}
