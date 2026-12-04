import 'package:flutter/material.dart';
import 'dart:ui' as ui;
import '../../services/api_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:async';
import '../../pages/player_management_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:super_clipboard/super_clipboard.dart';
import '../../config/theme.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;

enum RoleVisibilityFilter {
  all,
  hideGuests,
  guestsOnly,
}

class FinancialSummaryPage extends StatefulWidget {
  @override
  _FinancialSummaryPageState createState() => _FinancialSummaryPageState();
}

class _FinancialSummaryPageState extends State<FinancialSummaryPage> {
  final ApiService apiService = ApiService();
  bool isLoading = true;
  bool _isRefreshingData = false;
  bool accessDenied = false;
  List<dynamic> players = [];
  int defaultCost = 0;
  String? errorMessage;
  bool fromCache = false;
  bool _isHebrew = false;

  // Summary stats
  int totalDebt = 0;
  int totalPaid = 0;
  int totalBalance = 0;
  int pendingQueue = 0;
  int failedQueue = 0;
  int lastSyncedCount = 0;
  String? lastSyncedAt;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  StreamSubscription<bool>? _syncSub;
  bool _isSyncing = false;
  bool _autoRefreshing = false;
  bool _isForceRefreshing = false;
  String _preloadStatus = 'idle';
  String? _preloadUpdatedAt;
  String? _lastServerRefreshAt;
  IO.Socket? _socket;
  Timer? _liveRefreshTimer;
  int? _teamId;
  DateTime? _lastLiveRefreshAt;

  // Sorting state
  String _sortBy = 'name'; // 'name' or 'balance'
  bool _sortAscending = true;
  RoleVisibilityFilter _roleFilter = RoleVisibilityFilter.hideGuests;
  final Set<String> _manuallyHiddenPlayers = <String>{};

  @override
  void initState() {
    super.initState();
    _initializeAccess();
  }

  Future<void> _initializeAccess() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final isAdmin = prefs.getBool('is_admin') ?? false;
    _teamId = prefs.getInt('team_id');
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    if (mounted) {
      setState(() => _isHebrew = isHebrew);
    }

    if (!isAdmin) {
      if (!mounted) return;
      setState(() {
        accessDenied = true;
        isLoading = false;
      });
      return;
    }

