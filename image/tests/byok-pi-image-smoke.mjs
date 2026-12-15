// Run on a fresh candidate container, as uid 1001, without network (--network none).
// One BYOK chat, end to end: daemon HTTP API -> Pi (RPC mode) -> a provider stub on
// loopback. With --rollback, check a separate PaaS container using OpenCode in
// pure mode so startup does not need any plugin dependencies. No account and no real model are involved; the key is made up for this run.
//
// What it guards:
//   * the image default OD_BYOK_RUNTIME=pi really serves the BYOK agent with Pi;
//   * the Pi packages npm resolved at build time can load the provider the daemon hands
//     over (Pi 1.1.0 lists its own libraries with caret ranges, so they move between
//     builds even while PI_VERSION stays the same);
//   * the daemon removes every provider environment name declared by this pi-ai;
//   * the user's key reaches the provider and is written to no file.
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { createServer } from 'node:http';
import { lstat, readdir, readFile, realpath } from 'node:fs/promises';
import { createRequire, findPackageJSON } from 'node:module';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);
const base = process.env.OD_SMOKE_URL ?? 'http://127.0.0.1:7457';
const KEY = `sk-smoke-${randomUUID().replaceAll('-', '')}`;
const rollback = process.argv[2] === '--rollback';
assert.ok(process.argv.length <= 2 || (rollback && process.argv.length === 3), 'unexpected smoke arguments');
const engine = rollback ? 'opencode' : 'pi';
const MODEL = rollback ? 'gpt-4.1-mini' : 'vendor/smoke-model:8b';
const REPLY = 'BYOK_PI_SMOKE_OK';

assert.equal(process.getuid(), 1001);
if (rollback) {
  assert.equal(process.env.OD_BYOK_RUNTIME, 'opencode');
  assert.equal(process.env.OPENCODE_PURE, '1');
} else {
  assert.equal(process.env.OD_BYOK_RUNTIME, 'pi', 'the image must select Pi for BYOK');
}

// ── check the installed pi-ai before opening the provider stub ──────────────────────
// Both images run from /app. Use the shipped daemon's predicate and its production
// dependency Acorn. Never import pi-ai or look up the values of the names it reads.
const daemonModule = pathToFileURL(path.resolve('apps/daemon/dist/runtimes/byok-pi.js'));
const { isByokPiScrubbedEnvName } = await import(daemonModule);
const { parse } = createRequire(daemonModule)('acorn');

// Resolve from the real CLI entry point so npm's nested and hoisted layouts work.
const piEntry = await realpath((await run('sh', ['-c', 'command -v pi'])).stdout.trim());
async function piPackage(name) {
  const expected = `@earendil-works/${name}`;
  const file = findPackageJSON(name === 'pi-coding-agent' ? piEntry : expected, piEntry);
  assert.ok(file, `Cannot locate ${expected} from ${piEntry}`);
  const pkg = JSON.parse(await readFile(file, 'utf8'));
  assert.equal(pkg.name, expected, `Unexpected package at ${file}`);
  assert.ok(pkg.version, `Missing version at ${file}`);
  return { dir: path.dirname(file), version: pkg.version };
}
const pi = await piPackage('pi-coding-agent');
const ai = await piPackage('pi-ai');
const label = `pi ${pi.version}, pi-ai ${ai.version}`;

function providerEnvNames(source) {
  const names = new Set();
  const isName = value => typeof value === 'string' && /^[A-Z_][A-Z0-9_]*$/.test(value);
  const literal = node => node?.type === 'Literal' ? node.value
    : node?.type === 'TemplateLiteral' && !node.expressions.length ? node.quasis[0].value.cooked : undefined;
  const unsupported = `${label}: unrecognized dist/env-api-keys.js format, review provider environment discovery`;
  let foundMap = false;
  function visit(node) {
    if (!node || typeof node !== 'object') return;
    // Includes exported constants, special-case returns and Google/AWS lookups.
    // Parsing skips comments, including the examples in the Bedrock branch.
    const value = literal(node);
    if (isName(value)) names.add(value);
    if (node.type === 'MemberExpression' && (node.object.name === 'env' || node.object.property?.name === 'env')) {
      const key = node.computed ? literal(node.property) : node.property.name;
      assert.ok(isName(key), unsupported);
      names.add(key);
    }
    // Only these two lookups consume keys already discovered through the table.
    // Reject new computed lookups instead of silently skipping part of the file.
    if (node.type === 'CallExpression' && node.callee.name === 'getProviderEnvValue') {
      const key = node.arguments[0];
      const fromTable = key?.type === 'Identifier' && ['envVar', 'apiKeyEnv'].includes(key.name);
      assert.ok(fromTable || isName(literal(key)), unsupported);
    }
    if (node.type === 'VariableDeclarator' && node.id.name?.endsWith('_ENV')) {
      assert.ok(isName(literal(node.init)), unsupported);
    }
    if (node.type === 'VariableDeclarator' && node.id.name === 'envMap') {
      assert.ok(node.init?.type === 'ObjectExpression' && node.init.properties.length, unsupported);
      for (const entry of node.init.properties) {
        const keys = entry.value?.type === 'ArrayExpression' ? entry.value.elements : [entry.value];
        assert.ok(keys.length && keys.every(key => isName(literal(key))), unsupported);
      }
      foundMap = true;
    }
    for (const child of Object.values(node)) visit(child);
  }
  visit(parse(source, { ecmaVersion: 'latest', sourceType: 'module' }));
  // Guard against an empty scan or a discovery path moving to another file.
  assert.ok(foundMap, unsupported);
  for (const key of ['OPENAI_API_KEY', 'QWEN_TOKEN_PLAN_TEAM_API_KEY', 'COPILOT_GITHUB_TOKEN',
    'ANTHROPIC_AUTH_TOKEN', 'GOOGLE_APPLICATION_CREDENTIALS', 'AWS_PROFILE']) {
    assert.ok(names.has(key), `${unsupported} (missing ${key})`);
  }
  return names;
}

