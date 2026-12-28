import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_tinyasr_example/main.dart';

void main() {
  testWidgets('shows runtime status without starting inference', (
    tester,
  ) async {
    await tester.pumpWidget(const TinyAsrExampleApp());
    await tester.pumpAndSettle();

    expect(find.text('Runtime available: false'), findsOneWidget);
    expect(
      find.text('This scaffold does not run inference or download models.'),
      findsOneWidget,
    );
  });
}
