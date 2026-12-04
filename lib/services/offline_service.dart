import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../managers/environment_manager.dart';

typedef ApiDispatcher = Future<Map<String, dynamic>> Function(
    String method, String endpoint, Map<String, dynamic>? body);

/// Local-first data layer.
///
/// - Caches GET responses locally (SharedPreferences as JSON string).
/// - Saves every write to a local queue first and sends it to the server in
///   the background, strictly in the order the writes were made. The queue
///   stops at the first item that cannot be delivered (no network, server
///   down) and retries it later, so a newer change can never be overtaken by
///   an older one.
/// - Screens show pending queue items on top of server data, so a change is
///   visible immediately, before the server confirms it.
class OfflineService {
  OfflineService._internal();
  static final OfflineService _instance = OfflineService._internal();
  factory OfflineService() => _instance;

  final EnvironmentManager _envManager = EnvironmentManager();
  Timer? _retryTimer;
  bool _syncInProgress = false;
  bool _rerunRequested = false;
  String? _inFlightId;
  int _idSequence = 0;
  ApiDispatcher? _dispatcher;

  static const String _queueKey = 'pending_api_actions_v1';
  static const String _failedQueueKey = 'failed_api_actions_v1';
  static const String _metricsKey = 'pending_api_metrics_v1';

  /// Server errors (5xx) are retried this many times before the item is moved
  /// to the failed list. Network errors are retried without limit, because
  /// being offline for a long time is a normal situation.
  static const int _maxServerErrorAttempts = 8;

  // ---------------------------------------------------------------------------
  // Events
  // ---------------------------------------------------------------------------

  final _syncStatusController = StreamController<bool>.broadcast();
  final _syncedController = StreamController<Map<String, dynamic>>.broadcast();
  final _rejectedController =
      StreamController<Map<String, dynamic>>.broadcast();
  final _queueChangedController = StreamController<void>.broadcast();

  /// True while the queue is being sent to the server.
  Stream<bool> get isSyncing => _syncStatusController.stream;

  /// A queue item the server accepted. Includes `response` with the payload.
  Stream<Map<String, dynamic>> get onSynced => _syncedController.stream;

  /// A queue item the server refused. Includes `failed_reason`.
  Stream<Map<String, dynamic>> get onRejected => _rejectedController.stream;

  /// Any change to the pending queue (added, sent, refused, removed).
  Stream<void> get onQueueChanged => _queueChangedController.stream;

  // ---------------------------------------------------------------------------
  // Queue lock: every read-modify-write of the stored queue runs one at a time,
  // so a write made while the queue is being sent is never lost or duplicated.
  // ---------------------------------------------------------------------------

  Future<void> _queueLock = Future.value();

  Future<T> _withQueueLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queueLock = _queueLock.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  // ---------------------------------------------------------------------------
  // GET cache
  // ---------------------------------------------------------------------------

  String _cacheMetaKey(String cacheKey) => '${cacheKey}_meta_v1';

