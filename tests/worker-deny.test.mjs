// node tests/worker-deny.test.mjs — 입구 템플릿의 DENY_PREFIXES가 우회 경로도 막는지 확인한다.
import assert from 'node:assert/strict';
import worker from '../skills/solve/templates/edge/site/_worker.js';

const seen = [];
globalThis.fetch = async (r) => { seen.push(new URL(r.url).pathname); return new Response('ok'); };
const env = { ORIGIN: 'https://origin.test', DENY_PREFIXES: '/api/admin/' };
const status = async (path) => (await worker.fetch(new Request('https://edge.test' + path), env)).status;

for (const p of ['/api/admin', '/api/admin/x', '/API/Admin/x', '/api//admin/x', '//api/admin/x', '/api/%61dmin/x', '/api/admin%2Fx'])
  assert.equal(await status(p), 404, p);
assert.equal(await status('/api/%E0%A4%A'), 400);
for (const p of ['/api/administrator', '/api/users', '/']) assert.equal(await status(p), 200, p);
assert.deepEqual(seen, ['/api/administrator', '/api/users', '/']);
console.log('ok');
