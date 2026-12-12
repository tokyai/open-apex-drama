// 作者：SHIXIAOYANG，2026/12/12。
// 在仓库根目录运行 node tool/build_source_core.cjs <递增版本号> [--test]。
// 正式签名读取仓库外的 CORE_SIGNING_KEY 文件，测试模式只在内存中创建一次性密钥。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { execFileSync } = require('node:child_process');
const root = path.resolve(__dirname, '..');
const overlay = path.join(root, 'native/sourcecore');
const reference = path.resolve(process.env.JIHUIDUANJU_ROOT || path.join(root, '../jihuiduanju'));
const revision = 'e47288ea5da929c63647f90451e8cf5fff19c56b';
const version = Number(process.argv[2]);
const testing = process.argv[3] === '--test';
if (!Number.isSafeInteger(version) || version <= 0 || (process.argv[3] && !testing) || process.argv.length > 4) {
  throw new Error('参数应为递增的核心版本号，可附加 --test');
}
const coreVersion = `apex-${version}`;
const build = path.join(root, 'build');
const output = path.join(root, testing ? 'build/test-source-core' : 'dist/source-core');
const release = path.join(output, 'releases', String(version));
if (fs.existsSync(release)) throw new Error('该版本已存在，不能覆盖已分发的文件');
const env = { ...process.env, GOWORK: 'off', GOPROXY: 'off', GOTOOLCHAIN: 'local', GOFLAGS: '' };
const go = process.env.GO_EXE || 'go';

function signingKey() {
  if (testing) return crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).privateKey;
  if (!process.env.CORE_SIGNING_KEY) throw new Error('请设置 CORE_SIGNING_KEY 指向仓库外的 P-256 私钥');
  const keyFile = fs.realpathSync(process.env.CORE_SIGNING_KEY);
  const relative = path.relative(root, keyFile);
  if (!relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative)) throw new Error('请勿在仓库内保存私钥');
  const key = crypto.createPrivateKey(fs.readFileSync(keyFile));
  if (key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') throw new Error('核心签名需要 P-256 私钥');
  return key;
}

// 固定只读基线。git apply 在独立临时目录执行，禁止 Git 向上查找到 App 仓库。
function prepare(work) {
  const archive = path.join(work, 'base.tar');
  execFileSync('git', ['-C', reference, '-c', 'core.autocrlf=false', 'archive', '--format=tar', '-o', archive,
    `${revision}:native/ordinarycore`, 'core', 'hongguo', 'wasmhost', 'cmd/wasm', 'go.mod']);
  execFileSync('tar', ['-xf', archive, '-C', work]);
  const patch = fs.readFileSync(path.join(overlay, 'apex.patch'), 'utf8').replaceAll('\r\n', '\n');
  execFileSync('git', ['-c', 'core.autocrlf=false', 'apply', '-p2', '-'], {
    cwd: work, env: { ...env, GIT_CEILING_DIRECTORIES: build }, input: patch,
  });
  for (const file of fs.readdirSync(overlay)) {
    if (file.endsWith('.go')) fs.copyFileSync(path.join(overlay, file), path.join(work, 'core', file));
  }
}

function compile(work, artifacts) {
  const options = { cwd: work, env, stdio: 'inherit' };
  execFileSync(go, ['test', './...'], options);
  execFileSync(go, ['vet', './...'], options);
  const goRoot = execFileSync(go, ['env', 'GOROOT'], { cwd: work, env, encoding: 'utf8' }).trim();
  const wasm = { ...options, env: { ...env, GOOS: 'js', GOARCH: 'wasm', CGO_ENABLED: '0' } };
  execFileSync(go, ['vet', './cmd/wasm', './wasmhost'], wasm);
  const flags = `-s -w -X juhe/ordinarycore/core.apexVersion=${coreVersion}`;
  execFileSync(go, ['build', '-trimpath', '-buildvcs=false', '-ldflags', flags,
    '-o', path.join(artifacts, 'core.wasm'), './cmd/wasm'], wasm);
  fs.copyFileSync(path.join(goRoot, 'lib/wasm/wasm_exec.js'), path.join(artifacts, 'wasm_exec.js'));
  execFileSync(process.execPath, [path.join(overlay, 'smoke.cjs'), artifacts, coreVersion], options);
}

// 生成可直接放在 HTTPS 静态站点的目录，先落工件，最后原子切换清单。
function publishLocal(artifacts, key) {
  const files = [];
  for (const name of ['core.wasm', 'wasm_exec.js']) {
    const bytes = fs.readFileSync(path.join(artifacts, name));
    if (bytes.length < 1 || bytes.length > 32 * 1024 * 1024) throw new Error('核心大小越界');
    const sha256 = crypto.createHash('sha256').update(bytes).digest('hex');
    files.push({ path: name, size: bytes.length, sha256 });
  }
  const payload = Buffer.from(JSON.stringify({ schema: 1, runtimeABI: 1, minAppVersion: 191, version, coreVersion, files }));
  const signature = crypto.sign('sha256', payload, key);
  const publicKey = crypto.createPublicKey(key);
  if (!crypto.verify('sha256', payload, publicKey, signature)) throw new Error('清单自检失败');
  const envelope = { payload: payload.toString('base64'), signature: signature.toString('base64') };
  fs.mkdirSync(path.dirname(release), { recursive: true });
  fs.renameSync(artifacts, release);
  const temp = path.join(output, `manifest-${version}.tmp`);
  fs.writeFileSync(temp, JSON.stringify(envelope));
  fs.renameSync(temp, path.join(output, 'manifest.json'));
  const der = publicKey.export({ type: 'spki', format: 'der' });
  fs.writeFileSync(path.join(output, 'public-key.txt'), der.toString('base64'));
  console.log(`已生成 ${coreVersion} 到 ${output}`);
}

const key = signingKey();
fs.mkdirSync(build, { recursive: true });
const work = fs.mkdtempSync(path.join(build, 'source-core-'));
try {
  prepare(work);
  const artifacts = fs.mkdtempSync(path.join(work, 'artifacts-'));
  compile(work, artifacts);
  publishLocal(artifacts, key);
} finally {
  // 仅清理本次 mkdtemp 创建的工作目录，不进入参考仓库或更新包目录。
  if (path.dirname(work) === build && path.basename(work).startsWith('source-core-')) {
    fs.rmSync(work, { recursive: true, force: true });
  }
}
