// Only this isolated WebView2 host receives tokens. No user or device data
// crosses the boundary. All account operations stay in the native client.
if (window === window.top && window.chrome?.webview &&
    location.href === 'https://gagarinbefree.github.io/kitchentable/desktop-check.html') {
  const host = window.chrome.webview;
  try {
    const sdk = 'https://www.gstatic.com/firebasejs/13.3.0/';
    const [{initializeApp}, {initializeAppCheck, ReCaptchaEnterpriseProvider, getToken}, config] =
      await Promise.all([
        import(sdk + 'firebase-app.js'),
        import(sdk + 'firebase-app-check.js'),
        fetch('desktop-config.json', {cache: 'no-store'}).then(response => response.json()),
      ]);
    const {siteKey, ...options} = config;
    const check = initializeAppCheck(initializeApp(options), {
      provider: new ReCaptchaEnterpriseProvider(siteKey),
    });
    const {token} = await getToken(check, true);
    const payload = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    const {exp} = JSON.parse(atob(payload));
    if (!Number.isSafeInteger(exp)) throw new Error();
    host.postMessage(String(exp * 1000) + ' ' + token);
  } catch {
    host.postMessage('failed');
  }
}