    _loadData();
    _loadQueueStats();
    _startConnectivityListener();
    _startSyncListener();
    _startRealtimeFinanceListener();
    _startPeriodicRefresh();
    _loadPreloadStatus();
  }

  void _startConnectivityListener() {
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final hasConnection = results.any((r) => r != ConnectivityResult.none);
      if (hasConnection) {
        // Just got online!
        _handleOnlineRefresh();
      }
    });
  }

  void _startSyncListener() {
    _syncSub = apiService.isSyncing.listen((isSyncing) {
      if (mounted) {
        setState(() {
          _isSyncing = isSyncing;
        });
        if (!isSyncing) {
          // Sync finished, reload queue stats
          _loadQueueStats();
          _loadData(preferCache: false);
        }
      }
    });
  }

  void _startRealtimeFinanceListener() {
    final teamId = _teamId;
    if (teamId == null) return;

    _socket?.dispose();
    final socket = IO.io(apiService.apiUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
    });
    _socket = socket;

    socket.on('connect', (_) {
      socket.emit('joinTeam', {'team_id': teamId});
    });

    socket.on('financeSummaryUpdated', (payload) {
      if (!_belongsToCurrentTeam(payload)) return;
      _handleRealtimeFinanceUpdate();
    });

    socket.connect();
  }

  bool _belongsToCurrentTeam(dynamic payload) {
    final teamId = _teamId;
    if (teamId == null) return true;
    if (payload is Map) {
      final raw = payload['team_id'];
      if (raw is int) return raw == teamId;
      if (raw is String) return int.tryParse(raw) == teamId;
    }
    return true;
  }

  void _startPeriodicRefresh() {
    _liveRefreshTimer?.cancel();
    _liveRefreshTimer = Timer.periodic(const Duration(seconds: 35), (_) {
      _handleRealtimeFinanceUpdate();
    });
  }

  Future<void> _handleRealtimeFinanceUpdate() async {
    if (!mounted || accessDenied || _autoRefreshing) return;

    final now = DateTime.now();
    if (_lastLiveRefreshAt != null &&
        now.difference(_lastLiveRefreshAt!) < const Duration(seconds: 1)) {
      return;
    }
    _lastLiveRefreshAt = now;
    await _loadData(preferCache: false);
  }

  Future<void> _handleOnlineRefresh() async {
    if (accessDenied) return;
    if (_autoRefreshing) return;
    _autoRefreshing = true;
    try {
      await apiService.processQueue();
      await _loadData(preferCache: false);
      await _loadPreloadStatus();
    } finally {
      _autoRefreshing = false;
    }
  }

  Future<void> _forceRefreshFromServer() async {
    if (_isForceRefreshing || accessDenied) return;
    setState(() {
      _isForceRefreshing = true;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      final teamId = prefs.getInt('team_id');
      if (teamId == null) {
        if (mounted) {
          _showSnack(
            _isHebrew
                ? 'לא נמצא מזהה קבוצה. התחבר מחדש.'
                : 'Missing team id. Please login again.',
            AppTheme.danger,
          );
        }
        return;
      }

      final ts = DateTime.now().millisecondsSinceEpoch;
      final response =
          await apiService.get('finance/team-financial-summary/$teamId?ts=$ts');
      if (response is Map<String, dynamic> && response['success'] == true) {
        final cacheKey = 'cache_team_summary_$teamId';
        await apiService.upsertCache(cacheKey, response);
        final normalized = Map<String, dynamic>.from(response);
        normalized['_cached'] = false;
        normalized['_cache_updated_at'] = DateTime.now().toIso8601String();
        _processData(normalized);
        await _loadQueueStats();
        if (!mounted) return;
        _showSnack(
          _isHebrew
              ? 'הנתונים העדכניים נמשכו מהשרת.'
              : 'Pulled latest data from server.',
          AppTheme.primaryGreen,
        );
      } else {
        if (!mounted) return;
        _showSnack(
          (response is Map<String, dynamic> && response['message'] != null)
              ? response['message'].toString()
              : (_isHebrew
                  ? 'משיכת הנתונים מהשרת נכשלה.'
                  : 'Failed to pull latest server data.'),
          AppTheme.danger,
        );
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        _isHebrew ? 'הרענון נכשל: $e' : 'Refresh failed: $e',
        AppTheme.danger,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isForceRefreshing = false;
        });
      }
    }
  }

  Future<void> _loadData({bool preferCache = true}) async {
    // 1. Get Team ID
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    if (teamId == null) {
      setState(() {
        errorMessage = _isHebrew
            ? 'לא נמצא מזהה קבוצה. התחבר מחדש.'
            : 'Missing team id. Please login again.';
        isLoading = false;
      });
      return;
    }
    String cacheKey = 'cache_team_summary_$teamId';
    final hasExistingData = players.isNotEmpty;

    // 2. Try to load from cache immediately (Stale-while-revalidate)
    if (preferCache) {
      final cachedData = await apiService.getFromCacheOnly(cacheKey);
      if (cachedData != null && mounted) {
        _processData(cachedData);
        setState(() {
          isLoading = false;
          _isRefreshingData = true;
        });
      } else {
        setState(() {
          isLoading = !hasExistingData;
          _isRefreshingData = hasExistingData;
        });
      }
    } else {
      setState(() {
        isLoading = !hasExistingData;
        _isRefreshingData = hasExistingData;
      });
    }

    // 3. Update from Network (background)
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final response = await apiService.getWithCache(
          'finance/team-financial-summary/$teamId?ts=$ts',
          cacheKey: cacheKey);
      if (mounted) {
        if (response['success'] == true) {
          _processData(response);
        } else {
          // If network failed but we had cache, we are fine. If no cache, show error.
          if (players.isEmpty) {
            setState(() => errorMessage = response['message']);
          }
        }
      }
    } catch (e) {
      if (mounted && players.isEmpty) {
        setState(() => errorMessage = _isHebrew
            ? 'אין חיבור ואין נתונים שמורים עדיין.'
            : 'Offline and no cached data yet.');
      }
    } finally {
      if (mounted) {
        setState(() {
          isLoading = false;
          _isRefreshingData = false;
        });
      }
    }
    _loadQueueStats();
  }

  void _processData(Map<String, dynamic> response) {
    setState(() {
      players = response['summary'] ?? [];
      defaultCost = response['defaultGameCost'] ?? 0;
      fromCache = response['_cached'] == true;
      _lastServerRefreshAt = response['_cache_updated_at'] as String?;
      _applySorting();
      _recalculateTotals();
    });
  }

  String _roleOf(Map<String, dynamic> player) {
    final role = (player['role'] ?? 'player').toString().toLowerCase();
    if (role == 'manager' || role == 'guest') return role;
    return 'player';
  }

  bool _isVisibleByRole(Map<String, dynamic> player) {
    final username = (player['username'] ?? '').toString();
    if (_manuallyHiddenPlayers.contains(username)) return false;
    final role = _roleOf(player);
    switch (_roleFilter) {
      case RoleVisibilityFilter.hideGuests:
        return role != 'guest';
      case RoleVisibilityFilter.guestsOnly:
        return role == 'guest';
      case RoleVisibilityFilter.all:
        return true;
    }
  }

  List<Map<String, dynamic>> _visiblePlayers() {
    return players
        .map((p) => Map<String, dynamic>.from(p as Map))
        .where(_isVisibleByRole)
        .toList();
  }

  void _recalculateTotals() {
    totalDebt = 0;
    totalPaid = 0;
    totalBalance = 0;
    for (final p in _visiblePlayers()) {
      totalDebt += (p['debt'] as int? ?? 0);
      totalPaid += (p['paid'] as int? ?? 0);
      totalBalance += (p['balance'] as int? ?? 0);
    }
  }

  Future<void> _loadQueueStats() async {
    try {
      final stats = await apiService.getQueueStats();
      setState(() {
        pendingQueue = stats['pending'] ?? 0;
        failedQueue = stats['failed'] ?? 0;
        lastSyncedCount = stats['last_synced_count'] ?? 0;
        lastSyncedAt = stats['last_synced_at'] as String?;
      });
    } catch (_) {}
  }

  Future<void> _loadPreloadStatus() async {
    try {
      final status = await apiService.getPreloadStatus();
      setState(() {
        _preloadStatus = status['status'] ?? 'idle';
        _preloadUpdatedAt = status['updatedAt'] as String?;
      });
    } catch (_) {}
  }

  void _applySorting() {
    players.sort((a, b) {
      int cmp;
      if (_sortBy == 'balance') {
        final int aBalance = a['balance'] as int? ?? 0;
        final int bBalance = b['balance'] as int? ?? 0;
        cmp = aBalance.compareTo(bBalance);
      } else {
        final String aName = (a['username'] ?? '') as String;
        final String bName = (b['username'] ?? '') as String;
        cmp = aName.toLowerCase().compareTo(bName.toLowerCase());
      }
      return _sortAscending ? cmp : -cmp;
    });
    _recalculateTotals();
  }

  Future<void> _openPlayerFinancials(String username) async {
    showDialog(
      context: context,
      builder: (context) =>
          PlayerFinancialDialog(username: username, apiService: apiService),
    ).then((_) {
      // Refresh data after dialog closes
      _loadData(preferCache: false);
    });
  }

  // ---------- UI helpers (visual only) ----------

  static const Color _tabTrack = Color(0xFFE6ECE8);
  static const Color _rowDivider = Color(0xFFEDF2EE);

  TextDirection get _textDir =>
      _isHebrew ? TextDirection.rtl : TextDirection.ltr;

  String _t(String he, String en) => _isHebrew ? he : en;

  /// Forces left-to-right for numbers with signs / currency so they never flip.
  Widget _ltr(Widget child) =>
      Directionality(textDirection: TextDirection.ltr, child: child);

  void _showSnack(String message, Color background) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Directionality(
          textDirection: _textDir,
          child: Text(
            message,
            style: const TextStyle(fontSize: 15, color: Colors.white),
          ),
        ),
        backgroundColor: background,
      ),
    );
  }

  Widget _iconCircle(IconData icon, Color bg, Color fg, {double size = 42}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Icon(icon, color: fg, size: size * 0.5),
    );
  }

  Widget _pill(String text, {Color? bg, Color fg = Colors.white}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: bg ?? Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  Widget _statTile(String label, Widget value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.outlineSoft),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: value,
            ),
          ],
        ),
      ),
    );
  }

  Widget _statValue(String text, {Color color = AppTheme.textPrimary}) {
    return _ltr(
      Text(
        text,
        maxLines: 1,
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Widget _buildSortChip(String label, String field) {
    final bool active = _sortBy == field;
    final String dirSuffix = active ? (_sortAscending ? ' ↑' : ' ↓') : '';
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: Material(
          color: active ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              setState(() {
                if (_sortBy == field) {
                  _sortAscending = !_sortAscending;
                } else {
                  _sortBy = field;
                  _sortAscending = true;
                }
                _applySorting();
              });
            },
            child: SizedBox(
              height: 46,
              child: Center(
                child: Text(
                  '$label$dirSuffix',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active
                        ? AppTheme.primaryGreen
                        : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _hidePlayerFromSummary(String username) {
    setState(() {
      _manuallyHiddenPlayers.add(username);
      _recalculateTotals();
    });
  }

  void _restoreHiddenPlayers() {
    setState(() {
      _manuallyHiddenPlayers.clear();
      _recalculateTotals();
    });
  }

  Widget _buildQueueInfo() {
    final queueInfo = lastSyncedAt != null
        ? _t(
            'התור סונכרן: $lastSyncedCount ב-${DateTime.tryParse(lastSyncedAt!) != null ? _fmtDateTime(DateTime.parse(lastSyncedAt!)) : lastSyncedAt}',
            'Queue synced: $lastSyncedCount at ${DateTime.tryParse(lastSyncedAt!) != null ? _fmtDateTime(DateTime.parse(lastSyncedAt!)) : lastSyncedAt}')
        : _t('התור עדיין לא סונכרן', 'Queue not synced yet');
    final serverInfo = _lastServerRefreshAt != null
        ? _t(
            'נתוני השרת עודכנו: ${DateTime.tryParse(_lastServerRefreshAt!) != null ? _fmtDateTime(DateTime.parse(_lastServerRefreshAt!)) : _lastServerRefreshAt}',
            'Server data updated: ${DateTime.tryParse(_lastServerRefreshAt!) != null ? _fmtDateTime(DateTime.parse(_lastServerRefreshAt!)) : _lastServerRefreshAt}')
        : _t('נתוני השרת עדיין לא נטענו', 'Server data not loaded yet');
    final queueLine = _isHebrew
        ? 'תור לא מקוון: $pendingQueue ממתינות${failedQueue > 0 ? " | $failedQueue נכשלו" : ""}'
        : 'Offline queue: $pendingQueue pending${failedQueue > 0 ? " | $failedQueue failed" : ""}';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            queueLine,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            queueInfo,
            style:
                const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 2),
          Text(
            serverInfo,
            style:
                const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  String _fmtDateTime(DateTime d) {
    final two = (int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  String _formatMaybeIsoDate(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final d = parsed.toLocal();
    final two = (int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year}';
  }

  Map<String, int> _computeGamesAndRemainder(Map<String, dynamic> player) {
    final balance = player['balance'] as int? ?? 0;
    final customCost = player['custom_game_cost'] as int?;
    final playerCost = customCost ?? defaultCost;

    final int games;
    final int remainder;
    if (playerCost > 0) {
      if (balance >= 0) {
        games = balance ~/ playerCost;
      } else {
        final debtAbs = -balance;
        final debtGames = (debtAbs + playerCost - 1) ~/ playerCost;
        games = -debtGames;
      }
      remainder = balance - (games * playerCost);
    } else {
      games = 0;
      remainder = balance;
    }

    return {'games': games, 'remainder': remainder};
  }

  // In Hebrew the signed number is wrapped in a left-to-right isolate
  // (U+2066 ... U+2069) so "+11" does not render as "11+".
  String _ltrNumber(String value) =>
      _isHebrew ? '\u2066$value\u2069' : value;

  String _formatGamesValue(int games) {
    final prefix = games >= 0 ? (games > 0 ? '+' : '') : '';
    return '${_ltrNumber('$prefix$games')} ${_t('משחקים', 'games')}';
  }

  String _formatRemainderValue(int remainder) {
    final prefix = remainder > 0 ? '+' : '';
    return _ltrNumber('$prefix$remainder₪');
  }

  /// Games count: sign + number kept left-to-right, the word follows.
  Widget _gamesLabel(int games, Color color, {double size = 15}) {
    final sign = games > 0 ? '+' : '';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ltr(
          Text(
            '$sign$games',
            style: TextStyle(
              fontSize: size,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          _t('משחקים', 'games'),
          style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }

  String _lastPaymentLabel(Map<String, dynamic> p) {
    final lastPaymentAmount = p['last_payment_amount'] as int?;
    final lastPaymentDate = p['last_payment_date']?.toString();
    if (lastPaymentAmount == null ||
        lastPaymentDate == null ||
        lastPaymentDate.isEmpty) {
      return _t('תשלום אחרון: אין', 'Last payment: none');
    }
    return _t(
      'תשלום אחרון: ${lastPaymentAmount}₪ • ${_formatMaybeIsoDate(lastPaymentDate)}',
      'Last payment: ${lastPaymentAmount}₪ • ${_formatMaybeIsoDate(lastPaymentDate)}',
    );
  }

  String _buildDebtStatusText() {
    final snapshot = _visiblePlayers();

    final lines = <String>[
      _t('🏀 סטטוס תשלומים לקבוצה', '🏀 Team payment status'),
      '${_t('עודכן', 'Updated')}: ${_fmtDateTime(DateTime.now())}',
      '',
    ];

    for (final p in snapshot) {
      final username = (p['username'] ?? '').toString();
      final breakdown = _computeGamesAndRemainder(p);
      final games = breakdown['games'] ?? 0;
      final remainder = breakdown['remainder'] ?? 0;
      final paid = p['paid'] as int? ?? 0;
      final debt = p['debt'] as int? ?? 0;
      final gamesText = _formatGamesValue(games);
      final remainderText =
          remainder == 0 ? '' : ' | ${_formatRemainderValue(remainder)}';
      lines.add(_isHebrew
          ? '• $username: $gamesText$remainderText | שולם ${paid}₪ | חיוב ${debt}₪'
          : '• $username: $gamesText$remainderText | Paid ${paid}₪ | Charged ${debt}₪');
    }

    lines.add('');
    lines.add(_isHebrew
        ? 'סה"כ חוב: ${totalDebt}₪ | סה"כ שולם: ${totalPaid}₪'
        : 'Total debt: ${totalDebt}₪ | Total paid: ${totalPaid}₪');
    return lines.join('\n');
  }

  Future<void> _copyDebtStatus() async {
    final text = _buildDebtStatusText();
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _showSnack(
      _t('סטטוס החובות הועתק. אפשר להדביק בוואטסאפ.',
          'Debt status copied. Ready to paste to WhatsApp.'),
      AppTheme.primaryGreen,
    );
  }

  Future<Uint8List?> _captureCardPng(GlobalKey boundaryKey) async {
    await Future<void>.delayed(const Duration(milliseconds: 16));
    final renderObject = boundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return null;
    final image = await renderObject.toImage(pixelRatio: 3);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return byteData?.buffer.asUint8List();
  }

  Future<bool> _copyImageToClipboard(
      Uint8List pngBytes, String fallbackText) async {
    try {
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) return false;
      final item = DataWriterItem();
      item.add(Formats.png(pngBytes));
      item.add(Formats.plainText(fallbackText));
      await clipboard.write([item]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _buildSharePlayerCard(Map<String, dynamic> p) {
    final username = (p['username'] ?? '').toString();
    final balance = p['balance'] as int? ?? 0;
    final breakdown = _computeGamesAndRemainder(p);
    final games = breakdown['games'] ?? 0;
    final remainder = breakdown['remainder'] ?? 0;

    final bool isDebt = balance < 0;
    final Color tone = isDebt ? AppTheme.danger : AppTheme.primaryGreen;
    final String lastPaymentText = _lastPaymentLabel(p);

    return Container(
      width: 200,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tone.withValues(alpha: 0.35), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            username,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: tone.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: _gamesLabel(games, tone, size: 14),
              ),
              if (remainder != 0)
                _ltr(
                  Text(
                    _formatRemainderValue(remainder),
                    style: TextStyle(
                      fontSize: 14,
                      color: tone,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            lastPaymentText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              color: AppTheme.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShareBoard() {
    final visibleInCurrentOrder = _visiblePlayers();
    return Container(
      width: 1060,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppTheme.mintTint, Colors.white],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: visibleInCurrentOrder.map(_buildSharePlayerCard).toList(),
      ),
    );
  }

  Future<void> _showShareImageDialog() async {
    final boardKey = GlobalKey();
    final fallbackText = _buildDebtStatusText();

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: _textDir,
        child: AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          ),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          title: Text(
            _t('שיתוף יתרות וחובות', 'Share balances and debts'),
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: AppTheme.textPrimary,
            ),
          ),
          content: SizedBox(
            width: 1120,
            child: SingleChildScrollView(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: RepaintBoundary(
                  key: boardKey,
                  child: Directionality(
                    textDirection: _textDir,
                    child: _buildShareBoard(),
                  ),
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(64, 48),
                textStyle:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_t('סגור', 'Close')),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryGreen,
                foregroundColor: Colors.white,
                minimumSize: const Size(64, 48),
                textStyle:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
              ),
              onPressed: () async {
                final pngBytes = await _captureCardPng(boardKey);
                final imageCopied = pngBytes != null
                    ? await _copyImageToClipboard(pngBytes, fallbackText)
                    : false;

                if (!imageCopied) {
                  await Clipboard.setData(ClipboardData(text: fallbackText));
                }
                if (!mounted) return;
                if (Navigator.of(dialogContext).canPop()) {
                  Navigator.pop(dialogContext);
                }
                _showSnack(
                  imageCopied
                      ? _t('הכרטיס הועתק כתמונה. אפשר להדביק בוואטסאפ.',
                          'Card copied as an image. Ready to paste to WhatsApp.')
                      : _t('לא נתמכה העתקת תמונה בדפדפן זה. הועתק טקסט כגיבוי.',
                          'Image copy is not supported in this browser. Copied text instead.'),
                  AppTheme.primaryGreen,
                );
              },
              icon: const Icon(Icons.copy),
              label: Text(_t('העתק כתמונה', 'Copy as image')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreloadStatus() {
    String text;
    Color color;
    IconData icon;
    if (_preloadStatus == 'in_progress') {
      text = _t('מרענן קאש ברקע…', 'Refreshing cache in background…');
      color = AppTheme.warning;
      icon = Icons.cloud_download;
    } else if (_preloadStatus == 'ready') {
      text = _t('הקאש מעודכן', 'Cache up to date');
      color = AppTheme.primaryGreen;
      icon = Icons.check_circle;
    } else if (_preloadStatus == 'failed') {
      text = _t('רענון הקאש נכשל', 'Cache refresh failed');
      color = AppTheme.danger;
      icon = Icons.error_outline;
    } else {
      return const SizedBox.shrink();
    }
    final updatedAt = _preloadUpdatedAt != null
        ? DateTime.tryParse(_preloadUpdatedAt!)
        : null;
    final suffix =
        updatedAt != null ? ' (${_fmtDateTime(updatedAt.toLocal())})' : '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$text$suffix',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showPendingQueueDialog() async {
    final items = await apiService.getQueueItems();

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: _textDir,
        child: StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            ),
            title: Row(
              children: [
                const Icon(Icons.cloud_off, color: AppTheme.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _t('פעולות ממתינות (${items.length})',
                        'Pending Actions (${items.length})'),
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 320,
              child: items.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _iconCircle(Icons.check_circle, AppTheme.mintTint,
                              AppTheme.primaryGreen,
                              size: 64),
                          const SizedBox(height: 12),
                          Text(
                            _t('אין פעולות ממתינות', 'No pending actions'),
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _t('הכל מסונכרן!', 'All synced!'),
                            style: const TextStyle(
                              fontSize: 15,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final method = item['method'] ?? 'POST';
                        final endpoint = item['endpoint'] ?? '';
                        final createdAt = item['created_at'] ?? '';
                        final attempts = item['attempts'] ?? 0;

                        String description = _getActionDescription(
                            method, endpoint, item['body']);

                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.only(
                              left: 12, right: 4, top: 6, bottom: 6),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceMuted,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                method == 'DELETE'
                                    ? Icons.delete
                                    : Icons.cloud_upload,
                                color: method == 'DELETE'
                                    ? AppTheme.danger
                                    : AppTheme.primaryGreen,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      description,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${_t('ניסיונות', 'Attempts')}: $attempts | ${_formatQueueTime(createdAt)}',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                constraints: const BoxConstraints(
                                    minWidth: 48, minHeight: 48),
                                icon: const Icon(Icons.delete_outline,
                                    color: AppTheme.danger),
                                onPressed: () async {
                                  await apiService.removeFromQueue(item['id']);
                                  final newItems =
                                      await apiService.getQueueItems();
                                  setDialogState(() => items
                                    ..clear()
                                    ..addAll(newItems));
                                  _loadQueueStats();
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(64, 48),
                  textStyle: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: Text(_t('סגור', 'Close')),
              ),
              if (items.isNotEmpty) ...[
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(64, 48),
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => Directionality(
                        textDirection: _textDir,
                        child: AlertDialog(
                          backgroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppTheme.radiusLg),
                          ),
                          title: Text(
                            _t('למחוק הכל?', 'Clear All?'),
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          content: Text(
                            _t(
                                'למחוק את כל ${items.length} הפעולות הממתינות? לא ניתן לבטל.',
                                'Delete all ${items.length} pending actions? Cannot be undone.'),
                            style: const TextStyle(
                              fontSize: 16,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          actions: [
                            TextButton(
                              style: TextButton.styleFrom(
                                minimumSize: const Size(64, 48),
                                textStyle: const TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              onPressed: () => Navigator.pop(ctx, false),
                              child: Text(_t('ביטול', 'Cancel')),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                minimumSize: const Size(64, 48),
                                textStyle: const TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              onPressed: () => Navigator.pop(ctx, true),
                              child: Text(_t('מחק', 'Delete'),
                                  style:
                                      const TextStyle(color: AppTheme.danger)),
                            ),
                          ],
                        ),
                      ),
                    );
                    if (confirmed == true) {
                      await apiService.clearQueue();
                      Navigator.pop(ctx);
                      _loadQueueStats();
                      _showSnack(
                        _t('התור נוקה', 'Queue cleared'),
                        AppTheme.primaryGreen,
                      );
                    }
                  },
                  child: Text(_t('מחק הכל', 'Clear All'),
                      style: const TextStyle(color: AppTheme.danger)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primaryGreen,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(64, 48),
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    ),
                  ),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await apiService.processQueue();
                    _loadQueueStats();
                    _showSnack(
                      _t('מסנכרן...', 'Syncing...'),
                      AppTheme.primaryGreen,
                    );
                  },
                  child: Text(_t('סנכרן עכשיו', 'Sync Now')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _getActionDescription(String method, String endpoint, dynamic body) {
    final bodyMap = body is Map<String, dynamic> ? body : <String, dynamic>{};
    final amount = bodyMap['amount'];
    final username = bodyMap['username'] ?? bodyMap['player_username'] ?? '';

    if (endpoint.contains('add-payment')) {
      return '${_t('תשלום', 'Payment')}: ${amount != null ? "₪$amount" : ""} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('record-game')) {
      final fee = bodyMap['game_fee'] ?? bodyMap['fee'];
      return '${_t('משחק', 'Game')}: ${fee != null ? "₪$fee" : ""} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('delete-payment')) {
      return '${_t('מחיקת תשלום', 'Delete Payment')} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('delete-attendance')) {
      return '${_t('מחיקת נוכחות', 'Delete Attendance')} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('enlist')) {
      return '${_t('רישום שחקן', 'Enlist Player')} ${username.isNotEmpty ? "($username)" : ""}';
    }
    return '$method: $endpoint';
  }

  String _formatQueueTime(String isoString) {
    try {
      final d = DateTime.parse(isoString);
      return '${d.day}/${d.month} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return isoString;
    }
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _syncSub?.cancel();
    _liveRefreshTimer?.cancel();
    if (_teamId != null) {
      _socket?.emit('leaveTeam', {'team_id': _teamId});
    }
    _socket?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (accessDenied) {
      return Directionality(
        textDirection: _textDir,
        child: Scaffold(
          backgroundColor: AppTheme.backgroundLight,
          body: Stack(
            children: [
              AppTheme.background(),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 28),
                    decoration: AppTheme.cardDecoration(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _iconCircle(
                          Icons.lock_outline,
                          AppTheme.danger.withValues(alpha: 0.12),
                          AppTheme.danger,
                          size: 56,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _t('הגישה נדחתה', 'Access Denied'),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: AppTheme.danger,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (errorMessage != null && players.isEmpty) {
      return Directionality(
        textDirection: _textDir,
        child: Scaffold(
          backgroundColor: AppTheme.backgroundLight,
          body: Stack(
            children: [
              AppTheme.background(),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 28),
                    decoration: AppTheme.cardDecoration(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _iconCircle(
                          Icons.cloud_off,
                          AppTheme.warning.withValues(alpha: 0.14),
                          AppTheme.warning,
                          size: 56,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _t('אין חיבור ועדיין אין נתונים שמורים. התחבר פעם אחת כדי לטעון נתונים.',
                              'Offline/no cache yet. Connect once to load data.'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Directionality(
      textDirection: _textDir,
      child: Scaffold(
        backgroundColor: AppTheme.backgroundLight,
        body: Stack(
          children: [
            AppTheme.background(),
            RefreshIndicator(
              onRefresh: () => _loadData(preferCache: false),
              child: _buildContent(),
            ),
            if (isLoading && players.isEmpty)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(
                  minHeight: 3,
                  backgroundColor: Colors.transparent,
                  color: AppTheme.primaryGreen,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(List<Map<String, dynamic>> visiblePlayers) {
    final balanceColor = Colors.white;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      decoration: const BoxDecoration(
        color: AppTheme.appBarGreen,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.insights, size: 20, color: Colors.white70),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _t('סיכום פיננסי', 'Financial Summary'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.mintTint,
                  ),
                ),
              ),
              if (_isRefreshingData) ...[
                const SizedBox(width: 10),
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: Colors.white,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text(
            _t('יתרה כוללת', 'Total balance'),
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTheme.mintTint,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _ltr(
              Text(
                '$totalBalance ₪',
                maxLines: 1,
                style: TextStyle(
                  fontSize: 44,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                  color: balanceColor,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          _pill(
            _t('${visiblePlayers.length}/${players.length} שחקנים',
                '${visiblePlayers.length}/${players.length} players'),
          ),
          if (fromCache) ...[
            const SizedBox(height: 8),
            _pill(
              _t('מוצג מהקאש המקומי', 'Showing local cached data'),
              bg: Colors.white,
              fg: Colors.orange.shade800,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPendingBanner() {
    return Material(
      color: AppTheme.warning.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _showPendingQueueDialog,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              if (_isSyncing) ...[
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _t('מסנכרן...', 'Syncing...'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
              ] else ...[
                const Icon(Icons.cloud_off, color: AppTheme.warning, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _t('$pendingQueue ממתינות (לחץ לצפייה)',
                        '$pendingQueue pending (tap to view)'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                const Icon(Icons.chevron_right,
                    color: AppTheme.textSecondary, size: 22),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool primary = false,
    Widget? iconWidget,
  }) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
    );
    final labelWidget = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    );
    final iconW = iconWidget ?? Icon(icon, size: 20);
    if (primary) {
      return ElevatedButton.icon(
        onPressed: onPressed,
        icon: iconW,
        label: labelWidget,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.primaryGreen,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(52),
          shape: shape,
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
      );
    }
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: iconW,
      label: labelWidget,
      style: OutlinedButton.styleFrom(
        foregroundColor: AppTheme.primaryGreen,
        backgroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        side: const BorderSide(color: AppTheme.outlineSoft),
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
    );
  }

  Widget _buildPlayerRow(Map<String, dynamic> player, {required bool isLast}) {
    final username = (player['username'] ?? '').toString();
    final balance = player['balance'] as int? ?? 0;
    final breakdown = _computeGamesAndRemainder(player);
    final games = breakdown['games'] ?? 0;
    final remainder = breakdown['remainder'] ?? 0;
    final bool isPositive = balance >= 0;
    final role = _roleOf(player);
    final Color tone = isPositive ? AppTheme.primaryGreen : AppTheme.danger;

    return Container(
      constraints: const BoxConstraints(minHeight: 76),
      decoration: BoxDecoration(
        color: fromCache ? const Color(0xFFFFF8E7) : Colors.white,
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: _rowDivider)),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => _openPlayerFinancials(player['username']),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
                child: Row(
                  children: [
                    _iconCircle(
                      isPositive
                          ? Icons.arrow_upward_rounded
                          : Icons.arrow_downward_rounded,
                      tone.withValues(alpha: 0.12),
                      tone,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  username,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                              if (role == 'guest') ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: AppTheme.surfaceMuted,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    _t('אורח', 'Guest'),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _gamesLabel(games, tone),
                              if (remainder != 0)
                                _ltr(
                                  Text(
                                    _formatRemainderValue(remainder),
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: tone,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _lastPaymentLabel(player),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _ltr(
                      Text(
                        '$balance₪',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: tone,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Tooltip(
            message: _t('הסתר מהסיכום', 'Hide from summary'),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => _hidePlayerFromSummary(username),
              child: const SizedBox(
                width: 48,
                height: 48,
                child: Icon(
                  Icons.visibility_off_outlined,
                  size: 22,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _buildContent() {
    final visiblePlayers = _visiblePlayers();
    String roleFilterLabel;
    switch (_roleFilter) {
      case RoleVisibilityFilter.hideGuests:
        roleFilterLabel = _t('הסתר אורחים', 'Hide Guests');
        break;
      case RoleVisibilityFilter.guestsOnly:
        roleFilterLabel = _t('אורחים בלבד', 'Guests Only');
        break;
      case RoleVisibilityFilter.all:
        roleFilterLabel = _t('כל התפקידים', 'All Roles');
    }

    final tiles = IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _statTile(
            _t('חוב', 'Debt'),
            _statValue('$totalDebt ₪', color: AppTheme.danger),
          ),
          const SizedBox(width: 10),
          _statTile(
            _t('שולם', 'Paid'),
            _statValue('$totalPaid ₪', color: AppTheme.primaryGreen),
          ),
          const SizedBox(width: 10),
          _statTile(
            _t('עלות משחק', 'Game cost'),
            _statValue('$defaultCost ₪'),
          ),
        ],
      ),
    );

    final actions = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _actionButton(
                label: _t('העתק טקסט', 'Copy Text'),
                icon: Icons.copy,
                onPressed: _copyDebtStatus,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionButton(
                label: _t('העתק תמונה', 'Copy Image'),
                icon: Icons.image_outlined,
                onPressed: _showShareImageDialog,
                primary: true,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _actionButton(
          label: _isForceRefreshing
              ? _t('מרענן...', 'Refreshing...')
              : _t('משוך מהשרת', 'Pull From DB'),
          icon: Icons.cloud_download_outlined,
          onPressed: _isForceRefreshing ? null : _forceRefreshFromServer,
          iconWidget: _isForceRefreshing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : null,
        ),
      ],
    );

    final sortTabs = Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _tabTrack,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          _buildSortChip(_t('שם', 'Name'), 'name'),
          const SizedBox(width: 4),
          _buildSortChip(_t('יתרה', 'Balance'), 'balance'),
        ],
      ),
    );

    final roleFilterButton = PopupMenuButton<RoleVisibilityFilter>(
      onSelected: (value) {
        setState(() {
          _roleFilter = value;
          _recalculateTotals();
        });
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: RoleVisibilityFilter.all,
          height: 48,
          child: Text(_t('כל התפקידים', 'All Roles'),
              style: const TextStyle(fontSize: 16)),
        ),
        PopupMenuItem(
          value: RoleVisibilityFilter.hideGuests,
          height: 48,
          child: Text(_t('הסתר אורחים', 'Hide Guests'),
              style: const TextStyle(fontSize: 16)),
        ),
        PopupMenuItem(
          value: RoleVisibilityFilter.guestsOnly,
          height: 48,
          child: Text(_t('אורחים בלבד', 'Guests Only'),
              style: const TextStyle(fontSize: 16)),
        ),
      ],
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(color: AppTheme.outlineSoft),
        ),
        child: Row(
          children: [
            const Icon(Icons.filter_alt_outlined,
                size: 20, color: AppTheme.primaryGreen),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                roleFilterLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
            const Icon(Icons.arrow_drop_down,
                size: 24, color: AppTheme.textSecondary),
          ],
        ),
      ),
    );

    final hiddenButton = _actionButton(
      label: _manuallyHiddenPlayers.isEmpty
          ? _t('מוסתרים 0', 'Hidden 0')
          : _t('הצג מוסתרים (${_manuallyHiddenPlayers.length})',
              'Show Hidden (${_manuallyHiddenPlayers.length})'),
      icon: Icons.visibility,
      onPressed: _manuallyHiddenPlayers.isEmpty ? null : _restoreHiddenPlayers,
    );

    final Widget playersCard = Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: visiblePlayers.isEmpty
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
              child: Column(
                children: [
                  _iconCircle(
                    Icons.groups_outlined,
                    AppTheme.mintTint,
                    AppTheme.primaryGreen,
                    size: 56,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _t('אין שחקנים להצגה', 'No players to show'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            )
          : Column(
              children: [
                for (var i = 0; i < visiblePlayers.length; i++)
                  _buildPlayerRow(visiblePlayers[i],
                      isLast: i == visiblePlayers.length - 1),
              ],
            ),
    );

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      children: [
        _buildHeader(visiblePlayers),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (pendingQueue > 0 || _isSyncing) ...[
                _buildPendingBanner(),
                const SizedBox(height: 14),
              ],
              tiles,
              const SizedBox(height: 14),
              actions,
              const SizedBox(height: 14),
              _buildQueueInfo(),
              if (_preloadStatus == 'in_progress' ||
                  _preloadStatus == 'ready' ||
                  _preloadStatus == 'failed') ...[
                const SizedBox(height: 10),
                _buildPreloadStatus(),
              ],
              const SizedBox(height: 14),
              sortTabs,
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: roleFilterButton),
                  const SizedBox(width: 10),
                  Expanded(child: hiddenButton),
                ],
              ),
              const SizedBox(height: 14),
              playersCard,
            ],
          ),
        ),
      ],
    );
  }
}