const source = await readFile(path.join(ai.dir, 'dist/env-api-keys.js'), 'utf8');
const names = providerEnvNames(source);
const uncovered = [...names].filter(name => !isByokPiScrubbedEnvName(name)).sort();
assert.equal(uncovered.length, 0, `${label}: daemon does not scrub ${uncovered.join(', ')}`);
console.log(`BYOK environment check OK: ${label}, ${names.size} provider variable names covered`);

// ── provider stub: OpenAI chat-completions, streaming ───────────────────────────────
const seen = [];
const stub = createServer((request, response) => {
  const chunks = [];
  request.on('data', chunk => chunks.push(chunk));
  request.on('end', () => {
    let body = null;
    try { body = JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { /* recorded as null */ }
    seen.push({ method: request.method, url: request.url, authorization: request.headers.authorization, body });
    if (request.method !== 'POST' || request.url !== '/v1/chat/completions') {
      response.writeHead(404, { 'content-type': 'application/json' }).end('{"error":{"message":"unexpected request"}}');
      return;
    }
    const chunk = (delta, finish = null) => ({
      id: 'chatcmpl-smoke', object: 'chat.completion.chunk', created: 1, model: body?.model ?? MODEL,
      choices: [{ index: 0, delta, finish_reason: finish }],
    });
    const frames = [
      chunk({ role: 'assistant', content: '' }), chunk({ content: REPLY }), chunk({}, 'stop'),
      { id: 'chatcmpl-smoke', object: 'chat.completion.chunk', created: 1, model: body?.model ?? MODEL, choices: [],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } },
    ];
    response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
    for (const frame of frames) response.write(`data: ${JSON.stringify(frame)}\n\n`);
    response.end('data: [DONE]\n\n');
  });
});
await new Promise(resolve => stub.listen(0, '127.0.0.1', resolve));
const stubUrl = `http://127.0.0.1:${stub.address().port}`;

const api = async (method, route, body, timeoutMs = 30000) => {
  const response = await fetch(`${base}${route}`, {
    method, signal: AbortSignal.timeout(timeoutMs),
    headers: { 'content-type': 'application/json', origin: base },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  return { status: response.status, text: await response.text() };
};
const events = raw => raw.replaceAll('\r\n', '\n').split('\n\n').flatMap(block => {
  let name = 'message';
  const data = [];
  for (const line of block.split('\n')) {
    if (line.startsWith('event:')) name = line.slice(6).trim();
    else if (line.startsWith('data:')) data.push(line.slice(5).trimStart());
  }
  if (!data.length) return [];
  try { return [{ name, data: JSON.parse(data.join('\n')) }]; } catch { return [{ name, data: data.join('\n') }]; }
});
// Regular files only; a symlink or a special file is never followed or opened.
const filesWith = async (needle, root) => {
  const hits = [];
  const walk = async dir => {
    let entries;
    try { entries = await readdir(dir, { withFileTypes: true }); } catch { return; }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) { await walk(full); continue; }
      if (!entry.isFile()) continue;
      try {
        if ((await lstat(full)).size > 64 * 1024 * 1024) continue;
        if ((await readFile(full)).includes(needle)) hits.push(full);
      } catch { /* vanished or unreadable: nothing of ours */ }
    }
  };
  await walk(root);
  return hits;
};
const byokProcesses = async () => {
  const found = [];
  for (const pid of (await readdir('/proc')).filter(name => /^\d+$/.test(name))) {
    let argv;
    try { argv = (await readFile(`/proc/${pid}/cmdline`, 'utf8')).split('\0').filter(Boolean); } catch { continue; }
    if (argv.some(arg => arg.startsWith('open-design-byok/'))) found.push(pid);
  }
  return found;
};

