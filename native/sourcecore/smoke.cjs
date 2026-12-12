// 作者：SHIXIAOYANG，2026/12/12。只装载本次从源码编译的 Wasm，模拟宿主，禁止联网。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const [directory, version] = process.argv.slice(2);
const sources = ['bili', 'fanguo', 'heguo', 'hongguo', 'huangguoai', 'huangju', 'xingguo', 'yaguo'];
const profiles = new Map();
let complete;
let sequence = 0;

// 模拟受限档案和一页搜索结果，防止握手依赖远端服务。
function hostCall(id, method, encoded) {
  const input = JSON.parse(encoded);
  const data = {};
  if (method === 'readFile') {
    data.exists = profiles.has(input.path);
    data.content = profiles.get(input.path) || '';
  } else if (method === 'writeFile') {
    profiles.set(input.path, input.content);
  } else if (method === 'http') {
    const url = new URL(input.url);
    assert.equal(url.pathname, '/api/search');
    assert.equal(url.searchParams.get('q'), '测试剧');
    data.status = 200;
    data.headers = {};
    const body = { status: 1, data: { items: [{ id: 42, title: '测试剧' }], pagination: { pages: 3 } } };
    data.body = Buffer.from(JSON.stringify(body)).toString('base64');
  } else {
    throw new Error('意外宿主调用');
  }
  setImmediate(() => globalThis.juheHostResult(id, JSON.stringify({ ok: true, data })));
}

async function request(input) {
  const reply = new Promise(resolve => { complete = resolve; });
  globalThis.duanjuWasmRequest(String(++sequence), JSON.stringify(input));
  const result = await reply;
  assert.equal(result.ok, true, input.action);
  return result.data;
}

async function smoke() {
  require(path.join(directory, 'wasm_exec.js'));
  const ready = new Promise(resolve => { globalThis.juheCoreReady = resolve; });
  globalThis.juheHostCall = hostCall;
  globalThis.juheCoreResponse = (id, body) => {
    assert.equal(id, String(sequence));
    complete(JSON.parse(body));
  };
  const go = new Go();
  const bytes = fs.readFileSync(path.join(directory, 'core.wasm'));
  const module = await WebAssembly.instantiate(bytes, go.importObject);
  go.run(module.instance).catch(fail);
  await ready;
  const info = await request({ action: 'initialize', directory: '/core' });
  assert.equal(info.runtimeABI, 1);
  assert.equal(info.version, version);
  assert.deepEqual(info.supportedSources, sources);
  for (const source of sources) {
    const categories = await request({ action: 'categories', source });
    assert.ok(categories.items.length > 0, source);
    if (source === 'huangguoai') assert.equal(categories.items.length, 21);
  }
  const page = await request({ action: 'catalog', source: 'huangguoai', page: 2, query: '测试剧' });
  assert.equal(page.items[0].id, 'huangguoai:42');
  assert.equal(page.hasMore, true);
  console.log('Wasm 八源握手、分类与合成搜索通过');
  process.exit(0);
}

function fail(error) {
  console.error(error);
  process.exit(1);
}
setTimeout(fail, 20000, new Error('Wasm 验证超时'));
smoke().catch(fail);
