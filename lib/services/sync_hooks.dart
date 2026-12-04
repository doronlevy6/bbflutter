// lib/services/sync_hooks.dart
//
// App-wide reactions to the background queue:
// - after the server accepts a change, refresh the cached data it affects, so
//   the screens stay correct even when they are reopened offline later;
// - when the server refuses a change, tell the user from any screen.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'pending_changes.dart';
import 'rankings_service.dart';

/// Lets services show a SnackBar without a BuildContext.
final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

class SyncHooks {
  SyncHooks._();

  static bool _started = false;
  static final Map<String, Timer> _debounce = {};

  static void start() {
    if (_started) return;
    _started = true;
    final api = ApiService();
    api.onSynced.listen(_onSynced);
    api.onRejected.listen(_onRejected);
  }

  /// Run [action] once, 1.5 seconds after the last request for [key].
  static void _later(String key, Future<void> Function() action) {
    _debounce[key]?.cancel();
    _debounce[key] = Timer(const Duration(milliseconds: 1500), () {
      _debounce.remove(key);
      action().catchError((Object error) {
        debugPrint('[sync-hooks] refresh "$key" failed: $error');
      });
    });
  }

  static Map<String, dynamic> _bodyOf(Map<String, dynamic> item) {
    final body = item['body'];
    if (body is Map) return Map<String, dynamic>.from(body);
    return <String, dynamic>{};
  }

  static Map<String, dynamic> _metaOf(Map<String, dynamic> item) {
    final meta = item['meta'];
    if (meta is Map) return Map<String, dynamic>.from(meta);
    return <String, dynamic>{};
  }

  static void _onSynced(Map<String, dynamic> item) {
    final endpoint = (item['endpoint'] ?? '').toString();
    final body = _bodyOf(item);
    final meta = _metaOf(item);

    if (endpoint == 'finance/add-payment' ||
        endpoint.startsWith('finance/delete-payment/') ||
        endpoint.startsWith('finance/delete-attendance/')) {
      final username = (body['username'] ?? meta['username'])?.toString() ?? '';
      if (username.isNotEmpty) {
        _later('wallet_$username', () => _refreshWallet(username));
      }
      _later('team_summary', _invalidateTeamSummary);
      return;
    }

    if (endpoint == 'add-player') {
      _later('players', _refreshPlayers);
      _later('team_summary', _invalidateTeamSummary);
      return;
    }

    if (endpoint == 'rankings') {
      final rater = body['rater_username']?.toString() ?? '';
      if (rater.isNotEmpty) {
        _later('rankings_$rater', () => _refreshRankings(rater));
      }
    }
  }

  /// Tell the user, in the app's language, that the server refused a change.
  static Future<void> _showRejected(Map<String, dynamic> item) async {
    bool isHebrew = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      isHebrew = prefs.getBool('isHebrew') ?? false;
    } catch (_) {}
    final reason = item['failed_reason']?.toString() ??
        (isHebrew ? 'שגיאה לא ידועה' : 'unknown error');
    final message = isHebrew
        ? 'לא נשמר בשרת: ${describeQueueItem(item, hebrew: true)}. סיבה: $reason'
        : 'Not saved on the server: ${describeQueueItem(item)}. '
            'Reason: $reason';
    rootScaffoldMessengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Directionality(
          textDirection: isHebrew ? TextDirection.rtl : TextDirection.ltr,
          child: Text(message),
        ),
        backgroundColor: Colors.red[700],
        duration: const Duration(seconds: 8),
      ),
    );
  }

  static void _onRejected(Map<String, dynamic> item) {
    unawaited(_showRejected(item));
    // The local copy no longer shows the change; pull the real server state.
    _onSynced(item);
  }

  static Future<void> _refreshWallet(String username) async {
    final api = ApiService();
    final ts = DateTime.now().millisecondsSinceEpoch;
    await api.getWithCache(
      'finance/player-financials/$username?ts=$ts',
      cacheKey: 'cache_player_financials_$username',
    );
    await api.getWithCache(
      'finance/player-balance/$username',
      cacheKey: 'cache_player_balance_$username',
    );
  }

  static Future<void> _invalidateTeamSummary() async {
    final prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    if (teamId == null) return;
    await ApiService().clearCache('cache_team_summary_$teamId');
  }

  static Future<void> _refreshPlayers() async {
    final prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    final cacheKey =
        teamId == null ? 'cache_players' : 'cache_players_team_$teamId';
    await ApiService().getWithCache('players', cacheKey: cacheKey);
  }

  static Future<void> _refreshRankings(String rater) async {
    await ApiService().getWithCache(
      'rankings/$rater',
      cacheKey: gradeRankingsCacheKey(rater),
    );
    await Future.wait([
      RankingsService.fetchAndCachePlayerRankingsForUser(rater),
      RankingsService.fetchAndCacheOverallPlayerRankings(),
    ]);
  }
}

/// Cache key for the grades a rater gave (`/rankings/:username`).
String gradeRankingsCacheKey(String rater) => 'cache_grade_rankings_$rater';

/// Cache key for the team usernames list used by the grade page.
const String kGradeUsernamesCacheKey = 'cache_grade_usernames';
