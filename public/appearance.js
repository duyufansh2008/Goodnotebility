(() => {
  const root = document.documentElement;
  const key = 'miles-write-appearance';
  const system = matchMedia('(prefers-color-scheme: dark)');
  const normalize = value => value === 'light' || value === 'dark' ? value : 'system';

  function saved() {
    try { return normalize(localStorage.getItem(key)); }
    catch { return 'system'; }
  }

  function paint() {
    const preference = normalize(root.dataset.appearance);
    const dark = preference === 'dark' || (preference === 'system' && system.matches);
    root.classList.toggle('dark', dark);
    root.dataset.theme = dark ? 'dark' : 'light';
    document.querySelector('meta[name="theme-color"]')?.setAttribute('content', dark ? '#202328' : '#f6f7f9');
  }

  root.dataset.appearance = saved();
  paint();
  system.addEventListener('change', paint);
  window.addEventListener('storage', event => {
    if (event.key === key || event.key === null) root.dataset.appearance = saved();
  });
  new MutationObserver(() => {
    const preference = normalize(root.dataset.appearance);
    if (preference !== saved()) {
      try { localStorage.setItem(key, preference); } catch {}
    }
    paint();
  }).observe(root, {attributeFilter: ['data-appearance']});
})();
