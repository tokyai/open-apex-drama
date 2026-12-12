// 黄果公开分类页使用自己的图片组件加载海报。移植自 jihuiduanju，SHIXIAOYANG，2026/12/12。
(() => {
  async function renderPoster(url) {
    const objectUrl = await window.CryptoImage.decrypto_image(url);
    if (!objectUrl.startsWith('blob:' + location.origin + '/')) throw new Error('invalid poster');
    const response = await fetch(objectUrl);
    const bitmap = await createImageBitmap(await response.blob());
    try {
      const scale = Math.min(1, 440 / bitmap.width, 880 / bitmap.height);
      const canvas = document.createElement('canvas');
      canvas.width = Math.max(1, Math.round(bitmap.width * scale));
      canvas.height = Math.max(1, Math.round(bitmap.height * scale));
      canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
      return canvas.toDataURL('image/jpeg', 0.86).split(',')[1];
    } finally {
      bitmap.close();
    }
  }

  async function onRequest(event) {
    const {id, url} = JSON.parse(event.data);
    const port = event.currentTarget;
    try {
      port.postMessage(id + ':' + await renderPoster(url));
    } catch {
      port.postMessage(id + ':');
    }
  }

  function connect(event) {
    if (event.data !== 'apex-posters' || !event.ports[0]) return;
    window.removeEventListener('message', connect);
    const port = event.ports[0];
    port.onmessage = onRequest;
    port.postMessage('ready');
  }
  window.addEventListener('message', connect);
})();
