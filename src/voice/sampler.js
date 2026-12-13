// Transfer microphone samples in batches without routing the input to the speakers.
class VoiceSampler extends AudioWorkletProcessor {
  constructor(){
    super();
    this.batch=new Float32Array(4096);
    this.used=0;
    this.port.onmessage=()=>{this.flush();this.port.postMessage(null);};
  }
  flush(){
    if(!this.used)return;
    const samples=this.batch.slice(0,this.used);
    this.port.postMessage(samples,[samples.buffer]);
    this.used=0;
  }
  process(inputs){
    const mono=inputs[0]?.[0];
    if(mono)for(const sample of mono){
      this.batch[this.used++]=sample;
      if(this.used===this.batch.length)this.flush();
    }
    return true;
  }
}
registerProcessor('voice-sampler',VoiceSampler);
