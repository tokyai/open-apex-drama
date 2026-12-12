// 作者：SHIXIAOYANG，日期：2026/11/21。
// 系统 WebView 只执行本地核心；此文件随安装包固定，不渲染应用界面。
"use strict";

{
  const base = new URL(".", globalThis.location.href);
  const requests = new Map();

  function ignore() {}

  function post(event) {
    const message = JSON.stringify(event);
    if (globalThis.JuheCore) {
      globalThis.JuheCore.postMessage(message);
    } else {
      globalThis.webkit.messageHandlers.JuheCore.postMessage(message);
    }
  }

  function finish(id, value) {
    requests.delete(id);
    globalThis.juheHostResult(id, JSON.stringify(value));
  }

  async function host(id, method, encoded) {
    const controller = new AbortController();
    requests.set(id, controller);
    try {
      const response = await fetch(new URL("host", base), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id, method, parameters: JSON.parse(encoded) }),
        signal: controller.signal
      });
      if (!response.ok) throw new Error("host unavailable");
      const result = await response.json();
      finish(id, result);
    } catch (_) {
      finish(id, { ok: false });
    }
  }

  globalThis.juheHostCall = host;
  globalThis.juheHostCancel = function (id) {
    const request = requests.get(id);
    if (request) request.abort();
    // 一并取消设备上的真实上游 HTTP，而非只丢弃浏览器 fetch。
    fetch(new URL("cancel", base), {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id })
    }).catch(ignore);
  };
  globalThis.juheCoreReady = function () { post({ type: "ready" }); };
  globalThis.juheCoreResponse = function (id, body) {
    post({ type: "response", id, body });
  };

  async function start() {
    try {
      const response = await fetch(new URL("core.wasm", base));
      if (!response.ok) throw new Error("core unavailable");
      const bytes = await response.arrayBuffer();
      const go = new Go();
      const module = await WebAssembly.instantiate(bytes, go.importObject);
      await go.run(module.instance);
      post({ type: "fatal" });
    } catch (_) {
      post({ type: "fatal" });
    }
  }
  start();
}
