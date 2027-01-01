import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr_example/custom_model_import_dialog.dart';

void main() {
  test('accepts HTTPS sources without embedded credentials', () {
    expect(
      parseCustomModelHttpsUri(' https://models.example/model.bin?rev=1 '),
      Uri.parse('https://models.example/model.bin?rev=1'),
    );
    expect(parseCustomModelHttpsUri('http://models.example/model.bin'), isNull);
    expect(parseCustomModelHttpsUri('https:///model.bin'), isNull);
    expect(
      parseCustomModelHttpsUri('https://models.example/model.bin#fragment'),
      isNull,
    );
    expect(
      parseCustomModelHttpsUri('https://user:password@models.example/model'),
      isNull,
    );
  });

  testWidgets('returns explicit HTTPS and checksum identities', (tester) async {
    CustomModelImportRequest? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showCustomModelImportDialog(context);
              },
              child: const Text('Open import'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open import'));
    await tester.pumpAndSettle();

    final values = [
      'custom-en-v1',
      'revision-1',
      'https://models.example/recognizer.bin',
      'a' * 64,
      'https://models.example/vad.onnx',
      'b' * 64,
    ];
    for (var index = 0; index < values.length; index++) {
      final field = find.byType(TextFormField).at(index);
      await tester.ensureVisible(field);
      await tester.enterText(field, values[index]);
    }
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();

    expect(result?.id, 'custom-en-v1');
    expect(result?.revision, 'revision-1');
    expect(result?.modelUri, Uri.parse(values[2]));
    expect(result?.modelSha256, values[3]);
    expect(result?.vadUri, Uri.parse(values[4]));
    expect(result?.vadSha256, values[5]);
  });

  test('validates stable IDs and exact SHA-256 text', () {
    expect(isCustomModelId('tinyasr-fa-v1'), isTrue);
    expect(isCustomModelId('a' * 128), isTrue);
    expect(isCustomModelId('a' * 129), isFalse);
    expect(isCustomModelId('../model'), isFalse);
    expect(isCustomModelId(''), isFalse);
    expect(isCustomModelSha256('a' * 64), isTrue);
    expect(isCustomModelSha256('A' * 64), isTrue);
    expect(isCustomModelSha256('a' * 63), isFalse);
    expect(isCustomModelSha256('g' * 64), isFalse);
  });
}
