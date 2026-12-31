# Performance audit evidence index

This index identifies the persistent raw evidence used by performance-audit.md. It contains no audio, transcripts, private identifiers, or user paths. Set WORKSPACE_ROOT to the existing persistent workspace root to resolve the relative evidence names.

| Evidence | SHA-256 / identity | Use and limitation |
| --- | --- | --- |
| reports/performance-audit/linux-file.json | 0e1f38b5943056cd299c9e68bc416fd301432a1c2730f319508adef6d646a338 | File-backed Linux benchmark, pinned fixture and runtime recorded in JSON. |
| reports/performance-audit/linux-bytes.json | 91ab922fa18b053863a32255d80b762b98e712ad829805ec2b7cfc55029dcc7d | Memory-backed Linux benchmark; separate process measurement, not a per-model allocation. |
| reports/performance-audit/low_cpu_live.json | 480ce728159166c8a45b42a45788cdadcc03357c8dcc05b21fad8a216a16bf84 | Five paired lowCpu observations; same final hash is not an accuracy metric. |
| reports/performance-audit/diagnostic-long-100-20ms-trace.jsonl | 3a26bdc8c9f3f795084ed51a4417063668f861a7a17f10ab7be75fc545650ed5 | Timestamped 640-byte/nominal 20 ms overflow trace; completed push maximum and final in-flight interval are distinct. |
| reports/performance-audit/chunk-320b-20ms.json | 40c3458bbdbf8fcd54b188330ee48fbe84bcbf00e0dcaf5a0e3c5210fcd269ef | One run with 320-byte chunks; historical cadence metadata was nominal and is not treated as observed. |
| reports/performance-audit/chunk-1280b-40ms.json | 9f61b8bbfb58067fd206dfcd4df90266ad42251eec3af9a7c8c64a2ffdf70087 | One run with 1280-byte chunks; historical cadence metadata was nominal and is not treated as observed. |
| reports/performance-audit/issue70-bounded-benchmark-success.json | 690da15d557175bb3c6395030cae1ba0df4e86a4e73113be72649376dd7f7ef2 | One bounded diagnostics-off/on pair on the Issue #70 branch; validation only, n=1 is not an overhead conclusion. |
| SDK baseline | 2502f4f6f1ac1821d3fffb926a139c0a9aaf904026d83ec2a472683f0db987a9 | Audited main revision. |
| TinyASR baseline | 39021c5372df3d311c9968583c60331e03ab097b, API 10 | Pinned upstream source revision. |

Raw traces and logs remain on the persistent workspace and are not included in this public source change. Historical source instrumentation remains in an isolated disposable directory and is not part of the production checkout.
