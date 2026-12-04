{{flutter_js}}
{{flutter_build_config}}

function showStartupStage(completed, label) {
  const progress = document.getElementById('startup-progress');
  if (!progress || progress.hidden) return;
  progress.value = completed;
  document.getElementById('startup-label').textContent = label;
}

_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  onEntrypointLoaded: async (initializer) => {
    try {
      showStartupStage(1, '2 из 3 · Подготовка интерфейса');
      const runner = await initializer.initializeEngine();
      showStartupStage(2, '3 из 3 · Открытие приложения');
      await runner.runApp();
    } catch (error) {
      console.error(error);
      window.showStartupError?.();
    }
  }
}).catch((error) => {
  console.error(error);
  window.showStartupError?.();
});
