// lib/services/pending_changes.dart
//
// Pure helpers that show writes still waiting in the offline queue on top of
// data that came from the server (or from the local cache). The screens call
// these every time they render data, so a change is visible the moment it is
// made, and disappears into the server data once the server has it.

const List<String> kRankingFields = [
  'param1',
  'param2',
  'param3',
  'param4',
  'param5',
  'param6',
];

String _method(Map<String, dynamic> item) =>
    (item['method'] ?? 'POST').toString().toUpperCase();

String _endpoint(Map<String, dynamic> item) =>
    (item['endpoint'] ?? '').toString();

Map<String, dynamic> _body(Map<String, dynamic> item) {
  final body = item['body'];
  if (body is Map<String, dynamic>) return body;
  if (body is Map) return Map<String, dynamic>.from(body);
  return <String, dynamic>{};
}

Map<String, dynamic> _meta(Map<String, dynamic> item) {
  final meta = item['meta'];
  if (meta is Map<String, dynamic>) return meta;
  if (meta is Map) return Map<String, dynamic>.from(meta);
  return <String, dynamic>{};
}

num _num(dynamic value) {
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '') ?? 0;
}

int? _int(dynamic value) {
  if (value is int) return value;
  return int.tryParse(value?.toString() ?? '');
}

/// Number of queued writes that belong to one player's wallet.
int pendingFinancialChangesFor(
    String username, List<Map<String, dynamic>> queue) {
  return queue.where((item) => _isFinancialItemFor(username, item)).length;
}

bool _isFinancialItemFor(String username, Map<String, dynamic> item) {
  final endpoint = _endpoint(item);
  if (endpoint == 'finance/add-payment') {
    return _body(item)['username']?.toString() == username;
  }
  if (endpoint.startsWith('finance/delete-payment/') ||
      endpoint.startsWith('finance/delete-attendance/')) {
    return _meta(item)['username']?.toString() == username;
  }
  return false;
}

/// Player wallet (`/finance/player-financials/:username`) with queued payments
/// added and queued deletes removed.
///
/// Pending payments get `_pending: true` and `_queue_id` so the screen can mark
/// them and cancel them before they are sent.
Map<String, dynamic> applyPendingFinancials(
  Map<String, dynamic> data,
  String username,
  List<Map<String, dynamic>> queue,
) {
  final result = Map<String, dynamic>.from(data);
  final historyRaw = data['history'];
  final history = historyRaw is Map
      ? Map<String, dynamic>.from(historyRaw)
      : <String, dynamic>{};
  final games = List<dynamic>.from(history['games'] as List? ?? const []);
  final payments = List<dynamic>.from(history['payments'] as List? ?? const []);

  num balance = _num(data['balance']);
  num totalPaid = _num(data['totalPaid']);
  num totalCost = _num(data['totalCost']);
  int pendingCount = 0;

  for (final item in queue) {
    final method = _method(item);
    final endpoint = _endpoint(item);

    if (method == 'POST' && endpoint == 'finance/add-payment') {
      final body = _body(item);
      if (body['username']?.toString() != username) continue;
      final amount = _num(body['amount']);
      payments.add({
        'payment_id': null,
        'amount': amount,
        'method': body['method'] ?? 'other',
        'date': item['created_at'] ?? DateTime.now().toIso8601String(),
        'notes': body['notes'] ?? '',
        '_pending': true,
        '_queue_id': item['id'],
      });
      balance += amount;
      totalPaid += amount;
      pendingCount += 1;
      continue;
    }

    if (method == 'DELETE' && endpoint.startsWith('finance/delete-payment/')) {
      if (_meta(item)['username']?.toString() != username) continue;
      final id = _int(endpoint.split('/').last);
      final index = payments.indexWhere(
          (p) => p is Map && _int(p['payment_id']) == id && id != null);
      if (index == -1) continue;
      final amount = _num((payments[index] as Map)['amount']);
      payments.removeAt(index);
      balance -= amount;
      totalPaid -= amount;
      pendingCount += 1;
      continue;
    }

    if (method == 'DELETE' &&
        endpoint.startsWith('finance/delete-attendance/')) {
      if (_meta(item)['username']?.toString() != username) continue;
      final id = _int(endpoint.split('/').last);
      final index = games.indexWhere(
          (g) => g is Map && _int(g['attendance_id']) == id && id != null);
      if (index == -1) continue;
      final cost = _num((games[index] as Map)['applied_cost']);
      games.removeAt(index);
      balance += cost;
      totalCost -= cost;
      pendingCount += 1;
    }
  }

  if (pendingCount == 0) return result;

  history['games'] = games;
  history['payments'] = payments;
  result['history'] = history;
  result['balance'] = balance;
  result['totalPaid'] = totalPaid;
  result['totalCost'] = totalCost;
  result['gamesPlayed'] = games.length;

  final costPerGame = _num(data['costPerGame']);
  if (costPerGame > 0) {
    final int gamesEquivalent = balance >= 0
        ? (balance / costPerGame).floor()
        : -((-balance) / costPerGame).ceil();
    result['gamesEquivalent'] = gamesEquivalent;
    result['remainder'] = balance - gamesEquivalent * costPerGame;
  }
  result['_pending_changes'] = pendingCount;
  return result;
}

