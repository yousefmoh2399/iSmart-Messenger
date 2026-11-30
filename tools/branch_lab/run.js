const assert = require('node:assert/strict');
const { spawn, execFileSync } = require('node:child_process');
const { randomBytes, randomUUID, createHash } = require('node:crypto');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: sleep } = require('node:timers/promises');
const { createBranchLink, profiles } = require('./link');

const repo = path.resolve(__dirname, '../..');
const processes = [];
const root = process.env.ISMART_LAB_ROOT || os.tmpdir();
const username = process.env.ISMART_LAB_USERNAME || 'demo_user';
const password = process.env.ISMART_LAB_PASSWORD;
const bind = process.env.ISMART_LAB_BIND || '127.0.0.1';
const bindPort = Number(process.env.ISMART_LAB_PORT || 52172);
const keep = process.argv.includes('--keep');
const testProfile = process.argv.find((arg) => arg.startsWith('--profile='))?.slice(10) ||
  (process.argv.includes('--severe') ? 'severe' : 'weak');
let link;
let gatewayMonitor;

function runProcess(command, args, dir, env, logfile) {
  const fd = fs.openSync(logfile, 'a');
  try {
    const proc = spawn(command, args, { cwd: dir, env, windowsHide: true, stdio: ['ignore', fd, fd] });
    proc.on('error', (error) => fs.appendFileSync(logfile, error.message + '\n'));
    processes.push(proc);
    return proc;
  } finally {
    fs.closeSync(fd);
  }
}

function listen(server, port, host) {
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => resolve(server.address().port));
  });
}

async function freePort() {
  const server = net.createServer();
  const port = await listen(server, 0, '127.0.0.1');
  await new Promise((resolve) => server.close(resolve));
  return port;
}

async function waitFor(check, label) {
  for (let attempt = 0; attempt < 180; attempt++) {
    if (await check().catch(() => false)) return;
    await sleep(500);
  }
  throw new Error(label + ' did not start. See the lab logs.');
}

function portReady(port) {
  return new Promise((resolve) => {
    const socket = net.connect(port, '127.0.0.1');
    socket.once('error', () => resolve(false));
    socket.once('connect', () => { socket.end(); resolve(true); });
    socket.setTimeout(1000, () => { socket.destroy(); resolve(false); });
  });
}

function nextSocketEvent(socket, type, predicate = () => true) {
  return new Promise((resolve, reject) => {
    const signal = AbortSignal.timeout(20000);
    const onEvent = (event) => {
      if (!predicate(event)) return;
      signal.removeEventListener('abort', onTimeout);
      socket.removeEventListener(type, onEvent);
      resolve(event);
    };
    function onTimeout() {
      socket.removeEventListener(type, onEvent);
      reject(new Error('Realtime scenario timed out waiting for ' + type));
    }
    signal.addEventListener('abort', onTimeout, { once: true });
    socket.addEventListener(type, onEvent);
  });
}

async function openRealtime(url, token) {
  const address = new URL('/socket.io/?EIO=4&transport=websocket', url);
  address.protocol = 'ws:';
  const socket = new WebSocket(address);
  socket.addEventListener('message', ({ data }) => {
    if (data.startsWith('0')) socket.send('40' + JSON.stringify({ token, deviceUid: 'branch-lab-api' }));
    if (data === '2') socket.send('3');
  });
  try {
    await nextSocketEvent(socket, 'message', ({ data }) => data.startsWith('40'));
    return socket;
  } catch (error) {
    socket.close();
    throw error;
  }
}

function readAccessToken(session) {
  return session.accessToken || session.data?.accessToken || session.token || session.data?.token;
}

