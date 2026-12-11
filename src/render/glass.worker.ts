import { openWebGPU } from './webgpu';
import type { WorkerRequest, WorkerReply } from './frame';

const send = (reply: WorkerReply, transfer: Transferable[] = []) => self.postMessage(reply, { transfer });
let gpu: Awaited<ReturnType<typeof openWebGPU>>;
self.onmessage = async ({ data }: MessageEvent<WorkerRequest>) => {
  try {
    if (data.type === 'init') {
      gpu = await openWebGPU(() => new OffscreenCanvas(1, 1), () => send({ type: 'failed' }),undefined,undefined,data.detailed);
      send({ type: 'ready' });
    } else if (data.type === 'remove') {
      gpu.remove(data.id);
    } else {
      try {
        const canvas = gpu.draw(data.frame,data.images,timing=>send({type:'complete',id:data.frame.id,timing})) as OffscreenCanvas;
        const image = canvas.transferToImageBitmap();
        send({ type: 'frame', id: data.frame.id, image }, [image]);
      } finally {
        for (const image of Object.values(data.images)) image.close();
      }
    }
  } catch (error) {
    console.warn('[liquid-glass] worker renderer unavailable', error);
    send({ type: 'failed' });
  }
};
