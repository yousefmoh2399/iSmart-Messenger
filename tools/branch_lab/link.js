const net = require('node:net');
const tls = require('node:tls');
const { setTimeout: sleep } = require('node:timers/promises');
const { performance } = require('node:perf_hooks');

function createBranchLink(upstreamPort, certificate) {
  const profiles = {
    normal: { delay: 0, jitter: 0, upload: Infinity, download: Infinity },
    weak: { delay: 320, jitter: 120, upload: 12 * 1024, download: 24 * 1024 },
    severe: { delay: 750, jitter: 450, upload: 4 * 1024, download: 8 * 1024 },
    down: null,
  };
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
    for await (const chunk of source) {
      for (let offset = 0; offset < chunk.length; offset += 4096) {
        if (!profile || target.destroyed) return;
        const piece = chunk.subarray(offset, offset + 4096);
        const now = performance.now();
        const delivery = Math.max(next[direction], now + profile.delay +
          Math.random() * profile.jitter) + piece.length / profile[direction] * 1000;
        next[direction] = delivery;
        await sleep(Math.max(0, delivery - now));
        if (target.destroyed) return;
        counters[direction + 'Bytes'] += piece.length;
        await new Promise((resolve, reject) => target.write(piece, (error) => {
          if (error) reject(error);
          else resolve();
        }));
      }
    }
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

module.exports = { createBranchLink };
