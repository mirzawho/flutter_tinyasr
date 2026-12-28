import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';

void main() {
  test(
    'cancellation completes once and can be observed before or after',
    () async {
      final token = CancellationToken();
      var notifications = 0;
      final observed = token.whenCancelled.then((_) => notifications++);

      token.cancel();
      token.cancel();
      await observed;

      expect(token.isCancelled, isTrue);
      expect(notifications, 1);
      await token.whenCancelled;
    },
  );
}
