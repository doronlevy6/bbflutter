import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;

import '../../config/theme.dart';
import '../../services/api_service.dart';

class MyWalletPage extends StatefulWidget {
  @override
  State<MyWalletPage> createState() => _MyWalletPageState();
}

class _MyWalletPageState extends State<MyWalletPage> {
  final ApiService _apiService = ApiService();

  bool _loading = true;
  bool _refreshing = false;
  bool _fromCache = false;
  bool _isHebrew = false;
  String _filter = 'all';
  String? _errorMessage;
  String? _username;
  int? _teamId;
  String? _lastServerRefreshAt;
  Map<String, dynamic>? _data;

  IO.Socket? _socket;
  Timer? _timer;
  DateTime? _lastLiveRefreshAt;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    final prefs = await SharedPreferences.getInstance();
    final username = prefs.getString('user');
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    final teamId = prefs.getInt('team_id');

    if (!mounted) return;
    setState(() {
      _username = username;
      _isHebrew = isHebrew;
      _teamId = teamId;
    });

    await _loadData();
    _startRealtimeUpdates();
  }

  void _startRealtimeUpdates() {
    final teamId = _teamId;
    if (teamId == null) return;

    _socket?.dispose();
    final socket = IO.io(_apiService.apiUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
    });
    _socket = socket;

    socket.on('connect', (_) {
      socket.emit('joinTeam', {'team_id': teamId});
    });

    socket.on('financeSummaryUpdated', (payload) {
      if (!_belongsToCurrentTeam(payload)) return;
      _refreshLive();
    });

    socket.connect();

    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 40), (_) {
      _refreshLive();
    });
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

  Future<void> _refreshLive() async {
    final now = DateTime.now();
    if (_lastLiveRefreshAt != null &&
        now.difference(_lastLiveRefreshAt!) < const Duration(seconds: 1)) {
      return;
    }
    _lastLiveRefreshAt = now;
    await _loadData(preferCache: false);
  }

  Future<void> _loadData({bool preferCache = true}) async {
    if (_username == null || _username!.isEmpty) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        _errorMessage = _isHebrew
            ? 'לא נמצא משתמש. התחבר מחדש.'
            : 'Missing user. Please login again.';
      });
      return;
    }

    final cacheKey = 'cache_my_wallet_${_username!}';
    final hasData = _data != null;

    if (preferCache) {
      final cached = await _apiService.getFromCacheOnly(cacheKey);
      if (cached != null && cached['success'] == true && mounted) {
        setState(() {
          _data = cached;
          _fromCache = true;
          _lastServerRefreshAt = cached['_cache_updated_at'] as String?;
          _loading = false;
          _refreshing = true;
          _errorMessage = null;
        });
      } else {
        if (!mounted) return;
        setState(() {
          _loading = !hasData;
          _refreshing = hasData;
        });
      }
    } else {
      if (!mounted) return;
      setState(() {
        _loading = !hasData;
        _refreshing = hasData;
      });
    }

    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      Map<String, dynamic> response = await _apiService.getWithCache(
        'finance/my-financials?ts=$ts',
        cacheKey: cacheKey,
      );
      if (response['success'] != true) {
        // Backward compatibility when backend is not deployed yet.
        response = await _apiService.getWithCache(
          'finance/player-financials/${_username!}?ts=$ts',
          cacheKey: cacheKey,
        );
      }
      if (!mounted) return;
      if (response['success'] == true) {
        setState(() {
          _data = response;
          _fromCache = response['_cached'] == true;
          _lastServerRefreshAt = response['_cache_updated_at'] as String?;
          _errorMessage = null;
        });
      } else if (_data == null) {
        setState(() {
          _errorMessage = response['message']?.toString() ?? 'Failed to load';
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (_data == null) {
        setState(() {
          _errorMessage = _isHebrew
              ? 'אין נתונים מקומיים כרגע. התחבר עם אינטרנט לפחות פעם אחת.'
              : 'No cached data yet. Open once with internet connection.';
        });
      }
    } finally {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
      });
    }
  }

  String _fmtDate(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final d = parsed.toLocal();
    final two = (int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  String _fmtDateOnly(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final d = parsed.toLocal();
    final two = (int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year}';
  }

  @override
  void dispose() {
    if (_teamId != null) {
      _socket?.emit('leaveTeam', {'team_id': _teamId});
    }
    _timer?.cancel();
    _socket?.dispose();
    super.dispose();
  }

  // ---------- UI helpers (visual only) ----------

  static const Color _tabTrack = Color(0xFFE6ECE8);
  static const Color _gameIconBg = Color(0xFFFFF3E0);
  static const Color _gameIconFg = Color(0xFFC26A00);
  static const Color _rowDivider = Color(0xFFEDF2EE);

  /// Forces left-to-right for numbers with signs / currency so they never flip.
  Widget _ltr(Widget child) =>
      Directionality(textDirection: TextDirection.ltr, child: child);

  Widget _iconCircle(IconData icon, Color bg, Color fg, {double size = 42}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Icon(icon, color: fg, size: size * 0.5),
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

  Widget _tab(String id, String label) {
    final selected = _filter == id;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Material(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _filter = id),
            child: SizedBox(
              height: 46,
              child: Center(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: selected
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

  Widget _infoRow({
    required IconData icon,
    required Color iconBg,
    required Color iconFg,
    required String label,
    required Widget value,
  }) {
    return Row(
      children: [
        _iconCircle(icon, iconBg, iconFg, size: 40),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  color: AppTheme.textSecondary,
                ),
              ),
              value,
            ],
          ),
        ),
      ],
    );
  }

  Widget _historyRow(Map<String, dynamic> item, {required bool isLast}) {
    final amount = (item['amount'] as num?)?.toInt() ?? 0;
    final isPlus = amount >= 0;
    final isPayment = item['type'] == 'payment';
    return Container(
      constraints: const BoxConstraints(minHeight: 68),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: _rowDivider)),
      ),
      child: Row(
        children: [
          _iconCircle(
            isPayment ? Icons.payments_outlined : Icons.sports_basketball,
            isPayment ? AppTheme.mintTint : _gameIconBg,
            isPayment ? AppTheme.primaryGreen : _gameIconFg,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item['desc']?.toString() ?? '',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _fmtDate(item['date']?.toString() ?? ''),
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
              '${isPlus ? '+' : ''}$amount₪',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: isPlus ? AppTheme.primaryGreen : AppTheme.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textDir = _isHebrew ? TextDirection.rtl : TextDirection.ltr;

    if (_loading) {
      return Directionality(
        textDirection: textDir,
        child: const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    if (_errorMessage != null && _data == null) {
      return Directionality(
        textDirection: textDir,
        child: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.orange.shade700,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final payload = _data ?? <String, dynamic>{};
    final balance = payload['balance'] as int? ?? 0;
    final totalPaid = payload['totalPaid'] as int? ?? 0;
    final totalCost = payload['totalCost'] as int? ?? 0;
    final gamesPlayed = payload['gamesPlayed'] as int? ?? 0;
    final gamesEquivalent = payload['gamesEquivalent'] as int? ?? 0;
    final remainder = payload['remainder'] as int? ?? 0;
    final lastPaymentAmount = payload['lastPaymentAmount'] as int?;
    final lastPaymentDate = payload['lastPaymentDate']?.toString();
    final history = payload['history'] as Map<String, dynamic>? ?? {};
    final games = history['games'] as List<dynamic>? ?? [];
    final payments = history['payments'] as List<dynamic>? ?? [];

    final entries = <Map<String, dynamic>>[];
    if (_filter == 'all' || _filter == 'games') {
      for (final g in games) {
        entries.add({
          'type': 'game',
          'date': g['date'],
          'amount': -1 * ((g['applied_cost'] as num?) ?? 0),
          'desc': _isHebrew ? 'משחק' : 'Game',
        });
      }
    }
    if (_filter == 'all' || _filter == 'payments') {
      for (final p in payments) {
        entries.add({
          'type': 'payment',
          'date': p['date'],
          'amount': p['amount'],
          'desc':
              _isHebrew ? 'תשלום (${p['method']})' : 'Payment (${p['method']})',
        });
      }
    }
    entries.sort((a, b) =>
        DateTime.parse(b['date']).compareTo(DateTime.parse(a['date'])));

    // ----- derived display strings -----
    final balanceText = balance < 0
        ? '${_isHebrew ? 'חוב' : 'Debt'} ${-balance} ₪'
        : balance > 0
            ? '${_isHebrew ? 'זכות' : 'Credit'} $balance ₪'
            : '0 ₪';
    final gamesStateColor =
        balance >= 0 ? AppTheme.primaryGreen : AppTheme.danger;
    final gamesSigned = '${gamesEquivalent >= 0 ? '+' : ''}$gamesEquivalent';
    final remainderText =
        remainder == 0 ? '' : '| ${remainder > 0 ? '+' : ''}$remainder₪';

    final hasLastPayment = lastPaymentAmount != null &&
        lastPaymentDate != null &&
        lastPaymentDate.isNotEmpty;
    final lastPaymentValue = hasLastPayment
        ? '$lastPaymentAmount₪ • ${_fmtDateOnly(lastPaymentDate)}'
        : (_isHebrew ? 'אין' : 'None');

    final updatedText = _lastServerRefreshAt == null
        ? null
        : (_isHebrew
            ? 'עודכן: ${_fmtDate(_lastServerRefreshAt!)}'
            : 'Updated: ${_fmtDate(_lastServerRefreshAt!)}');
    final syncPillText = _fromCache
        ? updatedText
        : (updatedText == null
            ? null
            : '${_isHebrew ? 'מסונכרן' : 'Synced'} · $updatedText');

    // ----- balance header -----
    final header = Container(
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
              const Icon(Icons.account_balance_wallet,
                  size: 20, color: Colors.white70),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _username ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.mintTint,
                  ),
                ),
              ),
              if (_refreshing) ...[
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
            _isHebrew ? 'יתרה' : 'Balance',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTheme.mintTint,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              balanceText,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 44,
                height: 1.1,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          if (syncPillText != null) ...[
            const SizedBox(height: 12),
            _pill(syncPillText),
          ],
          if (_fromCache) ...[
            const SizedBox(height: 8),
            _pill(
              _isHebrew ? 'מוצג מהקאש המקומי' : 'Showing local cached data',
              bg: Colors.white,
              fg: Colors.orange.shade800,
            ),
          ],
        ],
      ),
    );

    // ----- summary tiles -----
    final tiles = IntrinsicHeight(
      child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statTile(
          _isHebrew ? 'שולם' : 'Paid',
          _statValue('$totalPaid ₪'),
        ),
        const SizedBox(width: 10),
        _statTile(
          _isHebrew ? 'חיובים' : 'Charged',
          _statValue('$totalCost ₪', color: AppTheme.danger),
        ),
        const SizedBox(width: 10),
        _statTile(
          _isHebrew ? 'משחקים' : 'Games',
          _statValue('$gamesPlayed'),
        ),
      ],
      ),
    );

    // ----- last payment + games state card -----
    final infoCard = Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Column(
        children: [
          _infoRow(
            icon: Icons.event_available_outlined,
            iconBg: AppTheme.mintTint,
            iconFg: AppTheme.primaryGreen,
            label: _isHebrew ? 'תשלום אחרון' : 'Last payment',
            value: _ltr(
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: hasLastPayment
                    ? Text(
                        lastPaymentValue,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      )
                    : Directionality(
                        textDirection: textDir,
                        child: Text(
                          lastPaymentValue,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: _rowDivider),
          ),
          _infoRow(
            icon: Icons.insights,
            iconBg: gamesStateColor.withValues(alpha: 0.12),
            iconFg: gamesStateColor,
            label: _isHebrew ? 'מצב משחקים' : 'Games state',
            value: Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ltr(Text(
                  gamesSigned,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: gamesStateColor,
                  ),
                )),
                Text(
                  _isHebrew ? 'משחקים' : 'games',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: gamesStateColor,
                  ),
                ),
                if (remainderText.isNotEmpty)
                  _ltr(Text(
                    remainderText,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: gamesStateColor,
                    ),
                  )),
              ],
            ),
          ),
        ],
      ),
    );

    // ----- segmented tabs -----
    final tabs = Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _tabTrack,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          _tab('all', _isHebrew ? 'הכל' : 'All'),
          const SizedBox(width: 4),
          _tab('games', _isHebrew ? 'משחקים' : 'Games'),
          const SizedBox(width: 4),
          _tab('payments', _isHebrew ? 'תשלומים' : 'Payments'),
        ],
      ),
    );

    // ----- history card -----
    final Widget historyCard = Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: entries.isEmpty
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
              child: Column(
                children: [
                  _iconCircle(
                    Icons.receipt_long_outlined,
                    AppTheme.mintTint,
                    AppTheme.primaryGreen,
                    size: 56,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _isHebrew ? 'אין היסטוריה להצגה' : 'No history found',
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
                for (var i = 0; i < entries.length; i++)
                  _historyRow(entries[i], isLast: i == entries.length - 1),
              ],
            ),
    );

    return Directionality(
      textDirection: textDir,
      child: Scaffold(
        backgroundColor: AppTheme.backgroundLight,
        body: Stack(
          children: [
            AppTheme.background(),
            RefreshIndicator(
              onRefresh: () => _loadData(preferCache: false),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                children: [
                  header,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        tiles,
                        const SizedBox(height: 14),
                        infoCard,
                        const SizedBox(height: 14),
                        tabs,
                        const SizedBox(height: 14),
                        historyCard,
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