async function testBranch(url, runDirectory) {
  const report = [];
  function measure(name, start, detail = {}) {
    report.push({ name, ms: Math.round(performance.now() - start), ...detail });
  }
  async function request(route, { token, data, ...options } = {}) {
    const response = await fetch(url + route, {
      signal: AbortSignal.timeout(150000),
      ...options,
      method: options.method || (data ? 'POST' : 'GET'),
      headers: {
        ...(data ? { 'Content-Type': 'application/json' } : {}),
        ...(token ? { Authorization: 'Bearer ' + token } : {}),
        ...options.headers,
      },
      body: data ? JSON.stringify(data) : options.body,
    });
    assert.ok(response.ok, route + ' returned HTTP ' + response.status);
    return response;
  }
  let start = performance.now();
  await (await request('/health')).arrayBuffer();
  measure('Normal link health', start);

  link.setProfile(testProfile);
  const probeSamples = [];
  for (let attempt = 0; attempt < 3; attempt++) {
    start = performance.now();
    await (await request('/health')).arrayBuffer();
    probeSamples.push(Math.round(performance.now() - start));
  }
  report.push({ name: 'Shaped HTTP health round trip', samplesMs: probeSamples });
  start = performance.now();
  const session = await (await request('/api/auth/login', {
    data: { username, password, deviceUid: 'branch-lab-api', platform: 'desktop_electron' },
  })).json();
  const token = readAccessToken(session);
  assert.ok(token, 'Login response must contain an access token');
  measure('Shaped link login', start);

  await (await request('/api/auth/me', { token })).json();
  const chats = await (await request('/api/chat/conversations', { token })).json();
  const list = chats.conversations || chats.data?.conversations || chats.data;
  assert.ok(Array.isArray(list), 'Expected chat list');
  const conversation = list.find((item) => item.name === 'Branch lab');
  assert.ok(conversation, 'Lab conversation must be visible');
  const id = conversation.id || conversation._id;
  const direct = list.find((item) => item.type === 'direct');

  const message = { conversationId: id, content: 'Branch reconnect check', clientMessageId: randomUUID() };
  start = performance.now();
  const send = async () => {
    const result = await (await request('/api/chat/messages', { token, data: message })).json();
    const posted = result.message || result.data?.message;
    assert.ok(posted?.id, 'Expected a confirmed message');
    return posted.id;
  };
  const incoming = ({ data }) => data.startsWith('42["receive_message"');
  const socket = await openRealtime(url, token);
  try {
    const [first, event] = await Promise.all([send(), nextSocketEvent(socket, 'message', incoming)]);
    const groupEvent = JSON.parse(event.data.slice(2))[1];
    assert.equal(groupEvent.id, first);
    assert.equal(groupEvent.conversationType, 'group');
    const disconnected = nextSocketEvent(socket, 'close');
    link.setProfile('down');
    await Promise.all([disconnected, assert.rejects(fetch(url + '/health', { signal: AbortSignal.timeout(4000) }))]);
    await sleep(1800);
    link.setProfile(testProfile);
    const retry = await send();
    assert.equal(retry, first, 'Resending after a disconnect must not duplicate the message');
    await (await request('/api/chat/conversations/' + id + '/messages', { token })).json();
    const reconnected = await openRealtime(url, token);
    try {
      message.clientMessageId = randomUUID();
      const [second, after] = await Promise.all([send(), nextSocketEvent(reconnected, 'message', incoming)]);
      assert.equal(JSON.parse(after.data.slice(2))[1].id, second);
    } finally {
      reconnected.close();
    }
    measure('Realtime drop, reconnect, and resend without duplicate', start);
    start = performance.now();
    const peer = await (await request('/api/auth/login', {
      data: { username: 'branch_lab_peer', password, deviceUid: 'branch-lab-peer', platform: 'desktop_electron' },
    })).json();
    const peerToken = readAccessToken(peer);
    assert.ok(peerToken);
    assert.ok(direct, 'Direct conversation should be visible');
    const directId = direct.id || direct._id;
    const listener = await openRealtime(url, token);
    try {
      const [directResponse, directEvent] = await Promise.all([
        request('/api/chat/messages', {
          token: peerToken,
          data: { conversationId: directId, content: 'Branch direct notification', clientMessageId: randomUUID() },
        }),
        nextSocketEvent(listener, 'message', incoming),
      ]);
      const directPosted = await directResponse.json();
      const directMessageId = (directPosted.message || directPosted.data?.message).id;
      const directIncoming = JSON.parse(directEvent.data.slice(2))[1];
      assert.equal(directIncoming.id, directMessageId);
      assert.equal(directIncoming.conversationType, 'direct');
      const [reactionResponse, reactionEvent] = await Promise.all([
        request('/api/chat/messages/' + first + '/reactions', { token: peerToken, method: 'PATCH', data: { emoji: '👍' } }),
        nextSocketEvent(listener, 'message', ({ data }) => data.startsWith('42["message_reaction_added"')),
      ]);
      const reaction = await reactionResponse.json();
      const reactedMessage = reaction.message || reaction.data?.message;
      assert.ok(Object.values(reactedMessage.metadata.reactorNames).includes('Branch lab peer'));
      assert.equal(JSON.parse(reactionEvent.data.slice(2))[1].conversationType, 'group');
    } finally {
      listener.close();
    }
    measure('Direct message, group reaction and reactor name', start);
  } finally {
    socket.close();
  }

  const file = randomBytes(128 * 1024);
  const form = new FormData();
  form.set('conversationId', id);
  form.set('file', new Blob([file]), 'branch-fixture.bin');
  start = performance.now();
  const upload = await (await request('/api/chat/messages', { token, method: 'POST', body: form })).json();
  measure('Shaped link upload', start, { bytes: file.length });
  const attachment = upload.message || upload.data?.message;
  assert.ok(attachment?.fileUrl, 'Attachment URL is missing');
  const downloadPath = new URL(attachment.fileUrl, url).pathname.replace(/\/file$/, '/download');
  start = performance.now();
  const initial = await request(downloadPath, { token, headers: { Range: 'bytes=0-32767' } });
  const tag = initial.headers.get('etag');
  assert.ok(tag, 'Attachment validator is missing');
  assert.equal(initial.status, 206);
  const head = Buffer.from(await initial.arrayBuffer());
  link.setProfile('down');
  await sleep(900);
  link.setProfile(testProfile);
  const remaining = await request(downloadPath, {
    token, headers: { Range: 'bytes=' + head.length + '-', 'If-Range': tag },
  });
  assert.equal(remaining.status, 206);
  const merged = Buffer.concat([head, Buffer.from(await remaining.arrayBuffer())]);
  assert.equal(createHash('sha256').update(merged).digest('hex'), createHash('sha256').update(file).digest('hex'));
  measure('Resumed attachment after outage', start, { bytes: merged.length });

  if (testProfile.startsWith('rtt-')) {
    const largeContent = randomBytes(512 * 1024);
    const uploadForm = new FormData();
    uploadForm.set('conversationId', id);
    uploadForm.set('file', new Blob([largeContent]), 'concurrent-transfer.bin');
    start = performance.now();
    const transfer = request('/api/chat/messages', { token, method: 'POST', body: uploadForm })
      .then((response) => response.json())
      .then(() => measure('512 KiB upload concurrent with text', start, { bytes: largeContent.length }));
    const duringUpload = performance.now();
    message.clientMessageId = randomUUID();
    message.content = 'Message while uploading large file';
    await Promise.all([
      transfer,
      sleep(700).then(send).then(() => measure('Text confirmation while uploading', duringUpload)),
    ]);
  }

  start = performance.now();
  const update = await request('/api/updates/devices/heartbeat', {
    token,
    data: { deviceUid: 'branch-lab-api', platform: 'desktop_electron', appVersion: '1.1.32', architecture: 'ia32' },
  });
  const info = await update.json();
  assert.equal(info.success, true, 'Empty update catalog failed');
  assert.equal(info.data?.activeTask ?? null, null, 'An empty update catalog must not schedule a download');
  measure('Check for updates with no release published', start);
  start = performance.now();
  const registration = await (await request('/api/users/me/push-devices', {
    token,
    data: {
      token: 'synthetic-' + randomUUID(),
      platform: 'android',
      deviceId: 'branch-lab-tone-registration',
      notificationToneId: 'alert',
      groupNotificationToneId: 'chime',
    },
  })).json();
  const registered = registration.device || registration.data?.device;
  assert.equal(registered.notificationToneId, 'alert');
  assert.equal(registered.groupNotificationToneId, 'chime');
  measure('Register distinct direct and group push tones', start);
  const summary = { profile: testProfile, configuration: profiles[testProfile], scenarios: report, traffic: link.counters };
  fs.writeFileSync(path.join(runDirectory, 'results.json'), JSON.stringify(summary, null, 2));
  console.log(JSON.stringify(summary, null, 2));
}

