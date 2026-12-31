// TinyASR Web Worker protocol version 1.
//
// This worker is deliberately a classic same-origin worker: the SDK does not
// register a service worker, use SharedArrayBuffer, or require COOP/COEP. All
// upstream pointers and handles remain in this worker.
'use strict';

const PROTOCOL_VERSION = 1;
const TINYASR_API_VERSION = 10;
const WORKER_BUILD_ID = 'tinyasr-worker-17596692bbf58627';
const MAX_PCM_SAMPLES_PER_MESSAGE = 32_000; // 2 seconds at 16 kHz, 128,000 bytes.
const MAX_COMPRESSED_AUDIO_BYTES = 16 * 1024 * 1024;
const MAX_DECODED_AUDIO_SAMPLES = 16_000 * 60;
const ERROR_BUFFER_BYTES = 2_048;

let instanceId = null;
let exports = null;
let models = new Map();
let languageModels = new Map();
let nextModelId = 0;
let nextLanguageModelId = 0;
let activeOperation = null;
let disposed = false;
let commandInFlight = false;

function send(id, ok, value, error, transfer = []) {
  const memoryBytes = exports?.memory?.buffer?.byteLength;
  const response = {
    protocolVersion: PROTOCOL_VERSION,
    instanceId,
    id,
    ok,
    ...(Number.isSafeInteger(memoryBytes) ? { memoryBytes } : {}),
    ...(ok ? { value } : { error }),
  };
  if (transfer.length > 0) self.postMessage(response, transfer);
  else self.postMessage(response);
}