try {
  // ── check the active CLI against the one installed on PATH ─────────────────────
  const version = (await run(engine, ['--version'], { timeout: 60000 })).stdout.trim();
  const listed = await api('GET', '/api/agents', undefined, 120000);
  assert.equal(listed.status, 200);
  const agents = JSON.parse(listed.text).agents ?? [];
  const byok = agents.find(agent => agent.id === 'byok-opencode');
  assert.ok(byok, 'the BYOK agent is missing from /api/agents');
  if (rollback) {
    assert.equal(byok.streamFormat, 'json-event-stream', 'rollback did not select OpenCode');
  } else {
    assert.equal(byok.streamFormat, 'pi-rpc', 'BYOK is not served by Pi');
  }
  assert.equal(byok.available, true, 'BYOK is not available');
  assert.equal(byok.version, version, 'BYOK reports a different version from the CLI on PATH');

  // ── one chat through it ────────────────────────────────────────────────────────────
  const projectId = `byok-pi-smoke-${randomUUID().slice(0, 8)}`;
  const project = await api('POST', '/api/projects', {
    id: projectId, name: 'BYOK image smoke', metadata: { kind: 'prototype' }, skipDiscoveryBrief: true,
  });
  assert.equal(project.status, 200, `project: ${project.text.slice(0, 300)}`);
  const chat = await api('POST', '/api/chat', {
    agentId: 'byok-opencode', projectId, message: 'Reply with one short word.', model: MODEL,
    byokProvider: { protocol: 'openai', baseUrl: `${stubUrl}/v1`, apiKey: KEY },
  }, 180000);
  assert.ok(!chat.text.includes(KEY), 'the key came back in the response stream');
  const stream = events(chat.text);
  const end = stream.filter(event => event.name === 'end').at(-1)?.data ?? {};
  const text = stream.filter(event => event.name === 'agent' && event.data?.type === 'text_delta')
    .map(event => String(event.data.delta ?? '')).join('');
  const failure = stream.filter(event => event.name === 'error').map(event => JSON.stringify(event.data)).join(' ').slice(0, 600);
  assert.equal(chat.status, 200, `chat: ${chat.text.slice(0, 300)}`);
  assert.equal(end.status, 'succeeded', `run ended as ${end.status ?? 'unknown'} ${failure}`);
  assert.equal(text.trim(), REPLY);

  // ── the provider saw exactly the user's key and model ──────────────────────────────
  // OpenCode also requests a title on a fresh conversation. Never accept a
  // second answer request as a title, even if both receive the same response.
  let titles = 0;
  for (const { method, url, authorization, body } of seen) {
    assert.equal(method, 'POST');
    assert.equal(url, '/v1/chat/completions');
    assert.ok(authorization === `Bearer ${KEY}`, 'unexpected provider authorization');
    assert.equal(body?.model, MODEL);
    assert.equal(body?.stream, true);
    if (rollback && body.messages?.[0]?.content?.startsWith?.('You are a title generator.')) {
      assert.ok(!body.tools?.length);
      titles++;
    }
  }
  assert.ok(titles <= 1, 'duplicate title request');
  assert.equal(seen.length - titles, 1, 'expected exactly one answer request');

  // ── nothing keeps the key, nothing keeps running ───────────────────────────────────
  const roots = [...new Set([process.env.OD_DATA_DIR, process.env.HOME, tmpdir()].filter(Boolean))];
  for (const root of roots) {
    assert.deepEqual(await filesWith(KEY, root), [], `the key was written under ${root}`);
  }
  let left = await byokProcesses();
  for (let i = 0; left.length && i < 20; i += 1) {
    await new Promise(resolve => setTimeout(resolve, 500));
    left = await byokProcesses();
  }
  assert.deepEqual(left, [], 'a BYOK process of the finished run is still alive');

  const libraries = [`pi-ai ${ai.version}`];
  for (const name of ['pi-agent-core', 'pi-tui']) {
    try { libraries.push(`${name} ${(await piPackage(name)).version}`); } catch { /* diagnostic only */ }
  }
  if (rollback) {
    console.log(`BYOK rollback smoke OK: opencode ${version}, one answer, ${titles} title, no key or child left`);
  } else {
    console.log(`BYOK through Pi smoke OK: pi ${version} (${libraries.join(', ')}), one request, key on no disk, no process left`);
  }
} finally {
  stub.closeAllConnections?.();
  stub.close();
}
