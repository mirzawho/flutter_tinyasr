// Deterministic browser fault injector for the WebWorkerClient smoke test.
'use strict';

const mode = new URL(self.location.href).searchParams.get('mode');

self.onmessage = ({ data }) => {
  if (data.method === 'initialize') {
    self.postMessage({
      protocolVersion: data.protocolVersion,
      instanceId: data.instanceId,
      id: data.id,
      ok: true,
      value: {
        apiVersion: 10,
        effectiveThreads: 1,
        artifact: 'tinyasr.wasm',
        compressedAudioDecoderAvailable: false,
        memoryBytes: 65_536,
      },
    });
    return;
  }
  if (mode === 'crash') {
    setTimeout(() => {
      throw new Error('injected Web Worker crash');
    }, 0);
    return;
  }
  if (mode === 'invalid-reply') {
    self.postMessage({
      protocolVersion: data.protocolVersion + 1,
      instanceId: data.instanceId,
      id: data.id,
      ok: true,
      value: { modelId: 1, memoryBytes: 65_536 },
    });
    return;
  }
  self.postMessage({
    protocolVersion: data.protocolVersion,
    instanceId: data.instanceId,
    id: data.id,
    ok: false,
    error: { code: 'protocolMismatch', message: 'Unexpected fault test request.' },
  });
};
