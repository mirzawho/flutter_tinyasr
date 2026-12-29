#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "tinyasr.h"

static uint16_t read_u16_le(const uint8_t *bytes) {
  return (uint16_t)bytes[0] | ((uint16_t)bytes[1] << 8);
}

static uint32_t read_u32_le(const uint8_t *bytes) {
  return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
         ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

static uint8_t *read_file(const char *path, size_t *length) {
  FILE *file = fopen(path, "rb");
  if (file == NULL || fseek(file, 0, SEEK_END) != 0) {
    if (file != NULL) fclose(file);
    return NULL;
  }
  const long size = ftell(file);
  if (size < 0 || fseek(file, 0, SEEK_SET) != 0) {
    fclose(file);
    return NULL;
  }
  uint8_t *bytes = malloc((size_t)size);
  if (bytes == NULL || fread(bytes, 1, (size_t)size, file) != (size_t)size) {
    free(bytes);
    fclose(file);
    return NULL;
  }
  fclose(file);
  *length = (size_t)size;
  return bytes;
}

static int has_nonempty_text(const char *json) {
  const char *text = strstr(json, "\"text\"");
  if (text == NULL) return 0;
  text = strchr(text, ':');
  if (text == NULL) return 0;
  for (text++; *text == ' ' || *text == '\t' || *text == '\n'; text++) {}
  if (*text++ != '"') return 0;
  return *text != '\0' && *text != '"';
}

int main(int argc, char **argv) {
  if (argc != 4) {
    fprintf(stderr, "usage: %s <recognizer.tzf> <silero_vad.onnx> <speech.wav>\n",
            argv[0]);
    return 2;
  }
  if (tinyasr_version() != 10) {
    fprintf(stderr, "unexpected TinyASR API version\n");
    return 1;
  }

  char error[512] = {0};
  tinyasr_models *model = tinyasr_load_file(argv[1], argv[2], error,
                                             sizeof(error));
  if (model == NULL) {
    fprintf(stderr, "model load failed: %s\n", error);
    return 1;
  }
  int has_english = 0;
  for (uint32_t index = 0; index < tinyasr_lang_count(model); index++) {
    const char *language = tinyasr_lang(model, index);
    if (language != NULL && strcmp(language, "en") == 0) has_english = 1;
  }
  if (!has_english) {
    fprintf(stderr, "model does not advertise English\n");
    tinyasr_free(model);
    return 1;
  }

  size_t wav_length = 0;
  uint8_t *wav = read_file(argv[3], &wav_length);
  if (wav == NULL || wav_length < 12 || memcmp(wav, "RIFF", 4) != 0 ||
      memcmp(wav + 8, "WAVE", 4) != 0) {
    fprintf(stderr, "invalid WAV fixture\n");
    free(wav);
    tinyasr_free(model);
    return 1;
  }
  uint16_t encoding = 0;
  uint16_t channels = 0;
  uint16_t bits = 0;
  uint32_t sample_rate = 0;
  const uint8_t *pcm_bytes = NULL;
  size_t pcm_length = 0;
  for (size_t offset = 12; offset + 8 <= wav_length;) {
    const uint32_t chunk_length = read_u32_le(wav + offset + 4);
    const size_t start = offset + 8;
    const size_t end = start + chunk_length;
    if (end > wav_length) break;
    if (memcmp(wav + offset, "fmt ", 4) == 0 && chunk_length >= 16) {
      encoding = read_u16_le(wav + start);
      channels = read_u16_le(wav + start + 2);
      sample_rate = read_u32_le(wav + start + 4);
      bits = read_u16_le(wav + start + 14);
    } else if (memcmp(wav + offset, "data", 4) == 0) {
      pcm_bytes = wav + start;
      pcm_length = chunk_length;
    }
    offset = end + (chunk_length & 1u);
  }
  if (encoding != 1 || channels != 1 || sample_rate != 16000 || bits != 16 ||
      pcm_bytes == NULL || pcm_length == 0 || pcm_length % 2 != 0) {
    fprintf(stderr, "fixture must be mono 16 kHz PCM16 WAV\n");
    free(wav);
    tinyasr_free(model);
    return 1;
  }

  tinyasr_file *recognition = tinyasr_file_new(model, "en", 1, error,
                                                sizeof(error));
  if (recognition == NULL) {
    fprintf(stderr, "recognition start failed: %s\n", error);
    free(wav);
    tinyasr_free(model);
    return 1;
  }
  const size_t total_samples = pcm_length / 2;
  const size_t chunk_samples = 4000;
  float *samples = malloc(chunk_samples * sizeof(float));
  if (samples == NULL) {
    tinyasr_file_free(recognition);
    free(wav);
    tinyasr_free(model);
    return 1;
  }
  for (size_t start = 0; start < total_samples; start += chunk_samples) {
    const size_t count = total_samples - start < chunk_samples
                             ? total_samples - start
                             : chunk_samples;
    for (size_t index = 0; index < count; index++) {
      const uint16_t raw = read_u16_le(pcm_bytes + (start + index) * 2);
      const int32_t signed_sample =
          raw < 0x8000u ? (int32_t)raw : (int32_t)raw - 0x10000;
      samples[index] = (float)signed_sample / 32768.0f;
    }
    tinyasr_file_push(recognition, samples, count);
  }
  tinyasr_file_finish(recognition);

  int recognized_text = 0;
  const char *event = NULL;
  while ((event = tinyasr_file_next(recognition)) != NULL) {
    if (has_nonempty_text(event)) recognized_text = 1;
  }
  free(samples);
  tinyasr_file_free(recognition);
  tinyasr_free(model);
  free(wav);
  if (!recognized_text) {
    fprintf(stderr, "recognition returned no non-empty text event\n");
    return 1;
  }
  puts("macOS x86_64 TinyASR runtime smoke passed with non-empty speech output");
  return 0;
}
