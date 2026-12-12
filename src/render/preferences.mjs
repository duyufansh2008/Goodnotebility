export const settingsKey='miles-write-render-settings-v1';
export const baselineRevision='18f22988ad5b';

export function readRenderSettings() {
  // Phone defaults follow device identity, not the width of a split-screen iPad.
  const ua=globalThis.navigator?.userAgent ?? '';
  const phone=/iPhone|iPod|Windows Phone|Android.*Mobile|Mobile.*Android/i.test(ua);
  try {
    const settings=JSON.parse(localStorage.getItem(settingsKey) ?? '{}');
    return {
      mode:settings.mode==='previous' || settings.mode==='webgpu' ? settings.mode : 'auto',
      powerSaving:typeof settings.powerSaving==='boolean' ? settings.powerSaving : phone,
      recording:settings.recording===true,
      share:settings.share!==false
    };
  } catch { return {mode:'auto',powerSaving:phone,recording:false,share:true}; }
}

export function deviceClass() {
  const {userAgent,maxTouchPoints}=navigator;
  if (/iPad/i.test(userAgent) || (/Macintosh/i.test(userAgent) && maxTouchPoints>1)) return 'ipad';
  if (/iPhone|iPod/i.test(userAgent)) return 'iphone';
  return 'other';
}

export function renderVariant(mode=readRenderSettings().mode) {
  return mode==='previous' ? 'previous' : 'current';
}
