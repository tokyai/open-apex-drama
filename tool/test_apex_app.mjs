/** 以临时目录和本机 HTTP 验证整包路由，不读取正式安装包。SHIXIAOYANG，2026/12/14。 */
import assert from 'node:assert/strict';
import {mkdtemp, mkdir, rm, writeFile} from 'node:fs/promises';
import {createServer} from 'node:http';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {after, before, test} from 'node:test';
import {serveApexApp} from './apex_app.mjs';

const root = await mkdtemp(join(tmpdir(), 'apex-app-'));
const server = createServer((req, res) => serveApexApp(req, res, root));
const ios = `ios/${'a'.repeat(64)}/releases/1.9.1`;
const android = 'android/releases/1.9.1';
const apk = `${android}/ApexDrama-v1.9.1-arm64-v8a.apk`;
let base;

before(async () => {
  await mkdir(join(root, android), {recursive: true});
  await mkdir(join(root, ios), {recursive: true});
  await writeFile(join(root, apk), 'abcdef');
  await writeFile(join(root, ios, 'ApexDrama.ipa'), 'private');
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  base = `http://127.0.0.1:${server.address().port}/apex-app/`;
});
after(async () => {
  await new Promise(resolve => server.close(resolve));
  await rm(root, {recursive: true});
});

test('首发前返回 204，发布后返回无缓存的完整清单', async () => {
  const url = base + 'android/latest.json';
  assert.equal((await fetch(url)).status, 204);
  await writeFile(join(root, 'android/latest.json'), '{"build":191}');
  const response = await fetch(url);
  assert.match(response.headers.get('cache-control'), /no-store/);
  assert.deepEqual(await response.json(), {build: 191});
});

test('HEAD 和单区间下载正确返回长度、内容与边界错误', async () => {
  const head = await fetch(base + apk, {method: 'HEAD'});
  assert.equal(head.headers.get('content-length'), '6');
  assert.equal(await head.text(), '');
  for (const [range, content] of [['3-', 'def'], ['1-3', 'bcd'], ['-2', 'ef']]) {
    const response = await fetch(base + apk, {headers: {Range: `bytes=${range}`}});
    assert.equal(response.status, 206);
    assert.equal(await response.text(), content);
  }
  const bad = await fetch(base + apk, {headers: {Range: 'bytes=6-'}});
  assert.equal(bad.status, 416);
  assert.equal(bad.headers.get('content-range'), 'bytes */6');
});

test('不分发内部元数据、目录、写请求和不匹配的版本', async () => {
  for (const path of ['ios/', `${ios}/release.json`, 'android/.publish.lock', apk.replace('v1.9.1', 'v1.9.2')]) {
    assert.equal((await fetch(base + path)).status, 404);
  }
  assert.equal((await fetch(base + apk, {method: 'POST'})).status, 405);
});

test('私人安装包禁用缓存，签名到期后旧链接停止下载', async () => {
  const metadata = join(root, ios, 'release.json');
  const url = base + ios + '/ApexDrama.ipa';
  await writeFile(metadata, JSON.stringify({release: {expires: '2099-01-01T00:00:00Z'}}));
  const response = await fetch(url);
  assert.equal(response.headers.get('cache-control'), 'private, no-store');
  assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
  assert.equal(await response.text(), 'private');
  await writeFile(metadata, JSON.stringify({release: {expires: '2020-01-01T00:00:00Z'}}));
  assert.equal((await fetch(url)).status, 410);
});
