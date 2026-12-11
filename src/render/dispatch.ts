import { detailedRendering } from './pacing';
import type { GPUStats } from './gpu-work';
import { recordLensGPU } from './live-lens';
import type { GlassFrame, GlassImages, WorkerReply, WorkerRequest } from './frame';

export type GPUBackend = {
  name: 'webgpu-worker' | 'webgpu';
  available(id:number):boolean;
  draw(frame: GlassFrame, images: GlassImages<HTMLCanvasElement>, present: (source: CanvasImageSource) => void): void;
  remove(id: number): void;
  close(): void;
};

const report=(layer:string,timing:GPUStats)=>{
  if(detailedRendering)window.dispatchEvent(new CustomEvent('write-gpu-metrics',{detail:{layer,...timing}}));
};

function openWorker(lost: () => void, capacity:()=>void): Promise<GPUBackend> {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL('./glass.worker.ts', import.meta.url), { type: 'module', name: 'miles-glass' });
    const pending = new Map<number, { present?: (source: CanvasImageSource) => void; timeout: ReturnType<typeof setTimeout>; sent:boolean }>();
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
        try { slot?.present?.(data.image); } finally { data.image.close(); }
        return;
      }
      if(data.type==='complete'){
        forget(data.id);
        report('glass-worker',data.timing);
        capacity();
        return;
      }
      clearTimeout(startup);
      ready = true;
      resolve({
        name: 'webgpu-worker', close,
        available:id=>pending.size<3 && !pending.has(id),
        remove(id) {
          const slot=pending.get(id);
          if(slot?.sent)slot.present=undefined;
          else if(slot){forget(id);capacity();}
          send({ type: 'remove', id });
        },
        draw(frame, images, present) {
          recordLensGPU(frame,images.back);
          const slot = { present, timeout: setTimeout(fail, 8000),sent:false };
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
                slot.sent=true;
                send({ type: 'draw', frame, images: captured }, [frame.values.buffer, ...Object.values(captured)]);
              }
            } catch { fail(); } finally {
              for (const image of Object.values(captured)) image.close();
            }
          });
        },
      });
    };
    send({ type: 'init',detailed:detailedRendering });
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

async function openWindow(lost: () => void,capacity:()=>void): Promise<GPUBackend> {
  const { openWebGPU } = await import('./webgpu');
  const { acquireDevice } = await import('./device');
  const { device, release } = await acquireDevice(lost);
  try {
    checkWindowPresentation(device);
    const gpu = await openWebGPU(windowCanvas, lost);
    return { name: 'webgpu', available:()=>gpu.pending<3,
      remove: gpu.remove, close: gpu.close, draw(frame, images, present) {
      recordLensGPU(frame,images.back);
      const complete=(timing:GPUStats)=>{
        report('glass-window',timing);
        capacity();
      };
      presentCanvas(gpu.draw(frame,images,complete),present);
    } };
  } finally { release(); }
}

export async function selectWebGPU(lost: () => void,capacity:()=>void): Promise<GPUBackend> {
  if (!navigator.gpu) throw Error('WebGPU unavailable');
  // Reflections and same-paint popup geometry belong to the synchronous glass engine.
  // Independent paper lenses need one GPU backend, so only try the window if the worker fails.
  if(typeof Worker!=='undefined' && typeof OffscreenCanvas!=='undefined' && typeof createImageBitmap==='function'){
    try{return await openWorker(lost,capacity);}catch{/* Window WebGPU may still be available. */}
  }
  return openWindow(lost,capacity);
}
