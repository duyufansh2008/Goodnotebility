// X-ASR 480 ms INT8, identical weights to the native client.
export const model='voice-xasr-v1';
export const revision='4b86b17a5b96dcf6026a73e2239271faa9d6f5df';
export const weights=[
  ['tokens.txt',58806,'b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c'],
  ['decoder.onnx',11309084,'a1cbc9eac2d5e3fb6617a218c67ad6daaa7f4e0fd225f08b2c22ab0413c8c257'],
  ['joiner.int8.onnx',2581422,'aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3'],
  ['encoder.int8.onnx',155278641,'908596dcc137a73b95be908ca55e88caa1b3dbbe8027c171615f4b0609c5eb1e']
] as const;
