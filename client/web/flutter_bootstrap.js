{{flutter_js}}
{{flutter_build_config}}

const mainScript = _flutter.buildConfig.builds.find(build => build.compileTarget === 'dart2js')?.mainJsPath;
let sizes = new Map();
let wasmPath;
let wasmBytes = 0;
let scriptReady = false;

function showPercent(percent) {
  const bar = document.getElementById('startup-progress');
  if (!bar || bar.hidden || percent <= bar.value) return;
  bar.value = percent;
  document.getElementById('startup-label').textContent = percent + '%';
}

function updateDownload() {
  const wasmSize = sizes.get(wasmPath);
  const scriptSize = sizes.get(mainScript);
  if (!wasmSize || !scriptSize) return;
  const loaded = Math.min(wasmBytes, wasmSize) + (scriptReady ? scriptSize : 0);
  showPercent(Math.floor(100 * loaded / (wasmSize + scriptSize)));
}

window.startupAssetSizes?.then(entries => {
  sizes = entries;
  updateDownload();
});

// Count the decoded bytes on Flutter's own renderer request. The manifest records
// uncompressed sizes even when Pages sends gzip, and the compiler keeps streaming.
const originalFetch = window.fetch;
async function trackRenderer(input, options) {
  const url = new URL(input instanceof Request ? input.url : input, document.baseURI);
  if (!url.href.startsWith(new URL('canvaskit/', document.baseURI).href) ||
      !url.pathname.endsWith('/canvaskit.wasm')) {
    return originalFetch.call(window, input, options);
  }
  restoreFetch();
  wasmPath = url.href.slice(document.baseURI.length);
  const response = await originalFetch.call(window, input, options);
  if (!response.ok || !response.body || !window.TransformStream) return response;
  const stream = response.body.pipeThrough(new TransformStream({
    transform(chunk, controller) {
      wasmBytes += chunk.byteLength;
      updateDownload();
      controller.enqueue(chunk);
    }
  }));
  return new Response(stream, response);
}

function restoreFetch() {
  if (window.fetch === trackRenderer) window.fetch = originalFetch;
}

function startupFailed(error) {
  restoreFetch();
  console.error(error);
  window.showStartupError?.();
}

window.fetch = trackRenderer;
_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  onEntrypointLoaded: async (initializer) => {
    try {
      scriptReady = true;
      updateDownload();
      window.flutterCanvasKitLoaded?.catch(startupFailed);
      const runner = await initializer.initializeEngine();
      restoreFetch();
      showPercent(100);
      await runner.runApp();
    } catch (error) {
      startupFailed(error);
    }
  }
}).catch(startupFailed);
