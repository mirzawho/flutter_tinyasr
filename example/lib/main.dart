import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

void main() {
  runApp(const TinyAsrExampleApp());
}

class TinyAsrExampleApp extends StatefulWidget {
  const TinyAsrExampleApp({super.key});

  @override
  State<TinyAsrExampleApp> createState() => _TinyAsrExampleAppState();
}

class _TinyAsrExampleAppState extends State<TinyAsrExampleApp> {
  late final FlutterASR _asr;
  late final Future<RuntimeInfo> _runtimeInfo;

  @override
  void initState() {
    super.initState();
    _asr = FlutterASR();
    _runtimeInfo = _asr.runtime.info();
  }

  @override
  void dispose() {
    unawaited(_asr.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Flutter TinyASR status',
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: Scaffold(
      appBar: AppBar(title: const Text('Flutter TinyASR status')),
      body: Center(
        child: FutureBuilder<RuntimeInfo>(
          future: _runtimeInfo,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Text('Could not inspect runtime: ${snapshot.error}');
            }
            if (!snapshot.hasData) {
              return const CircularProgressIndicator();
            }

            final info = snapshot.requireData;
            return ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Platform: ${info.platform.name}'),
                    Text('Backend: ${info.backend.name}'),
                    Text('Runtime available: ${info.runtimeAvailable}'),
                    if (info.reason case final reason?)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(reason),
                      ),
                    const SizedBox(height: 16),
                    const Text(
                      'This scaffold does not run inference or download models.',
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
