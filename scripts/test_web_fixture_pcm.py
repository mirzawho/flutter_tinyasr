#!/usr/bin/env python3
"""Regression tests for standard-library decoding of pinned Web smoke WAVs."""

from __future__ import annotations

import pathlib
import struct
import tempfile
import unittest

from test_clean_web_consumer import wav_to_pcm_f32le


def _chunk(name: bytes, content: bytes) -> bytes:
    padding = b"\0" if len(content) & 1 else b""
    return name + struct.pack("<I", len(content)) + content + padding


def _wav(
    *,
    audio_format: int,
    channels: int,
    sample_rate: int,
    bits: int,
    audio: bytes,
    extra_chunk: bytes = b"",
) -> bytes:
    block_align = channels * bits // 8
    fmt = struct.pack(
        "<HHIIHH",
        audio_format,
        channels,
        sample_rate,
        sample_rate * block_align,
        block_align,
        bits,
    )
    body = b"WAVE" + _chunk(b"fmt ", fmt) + extra_chunk + _chunk(b"data", audio)
    return b"RIFF" + struct.pack("<I", len(body)) + body


class WebFixturePcmTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="tinyasr-wav-fixture-test-")
        self.wav_path = pathlib.Path(self.temporary.name) / "fixture.wav"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def convert(self, contents: bytes) -> bytes:
        self.wav_path.write_bytes(contents)
        return wav_to_pcm_f32le(self.wav_path)

    def test_converts_pcm16_to_normalized_float32(self) -> None:
        samples = (-32768, -1, 0, 32767)
        source = _wav(
            audio_format=1,
            channels=1,
            sample_rate=16000,
            bits=16,
            audio=struct.pack("<4h", *samples),
        )
        expected = struct.pack("<4f", -1.0, -1.0 / 32768.0, 0.0, 32767 / 32768.0)
        self.assertEqual(self.convert(source), expected)

    def test_preserves_finite_ieee_float32_pcm_bytes(self) -> None:
        audio = struct.pack("<3f", -1.0, 0.25, 1.0)
        source = _wav(
            audio_format=3,
            channels=1,
            sample_rate=16000,
            bits=32,
            audio=audio,
            extra_chunk=_chunk(b"JUNK", b"pad"),
        )
        self.assertEqual(self.convert(source), audio)

    def test_rejects_non_riff_input(self) -> None:
        with self.assertRaisesRegex(ValueError, "RIFF/WAVE"):
            self.convert(b"not a wave file")

    def test_rejects_stereo_or_wrong_rate(self) -> None:
        stereo = _wav(
            audio_format=1,
            channels=2,
            sample_rate=16000,
            bits=16,
            audio=struct.pack("<2h", 1, 2),
        )
        with self.assertRaisesRegex(ValueError, "mono 16 kHz"):
            self.convert(stereo)
        wrong_rate = _wav(
            audio_format=1,
            channels=1,
            sample_rate=8000,
            bits=16,
            audio=struct.pack("<h", 1),
        )
        with self.assertRaisesRegex(ValueError, "mono 16 kHz"):
            self.convert(wrong_rate)

    def test_rejects_unsupported_encoding_and_nonfinite_float(self) -> None:
        unsupported = _wav(
            audio_format=1,
            channels=1,
            sample_rate=16000,
            bits=24,
            audio=b"\0\0\0",
        )
        with self.assertRaisesRegex(ValueError, "PCM16 or IEEE float32"):
            self.convert(unsupported)
        nonfinite = _wav(
            audio_format=3,
            channels=1,
            sample_rate=16000,
            bits=32,
            audio=struct.pack("<f", float("inf")),
        )
        with self.assertRaisesRegex(ValueError, "non-finite"):
            self.convert(nonfinite)

    def test_rejects_truncated_or_misaligned_audio(self) -> None:
        source = _wav(
            audio_format=1,
            channels=1,
            sample_rate=16000,
            bits=16,
            audio=b"\0\0",
        )
        with self.assertRaisesRegex(ValueError, "RIFF size"):
            self.convert(source[:-1])
        misaligned = _wav(
            audio_format=1,
            channels=1,
            sample_rate=16000,
            bits=16,
            audio=b"\0",
        )
        with self.assertRaisesRegex(ValueError, "partial sample"):
            self.convert(misaligned)


if __name__ == "__main__":
    unittest.main()