  Future<String?> _getCacheUpdatedAt(
    SharedPreferences prefs,
    String cacheKey,
  ) async {
    final raw = prefs.getString(_cacheMetaKey(cacheKey));
    if (raw == null) return null;
    try {
      final meta = jsonDecode(raw) as Map<String, dynamic>;
      return meta['updated_at'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCache(
    SharedPreferences prefs,
    String cacheKey,
    Map<String, dynamic> data,
  ) async {
    final updatedAt = DateTime.now().toIso8601String();
    await prefs.setString(cacheKey, jsonEncode(data));
    await prefs.setString(
      _cacheMetaKey(cacheKey),
      jsonEncode({'updated_at': updatedAt}),
    );
  }

  /// Start periodic retry for queued actions (no-op if already started).
  void ensureBackgroundSync(ApiDispatcher dispatcher) {
    _dispatcher ??= dispatcher;
    _retryTimer ??= Timer.periodic(
        const Duration(seconds: 25), (_) => processQueue(dispatcher));
    // Kick off an immediate attempt
    processQueue(dispatcher);
  }

  /// Get directly from cache (no network). Returns null if not found.
  Future<Map<String, dynamic>?> getFromCacheOnly(String cacheKey) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final cachedString = prefs.getString(cacheKey);
    if (cachedString != null) {
      try {
        final data = jsonDecode(cachedString) as Map<String, dynamic>;
        final updatedAt = await _getCacheUpdatedAt(prefs, cacheKey);
        return {
          ...data,
          '_cached': true,
          '_cache_updated_at': updatedAt,
        };
      } catch (_) {}
    }
    return null;
  }

  /// GET with cache fallback. Returns the server payload; adds `_cached: true` when falling back.
  Future<Map<String, dynamic>> getWithCache({
    required String endpoint,
    required String cacheKey,
    required ApiDispatcher dispatcher,
  }) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    Map<String, dynamic>? cached;
    String? cachedUpdatedAt;
    final cachedString = prefs.getString(cacheKey);
    if (cachedString != null) {
      try {
        cached = jsonDecode(cachedString) as Map<String, dynamic>;
        cachedUpdatedAt = await _getCacheUpdatedAt(prefs, cacheKey);
      } catch (_) {}
    }

    try {
      final result = await dispatcher('GET', endpoint, null);
      final status = result['statusCode'] as int? ?? 500;
      final data = result['data'];
      if (status >= 200 && status < 300 && data is Map<String, dynamic>) {
        await _saveCache(prefs, cacheKey, data);
        final updatedAt = await _getCacheUpdatedAt(prefs, cacheKey);
        return {
          ...data,
          '_cached': false,
          '_cache_updated_at': updatedAt,
        };
      }
      // Non-200: surface payload
      if (data is Map<String, dynamic>) return data;
      return {'success': false, 'message': 'Failed to fetch ($status)'};
    } catch (e) {
      if (cached != null) {
        return {
          ...cached,
          '_cached': true,
          '_cache_error': e.toString(),
          '_cache_updated_at': cachedUpdatedAt,
        };
      }
      rethrow;
    }
  }

  /// Manually inject data into the cache (used for bulk loading).
  Future<void> manuallyCache(String cacheKey, Map<String, dynamic> data) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await _saveCache(prefs, cacheKey, data);
  }

