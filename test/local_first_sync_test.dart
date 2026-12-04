import 'dart:async';
import 'dart:convert';

import 'package:bb22/services/offline_service.dart';
import 'package:bb22/services/pending_changes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for the server. Records every request in the order received.
class FakeServer {
  bool online = true;
  final List<String> received = [];
  final List<Map<String, dynamic>?> bodies = [];

  /// Optional per-endpoint response: returns {statusCode, data}.
  Map<String, dynamic> Function(
      String method, String endpoint, Map<String, dynamic>? body)? respond;

  Future<Map<String, dynamic>> dispatch(
      String method, String endpoint, Map<String, dynamic>? body) async {
    if (!online) throw http.ClientException('Failed host lookup');
    received.add('$method $endpoint');
    bodies.add(body);
    final custom = respond?.call(method, endpoint, body);
    return custom ??
        {
          'statusCode': 200,
          'data': {'success': true}
        };
  }
}

/// Let queued background work (unawaited futures) run.
Future<void> settle() async {
  for (var i = 0; i < 50; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final offline = OfflineService();
  late FakeServer server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = FakeServer();
    await offline.clearQueue();
    await offline.clearFailedQueue();
    await settle();
  });

  group('queue order', () {
    test('a write made offline is sent before a newer one, in order', () async {
      server.online = false;
      await offline.enqueueWrite(
          method: 'PUT',
          endpoint: 'finance/update-team-settings',
          body: {'default_game_cost': 30},
          dispatcher: server.dispatch);
      await settle();
      expect((await offline.getQueueItems()).length, 1,
          reason: 'offline: the change stays queued');

      server.online = true;
      // sendOrQueue must queue behind the pending item, not jump ahead.
      final result = await offline.sendOrQueue(
          method: 'PUT',
          endpoint: 'finance/update-team-settings',
          body: {'default_game_cost': 40},
          dispatcher: server.dispatch);
      expect(result['queued'], true);
      await settle();
      await offline.processQueue(server.dispatch);

      expect(server.received, [
        'PUT finance/update-team-settings',
        'PUT finance/update-team-settings',
      ]);
      expect(server.bodies.last?['default_game_cost'], 40,
          reason: 'the newest value reaches the server last');
      expect(await offline.getQueueItems(), isEmpty);
    });

    test('sending stops at the first undeliverable item', () async {
      server.online = false;
      for (final amount in [10, 20, 30]) {
        await offline.enqueueWrite(
            method: 'POST',
            endpoint: 'finance/add-payment',
            body: {'username': 'dan', 'amount': amount},
            dispatcher: server.dispatch);
      }
      await settle();
      expect(server.received, isEmpty);
      expect((await offline.getQueueItems()).length, 3);

      server.online = true;
      await offline.processQueue(server.dispatch);
      expect(server.bodies.map((b) => b?['amount']).toList(), [10, 20, 30]);
    });

    test('long offline periods never drop changes', () async {
      server.online = false;
      await offline.enqueueWrite(
          method: 'POST',
          endpoint: 'finance/add-payment',
          body: {'username': 'dan', 'amount': 50},
          dispatcher: server.dispatch);
      for (var i = 0; i < 20; i++) {
        await offline.processQueue(server.dispatch);
      }
      expect((await offline.getQueueItems()).length, 1);
      expect(await offline.getFailedQueueItems(), isEmpty);
    });

    test('a write made while sending is not lost', () async {
      final gate = Completer<void>();
      server.respond = (method, endpoint, body) => {
            'statusCode': 200,
            'data': {'success': true}
          };
      Future<Map<String, dynamic>> slowDispatch(
          String m, String e, Map<String, dynamic>? b) async {
        if (b?['amount'] == 1) await gate.future;
        return server.dispatch(m, e, b);
      }

      await offline.enqueueWrite(
          method: 'POST',
          endpoint: 'finance/add-payment',
          body: {'username': 'dan', 'amount': 1},
          dispatcher: slowDispatch);
      await settle(); // first item is now in flight, waiting on the gate
      await offline.enqueueWrite(
          method: 'POST',
          endpoint: 'finance/add-payment',
          body: {'username': 'dan', 'amount': 2},
          dispatcher: slowDispatch);
      gate.complete();
      await settle();
      await offline.processQueue(slowDispatch);

      expect(server.bodies.map((b) => b?['amount']).toList(), [1, 2]);
      expect(await offline.getQueueItems(), isEmpty);
    });
  });

  group('merging and server answers', () {
    test('grades by the same rater merge into one pending request', () async {
      server.online = false;
      Future<void> grade(Map<String, dynamic> entry) => offline.enqueueWrite(
          method: 'POST',
          endpoint: 'rankings',
          body: {
            'rater_username': 'moshe',
            'rankings': [entry]
          },
          mergeKey: 'rankings:moshe',
          mergeListField: 'rankings',
          mergeIdField: 'username',
          dispatcher: server.dispatch);

      await grade({'username': 'dan', 'param1': 5});
      await grade({'username': 'avi', 'param1': 6});
      await grade({'username': 'dan', 'param1': 9});
      await settle();

      final queue = await offline.getQueueItems();
      expect(queue.length, 1);
      final rankings = (queue.single['body'] as Map)['rankings'] as List;
      expect(rankings.length, 2);
      expect(rankings.firstWhere((r) => r['username'] == 'dan')['param1'], 9);

      server.online = true;
      await offline.processQueue(server.dispatch);
      expect(server.received, ['POST rankings']);
    });

    test('a taken username is refused at once, not retried', () async {
      server.respond = (method, endpoint, body) => {
            'statusCode': 500,
            'data': {
              'success': false,
              'message':
                  'Username already exists. Please choose a different one.'
            }
          };
      final rejected = <Map<String, dynamic>>[];
      final sub = offline.onRejected.listen(rejected.add);

      await offline.enqueueWrite(
          method: 'POST',
          endpoint: 'add-player',
          body: {'username': 'dan'},
          dispatcher: server.dispatch);
      await settle();
      await sub.cancel();

      expect(server.received.length, 1);
      expect(await offline.getQueueItems(), isEmpty);
      expect(rejected.single['failed_reason'], contains('already exists'));
    });

    test('a resent new player whose first answer was lost counts as saved', () {
      expect(
        OfflineService.isTerminalSuccess(
          method: 'POST',
          endpoint: 'add-player',
          statusCode: 500,
          data: {'message': 'Username already exists.'},
          previousAttempts: 1,
        ),
        isTrue,
      );
    });

    test('a pending item can be cancelled before it is sent', () async {
      server.online = false;
      final result = await offline.enqueueWrite(
          method: 'POST',
          endpoint: 'finance/add-payment',
          body: {'username': 'dan', 'amount': 70},
          dispatcher: server.dispatch);
      await settle();
      expect(
          await offline.removeFromQueue(result['queue_id'] as String), isTrue);
      expect(await offline.getQueueItems(), isEmpty);
    });
  });

  group('pending changes on screen', () {
    final wallet = <String, dynamic>{
      'success': true,
      'balance': -60,
      'totalPaid': 0,
      'totalCost': 60,
      'costPerGame': 30,
      'history': {
        'games': [
          {'attendance_id': 7, 'applied_cost': 30, 'date': '2026-12-01'},
          {'attendance_id': 8, 'applied_cost': 30, 'date': '2026-12-02'},
        ],
        'payments': [
          {'payment_id': 3, 'amount': 100, 'date': '2026-11-01'},
        ],
      },
    };

    test('a pending payment is added to the balance and history', () {
      final shown = applyPendingFinancials(wallet, 'dan', [
        {
          'id': 'q1',
          'method': 'POST',
          'endpoint': 'finance/add-payment',
          'body': {'username': 'dan', 'amount': 90, 'method': 'bit'},
          'created_at': '2026-12-04T10:00:00.000',
        },
        {
          'id': 'q2',
          'method': 'POST',
          'endpoint': 'finance/add-payment',
          'body': {'username': 'avi', 'amount': 500},
        },
      ]);
      expect(shown['balance'], 30);
      final payments = (shown['history'] as Map)['payments'] as List;
      expect(payments.length, 2);
      expect(payments.last['_pending'], true);
      expect(payments.last['_queue_id'], 'q1');
      expect(shown['gamesEquivalent'], 1);
    });

    test('pending deletes are removed from the balance', () {
      final shown = applyPendingFinancials(wallet, 'dan', [
        {
          'id': 'q1',
          'method': 'DELETE',
          'endpoint': 'finance/delete-payment/3',
          'meta': {'username': 'dan'},
        },
        {
          'id': 'q2',
          'method': 'DELETE',
          'endpoint': 'finance/delete-attendance/8',
          'meta': {'username': 'dan'},
        },
      ]);
      // -60 - 100 (payment removed) + 30 (game charge removed)
      expect(shown['balance'], -130);
      final history = shown['history'] as Map;
      expect(history['payments'], isEmpty);
      expect((history['games'] as List).length, 1);
    });

    test('the server data itself is never changed', () {
      final before = jsonEncode(wallet);
      applyPendingFinancials(wallet, 'dan', [
        {
          'method': 'POST',
          'endpoint': 'finance/add-payment',
          'body': {'username': 'dan', 'amount': 90},
        },
      ]);
      expect(jsonEncode(wallet), before);
    });

    test('a pending player appears once in the list', () {
      final shown = applyPendingPlayers([
        {'username': 'dan', 'role': 'player'},
      ], [
        {
          'id': 'q1',
          'method': 'POST',
          'endpoint': 'add-player',
          'body': {'username': 'avi', 'role': 'guest'},
        },
        {
          'id': 'q2',
          'method': 'POST',
          'endpoint': 'add-player',
          'body': {'username': 'dan'},
        },
      ]);
      expect(shown.length, 2);
      expect(shown.last['username'], 'avi');
      expect(shown.last['_pending'], true);
    });

    test('pending grades override the saved ones', () {
      final pending = pendingRankingsBy('moshe', [
        {
          'method': 'POST',
          'endpoint': 'rankings',
          'body': {
            'rater_username': 'moshe',
            'rankings': [
              {'username': 'dan', 'param1': 8, 'param2': 7}
            ],
          },
        },
      ]);
      expect(pending['dan']?['param1'], 8);

      final merged = mergeRankingsIntoList([
        {'username': 'dan', 'param1': '5.0000', 'param2': '5.0000'},
        {'username': 'avi', 'param1': '6.0000'},
      ], [
        {'username': 'dan', 'param1': 8, 'param2': 7},
      ]);
      expect(merged.first['param1'], 8);
      expect(merged.last['param1'], '6.0000');
    });
  });
}
