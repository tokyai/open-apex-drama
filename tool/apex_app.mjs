/** ApexDrama 整包更新入口。SHIXIAOYANG，2026/12/14。 */
import fs from 'node:fs';
import {pipeline} from 'node:stream/promises';

// 不做 URL 解码或任意路径拼接。上传目录、锁和内部 release.json 始终不可下载。
const latest = /^\/apex-app\/(android|ios\/[a-f0-9]{64})\/latest\.json$/;
const apk = /^\/apex-app\/android\/releases\/(\d+\.\d+\.\d)\/ApexDrama-v\1-(arm64-v8a|armeabi-v7a)\.apk$/;
const ota = /^\/apex-app\/ios\/[a-f0-9]{64}\/releases\/\d+\.\d+\.\d\/(ApexDrama\.ipa|manifest\.plist|index\.html)$/;
const types = {
  'latest.json': 'application/json; charset=utf-8',
  'manifest.plist': 'text/xml; charset=utf-8',
  'index.html': 'text/html; charset=utf-8',
  'ApexDrama.ipa': 'application/octet-stream',
};

/** 下载器仅请求单个区间，支持从断点到结尾及末尾若干字节。 */
function byteRange(value, size) {
  const match = /^bytes=(\d*)-(\d*)$/.exec(value);
  if (!match || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  let end = size - 1;
  if (match[1] && match[2]) end = Math.min(end, Number(match[2]));
  if (start > end || start >= size) return null;
  return {start, end};
}

/** 以同一个文件句柄读取大小与内容，防止切换 latest.json 时响应长度错误。 */
async function sendFile(request, response, file, name, isApk) {
  const stat = await file.stat();
  if (!stat.isFile() || !stat.size) return response.writeHead(404).end();
  const size = stat.size;
  const headers = {
    'Content-Type': isApk ? 'application/vnd.android.package-archive' : types[name],
    'Content-Length': size,
    'Accept-Ranges': 'bytes',
    'Cache-Control': isApk ? 'public, max-age=31536000, immutable' : 'private, no-store',
    'X-Content-Type-Options': 'nosniff',
    'X-Robots-Tag': 'noindex, nofollow',
    'Referrer-Policy': 'no-referrer',
    'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
  };
  let range;
  if (request.headers.range && request.method === 'GET') {
    range = byteRange(request.headers.range, size);
    if (!range) return response.writeHead(416, {'Content-Range': `bytes */${size}`}).end();
    headers['Content-Range'] = `bytes ${range.start}-${range.end}/${size}`;
    headers['Content-Length'] = range.end - range.start + 1;
  }
  response.setTimeout(30000, () => response.destroy());
  response.writeHead(range ? 206 : 200, headers);
  if (request.method === 'HEAD') return response.end();
  await pipeline(file.createReadStream(range), response);
}

/** 只处理 /apex-app/ 内的 GET 和 HEAD，不向上游转发私人链接。 */
export async function serveApexApp(request, response, root = '/runtime/apex-app') {
  response.setHeader('Cache-Control', 'no-store');
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return response.writeHead(405, {Allow: 'GET, HEAD'}).end();
  }
  const path = request.url;
  const isLatest = latest.test(path);
  const isApk = apk.test(path);
  if (!isLatest && !isApk && !ota.test(path)) return response.writeHead(404).end();
  const source = root + path.slice('/apex-app'.length);
  let file;
  try {
    // 过期的私人包不再对旧链接提供下载，清单仍供客户端提示有效期。
    if (!isLatest && !isApk) {
      const metadata = source.slice(0, source.lastIndexOf('/') + 1) + 'release.json';
      const data = JSON.parse(await fs.promises.readFile(metadata, 'utf8'));
      if (!(Date.parse(data.release.expires) > Date.now())) return response.writeHead(410).end();
    }
    file = await fs.promises.open(source, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    await sendFile(request, response, file, path.split('/').pop(), isApk);
  } catch (error) {
    if (response.headersSent) return response.destroy();
    if (error.code === 'ENOENT') return response.writeHead(isLatest ? 204 : 404).end();
    // 不把内部路径或含描述文件摘要的 URL 写入共用入口日志。
    response.writeHead(500).end();
  } finally {
    await file?.close();
  }
}
