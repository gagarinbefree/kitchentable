(() => {
  const scope = new URL('./', document.baseURI);
  const ios = /iPhone|iPod|iPad/.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  function availability() {
    if (ios && !navigator.standalone && !matchMedia('(display-mode: standalone)').matches) return 'install';
    if (!isSecureContext || !('serviceWorker' in navigator) ||
        !('PushManager' in window) || !('Notification' in window)) return 'unsupported';
    return Notification.permission;
  }

  async function registration() {
    const reg = await navigator.serviceWorker.register(new URL('call-worker.js', scope), {scope: scope.href});
    if (!reg.active || !reg.active.scriptURL.endsWith('/call-worker.js')) {
      const worker = reg.installing || reg.waiting;
      if (!worker) throw new Error('Worker unavailable');
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => finish(false), 15000);
        function finish(ok) {
          clearTimeout(timer);
          worker.removeEventListener('statechange', changed);
          ok ? resolve() : reject(new Error('Worker not active'));
        }
        function changed() {
          if (worker.state === 'activated') finish(true);
          if (worker.state === 'redundant') finish(false);
        }
        worker.addEventListener('statechange', changed);
        changed();
      });
    }
    return reg;
  }

  window.ktCallPush = {
    availability,
    async current() {
      if (availability() !== 'granted') return '';
      const reg = await registration();
      return (await reg.pushManager.getSubscription())?.endpoint || '';
    },
    async enable(publicKey) {
      const status = availability();
      if (status !== 'default' && status !== 'granted') return '';
      // Safari requires the permission request inside the original tap handler.
      if (status === 'default' && await Notification.requestPermission() !== 'granted') return '';
      const reg = await registration();
      const bytes = Uint8Array.from(atob(publicKey.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
      let sub = await reg.pushManager.getSubscription();
      if (sub && sub.options.applicationServerKey &&
          String(new Uint8Array(sub.options.applicationServerKey)) !== String(bytes)) {
        if (!await sub.unsubscribe()) throw new Error('Unable to replace subscription');
        sub = null;
      }
      sub ||= await reg.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: bytes});
      return sub.endpoint;
    },
    async disable() {
      const reg = await registration();
      const sub = await reg.pushManager.getSubscription();
      if (sub && !await sub.unsubscribe()) throw new Error('Unable to unsubscribe');
    }
  };
})();
