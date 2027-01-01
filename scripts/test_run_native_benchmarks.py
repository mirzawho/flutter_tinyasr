import importlib.util
import json
import pathlib
import tempfile
import types
import unittest

SCRIPT = pathlib.Path(__file__).with_name('run_native_benchmarks.py')

class FailureReportTest(unittest.TestCase):
    def test_failure_report_keeps_configuration_provenance_and_cgroup_only(self):
        spec = importlib.util.spec_from_file_location('benchmark_runner', SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            output = pathlib.Path(directory) / 'failed.json'
            args = types.SimpleNamespace(samples=5, lifecycle_cycles=3,
                model_source='file', long_recording_repeats=10, live_chunk_bytes=1280, live_interval_ms=40)
            manifest = {
                'runtime': {'repository': 'dkaraush/tinyasr', 'revision': 'abc', 'apiVersion': 10},
                'audio': {'sha256': 'audiohash'},
                'model': {'artifacts': {'recognizer.tzf': {'installedSha256': 'modelhash'}}},
            }
            module.write_failed_report(output, commit='sdksha', manifest=manifest,
                args=args, exit_code=1)
            report = json.loads(output.read_text())
        self.assertEqual(report['status'], 'failed')
        self.assertEqual(report['failure']['processExitCode'], 1)
        self.assertIsNone(report['failure']['stderrOrException'])
        self.assertEqual(report['provenance']['sdkCommit'], 'sdksha')
        self.assertEqual(report['provenance']['audioFixtureSha256'], 'audiohash')
        self.assertEqual(report['configuration']['livePcmChunkBytes'], 1280)
        self.assertEqual(report['configuration']['livePcmCadenceRequestedMicros'], 40000)
        self.assertIn('cgroup', report['environment'])
        self.assertNotIn('privatePath', json.dumps(report))

if __name__ == '__main__':
    unittest.main()
