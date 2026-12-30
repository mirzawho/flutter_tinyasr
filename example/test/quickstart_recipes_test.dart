import 'package:cross_file/cross_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr_example/quickstart_recipes.dart';

void main() {
  test('documented quickstart recipes have typed public API signatures', () {
    final Future<Transcript> Function(String) nativeRecipe =
        transcribeSelectedWav;
    final Future<Transcript> Function(FlutterASR, AsrModel, XFile)
    browserRecipe = transcribeSelectedBrowserWav;

    expect(nativeRecipe, same(transcribeSelectedWav));
    expect(browserRecipe, same(transcribeSelectedBrowserWav));
  });
}