/// Team player list (`/players` → `users`) with queued new players added.
///
/// Pending players get `_pending: true` and `_queue_id`.
List<dynamic> applyPendingPlayers(
  List<dynamic> users,
  List<Map<String, dynamic>> queue,
) {
  final result = List<dynamic>.from(users);
  final existing = <String>{
    for (final user in users)
      if (user is Map && user['username'] != null) user['username'].toString()
  };

  for (final item in queue) {
    if (_method(item) != 'POST' || _endpoint(item) != 'add-player') continue;
    final body = _body(item);
    final username = body['username']?.toString().trim() ?? '';
    if (username.isEmpty || existing.contains(username)) continue;
    existing.add(username);
    result.add({
      'username': username,
      'email': body['email'] ?? '',
      'role': body['role'] ?? 'player',
      'custom_game_cost': null,
      '_pending': true,
      '_queue_id': item['id'],
    });
  }
  return result;
}

/// Grades a rater has queued but the server does not have yet,
/// as rated username → {param1..param6}.
Map<String, Map<String, dynamic>> pendingRankingsBy(
  String rater,
  List<Map<String, dynamic>> queue,
) {
  final result = <String, Map<String, dynamic>>{};
  for (final item in queue) {
    if (_method(item) != 'POST' || _endpoint(item) != 'rankings') continue;
    final body = _body(item);
    if (body['rater_username']?.toString() != rater) continue;
    final rankings = body['rankings'];
    if (rankings is! List) continue;
    for (final entry in rankings) {
      if (entry is! Map) continue;
      final rated = entry['username']?.toString();
      if (rated == null || rated.isEmpty) continue;
      result[rated] = {
        for (final field in kRankingFields) field: entry[field],
      };
    }
  }
  return result;
}

/// Update a rater's cached rankings list (the `playersRankings_<user>` and
/// `rankings/<user>` shapes) with newly submitted grades.
///
/// [entries] are maps with `username` and `param1..param6`. Works on lists
/// whose items name the rated player either `username` or `rated_username`.
List<Map<String, dynamic>> mergeRankingsIntoList(
  List<dynamic> current,
  List<Map<String, dynamic>> entries, {
  String nameField = 'username',
}) {
  final result = <Map<String, dynamic>>[
    for (final row in current)
      if (row is Map) Map<String, dynamic>.from(row)
  ];
  for (final entry in entries) {
    final rated = entry['username']?.toString();
    if (rated == null || rated.isEmpty) continue;
    final index =
        result.indexWhere((row) => row[nameField]?.toString() == rated);
    final values = {for (final field in kRankingFields) field: entry[field]};
    if (index == -1) {
      result.add({nameField: rated, ...values});
    } else {
      result[index] = {...result[index], ...values};
    }
  }
  return result;
}

/// Short human description of a queued write, for messages.
/// [hebrew] picks the UI language (English by default).
String describeQueueItem(Map<String, dynamic> item, {bool hebrew = false}) {
  final endpoint = _endpoint(item);
  final body = _body(item);
  if (endpoint == 'finance/add-payment') {
    return hebrew
        ? 'תשלום של ${body['amount']} עבור ${body['username']}'
        : 'Payment of ${body['amount']} for ${body['username']}';
  }
  if (endpoint == 'add-player') {
    return hebrew
        ? 'שחקן חדש ${body['username']}'
        : 'New player ${body['username']}';
  }
  if (endpoint == 'rankings') {
    return hebrew
        ? 'ציונים של ${body['rater_username']}'
        : 'Grades by ${body['rater_username']}';
  }
  if (endpoint.startsWith('finance/delete-payment/')) {
    return hebrew ? 'מחיקת תשלום' : 'Payment delete';
  }
  if (endpoint.startsWith('finance/delete-attendance/')) {
    return hebrew ? 'מחיקת חיוב משחק' : 'Game charge delete';
  }
  return '${_method(item)} $endpoint';
}