function fail(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function checkMessage(message) {
  if (!message || typeof message !== 'object') {
    throw fail('protocolMismatch', 'Worker request was not an object.');
  }
  if (message.protocolVersion !== PROTOCOL_VERSION) {
    throw fail('protocolMismatch', 'Worker protocol version did not match.');
  }
  if (typeof message.id !== 'number' || !Number.isSafeInteger(message.id)) {
    throw fail('protocolMismatch', 'Worker request ID was invalid.');
  }
  if (message.method === 'initialize' && instanceId === null) {
    if (typeof message.instanceId !== 'string' || message.instanceId.length < 8) {
      throw fail('protocolMismatch', 'Worker instance identity was invalid.');
    }
    instanceId = message.instanceId;
  }
  if (message.instanceId !== instanceId) {
    throw fail('protocolMismatch', 'Worker instance identity did not match.');
  }
  if (disposed && message.method !== 'dispose') {
    throw fail('engineDisposed', 'The TinyASR worker is disposed.');
  }
}

function readCString(pointer, limit = 1_048_576) {
  if (!pointer) return '';
  const memory = new Uint8Array(exports.memory.buffer);
  let end = pointer;
  const max = Math.min(memory.length, pointer + limit);
  while (end < max && memory[end] !== 0) end++;
  return new TextDecoder().decode(memory.subarray(pointer, end));
}

function withBytes(bytes, callback) {
  if (!(bytes instanceof Uint8Array)) {
    throw fail('invalidModelSource', 'Model input must be a byte array.');
  }
  const pointer = exports.tinyasr_alloc(bytes.byteLength);
  if (!pointer) throw fail('insufficientStorage', 'TinyASR could not allocate model input memory.');
  try {
    new Uint8Array(exports.memory.buffer, pointer, bytes.byteLength).set(bytes);
    return callback(pointer);
  } finally {
    exports.tinyasr_dealloc(pointer, bytes.byteLength);
  }
}

function withCString(value, callback) {
  const encoded = new TextEncoder().encode(`${value}\0`);
  return withBytes(encoded, callback);
}

function setParagraphModel(modelPointer, paragraphBytes) {
  if (paragraphBytes !== null && paragraphBytes !== undefined &&
      !(paragraphBytes instanceof Uint8Array)) {
    throw fail('modelCorrupted', 'TinyPar input must be a byte array.');
  }
  if (paragraphBytes &&
      (paragraphBytes.byteLength < 8 ||
       String.fromCharCode(...paragraphBytes.subarray(0, 5)) !== 'TPAR4' ||
       paragraphBytes[5] !== 0 || paragraphBytes[6] !== 0 ||
       paragraphBytes[7] !== 0)) {
    throw fail('modelCorrupted', 'The paragraph artifact does not have a valid TPAR4 header.');
  }
  const errorPointer = exports.tinyasr_alloc(ERROR_BUFFER_BYTES);
  if (!errorPointer) throw fail('insufficientStorage', 'TinyASR could not allocate its error buffer.');
  new Uint8Array(exports.memory.buffer, errorPointer, ERROR_BUFFER_BYTES).fill(0);
  try {
    const result = paragraphBytes
      ? withBytes(paragraphBytes, (pointer) =>
        exports.tinyasr_set_para(modelPointer, pointer, paragraphBytes.byteLength,
          errorPointer, ERROR_BUFFER_BYTES))
      : exports.tinyasr_set_para(modelPointer, 0, 0, errorPointer, ERROR_BUFFER_BYTES);
    if (result !== 1) {
      const reason = readCString(errorPointer) || 'TinyASR rejected the TinyPar artifact.';
      if (paragraphBytes) {
        try { setParagraphModel(modelPointer, null); } catch (_) {}
        throw fail('modelCorrupted', reason);
      }
      throw fail('modelIncompatible', 'TinyASR could not clear paragraph formatting state.');
    }
  } finally {
    exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
  }
}

function applyFileContext(pointer, context, method) {
  if (context === undefined || context === null || context === '') return;
  if (typeof context !== 'string') {
    throw fail('invalidAudio', 'Recognition context must be a string.');
  }
  withCString(context, (descriptionPointer) => {
    if (method === 'file') {
      exports.tinyasr_file_set_context(pointer, 0, descriptionPointer, 0, 0);
    } else {
      exports.tinyasr_session_set_context(pointer, 0, descriptionPointer, 0, 0);
    }
  });
}

function ensureInitialized() {
  if (!exports) throw fail('runtimeUnavailable', 'TinyASR Wasm is not initialized.');
}

function ensureIdleForModelChange() {
  if (activeOperation) {
    throw fail('resourceBusy', 'A recognition operation is active.');
  }
}

async function initialize(message) {
  if (exports) throw fail('resourceBusy', 'TinyASR Wasm is already initialized.');
  if (typeof message.wasmUrl !== 'string') {
    throw fail('runtimeUnavailable', 'TinyASR Wasm URL was missing.');
  }
  if (message.expectedWorkerBuildId !== undefined &&
      message.expectedWorkerBuildId !== WORKER_BUILD_ID) {
    throw fail('runtimeUnavailable', 'The TinyASR Web Worker identity did not match the package manifest.');
  }
  const wasmUrl = new URL(message.wasmUrl, self.location.href);
  if (wasmUrl.origin !== self.location.origin ||
      (wasmUrl.protocol !== 'https:' && wasmUrl.protocol !== 'http:')) {
    throw fail('runtimeUnavailable', 'TinyASR Wasm must be served from the application origin.');
  }
  let response;
  try {
    response = await fetch(message.wasmUrl, { credentials: 'same-origin' });
  } catch (error) {
    throw fail('runtimeUnavailable', 'TinyASR Wasm could not be fetched from the application origin.');
  }
  if (!response.ok) throw fail('runtimeUnavailable', `TinyASR Wasm request failed (${response.status}).`);
  const contentType = (response.headers.get('content-type') || '')
    .split(';', 1)[0].trim().toLowerCase();
  if (contentType !== 'application/wasm') {
    throw fail('runtimeUnavailable', `TinyASR Wasm response used unsupported MIME type "${contentType || 'missing'}".`);
  }
  let bytes;
  try {
    bytes = await response.arrayBuffer();
  } catch (error) {
    throw fail('runtimeUnavailable', 'TinyASR Wasm response could not be read.');
  }
  let wasmSha256 = null;
  if (message.expectedWasmSha256 !== undefined) {
    if (typeof message.expectedWasmSha256 !== 'string' ||
        !/^[0-9a-f]{64}$/.test(message.expectedWasmSha256)) {
      throw fail('runtimeUnavailable', 'The expected TinyASR Wasm checksum was invalid.');
    }
    if (!self.crypto || !self.crypto.subtle) {
      throw fail('runtimeUnavailable', 'Web Crypto is required to verify TinyASR Wasm.');
    }
    let digest;
    try {
      digest = new Uint8Array(await self.crypto.subtle.digest('SHA-256', bytes));
    } catch (error) {
      throw fail('runtimeUnavailable', 'TinyASR Wasm checksum could not be verified.');
    }
    wasmSha256 = Array.from(digest, (byte) => byte.toString(16).padStart(2, '0')).join('');
    if (wasmSha256 !== message.expectedWasmSha256) {
      throw fail('runtimeUnavailable', 'TinyASR Wasm checksum did not match the package manifest.');
    }
  }
  let module;
  try {
    module = await WebAssembly.compile(bytes);
    const imports = WebAssembly.Module.imports(module);
    const importObject = { env: { now: () => performance.now() / 1000 } };
    for (const item of imports) {
      if (item.module !== 'env' || item.name !== 'now' || item.kind !== 'function') {
        throw fail('runtimeUnavailable', 'TinyASR Wasm imports did not match the pinned build.');
      }
    }
    const instance = await WebAssembly.instantiate(module, importObject);
    exports = instance.exports;
  } catch (error) {
    exports = null;
    if (error && error.code) throw error;
    throw fail('runtimeUnavailable', 'TinyASR Wasm could not be instantiated.');
  }
  const required = [
    'memory', 'tinyasr_alloc', 'tinyasr_dealloc', 'tinyasr_version',
    'tinyasr_load', 'tinyasr_set_para', 'tinyasr_free', 'tinyasr_lang_count', 'tinyasr_lang',
    'tinyasr_clock', 'tinyasr_session_new', 'tinyasr_session_push',
    'tinyasr_session_finish', 'tinyasr_session_set_context', 'tinyasr_session_free',
    'tinyasr_file_new', 'tinyasr_file_push',
    'tinyasr_file_finish', 'tinyasr_file_set_context', 'tinyasr_file_next', 'tinyasr_file_free',
    'tinylid_load', 'tinylid_free', 'tinylid_num_languages',
    'tinylid_language', 'tinylid_set_threads', 'tinylid_set_vad',
    'tinylid_speech', 'tinylid_detect',
  ];
  if (required.some((name) => !(name in exports))) {
    exports = null;
    throw fail('runtimeUnavailable', 'TinyASR Wasm exports did not match the pinned C API.');
  }
  const apiVersion = exports.tinyasr_version();
  if (apiVersion !== TINYASR_API_VERSION) {
    exports = null;
    throw fail('modelIncompatible', `TinyASR C API ${apiVersion} is not supported.`);
  }
  return {
    apiVersion,
    workerBuildId: WORKER_BUILD_ID,
    wasmSha256,
    effectiveThreads: 1,
    artifact: 'tinyasr.wasm',
    compressedAudioDecoderAvailable: typeof exports.tinyasr_decode_audio === 'function',
    memoryBytes: exports.memory.buffer.byteLength,
  };
}

function decodeAudio(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  if (typeof exports.tinyasr_decode_audio !== 'function') {
    throw fail('unsupportedAudioFormat', 'This Web runtime does not include compressed audio decoding.');
  }
  const encoded = message.encoded;
  if (!(encoded instanceof Uint8Array) || encoded.byteLength === 0) {
    throw fail('invalidAudio', 'Encoded audio must be a non-empty byte array.');
  }
  if (encoded.byteLength > MAX_COMPRESSED_AUDIO_BYTES) {
    throw fail('bufferOverflow', 'Encoded audio is over the 16 MiB complete-file limit.');
  }

  const encodedPointer = exports.tinyasr_alloc(encoded.byteLength);
  const outputPointer = exports.tinyasr_alloc(MAX_DECODED_AUDIO_SAMPLES * Float32Array.BYTES_PER_ELEMENT);
  const outputLengthPointer = exports.tinyasr_alloc(4);
  const errorPointer = exports.tinyasr_alloc(ERROR_BUFFER_BYTES);
  if (!encodedPointer || !outputPointer || !outputLengthPointer || !errorPointer) {
    if (errorPointer) exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
    if (outputLengthPointer) exports.tinyasr_dealloc(outputLengthPointer, 4);
    if (outputPointer) exports.tinyasr_dealloc(outputPointer, MAX_DECODED_AUDIO_SAMPLES * Float32Array.BYTES_PER_ELEMENT);
    if (encodedPointer) exports.tinyasr_dealloc(encodedPointer, encoded.byteLength);
    throw fail('insufficientStorage', 'TinyASR could not allocate its decoder buffers.');
  }
  try {
    new Uint8Array(exports.memory.buffer, encodedPointer, encoded.byteLength).set(encoded);
    new Uint8Array(exports.memory.buffer, errorPointer, ERROR_BUFFER_BYTES).fill(0);
    const result = exports.tinyasr_decode_audio(
      encodedPointer,
      encoded.byteLength,
      outputPointer,
      MAX_DECODED_AUDIO_SAMPLES,
      outputLengthPointer,
      errorPointer,
      ERROR_BUFFER_BYTES,
    );
    if (result !== 1) {
      const code = result === -1 ? 'unsupportedAudioFormat'
        : result === -3 ? 'bufferOverflow' : 'invalidAudio';
      const fallback = result === -1 ? 'Audio container or codec is not supported.'
        : result === -3 ? 'Encoded audio exceeds the complete-file decode limit.'
        : 'Encoded audio is invalid or corrupt.';
      throw fail(code, readCString(errorPointer) || fallback);
    }
    const outputLength = new DataView(exports.memory.buffer).getUint32(outputLengthPointer, true);
    if (outputLength === 0 || outputLength > MAX_DECODED_AUDIO_SAMPLES) {
      throw fail('nativeError', 'TinyASR returned decoded audio outside the supported bound.');
    }
    return { samples: new Float32Array(exports.memory.buffer, outputPointer, outputLength).slice() };
  } finally {
    exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
    exports.tinyasr_dealloc(outputLengthPointer, 4);
    exports.tinyasr_dealloc(outputPointer, MAX_DECODED_AUDIO_SAMPLES * Float32Array.BYTES_PER_ELEMENT);
    exports.tinyasr_dealloc(encodedPointer, encoded.byteLength);
  }
}

function loadModel(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  if (models.size !== 0) throw fail('resourceBusy', 'This worker already owns a loaded model.');
  const recognizer = message.recognizer;
  const vad = message.vad;
  if (!(recognizer instanceof Uint8Array) || recognizer.byteLength === 0 ||
      !(vad instanceof Uint8Array) || vad.byteLength === 0) {
    throw fail('invalidModelSource', 'Recognizer and VAD bytes are required.');
  }
  const errorPointer = exports.tinyasr_alloc(ERROR_BUFFER_BYTES);
  if (!errorPointer) throw fail('insufficientStorage', 'TinyASR could not allocate its error buffer.');
  new Uint8Array(exports.memory.buffer, errorPointer, ERROR_BUFFER_BYTES).fill(0);
  let modelPointer = 0;
  try {
    modelPointer = withBytes(recognizer, (recognizerPointer) =>
      withBytes(vad, (vadPointer) => exports.tinyasr_load(
        recognizerPointer,
        recognizer.byteLength,
        vadPointer,
        vad.byteLength,
        errorPointer,
        ERROR_BUFFER_BYTES,
      )),
    );
    if (!modelPointer) {
      const reason = readCString(errorPointer) || 'TinyASR rejected the supplied model files.';
      throw fail('modelIncompatible', reason);
    }
  } finally {
    exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
  }
  let languages;
  try {
    const count = exports.tinyasr_lang_count(modelPointer);
    if (!Number.isInteger(count) || count < 0 || count > 256) {
      throw fail('modelCorrupted', 'TinyASR returned an invalid language count.');
    }
    languages = [];
    for (let index = 0; index < count; index++) {
      const pointer = exports.tinyasr_lang(modelPointer, index);
      const language = readCString(pointer, 256);
      if (!pointer || language.length === 0) {
        throw fail('modelCorrupted', 'TinyASR returned incomplete model language metadata.');
      }
      languages.push(language);
    }
  } catch (error) {
    exports.tinyasr_free(modelPointer);
    throw error;
  }
  const id = ++nextModelId;
  models.set(id, modelPointer);
  return { modelId: id, languages, memoryBytes: exports.memory.buffer.byteLength };
}

function loadLanguageModel(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  const tinylid = message.tinylid;
  const vad = message.vad;
  if (!(tinylid instanceof Uint8Array) || tinylid.byteLength === 0 ||
      !(vad instanceof Uint8Array) || vad.byteLength === 0) {
    throw fail('invalidModelSource', 'TinyLID and VAD bytes are required.');
  }
  let modelPointer = 0;
  try {
    modelPointer = withBytes(tinylid, (pointer) =>
      exports.tinylid_load(pointer, tinylid.byteLength));
    if (!modelPointer) throw fail('modelIncompatible', 'TinyLID rejected the selected model.');
    exports.tinylid_set_threads(modelPointer, 1);
    const vadResult = withBytes(vad, (pointer) =>
      exports.tinylid_set_vad(modelPointer, pointer, vad.byteLength));
    if (vadResult !== 0) throw fail('modelIncompatible', 'TinyLID rejected the selected VAD.');
    const count = exports.tinylid_num_languages(modelPointer);
    if (!Number.isInteger(count) || count <= 0 || count > 256) {
      throw fail('modelCorrupted', 'TinyLID returned an invalid language count.');
    }
    const languages = [];
    for (let index = 0; index < count; index++) {
      const pointer = exports.tinylid_language(modelPointer, index);
      const language = readCString(pointer, 256);
      if (!pointer || !language || languages.includes(language)) {
        throw fail('modelCorrupted', 'TinyLID returned invalid language metadata.');
      }
      languages.push(language);
    }
    const modelId = ++nextLanguageModelId;
    languageModels.set(modelId, modelPointer);
    modelPointer = 0;
    return { modelId, languages, memoryBytes: exports.memory.buffer.byteLength };
  } finally {
    if (modelPointer) exports.tinylid_free(modelPointer);
  }
}

function getLanguageModel(modelId) {
  ensureInitialized();
  const model = languageModels.get(modelId);
  if (!model) throw fail('modelNotOwned', 'The TinyLID model handle is not active.');
  return model;
}

function detectLanguage(message) {
  const model = getLanguageModel(message.modelId);
  const samples = message.samples;
  if (!(samples instanceof Float32Array) || samples.length === 0 ||
      samples.length > 30 * 16000) {
    throw fail('invalidAudio', 'TinyLID requires up to 30 seconds of normalized mono PCM.');
  }
  for (const sample of samples) {
    if (!Number.isFinite(sample) || Math.abs(sample) > 1) {
      throw fail('invalidAudio', 'TinyLID input must contain finite normalized samples.');
    }
  }
  if (message.candidates !== undefined && typeof message.candidates !== 'string') {
    throw fail('unsupportedLanguage', 'TinyLID candidates must be a comma-separated string.');
  }
  const audio = exports.tinyasr_alloc(samples.length * Float32Array.BYTES_PER_ELEMENT);
  const speech = exports.tinyasr_alloc(samples.length * Float32Array.BYTES_PER_ELEMENT);
  const languageOut = exports.tinyasr_alloc(32);
  const probabilityOut = exports.tinyasr_alloc(Float32Array.BYTES_PER_ELEMENT);
  if (!audio || !speech || !languageOut || !probabilityOut) {
    for (const pointer of [audio, speech, languageOut, probabilityOut]) {
      if (pointer) exports.tinyasr_dealloc(pointer, pointer === languageOut ? 32 :
        pointer === probabilityOut ? Float32Array.BYTES_PER_ELEMENT : samples.length * Float32Array.BYTES_PER_ELEMENT);
    }
    throw fail('insufficientStorage', 'TinyLID could not allocate audio input memory.');
  }
  try {
    new Float32Array(exports.memory.buffer, audio, samples.length).set(samples);
    new Uint8Array(exports.memory.buffer, languageOut, 32).fill(0);
    const rawSpeechSamples = exports.tinylid_speech(model, audio, samples.length, speech);
    const speechSamples = typeof rawSpeechSamples === 'bigint'
      ? Number(rawSpeechSamples)
      : rawSpeechSamples;
    if (!Number.isSafeInteger(speechSamples) || speechSamples < 0 || speechSamples > samples.length) {
      throw fail('modelIncompatible', 'TinyLID could not run its configured voice activity detector.');
    }
    const run = (candidatesPointer) => exports.tinylid_detect(
      model, audio, samples.length, candidatesPointer, languageOut, 32, probabilityOut);
    const result = message.candidates === undefined || message.candidates === ''
      ? run(0)
      : withCString(message.candidates, run);
    if (result < 0) throw fail('nativeError', 'TinyLID rejected the audio or candidate list.');
    if (result === 0) return { language: null, probability: null, hasSpeech: speechSamples > 0 };
    const language = readCString(languageOut, 32);
    const probability = new Float32Array(exports.memory.buffer, probabilityOut, 1)[0];
    if (!language || !Number.isFinite(probability) || probability < 0 || probability > 1) {
      throw fail('modelCorrupted', 'TinyLID returned an invalid detection result.');
    }
    return { language, probability, hasSpeech: speechSamples > 0 };
  } finally {
    exports.tinyasr_dealloc(probabilityOut, Float32Array.BYTES_PER_ELEMENT);
    exports.tinyasr_dealloc(languageOut, 32);
    exports.tinyasr_dealloc(speech, samples.length * Float32Array.BYTES_PER_ELEMENT);
    exports.tinyasr_dealloc(audio, samples.length * Float32Array.BYTES_PER_ELEMENT);
  }
}

function unloadLanguageModel(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  const model = getLanguageModel(message.modelId);
  exports.tinylid_free(model);
  languageModels.delete(message.modelId);
  return null;
}

function getModel(modelId) {
  if (!Number.isSafeInteger(modelId) || !models.has(modelId)) {
    throw fail('sessionClosed', 'The model handle is stale or no longer loaded.');
  }
  return models.get(modelId);
}

function beginRecognition(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  const modelPointer = getModel(message.modelId);
  if (typeof message.language !== 'string' || message.language.length === 0) {
    throw fail('unsupportedLanguage', 'An explicit recognition language is required.');
  }
  if (message.context !== undefined && message.context !== null &&
      typeof message.context !== 'string') {
    throw fail('invalidAudio', 'Recognition context must be a string.');
  }
  const paragraphBytes = message.paragraphModel ?? null;
  const errorPointer = exports.tinyasr_alloc(ERROR_BUFFER_BYTES);
  if (!errorPointer) throw fail('insufficientStorage', 'TinyASR could not allocate its error buffer.');
  new Uint8Array(exports.memory.buffer, errorPointer, ERROR_BUFFER_BYTES).fill(0);
  let filePointer = 0;
  try {
    setParagraphModel(modelPointer, paragraphBytes);
    filePointer = withCString(message.language, (languagePointer) =>
      exports.tinyasr_file_new(modelPointer, languagePointer, 1, errorPointer, ERROR_BUFFER_BYTES),
    );
    if (!filePointer) {
      const reason = readCString(errorPointer) || 'TinyASR rejected the requested language.';
      throw fail('unsupportedLanguage', reason);
    }
    applyFileContext(filePointer, message.context, 'file');
  } catch (error) {
    setParagraphModel(modelPointer, null);
    throw error;
  } finally {
    exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
  }
  const operationId = `${instanceId}:${message.id}`;
  activeOperation = { id: operationId, modelId: message.modelId, kind: 'file', pointer: filePointer, processing: false, cancelled: false };
  return { operationId };
}

function beginLiveSession(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  const modelPointer = getModel(message.modelId);
  if (typeof message.language !== 'string' || message.language.length === 0 ||
      typeof message.lowCpu !== 'boolean') {
    throw fail('unsupportedLanguage', 'A supported language and explicit live-session options are required.');
  }
  if (message.context !== undefined && message.context !== null &&
      typeof message.context !== 'string') {
    throw fail('invalidAudio', 'Recognition context must be a string.');
  }
  const paragraphBytes = message.paragraphModel ?? null;
  const errorPointer = exports.tinyasr_alloc(ERROR_BUFFER_BYTES);
  if (!errorPointer) throw fail('insufficientStorage', 'TinyASR could not allocate its error buffer.');
  new Uint8Array(exports.memory.buffer, errorPointer, ERROR_BUFFER_BYTES).fill(0);
  let sessionPointer = 0;
  try {
    setParagraphModel(modelPointer, paragraphBytes);
    sessionPointer = withCString(message.language, (languagePointer) =>
      exports.tinyasr_session_new(
        modelPointer,
        languagePointer,
        exports.tinyasr_clock(),
        0,
        message.lowCpu ? 1 : 0,
        errorPointer,
        ERROR_BUFFER_BYTES,
      ),
    );
    if (!sessionPointer) {
      const reason = readCString(errorPointer) || 'TinyASR rejected the requested language.';
      throw fail('unsupportedLanguage', reason);
    }
    applyFileContext(sessionPointer, message.context, 'session');
  } catch (error) {
    setParagraphModel(modelPointer, null);
    throw error;
  } finally {
    exports.tinyasr_dealloc(errorPointer, ERROR_BUFFER_BYTES);
  }
  const operationId = `${instanceId}:${message.id}`;
  activeOperation = {
    id: operationId,
    modelId: message.modelId,
    kind: 'live',
    pointer: sessionPointer,
    processing: false,
    cancelled: false,
  };
  return { operationId };
}

function drainSegments(operation) {
  const segments = [];
  while (true) {
    // tinyasr_file_next returns borrowed JSON; copy it before the next C call.
    const pointer = exports.tinyasr_file_next(operation.pointer);
    if (!pointer) break;
    const json = readCString(pointer);
    let batch;
    try {
      batch = JSON.parse(json);
    } catch (_) {
      throw fail('nativeError', 'TinyASR returned malformed segment JSON.');
    }
    if (!Array.isArray(batch)) throw fail('nativeError', 'TinyASR returned an invalid segment batch.');
    for (const segment of batch) {
      if (!segment || typeof segment.text !== 'string' ||
          typeof segment.start !== 'number' || typeof segment.end !== 'number' ||
          !Number.isFinite(segment.start) || !Number.isFinite(segment.end) ||
          segment.start < 0 || segment.end < segment.start) {
        throw fail('nativeError', 'TinyASR returned an invalid segment.');
      }
      segments.push({
        text: segment.text,
        start: segment.start,
        end: segment.end,
        join: segment.join === true,
      });
    }
  }
  return segments;
}

function freeOperation(operation) {
  if (operation && operation.pointer && exports) {
    try {
      if (operation.kind === 'live') exports.tinyasr_session_free(operation.pointer);
      else exports.tinyasr_file_free(operation.pointer);
    } finally {
      operation.pointer = 0;
      try {
        const modelPointer = models.get(operation.modelId);
        if (modelPointer) setParagraphModel(modelPointer, null);
      } finally {
        if (activeOperation === operation) activeOperation = null;
      }
    }
  } else if (activeOperation === operation) {
    activeOperation = null;
  }
}

function decodeSessionEvents(pointer) {
  if (!pointer) return [];
  let events;
  try {
    events = JSON.parse(readCString(pointer));
  } catch (_) {
    throw fail('nativeError', 'TinyASR returned malformed live-session event JSON.');
  }
  if (!Array.isArray(events)) {
    throw fail('nativeError', 'TinyASR returned an invalid live-session event list.');
  }
  return events;
}

async function pushLivePcm(message) {
  ensureInitialized();
  const operation = activeOperation;
  if (!operation || operation.kind !== 'live' || operation.id !== message.operationId) {
    throw fail('sessionClosed', 'The live recognition session is stale or no longer active.');
  }
  if (operation.processing) throw fail('resourceBusy', 'The recognition worker is busy.');
  const samples = message.samples;
  if (!(samples instanceof Float32Array) || samples.length === 0 ||
      samples.length > MAX_PCM_SAMPLES_PER_MESSAGE) {
    throw fail('bufferOverflow', 'Live PCM must contain between 1 and 32,000 float samples.');
  }
  for (const sample of samples) {
    if (!Number.isFinite(sample) || Math.abs(sample) > 1) {
      throw fail('invalidAudio', 'Live PCM samples must be finite values in [-1, 1].');
    }
  }
  operation.processing = true;
  try {
    const pointer = exports.tinyasr_alloc(samples.byteLength);
    if (!pointer) throw fail('insufficientStorage', 'TinyASR could not allocate live PCM memory.');
    let events;
    try {
      new Float32Array(exports.memory.buffer, pointer, samples.length).set(samples);
      const encoded = exports.tinyasr_session_push(operation.pointer, pointer, samples.length);
      events = decodeSessionEvents(encoded);
    } finally {
      exports.tinyasr_dealloc(pointer, samples.byteLength);
    }
    operation.processing = false;
    await new Promise((resolve) => setTimeout(resolve, 0));
    if (operation.cancelled || activeOperation !== operation) {
      throw fail('cancelled', 'Recognition was cancelled.');
    }
    return { events };
  } catch (error) {
    operation.processing = false;
    if (operation.cancelled || error.code === 'cancelled') freeOperation(operation);
    throw error;
  }
}

async function finishLiveSession(message) {
  ensureInitialized();
  const operation = activeOperation;
  if (!operation || operation.kind !== 'live' || operation.id !== message.operationId) {
    throw fail('sessionClosed', 'The live recognition session is stale or no longer active.');
  }
  if (operation.processing) throw fail('resourceBusy', 'The recognition worker is busy.');
  operation.processing = true;
  try {
    const encoded = exports.tinyasr_session_finish(operation.pointer);
    const events = decodeSessionEvents(encoded);
    operation.processing = false;
    await new Promise((resolve) => setTimeout(resolve, 0));
    if (operation.cancelled || activeOperation !== operation) {
      throw fail('cancelled', 'Recognition was cancelled.');
    }
    freeOperation(operation);
    return { events };
  } catch (error) {
    operation.processing = false;
    freeOperation(operation);
    throw error;
  }
}

async function pushPcm(message) {
  ensureInitialized();
  const operation = activeOperation;
  if (!operation || operation.id !== message.operationId) {
    throw fail('sessionClosed', 'The recognition operation is stale or belongs to another worker.');
  }
  if (operation.processing) throw fail('resourceBusy', 'The recognition worker is busy.');
  const samples = message.samples;
  if (!(samples instanceof Float32Array) || samples.length === 0 || samples.length > MAX_PCM_SAMPLES_PER_MESSAGE) {
    throw fail('bufferOverflow', 'PCM input must contain between 1 and 32,000 float samples.');
  }
  operation.processing = true;
  try {
    const pointer = exports.tinyasr_alloc(samples.byteLength);
    if (!pointer) throw fail('insufficientStorage', 'TinyASR could not allocate PCM input memory.');
    try {
      new Float32Array(exports.memory.buffer, pointer, samples.length).set(samples);
      exports.tinyasr_file_push(operation.pointer, pointer, samples.length);
    } finally {
      exports.tinyasr_dealloc(pointer, samples.byteLength);
    }
    const segments = drainSegments(operation);
    operation.processing = false;
    // Give queued cancel messages a safe point between upstream C calls.
    await new Promise((resolve) => setTimeout(resolve, 0));
    if (operation.cancelled || activeOperation !== operation) {
      throw fail('cancelled', 'Recognition was cancelled.');
    }
    return { segments };
  } catch (error) {
    operation.processing = false;
    if (operation.cancelled || error.code === 'cancelled') freeOperation(operation);
    throw error;
  }
}

async function finishRecognition(message) {
  ensureInitialized();
  const operation = activeOperation;
  if (!operation || operation.id !== message.operationId) {
    throw fail('sessionClosed', 'The recognition operation is stale or belongs to another worker.');
  }
  if (operation.processing) throw fail('resourceBusy', 'The recognition worker is busy.');
  operation.processing = true;
  try {
    exports.tinyasr_file_finish(operation.pointer);
    const segments = drainSegments(operation);
    operation.processing = false;
    await new Promise((resolve) => setTimeout(resolve, 0));
    if (operation.cancelled || activeOperation !== operation) {
      throw fail('cancelled', 'Recognition was cancelled.');
    }
    freeOperation(operation);
    return { segments };
  } catch (error) {
    operation.processing = false;
    freeOperation(operation);
    throw error;
  }
}

function unloadModel(message) {
  ensureInitialized();
  ensureIdleForModelChange();
  const modelPointer = getModel(message.modelId);
  exports.tinyasr_free(modelPointer);
  models.delete(message.modelId);
  return null;
}

function cancelOperation(message) {
  const operation = activeOperation;
  if (!operation || operation.id !== message.operationId) return { cancelled: false };
  operation.cancelled = true;
  if (!operation.processing) freeOperation(operation);
  return { cancelled: true };
}

function dispose() {
  if (activeOperation) {
    activeOperation.cancelled = true;
    freeOperation(activeOperation);
  }
  if (exports) {
    for (const pointer of models.values()) exports.tinyasr_free(pointer);
    models.clear();
    for (const pointer of languageModels.values()) exports.tinylid_free(pointer);
    languageModels.clear();
  }
  disposed = true;
  return null;
}

async function dispatch(message) {
  checkMessage(message);
  switch (message.method) {
    case 'initialize': return initialize(message);
    case 'decodeAudio': return decodeAudio(message);
    case 'loadModel': return loadModel(message);
    case 'loadLanguageModel': return loadLanguageModel(message);
    case 'detectLanguage': return detectLanguage(message);
    case 'beginRecognition': return beginRecognition(message);
    case 'beginLiveSession': return beginLiveSession(message);
    case 'pushPcm': return pushPcm(message);
    case 'pushLivePcm': return pushLivePcm(message);
    case 'finishRecognition': return finishRecognition(message);
    case 'finishLiveSession': return finishLiveSession(message);
    case 'cancel': return cancelOperation(message);
    case 'unloadModel': return unloadModel(message);
    case 'unloadLanguageModel': return unloadLanguageModel(message);
    case 'dispose': return dispose();
    default: throw fail('protocolMismatch', 'Worker method was not recognized.');
  }
}

self.onmessage = async (event) => {
  const message = event.data;
  const id = message && typeof message.id === 'number' ? message.id : -1;
  const isCancellation = message && message.method === 'cancel';
  if (commandInFlight && !isCancellation) {
    send(id, false, null, {
      code: 'resourceBusy',
      message: 'The TinyASR worker already has a request in flight.',
    });
    return;
  }
  if (!isCancellation) commandInFlight = true;
  try {
    const value = await dispatch(message);
    // decodeAudio already copied its samples out of Wasm memory with slice();
    // transfer that stable result buffer instead of structured-cloning it.
    const transfer = message.method === 'decodeAudio' &&
        value?.samples instanceof Float32Array
      ? [value.samples.buffer]
      : [];
    send(id, true, value, null, transfer);
  } catch (error) {
    const code = error && typeof error.code === 'string' ? error.code : 'nativeError';
    const reason = error && typeof error.message === 'string' ? error.message : 'TinyASR worker request failed.';
    send(id, false, null, { code, message: reason });
  } finally {
    if (!isCancellation) commandInFlight = false;
  }
};
