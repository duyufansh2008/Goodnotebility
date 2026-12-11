import { recordLensGPU } from './live-lens';
import type { GlassFrame, GlassImages, WorkerReply, WorkerRequest } from './frame';

export type GPUBackend = {
  name: 'webgpu-worker' | 'webgpu';
  draw(frame: GlassFrame, images: GlassImages<HTMLCanvasElement>, present: (source: CanvasImageSource) => void, sameFrame: boolean): void;
  remove(id: number): void;
  close(): void;
};

function openWorker(lost: () => void): Promise<GPUBackend> {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL('./glass.worker.ts', import.meta.url), { type: 'module', name: 'miles-glass' });
    const pending = new Map<number, { present: (source: CanvasImageSource) => void; timeout: ReturnType<typeof setTimeout> }>();
    let ready = false, closed = false;
    const send = (packet: WorkerRequest, transfer: Transferable[] = []) => worker.postMessage(packet, transfer);
    const forget = (id: number) => {
      clearTimeout(pending.get(id)?.timeout);
      pending.delete(id);
    };
    const close = () => {
      closed = true;
      clearTimeout(startup);
      for (const id of pending.keys()) forget(id);
      worker.terminate();
    };
    const fail = () => {
      if (closed) return;
      close();
      if (ready) lost();
      else reject(Error('Glass worker unavailable'));
    };
    const startup = setTimeout(fail, 8000);
    worker.onerror = event => { event.preventDefault(); fail(); };
    worker.onmessageerror = fail;
    worker.onmessage = ({ data }: MessageEvent<WorkerReply>) => {
      if (data.type === 'failed') return fail();
      if (data.type === 'frame') {
        const slot = pending.get(data.id);
        forget(data.id);
        try { slot?.present(data.image); } finally { data.image.close(); }
        return;
      }
      clearTimeout(startup);
      ready = true;
      resolve({
        name: 'webgpu-worker', close,
        remove(id) { forget(id); send({ type: 'remove', id }); },
        draw(frame, images, present) {
          recordLensGPU(frame,images.back);
          const slot = { present, timeout: setTimeout(fail, 8000) };
          pending.set(frame.id, slot);
          // createImageBitmap snapshots each shared staging canvas before the next lens paints it.
          const captured: GlassImages<ImageBitmap> = {};
          const copies = (Object.keys(images) as (keyof typeof images)[]).map(async name => {
            const source = images[name];
            if (source) captured[name] = await createImageBitmap(source);
          });
          void Promise.allSettled(copies).then(results => {
            try {
              if (!closed && pending.get(frame.id) === slot) {
                if (results.some(r => r.status === 'rejected')) throw Error('Glass snapshot unavailable');
                send({ type: 'draw', frame, images: captured }, [frame.values.buffer, ...Object.values(captured)]);
              }
            } catch { fail(); } finally {
              for (const image of Object.values(captured)) image.close();
            }
          });
        },
      });
    };
    send({ type: 'init' });
  });
}

const windowCanvas = () => typeof OffscreenCanvas === 'undefined' ? document.createElement('canvas') : new OffscreenCanvas(1, 1);

function presentCanvas(canvas: HTMLCanvasElement | OffscreenCanvas, present: (source: CanvasImageSource) => void) {
  if ('transferToImageBitmap' in canvas) {
    const image = canvas.transferToImageBitmap();
    try { present(image); } finally { image.close(); }
  } else present(canvas);
}

// A working adapter is insufficient for a popup: its DOM clip and both lenses
// must show the same frame. Exercise the actual snapshot path before selecting it.
function checkWindowPresentation(device: GPUDevice) {
  const canvas = windowCanvas();
  canvas.width = canvas.height = 2;
  const context = canvas.getContext('webgpu');
  if (!context || !('configure' in context)) throw Error('WebGPU canvas unavailable');
  const probe = document.createElement('canvas');
  probe.width = probe.height = 1;
  const reader = probe.getContext('2d', {willReadFrequently: true})!;
  context.configure({device, format: navigator.gpu.getPreferredCanvasFormat(), alphaMode: 'premultiplied'});
  try {
    for (const red of [1, 0]) {
      const encoder = device.createCommandEncoder();
      encoder.beginRenderPass({colorAttachments: [{
        view: context.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store',
        clearValue: [red, 0, 1-red, 1],
      }]}).end();
      device.queue.submit([encoder.finish()]);
      reader.globalCompositeOperation = 'copy';
      presentCanvas(canvas, source => reader.drawImage(source, 0, 0, 1, 1));
      const [r,,b,a] = reader.getImageData(0, 0, 1, 1).data;
      if (a !== 255 || (red ? r-b : b-r) < 200) throw Error('WebGPU snapshot did not present the current frame');
    }
  } finally { context.unconfigure(); }
}

async function openWindow(lost: () => void): Promise<GPUBackend> {
  const { openWebGPU } = await import('./webgpu');
  const { acquireDevice } = await import('./device');
  const { device, release } = await acquireDevice(lost);
  try {
    checkWindowPresentation(device);
    const gpu = await openWebGPU(windowCanvas, lost);
    return { name: 'webgpu', remove: gpu.remove, close: gpu.close, draw(frame, images, present) {
      recordLensGPU(frame,images.back);
      presentCanvas(gpu.draw(frame, images), present);
    } };
  } finally { release(); }
}

export async function selectWebGPU(lost: () => void): Promise<GPUBackend> {
  if (!navigator.gpu) throw Error('WebGPU unavailable');
  if (typeof Worker === 'undefined' || typeof OffscreenCanvas === 'undefined' || typeof createImageBitmap !== 'function') {
    return openWindow(lost);
  }
  // A popup uses two canvases and a DOM clip that move together in the same browser paint.
  // Independent surfaces can still present the worker's bitmaps as they arrive.
  const [local, remote] = await Promise.allSettled([openWindow(lost), openWorker(lost)]);
  if (local.status === 'rejected') {
    if (remote.status === 'fulfilled') remote.value.close();
    throw local.reason; // The engine falls back to synchronous WebGL2.
  }
  if (remote.status === 'rejected') return local.value;
  const windowGPU = local.value, workerGPU = remote.value;
  return {
    name: workerGPU.name,
    draw(frame, images, present, sameFrame) {
      (sameFrame ? windowGPU : workerGPU).draw(frame, images, present, sameFrame);
    },
    remove(id) { windowGPU.remove(id); workerGPU.remove(id); },
    close() { windowGPU.close(); workerGPU.close(); },
  };
}
