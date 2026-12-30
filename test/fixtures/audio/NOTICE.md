# Compressed speech fixtures

These short test fixtures are encoded derivatives of a Google FLEURS English
speech sample. FLEURS is licensed CC BY 4.0. Attribution: Conneau et al.,
“FLEURS: Few-shot Learning Evaluation of Universal Representations of Speech”
(2022), Google FLEURS. The dataset card and license are at
https://huggingface.co/datasets/google/fleurs.

The source WAV is the pinned fixture
`fleurs_en_test_3529855487992513201.wav` from
`podscripter-project/test-fixtures@6e1c1eced6e68bb35b1f1d89c56478229201a2f7`;
its SHA-256 is recorded in `manifest.json`. The fixture provisioner in
`scripts/provision_native_smoke_fixture.py` uses the same source hash.

The checked-in derivatives were created with FFmpeg 9.1 from that WAV, with
metadata removed, mono output and a 16 kHz sample rate. The commands and exact
output checksums are listed in `manifest.json`. They are test inputs, not
model weights or production audio.

Two additional FLAC files are synthetic rejection fixtures, generated from a
250 ms 440 Hz sine wave with FFmpeg's `lavfi` source. `reject_three_channel.flac`
uses a three channel pan layout at 16 kHz; `reject_4khz.flac` is mono at 4 kHz.
They exercise the documented channel-count and sample-rate boundaries. Their
exact options, sizes and SHA-256 values are in `manifest.json`.
