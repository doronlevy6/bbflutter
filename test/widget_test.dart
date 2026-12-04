// Messages about queued writes are shown in the app's language.
import 'package:flutter_test/flutter_test.dart';

import 'package:bb22/services/pending_changes.dart';

Map<String, dynamic> _item(String method, String endpoint,
        [Map<String, dynamic>? body]) =>
    {'method': method, 'endpoint': endpoint, 'body': body ?? {}};

void main() {
  group('describeQueueItem', () {
    test('English stays the default', () {
      expect(
        describeQueueItem(_item('POST', 'add-player', {'username': 'kobe'})),
        'New player kobe',
      );
    });

    test('Hebrew when the app is in Hebrew', () {
      expect(
        describeQueueItem(
          _item('POST', 'finance/add-payment',
              {'amount': 30, 'username': 'ari'}),
          hebrew: true,
        ),
        'תשלום של 30 עבור ari',
      );
      expect(
        describeQueueItem(
          _item('POST', 'rankings', {'rater_username': 'doron'}),
          hebrew: true,
        ),
        'ציונים של doron',
      );
      expect(
        describeQueueItem(_item('DELETE', 'finance/delete-payment/7'),
            hebrew: true),
        'מחיקת תשלום',
      );
    });
  });
}
