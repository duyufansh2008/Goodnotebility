// Paper and sliders share a device on the window. The glass worker owns its own device.
let current: Promise<GPUDevice> | undefined;
let users = 0;
export async function acquireDevice(onLost: () => void) {
  const request = current ??= (async () => {
    const adapter = await navigator.gpu?.requestAdapter();
    if (!adapter) throw Error('WebGPU adapter unavailable');
    return adapter.requestDevice();
  })();
  let device: GPUDevice;
  try { device = await request; }
  catch (error) { if (current === request) current = undefined; throw error; }
  users++;
  let released = false;
  const lost = () => { if (!released) onLost(); };
  void device.lost.then(lost);
  device.addEventListener('uncapturederror', lost);
  return { device, release() {
    if (released) return;
    released = true;
    device.removeEventListener('uncapturederror', lost);
    if (--users === 0) { current = undefined; device.destroy(); }
  }};
}