function stop() {
  if (gatewayMonitor) clearInterval(gatewayMonitor);
  link?.close();
  for (const proc of processes) proc.kill();
}

async function main() {
  assert.ok(profiles[testProfile], 'Unknown test profile: ' + testProfile);
  assert.ok(password, 'Set ISMART_LAB_PASSWORD before starting the lab');
  if (bind !== '127.0.0.1') {
    const isolatedInterface = Object.entries(os.networkInterfaces()).some(([name, addresses]) =>
      /\bVMnet1$/i.test(name) && addresses.some((entry) => entry.family === 'IPv4' && entry.address === bind));
    assert.ok(isolatedInterface, 'Bind to loopback or the VMware host-only VMnet1 interface');
  }
  const runDirectory = fs.mkdtempSync(path.join(root, 'run-'));
  console.log('Lab files: ' + runDirectory);
  const isolatedBackend = path.join(runDirectory, 'backend');
  fs.mkdirSync(isolatedBackend);
  fs.cpSync(path.join(repo, 'backend', 'src'), path.join(isolatedBackend, 'src'), { recursive: true });
  fs.symlinkSync(path.join(repo, 'backend', 'node_modules'), path.join(isolatedBackend, 'node_modules'), 'junction');
  const db = path.join(runDirectory, 'mongo');
  fs.mkdirSync(db);
  const mongoPort = await freePort();
  const backendPort = await freePort();
  const env = {
    PATH: process.env.PATH, SystemRoot: process.env.SystemRoot, TEMP: process.env.TEMP, TMP: process.env.TMP,
    HOST: '127.0.0.1', PORT: String(backendPort),
    MONGODB_URI: 'mongodb://127.0.0.1:' + mongoPort + '/ismart_branch_lab',
    NODE_ENV: 'development', JWT_SECRET: randomBytes(48).toString('hex'),
    BASE_URL: 'http://' + bind + ':' + bindPort,
    UPLOADS_DIR: path.join(runDirectory, 'uploads'),
    BACKUPS_DIR: path.join(runDirectory, 'backups'),
    UPDATE_RELEASES_DIR: path.join(runDirectory, 'releases'),
    BOOTSTRAP_ADMIN_ENABLED: 'false', ALLOW_QUERY_TOKENS: 'false', PUSH_NOTIFICATIONS_ENABLED: 'false',
  };
  runProcess(process.env.ISMART_LAB_MONGOD || 'mongod', [
    '--bind_ip', '127.0.0.1', '--port', String(mongoPort), '--dbpath', db, '--wiredTigerCacheSizeGB', '0.25',
  ], runDirectory, env, path.join(runDirectory, 'mongo.log'));
  await waitFor(() => portReady(mongoPort), 'Isolated MongoDB');
  runProcess(process.execPath, ['src/server.js'], isolatedBackend, env, path.join(runDirectory, 'api.log'));
  await waitFor(async () => (await fetch('http://127.0.0.1:' + backendPort + '/health', {
    signal: AbortSignal.timeout(2000),
  })).ok, 'Isolated API');
  execFileSync(process.execPath, [path.join(__dirname, 'seed.js'), isolatedBackend], {
    cwd: isolatedBackend,
    env: { ...env, ISMART_LAB_USERNAME: username, ISMART_LAB_PASSWORD: password },
    timeout: 30000, windowsHide: true, stdio: 'ignore',
  });
  execFileSync(process.env.ISMART_LAB_OPENSSL || 'openssl', [
    'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
    '-subj', '/CN=localhost', '-keyout', 'tunnel.key', '-out', 'tunnel.crt',
  ], { cwd: runDirectory, windowsHide: true, stdio: 'ignore' });
  link = createBranchLink(backendPort, {
    key: fs.readFileSync(path.join(runDirectory, 'tunnel.key')),
    cert: fs.readFileSync(path.join(runDirectory, 'tunnel.crt')),
  });
  await listen(link.terminator, 0, '127.0.0.1');
  const url = 'http://' + bind + ':' + await listen(link.gateway, bindPort, bind);
  console.log('Branch gateway: ' + url);
  if (!process.argv.includes('--no-test')) await testBranch(url, runDirectory);
  if (!keep) return stop();
  link.setProfile(testProfile);
  const profileFile = path.join(runDirectory, 'link-profile.txt');
  fs.writeFileSync(profileFile, testProfile + '\n');
  let last = testProfile;
  gatewayMonitor = setInterval(() => {
    let profile;
    try {
      profile = fs.readFileSync(profileFile, 'utf8').trim();
    } catch (error) {
      if (error.code !== 'ENOENT') console.error('Unable to read lab link profile: ' + error.message);
      return;
    }
    if (profile !== last && Object.hasOwn(profiles, profile)) {
      link.setProfile(profile);
      last = profile;
    }
  }, 500);
  console.log('Lab ready; use link-profile.txt to change network conditions.');
}

process.on('SIGINT', stop);
process.on('SIGTERM', stop);
main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
  stop();
});
