const net = require('node:net');
const tls = require('node:tls');
const { setTimeout: sleep } = require('node:timers/promises');
const { performance } = require('node:perf_hooks');

const profiles = {
  normal: { delay: 0, jitter: 0, upload: Infinity, download: Infinity },
  weak: { delay: 320, jitter: 120, upload: 12 * 1024, download: 24 * 1024 },
  severe: { delay: 750, jitter: 450, upload: 4 * 1024, download: 8 * 1024 },
  'rtt-2000': { delay: 900, jitter: 100, upload: 40 * 1024, download: 40 * 1024 },
  'rtt-2800': { delay: 1100, jitter: 300, upload: 20 * 1024, download: 20 * 1024 },
  down: null,
};

function createBranchLink(upstreamPort, certificate) {
  let profile = profiles.normal;
  const sockets = new Set();
  const next = { upload: 0, download: 0 };
  const counters = { connections: 0, uploadBytes: 0, downloadBytes: 0, droppedConnections: 0 };

  function track(socket) {
    sockets.add(socket);
    socket.on('error', () => {});
    socket.once('close', () => sockets.delete(socket));
    socket.setNoDelay();
    return socket;
  }

  async function copy(source, target, direction) {
    const queue = [];
    let lastDelivery = 0;

    async function deliver() {
      const { piece, delivery } = queue.shift();
      const wait = delivery - performance.now();
      if (wait > 0) await sleep(wait);
      if (target.destroyed) return;
      counters[direction + 'Bytes'] += piece.length;
      await new Promise((resolve, reject) => target.write(piece, (error) => {
        if (error) reject(error);
        else resolve();
      }));
    }

    // Deliver while reading the next source chunk. A slow sender can pause
    // between HTTP frames, so a partially filled window must still drain.
    let pumping;
    let failure;
    let wakeProducer;
    function startPump() {
      pumping ??= (async () => {
        try {
          while (queue.length && !target.destroyed) {
            await deliver();
            wakeProducer?.();
            wakeProducer = undefined;
          }
        } catch (error) {
          failure = error;
          source.destroy();
          target.destroy();
        } finally {
          wakeProducer?.();
          wakeProducer = undefined;
          pumping = undefined;
        }
      })();
    }
    for await (const chunk of source) {
      for (let offset = 0; offset < chunk.length; offset += 4096) {
        // Bound bytes waiting on propagation or downstream backpressure.
        if (queue.length >= 16) {
          await new Promise((resolve) => { wakeProducer = resolve; });
        }
        if (!profile || target.destroyed) return;
        const piece = chunk.subarray(offset, offset + 4096);
        const now = performance.now();
        next[direction] = Math.max(next[direction], now) +
          piece.length / profile[direction] * 1000;
        lastDelivery = Math.max(lastDelivery, next[direction] + profile.delay +
          Math.random() * profile.jitter);
        queue.push({ piece, delivery: lastDelivery });
        startPump();
      }
    }
    await pumping;
    if (failure) throw failure;
    target.end();
  }

  function relay(client, upstream, shaped) {
    const close = () => { client.destroy(); upstream.destroy(); };
    client.once('error', close);
    upstream.once('error', close);
    if (shaped) {
      Promise.all([copy(client, upstream, 'upload'), copy(upstream, client, 'download')])
        .catch(close);
    } else {
      client.pipe(upstream).pipe(client);
    }
  }

  const terminator = tls.createServer({ ...certificate, allowHalfOpen: true }, (socket) => {
    relay(track(socket), track(net.connect({ port: upstreamPort, host: '127.0.0.1', allowHalfOpen: true })), false);
  });
  const gateway = net.createServer({ allowHalfOpen: true }, (socket) => {
    counters.connections++;
    if (!profile) { socket.destroy(); return; }
    const peer = tls.connect({
      host: '127.0.0.1',
      port: terminator.address().port,
      servername: 'localhost',
      ca: certificate.cert,
      allowHalfOpen: true,
    });
    relay(track(socket), track(peer), true);
  });

  return {
    gateway, terminator, counters,
    setProfile(name) {
      if (!Object.hasOwn(profiles, name)) throw new Error('Unknown branch link profile');
      profile = profiles[name];
      if (name === 'down') {
        counters.droppedConnections += sockets.size;
        for (const socket of sockets) socket.destroy();
      }
      next.upload = next.download = 0;
    },
    close() {
      for (const socket of sockets) socket.destroy();
      gateway.close();
      terminator.close();
    },
  };
}

module.exports = { createBranchLink, profiles };