  Future<void> removeCache(String cacheKey) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(cacheKey);
    await prefs.remove(_cacheMetaKey(cacheKey));
  }

  // ---------------------------------------------------------------------------
  // Writes
  // ---------------------------------------------------------------------------

  /// Save a write locally and send it to the server in the background.
  ///
  /// Returns at once with `success: true, queued: true, queue_id: ...`; the
  /// server result arrives later through [onSynced] or [onRejected].
  ///
  /// [mergeKey] marks writes that replace the same server value (for example
  /// all rankings of one rater). A new write with the same key replaces a
  /// pending one that has not started sending yet, instead of queueing both.
  /// With [mergeListField] and [mergeIdField], the list in that field is
  /// merged entry by entry, newest entry winning.
  ///
  /// [meta] is stored with the item but never sent; screens use it to show the
  /// pending change (for example which player a delete belongs to).
  Future<Map<String, dynamic>> enqueueWrite({
    required String method,
    required String endpoint,
    Map<String, dynamic>? body,
    String? mergeKey,
    String? mergeListField,
    String? mergeIdField,
    Map<String, dynamic>? meta,
    required ApiDispatcher dispatcher,
  }) async {
    _dispatcher ??= dispatcher;
    // Copy now, so later edits to the caller's objects cannot change what is sent.
    final bodyCopy = body == null
        ? null
        : jsonDecode(jsonEncode(body)) as Map<String, dynamic>;
    final metaCopy = meta == null
        ? null
        : jsonDecode(jsonEncode(meta)) as Map<String, dynamic>;

    final queueId = await _withQueueLock<String>(() async {
      final queue = await _loadQueue();
      if (mergeKey != null) {
        for (final raw in queue) {
          final item = raw as Map;
          if (item['merge_key'] == mergeKey && item['id'] != _inFlightId) {
            item['body'] = mergeBodies(
              item['body'] is Map
                  ? Map<String, dynamic>.from(item['body'] as Map)
                  : null,
              bodyCopy,
              listField: mergeListField,
              idField: mergeIdField,
            );
            if (metaCopy != null) item['meta'] = metaCopy;
            item['updated_at'] = DateTime.now().toIso8601String();
            await _saveQueue(queue);
            return item['id'] as String;
          }
        }
      }

      final id = _newId();
      queue.add({
        'id': id,
        'method': method,
        'endpoint': endpoint,
        'body': bodyCopy,
        if (metaCopy != null) 'meta': metaCopy,
        if (mergeKey != null) 'merge_key': mergeKey,
        'created_at': DateTime.now().toIso8601String(),
        'attempts': 0,
      });
      await _saveQueue(queue);
      return id;
    });

    _queueChangedController.add(null);
    unawaited(processQueue(dispatcher));
    return {
      'success': true,
      'queued': true,
      'queue_id': queueId,
      'message': 'Saved locally, syncing in background',
    };
  }

  /// Send write action, queue on connectivity issues. Returns payload; when queued adds `queued: true`.
  ///
  /// When earlier writes are still waiting in the queue, this write is queued
  /// behind them instead of being sent directly, so the server receives
  /// changes in the order they were made.
  Future<Map<String, dynamic>> sendOrQueue({
    required String method,
    required String endpoint,
    Map<String, dynamic>? body,
    required ApiDispatcher dispatcher,
  }) async {
    final pending = await _loadQueue();
    if (pending.isNotEmpty || _syncInProgress) {
      return enqueueWrite(
        method: method,
        endpoint: endpoint,
        body: body,
        dispatcher: dispatcher,
      );
    }

    try {
      final result = await dispatcher(method, endpoint, body);
      final status = result['statusCode'] as int? ?? 500;
      final data = result['data'];
      if (status >= 200 && status < 300) {
        if (data is Map<String, dynamic>) return data;
        return {'success': true};
      }
      // Server-side error: return as-is (do not queue)
      if (data is Map<String, dynamic>) return data;
      return {'success': false, 'message': 'Request failed ($status)'};
    } catch (e) {
      if (_isRetryableException(e)) {
        return enqueueWrite(
          method: method,
          endpoint: endpoint,
          body: body,
          dispatcher: dispatcher,
        );
      }
      return {
        'success': false,
        'queued': false,
        'message': _humanError(e),
      };
    }
  }

  /// Merge two request bodies for the same [mergeKey]. Public for tests.
  static Map<String, dynamic>? mergeBodies(
    Map<String, dynamic>? older,
    Map<String, dynamic>? newer, {
    String? listField,
    String? idField,
  }) {
    if (newer == null) return older;
    if (older == null || listField == null || idField == null) return newer;
    final olderList = older[listField];
    final newerList = newer[listField];
    if (olderList is! List || newerList is! List) return newer;

    final merged = <String, Map<String, dynamic>>{};
    final order = <String>[];
    void addAll(List<dynamic> list) {
      for (final entry in list) {
        if (entry is! Map) continue;
        final key = entry[idField]?.toString();
        if (key == null) continue;
        if (!merged.containsKey(key)) order.add(key);
        merged[key] = Map<String, dynamic>.from(entry);
      }
    }

    addAll(olderList);
    addAll(newerList);
    return {
      ...newer,
      listField: [for (final key in order) merged[key]],
    };
  }

  String _newId() {
    _idSequence += 1;
    return '${DateTime.now().microsecondsSinceEpoch}_$_idSequence';
  }

  // ---------------------------------------------------------------------------
  // Queue storage
  // ---------------------------------------------------------------------------

  Future<List<dynamic>> _loadQueue() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    return raw != null ? jsonDecode(raw) as List<dynamic> : <dynamic>[];
  }

  Future<void> _saveQueue(List<dynamic> queue) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_queueKey, jsonEncode(queue));
    final existing = await getQueueStats();
    existing['pending'] = queue.length;
    await prefs.setString(_metricsKey, jsonEncode(existing));
  }

  Future<void> _recordSynced(int synced) async {
    if (synced <= 0) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final metrics = await getQueueStats();
    metrics['last_synced_count'] = synced;
    metrics['last_synced_at'] = DateTime.now().toIso8601String();
    await prefs.setString(_metricsKey, jsonEncode(metrics));
  }

  Future<List<dynamic>> _loadFailedQueue() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_failedQueueKey);
    return raw != null ? jsonDecode(raw) as List<dynamic> : <dynamic>[];
  }

  Future<void> _saveFailedQueue(List<dynamic> queue) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_failedQueueKey, jsonEncode(queue));
    final metrics = await getQueueStats();
    await prefs.setString(_metricsKey, jsonEncode(metrics));
  }

  Future<void> _removeById(String id) async {
    await _withQueueLock<void>(() async {
      final queue = await _loadQueue();
      queue.removeWhere((item) => item['id'] == id);
      await _saveQueue(queue);
    });
  }

  Future<void> _updateAttempts(String id, int attempts, String error) async {
    await _withQueueLock<void>(() async {
      final queue = await _loadQueue();
      for (final item in queue) {
        if (item['id'] == id) {
          item['attempts'] = attempts;
          item['last_error'] = error;
          item['last_attempt_at'] = DateTime.now().toIso8601String();
        }
      }
      await _saveQueue(queue);
    });
  }

  Future<void> _reject(Map<String, dynamic> item, String reason) async {
    final failedItem = Map<String, dynamic>.from(item);
    failedItem['failed_at'] = DateTime.now().toIso8601String();
    failedItem['failed_reason'] = reason;
    await _withQueueLock<void>(() async {
      final failed = await _loadFailedQueue();
      failed.add(failedItem);
      await _saveFailedQueue(failed);
      final queue = await _loadQueue();
      queue.removeWhere((entry) => entry['id'] == item['id']);
      await _saveQueue(queue);
    });
    _rejectedController.add(failedItem);
    _queueChangedController.add(null);
  }

  // ---------------------------------------------------------------------------
  // Sending
  // ---------------------------------------------------------------------------

  /// Send queued actions to the server, oldest first.
  ///
  /// Stops at the first item that cannot be delivered right now and leaves it
  /// at the head of the queue, so the order is always kept.
  Future<void> processQueue(ApiDispatcher dispatcher) async {
    _dispatcher ??= dispatcher;
    if (_syncInProgress) {
      _rerunRequested = true;
      return;
    }
    // Claim the sender role before any await, so two callers never send the
    // same item twice.
    _syncInProgress = true;
    bool announced = false;
    int synced = 0;
    try {
      while (true) {
        final queue = await _loadQueue();
        if (queue.isEmpty) break;
        if (!announced) {
          announced = true;
          _syncStatusController.add(true);
        }
        final item = Map<String, dynamic>.from(queue.first as Map);
        final id = item['id']?.toString() ?? '';
        final method = item['method'] as String? ?? 'POST';
        final endpoint = item['endpoint'] as String? ?? '';
        final bodyRaw = item['body'];
        final body = bodyRaw is Map<String, dynamic>
            ? bodyRaw
            : bodyRaw is Map
                ? Map<String, dynamic>.from(bodyRaw)
                : null;
        final attempts = (item['attempts'] as num?)?.toInt() ?? 0;

        int status = 0;
        dynamic data;
        Object? error;
        _inFlightId = id;
        try {
          final result = await dispatcher(method, endpoint, body);
          status = result['statusCode'] as int? ?? 500;
          data = result['data'];
        } catch (e) {
          error = e;
        } finally {
          _inFlightId = null;
        }

        if (error != null) {
          if (_isRetryableException(error)) {
            // Offline or timed out: keep the item first in line and try later.
            await _updateAttempts(id, attempts + 1, _humanError(error));
            break;
          }
          await _reject(item, _humanError(error));
          continue;
        }

        if (isTerminalSuccess(
          method: method,
          endpoint: endpoint,
          statusCode: status,
          data: data,
          previousAttempts: attempts,
        )) {
          await _removeById(id);
          synced += 1;
          _syncedController.add({...item, 'response': data});
          _queueChangedController.add(null);
          continue;
        }

        if (status == 401) {
          // Session expired and could not be refreshed. Keep the change and
          // send it after the user logs in again.
          await _updateAttempts(id, attempts + 1, 'HTTP 401');
          break;
        }

        if (!isPermanentFailure(endpoint: endpoint, data: data) &&
            _isRetryableStatus(status) &&
            attempts + 1 < _maxServerErrorAttempts) {
          await _updateAttempts(id, attempts + 1, 'HTTP $status');
          break;
        }

        await _reject(item, _messageFrom(data) ?? 'HTTP $status');
      }
    } finally {
      _inFlightId = null;
      await _recordSynced(synced);
      _syncInProgress = false;
      if (announced) _syncStatusController.add(false);
      if (_rerunRequested) {
        _rerunRequested = false;
        unawaited(processQueue(dispatcher));
      }
    }
  }

  /// Helper dispatcher used by offline service when invoked directly.
  Future<Map<String, dynamic>> directDispatch(String method, String endpoint,
      {Map<String, dynamic>? body}) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('token');
    final uri = Uri.parse('${_envManager.apiUrl}/$endpoint');
    final headers = {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };

    http.Response response;
    switch (method.toUpperCase()) {
      case 'PUT':
        response =
            await http.put(uri, headers: headers, body: jsonEncode(body ?? {}));
        break;
      case 'DELETE':
        response = await http.delete(uri, headers: headers);
        break;
      case 'POST':
        response = await http.post(uri,
            headers: headers, body: jsonEncode(body ?? {}));
        break;
      default:
        response = await http.get(uri, headers: headers);
    }

    final decoded = response.body.isNotEmpty ? jsonDecode(response.body) : {};
    return {
      'statusCode': response.statusCode,
      'data': decoded,
    };
  }

  // ---------------------------------------------------------------------------
  // Queue inspection and management
  // ---------------------------------------------------------------------------

  /// Expose queue metrics: pending count and last sync info.
  Future<Map<String, dynamic>> getQueueStats() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_metricsKey);
    Map<String, dynamic> metrics = {
      'pending': 0,
      'failed': 0,
      'last_synced_count': 0,
      'last_synced_at': null,
    };
    if (raw != null) {
      try {
        metrics = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {}
    }
    final queue = await _loadQueue();
    final failedQueue = await _loadFailedQueue();
    metrics['pending'] = queue.length;
    metrics['failed'] = failedQueue.length;
    return metrics;
  }

  /// Get all pending queue items for display
  Future<List<Map<String, dynamic>>> getQueueItems() async {
    final queue = await _loadQueue();
    return queue.map((item) => Map<String, dynamic>.from(item as Map)).toList();
  }

  Future<List<Map<String, dynamic>>> getFailedQueueItems() async {
    final queue = await _loadFailedQueue();
    return queue.map((item) => Map<String, dynamic>.from(item as Map)).toList();
  }

  /// True while this queue item is being sent and can no longer be cancelled.
  bool isInFlight(String id) => _inFlightId == id;

  /// Remove a pending item. Returns false when it is being sent right now.
  Future<bool> removeFromQueue(String id) async {
    final removed = await _withQueueLock<bool>(() async {
      if (_inFlightId == id) return false;
      final queue = await _loadQueue();
      final before = queue.length;
      queue.removeWhere((item) => item['id'] == id);
      await _saveQueue(queue);
      return queue.length != before;
    });
    if (removed) _queueChangedController.add(null);
    return removed;
  }

  /// Clear all pending queue items
  Future<void> clearQueue() async {
    await _withQueueLock<void>(() async {
      await _saveQueue([]);
    });
    _queueChangedController.add(null);
  }

  Future<void> clearFailedQueue() async {
    await _saveFailedQueue([]);
  }

  /// Clear user-scoped local state (cache + queues + debug traces).
  /// Keeps unrelated app preferences (language/theme) intact.
  Future<void> clearUserScopedState() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    final keysToRemove = <String>{};

    for (final key in keys) {
      if (key.startsWith('cache_') ||
          key.endsWith('_meta_v1') ||
          key.startsWith('last_payment_debug_') ||
          key.startsWith('playersRankings_') ||
          key == 'overallPlayersRankings' ||
          key == 'playersRankings' ||
          key == 'enlistedPlayers' ||
          key.startsWith('enlistedPlayers_') ||
          key == _queueKey ||
          key == _failedQueueKey ||
          key == _metricsKey) {
        keysToRemove.add(key);
      }
    }

    for (final key in keysToRemove) {
      await prefs.remove(key);
    }
    _queueChangedController.add(null);
  }

  // ---------------------------------------------------------------------------
  // Result classification (public static for tests)
  // ---------------------------------------------------------------------------

  bool _isRetryableStatus(int statusCode) {
    return statusCode == 408 ||
        statusCode == 425 ||
        statusCode == 429 ||
        statusCode >= 500;
  }

  bool _isRetryableException(Object error) {
    if (error is TimeoutException) return true;
    if (error is http.ClientException) return true;
    final message = error.toString().toLowerCase();
    return message.contains('socketexception') ||
        message.contains('connection') ||
        message.contains('network') ||
        message.contains('timed out') ||
        message.contains('failed to fetch');
  }

  static bool _isUsernameTaken(dynamic data) {
    final message = _messageFrom(data)?.toLowerCase() ?? '';
    return message.contains('already exists');
  }

  /// The server accepted the item, or already has it from an earlier attempt.
  static bool isTerminalSuccess({
    required String method,
    required String endpoint,
    required int statusCode,
    required dynamic data,
    int previousAttempts = 0,
  }) {
    if (statusCode >= 200 && statusCode < 300) return true;

    // Replayed deletes or idempotent conflicts should not stay queued forever.
    final upperMethod = method.toUpperCase();
    if (upperMethod == 'DELETE' && statusCode == 404) {
      if (endpoint.contains('delete-payment') ||
          endpoint.contains('delete-attendance')) {
        return true;
      }
      if (data is Map<String, dynamic> && data['alreadyDeleted'] == true) {
        return true;
      }
    }

    if (statusCode == 409 &&
        data is Map<String, dynamic> &&
        data['duplicate'] == true) {
      return true;
    }

    // A player added by an earlier attempt whose answer was lost (timeout).
    if (endpoint == 'add-player' &&
        previousAttempts > 0 &&
        _isUsernameTaken(data)) {
      return true;
    }

    return false;
  }

  /// Errors that will not go away by retrying, even if the status is 5xx.
  static bool isPermanentFailure({
    required String endpoint,
    required dynamic data,
  }) {
    return endpoint == 'add-player' && _isUsernameTaken(data);
  }

  static String? _messageFrom(dynamic data) {
    if (data is Map && data['message'] != null) {
      return data['message'].toString();
    }
    return null;
  }

  String _humanError(Object error) {
    final message = error.toString();
    if (message.startsWith('Exception: ')) {
      return message.substring('Exception: '.length);
    }
    return message;
  }
} // End class
