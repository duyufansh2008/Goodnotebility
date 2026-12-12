(() => {
  const root = document.documentElement;
  const preferences = {
    appearance: ['system', 'light', 'dark'],
    paperPattern: ['dots', 'lines', 'blank'],
    paperColor: ['auto', 'white', 'black', 'cream'],
  };
  const attributes = new Map(Object.keys(preferences).map(name => [
    'data-'+name.replace(/[A-Z]/g, letter => '-'+letter.toLowerCase()), name
  ]));
  const storageKey = attribute => 'miles-write-'+attribute.slice(5);
  const system = matchMedia('(prefers-color-scheme: dark)');
  function normalize(name, value) {
    const choices = preferences[name];
    return choices.includes(value) ? value : choices[0];
  }

  function saved(attribute, name) {
    try { return normalize(name, localStorage.getItem(storageKey(attribute))); }
    catch { return normalize(name, null); }
  }

  function paint() {
    const preference = normalize('appearance', root.dataset.appearance);
    const dark = preference === 'dark' || (preference === 'system' && system.matches);
    root.classList.toggle('dark', dark);
    root.dataset.theme = dark ? 'dark' : 'light';
    document.querySelector('meta[name="theme-color"]')?.setAttribute('content', dark ? '#202328' : '#f6f7f9');
  }

  for (const [attribute, name] of attributes) root.dataset[name] = saved(attribute, name);
  paint();
  system.addEventListener('change', paint);
  window.addEventListener('storage', event => {
    for (const [attribute, name] of attributes) {
      if (event.key === storageKey(attribute) || event.key === null) root.dataset[name] = saved(attribute, name);
    }
  });
  new MutationObserver(records => {
    for (const {attributeName} of records) {
      const name = attributes.get(attributeName);
      const preference = normalize(name, root.dataset[name]);
      if (preference !== saved(attributeName, name)) {
        try { localStorage.setItem(storageKey(attributeName), preference); } catch {}
      }
    }
    paint();
  }).observe(root, {attributeFilter: [...attributes.keys()]});
})();
