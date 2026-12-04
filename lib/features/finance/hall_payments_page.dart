import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'dart:ui' as ui;

import '../../config/theme.dart';
import '../../services/api_service.dart';

class HallPaymentsPage extends StatefulWidget {
  @override
  State<HallPaymentsPage> createState() => _HallPaymentsPageState();
}

class _HallPaymentsPageState extends State<HallPaymentsPage> {
  final ApiService _apiService = ApiService();
  final TextEditingController _paymentAmountController =
      TextEditingController();
  final TextEditingController _paymentDateController = TextEditingController();
  final TextEditingController _paymentNotesController = TextEditingController();

  bool _isHebrew = false;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _errorMessage;
  Map<String, dynamic> _summary = {};
  Map<String, dynamic> _settings = {};
  List<dynamic> _games = [];
  List<dynamic> _payments = [];
  DateTime? _rangeStart;
  DateTime? _rangeEnd;

  @override
  void initState() {
    super.initState();
    _paymentDateController.text = _dateOnly(DateTime.now().toIso8601String());
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final isHebrew = prefs.getBool('isHebrew') ?? false;
      if (mounted) setState(() => _isHebrew = isHebrew);
    } catch (_) {
      // Language falls back to English when preferences are unavailable.
    }
    if (!mounted) return;
    await _loadSummary();
  }

  @override
  void dispose() {
    _paymentAmountController.dispose();
    _paymentDateController.dispose();
    _paymentNotesController.dispose();
    super.dispose();
  }

  String _dateOnly(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      return raw.length >= 10 ? raw.substring(0, 10) : raw;
    }
    final local = parsed.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  String _money(dynamic value) {
    final amount = int.tryParse(value?.toString() ?? '0') ?? 0;
    return '$amount₪';
  }

  DateTime? _parseDateOnly(String? raw) {
    final date = _dateOnly(raw);
    if (date.isEmpty) return null;
    return DateTime.tryParse(date);
  }

  bool get _hasDateRange => _rangeStart != null || _rangeEnd != null;

  bool _isInSelectedRange(Map<String, dynamic> game) {
    final date = _parseDateOnly(game['game_date']?.toString());
    if (date == null) return false;
    if (_rangeStart != null && date.isBefore(_rangeStart!)) return false;
    if (_rangeEnd != null && date.isAfter(_rangeEnd!)) return false;
    return true;
  }

  void _showSnack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Directionality(
          textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
          child: Text(
            message,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        ),
        backgroundColor: error ? AppTheme.danger : AppTheme.primaryGreen,
      ),
    );
  }

  Future<void> _loadSummary() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final response = await _apiService.get('finance/hall/summary');
      if (response['success'] == true) {
        setState(() {
          _settings = Map<String, dynamic>.from(response['settings'] ?? {});
          _summary = Map<String, dynamic>.from(response['summary'] ?? {});
          _games = List<dynamic>.from(response['games'] ?? []);
          _payments = List<dynamic>.from(response['payments'] ?? []);
          _isLoading = false;
        });
      } else {
        setState(() {
          _errorMessage = response['message']?.toString() ??
              (_isHebrew ? 'הטעינה נכשלה' : 'Failed to load');
          _isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = _isHebrew
            ? 'שגיאה בטעינת תשלומי האולם: $e'
            : 'Error loading Hall Payments: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _addPayment() async {
    final amount = int.tryParse(_paymentAmountController.text.trim()) ?? 0;
    if (amount <= 0) {
      _showSnack(
          _isHebrew
              ? 'סכום התשלום חייב להיות חיובי'
              : 'Payment amount must be positive',
          error: true);
      return;
    }

    setState(() => _isSaving = true);
    try {
      final response = await _apiService.postQueued('finance/hall/payments', {
        'amount': amount,
        'date': _paymentDateController.text.trim(),
        'notes': _paymentNotesController.text.trim(),
      });
      if (response['success'] == true) {
        _showSnack(response['queued'] == true
            ? (_isHebrew
                ? 'נשמר במצב לא מקוון. יסונכרן מאוחר יותר.'
                : 'Saved offline. Will sync later.')
            : (_isHebrew ? 'תשלום האולם נוסף' : 'Hall payment added'));
        if (response['queued'] != true) {
          _paymentAmountController.clear();
          _paymentNotesController.clear();
          await _loadSummary();
        }
      } else {
        _showSnack(
            response['message']?.toString() ??
                (_isHebrew ? 'התשלום נכשל' : 'Payment failed'),
            error: true);
      }
    } catch (e) {
      _showSnack(
          _isHebrew
              ? 'שגיאה בהוספת התשלום: $e'
              : 'Error adding payment: $e',
          error: true);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _deletePayment(dynamic paymentId) async {
    setState(() => _isSaving = true);
    try {
      final response =
          await _apiService.deleteQueued('finance/hall/payments/$paymentId');
      if (response['success'] == true) {
        _showSnack(response['queued'] == true
            ? (_isHebrew
                ? 'המחיקה נשמרה ותבוצע מאוחר יותר'
                : 'Delete queued for later')
            : (_isHebrew ? 'התשלום נמחק' : 'Payment deleted'));
        if (response['queued'] != true) await _loadSummary();
      } else {
        _showSnack(
            response['message']?.toString() ??
                (_isHebrew ? 'המחיקה נכשלה' : 'Delete failed'),
            error: true);
      }
    } catch (e) {
      _showSnack(
          _isHebrew
              ? 'שגיאה במחיקת התשלום: $e'
              : 'Error deleting payment: $e',
          error: true);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  int _intValue(dynamic value) {
    return int.tryParse(value?.toString() ?? '0') ?? 0;
  }

  List<Map<String, dynamic>> _unpaidGames() {
    return _gamesWithPaymentStatus()
        .where((game) => game['_is_paid'] != true)
        .toList();
  }

  List<Map<String, dynamic>> _gamesWithPaymentStatus() {
    var remainingPaid = _intValue(_summary['totalPaid']);
    final games = <Map<String, dynamic>>[];

    for (final raw in _games) {
      final game = Map<String, dynamic>.from(raw as Map);
      final cost = _intValue(game['cost']);
      final isPaid = remainingPaid >= cost;
      if (isPaid) remainingPaid -= cost;
      game['_is_paid'] = isPaid;
      games.add(game);
    }

    return games;
  }

  List<Map<String, dynamic>> _visibleGamesForRange() {
    final games = _hasDateRange
        ? _gamesWithPaymentStatus().where(_isInSelectedRange).toList()
        : _unpaidGames();
    return games;
  }

  String _selectedRangeText() {
    if (!_hasDateRange) {
      return _isHebrew
          ? 'כל המשחקים הפתוחים שלא שולמו'
          : 'All open unpaid games';
    }
    final start = _rangeStart == null
        ? (_isHebrew ? 'התחלה' : 'Start')
        : _dateOnly(_rangeStart!.toIso8601String());
    final end = _rangeEnd == null
        ? (_isHebrew ? 'היום' : 'Today')
        : _dateOnly(_rangeEnd!.toIso8601String());
    return '$start - $end';
  }

  Future<void> _pickRangeDate({required bool isStart}) async {
    final now = DateTime.now();
    final current = isStart ? _rangeStart : _rangeEnd;
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked == null) return;

    setState(() {
      if (isStart) {
        _rangeStart = DateTime(picked.year, picked.month, picked.day);
        if (_rangeEnd != null && _rangeEnd!.isBefore(_rangeStart!)) {
          _rangeEnd = _rangeStart;
        }
      } else {
        _rangeEnd = DateTime(picked.year, picked.month, picked.day);
        if (_rangeStart != null && _rangeStart!.isAfter(_rangeEnd!)) {
          _rangeStart = _rangeEnd;
        }
      }
    });
  }

  void _clearDateRange() {
    setState(() {
      _rangeStart = null;
      _rangeEnd = null;
    });
  }

  List<Map<String, dynamic>> _paymentsWithCoverage() {
    final gameCosts = _games
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .map((game) => {
              ...game,
              '_remaining_cost': _intValue(game['cost']),
            })
        .toList();
    var gameIndex = 0;
    final payments = <Map<String, dynamic>>[];

    for (final raw in _payments) {
      final payment = Map<String, dynamic>.from(raw as Map);
      var amountLeft = _intValue(payment['amount']);
      String? startsFromDate;
      var coveredGames = 0;

      while (gameIndex < gameCosts.length &&
          _intValue(gameCosts[gameIndex]['_remaining_cost']) <= 0) {
        gameIndex += 1;
      }

      if (gameIndex < gameCosts.length && amountLeft > 0) {
        startsFromDate =
            _dateOnly(gameCosts[gameIndex]['game_date']?.toString());
      }

      while (gameIndex < gameCosts.length && amountLeft > 0) {
        final remainingCost =
            _intValue(gameCosts[gameIndex]['_remaining_cost']);
        final paidNow =
            amountLeft >= remainingCost ? remainingCost : amountLeft;
        amountLeft -= paidNow;
        gameCosts[gameIndex]['_remaining_cost'] = remainingCost - paidNow;

        if (_intValue(gameCosts[gameIndex]['_remaining_cost']) == 0) {
          coveredGames += 1;
          gameIndex += 1;
        }
      }

      payment['_starts_from_date'] = startsFromDate;
      payment['_covered_games'] = coveredGames;
      payment['_prepaid_amount'] = amountLeft;
      payments.add(payment);
    }

    return payments;
  }

  String _buildUnpaidDatesText() {
    final visibleGames = _visibleGamesForRange();
    final unpaidGames =
        visibleGames.where((game) => game['_is_paid'] != true).toList();
    final balance = _intValue(_summary['balance']);
    final gamesRemaining = _intValue(_summary['gamesRemaining']);
    final title = _hasDateRange
        ? 'משחקי אולם בטווח ${_selectedRangeText()}'
        : 'משחקים שלא שולמו לאולם';

    if (visibleGames.isEmpty) {
      return [
        title,
        '',
        _hasDateRange
            ? 'לא נמצאו משחקים בטווח הזה.'
            : balance > 0
                ? 'אין משחקים שלא שולמו. יש תשלום מראש לעוד $gamesRemaining משחקים.'
                : 'אין משחקים שלא שולמו.',
        'יתרה: ${_money(balance)}',
      ].join('\n');
    }

    final lines = <String>[
      title,
      '',
      ...visibleGames.map((game) {
        final date = _dateOnly(game['game_date']?.toString());
        final cost = _money(game['cost']);
        final status = game['_is_paid'] == true ? 'שולם' : 'לא שולם';
        return '• $date - $cost - $status';
      }),
      '',
      'סה"כ משחקים בטבלה: ${visibleGames.length}',
      'לא שולמו: ${unpaidGames.length}',
      _hasDateRange ? '' : 'סה"כ חוב: ${_money(balance.abs())}',
    ];

    return lines.join('\n');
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

  // ---------- UI helpers (visual only) ----------

  static const Color _rowDivider = Color(0xFFEDF2EE);
  static const Color _unpaidTint = Color(0xFFFDECEC);

  TextDirection get _textDir =>
      _isHebrew ? TextDirection.rtl : TextDirection.ltr;

  /// Forces left-to-right for numbers / currency so they never flip.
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
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  Widget _statTile(String label, String value,
      {Color color = AppTheme.textPrimary}) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: _ltr(
                Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow({
    required IconData icon,
    required Color iconBg,
    required Color iconFg,
    required String label,
    required String value,
    Color valueColor = AppTheme.textPrimary,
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
                  fontSize: 15,
                  color: AppTheme.textSecondary,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: valueColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader({
    required IconData icon,
    required String title,
    String? subtitle,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _iconCircle(icon, AppTheme.mintTint, AppTheme.primaryGreen),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 15,
                    height: 1.4,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
        backgroundColor: AppTheme.primaryGreen,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      );

  ButtonStyle _secondaryButtonStyle() => OutlinedButton.styleFrom(
        foregroundColor: AppTheme.primaryGreen,
        minimumSize: const Size.fromHeight(54),
        side: const BorderSide(color: AppTheme.outlineSoft, width: 1.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      );

  Widget _emptyState({
    required IconData icon,
    required String message,
    Color color = AppTheme.primaryGreen,
    Color bg = AppTheme.mintTint,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      child: Column(
        children: [
          _iconCircle(icon, bg, color, size: 56),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  // ---------- Share board (image copied for WhatsApp) ----------

  Widget _buildUnpaidShareBoard() {
    // The message/image sent to the hall stays in Hebrew, as before,
    // whatever language the app UI is in.
    // ignore: no_leading_underscores_for_local_identifiers
    const bool _isHebrew = true;
    final visibleGames = _visibleGamesForRange();
    final unpaidGames =
        visibleGames.where((game) => game['_is_paid'] != true).toList();
    final balance = _intValue(_summary['balance']);
    final gamesRemaining = _intValue(_summary['gamesRemaining']);
    final title = _hasDateRange
        ? (_isHebrew ? 'משחקי אולם בטווח' : 'Hall games in range')
        : visibleGames.isEmpty
            ? (_isHebrew ? 'אין משחקים שלא שולמו' : 'No unpaid games')
            : (_isHebrew ? 'משחקים שלא שולמו לאולם' : 'Unpaid hall games');
    final accent = balance < 0 ? AppTheme.danger : AppTheme.primaryGreen;

    return Directionality(
      textDirection: _textDir,
      child: Container(
        width: 520,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppTheme.mintTint, Colors.white],
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
          ),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppTheme.outlineSoft),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.home_work, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (_hasDateRange)
                        _ltr(
                          Text(
                            _selectedRangeText(),
                            style: const TextStyle(
                              fontSize: 15,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (visibleGames.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.mintTint,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AppTheme.primaryGreen.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  _hasDateRange
                      ? (_isHebrew
                          ? 'לא נמצאו משחקים בטווח הזה.'
                          : 'No games found in this range.')
                      : balance > 0
                          ? (_isHebrew
                              ? 'הכול שולם. יש תשלום מראש לעוד $gamesRemaining משחקים.'
                              : 'Everything is paid. Prepaid for $gamesRemaining more games.')
                          : (_isHebrew
                              ? 'הכול שולם עד עכשיו.'
                              : 'Everything is paid so far.'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primaryDark,
                  ),
                ),
              )
            else
              Column(
                children: visibleGames.map((game) {
                  final index = visibleGames.indexOf(game) + 1;
                  final isPaid = game['_is_paid'] == true;
                  final color =
                      isPaid ? AppTheme.primaryGreen : AppTheme.danger;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppTheme.outlineSoft),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '$index',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _dateOnly(game['game_date']?.toString()),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: isPaid ? AppTheme.mintTint : _unpaidTint,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            isPaid
                                ? (_isHebrew ? 'שולם' : 'Paid')
                                : (_isHebrew ? 'לא שולם' : 'Unpaid'),
                            style: TextStyle(
                              color: color,
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _ltr(
                          Text(
                            _money(game['cost']),
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: color,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            const SizedBox(height: 10),
            const Divider(color: AppTheme.outlineSoft),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _isHebrew ? 'סה"כ משחקים' : 'Total games',
                    style: const TextStyle(
                      fontSize: 16,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
                Text(
                  '${visibleGames.length}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_hasDateRange)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _isHebrew ? 'מתוכם לא שולמו' : 'Of which unpaid',
                      style: const TextStyle(
                        fontSize: 16,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    '${unpaidGames.length}',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 17),
                  ),
                ],
              ),
            if (_hasDateRange) const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    balance < 0
                        ? (_isHebrew ? 'סה"כ חוב' : 'Total debt')
                        : (_isHebrew ? 'יתרה' : 'Balance'),
                    style: const TextStyle(
                      fontSize: 16,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
                _ltr(
                  Text(
                    _money(balance.abs()),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                      color: accent,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showShareUnpaidDialog() async {
    final boardKey = GlobalKey();
    final fallbackText = _buildUnpaidDatesText();

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: _textDir,
        child: Dialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      _iconCircle(Icons.share_outlined, AppTheme.mintTint,
                          AppTheme.primaryGreen),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _isHebrew
                              ? 'שיתוף משחקים שלא שולמו'
                              : 'Share unpaid games',
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Flexible(
                    child: SingleChildScrollView(
                      child: RepaintBoundary(
                        key: boardKey,
                        child: _buildUnpaidShareBoard(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () async {
                      final pngBytes = await _captureCardPng(boardKey);
                      final imageCopied = pngBytes != null
                          ? await _copyImageToClipboard(pngBytes, fallbackText)
                          : false;

                      if (!imageCopied) {
                        await Clipboard.setData(
                            ClipboardData(text: fallbackText));
                      }
                      if (!mounted) return;
                      if (Navigator.of(dialogContext).canPop()) {
                        Navigator.pop(dialogContext);
                      }
                      _showSnack(
                        imageCopied
                            ? (_isHebrew
                                ? 'התמונה הועתקה. הדביקו בוואטסאפ.'
                                : 'Image copied. Paste it in WhatsApp.')
                            : (_isHebrew
                                ? 'העתקת תמונה לא נתמכת כאן. הטקסט הועתק במקום.'
                                : 'Image copy is not supported here. Text copied instead.'),
                      );
                    },
                    icon: const Icon(Icons.copy),
                    label: Text(_isHebrew ? 'העתק תמונה' : 'Copy Image'),
                    style: _primaryButtonStyle(),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                          ClipboardData(text: fallbackText));
                      if (!mounted) return;
                      Navigator.pop(dialogContext);
                      _showSnack(_isHebrew
                          ? 'התאריכים הועתקו כטקסט. מוכן לוואטסאפ.'
                          : 'Dates copied as text. Ready for WhatsApp.');
                    },
                    icon: const Icon(Icons.text_snippet_outlined),
                    label: Text(_isHebrew ? 'העתק טקסט' : 'Copy Text'),
                    style: _secondaryButtonStyle(),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(_isHebrew ? 'סגור' : 'Close'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------- Page sections ----------

  Widget _buildHeader() {
    final balance = int.tryParse(_summary['balance']?.toString() ?? '0') ?? 0;
    final isAhead = balance >= 0;

    return Container(
      width: double.infinity,
      padding: const EdgeInsetsDirectional.fromSTEB(20, 6, 8, 24),
      decoration: const BoxDecoration(
        color: AppTheme.appBarGreen,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.home_work, size: 20, color: Colors.white70),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _isHebrew ? 'תשלומי אולם' : 'Hall Payments',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.mintTint,
                  ),
                ),
              ),
              IconButton(
                tooltip: _isHebrew ? 'רענון' : 'Refresh',
                onPressed: _isSaving ? null : _loadSummary,
                color: Colors.white,
                disabledColor: Colors.white38,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            isAhead
                ? (_isHebrew ? 'יתרה' : 'Balance')
                : (_isHebrew ? 'חוב' : 'Debt'),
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
                _money(balance.abs()),
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 44,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          isAhead
              ? _pill(_isHebrew ? 'שולם מראש' : 'Paid ahead')
              : _pill(
                  _isHebrew ? 'נדרש תשלום' : 'Need to pay',
                  bg: Colors.white,
                  fg: AppTheme.danger,
                ),
        ],
      ),
    );
  }

  Widget _buildSummary() {
    final balance = int.tryParse(_summary['balance']?.toString() ?? '0') ?? 0;
    final balanceColor = balance >= 0 ? AppTheme.primaryGreen : AppTheme.danger;
    final defaultCost = _summary['defaultGameCost'] ?? 200;
    final coveredThrough = _dateOnly(
      _summary['coveredThroughDate']?.toString(),
    );
    final nextUncovered = _dateOnly(
      _summary['nextUncoveredGameDate']?.toString(),
    );
    final coverageValue = balance >= 0
        ? '${_summary['gamesRemaining'] ?? 0}'
        : '${_summary['gamesOwed'] ?? 0}';

    final tiles = IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _statTile(
            _isHebrew ? 'שולם' : 'Paid',
            _money(_summary['totalPaid']),
            color: AppTheme.primaryGreen,
          ),
          const SizedBox(width: 10),
          _statTile(
            _isHebrew ? 'עלות משחקים' : 'Game costs',
            _money(_summary['totalGameCost']),
            color: AppTheme.textPrimary,
          ),
        ],
      ),
    );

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
            icon: Icons.insights,
            iconBg: balanceColor.withValues(alpha: 0.12),
            iconFg: balanceColor,
            label: balance >= 0
                ? (_isHebrew ? 'משחקים מכוסים' : 'Games covered')
                : (_isHebrew ? 'משחקים בחוב' : 'Games owed'),
            value: coverageValue,
            valueColor: balanceColor,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: _rowDivider),
          ),
          _infoRow(
            icon: Icons.event_available_outlined,
            iconBg: AppTheme.mintTint,
            iconFg: AppTheme.primaryGreen,
            label: _isHebrew ? 'מכוסה עד' : 'Covered through',
            value: coveredThrough.isEmpty
                ? (_isHebrew ? 'עדיין אין' : 'none yet')
                : coveredThrough,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: _rowDivider),
          ),
          _infoRow(
            icon: Icons.event_busy_outlined,
            iconBg: _unpaidTint,
            iconFg: AppTheme.danger,
            label: _isHebrew ? 'המשחק הבא שלא שולם' : 'Next unpaid game',
            value: nextUncovered.isEmpty
                ? (_isHebrew ? 'אין' : 'none')
                : nextUncovered,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: _rowDivider),
          ),
          _infoRow(
            icon: Icons.sell_outlined,
            iconBg: const Color(0xFFFFF3E0),
            iconFg: const Color(0xFFC26A00),
            label: _isHebrew ? 'מחיר ברירת מחדל למשחק' : 'Default price per game',
            value: '$defaultCost₪',
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tiles,
        const SizedBox(height: 14),
        infoCard,
      ],
    );
  }

  Widget _buildDateRangePicker() {
    final fromLabel = _rangeStart == null
        ? (_isHebrew ? 'מתאריך' : 'From date')
        : _dateOnly(_rangeStart!.toIso8601String());
    final toLabel = _rangeEnd == null
        ? (_isHebrew ? 'עד תאריך' : 'To date')
        : _dateOnly(_rangeEnd!.toIso8601String());

    final buttonStyle = OutlinedButton.styleFrom(
      foregroundColor: AppTheme.primaryGreen,
      minimumSize: const Size(0, 52),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      side: const BorderSide(color: AppTheme.outlineSoft, width: 1.4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _pickRangeDate(isStart: true),
                icon: const Icon(Icons.calendar_today, size: 20),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(fromLabel, maxLines: 1),
                ),
                style: buttonStyle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _pickRangeDate(isStart: false),
                icon: const Icon(Icons.event, size: 20),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(toLabel, maxLines: 1),
                ),
                style: buttonStyle,
              ),
            ),
          ],
        ),
        if (_hasDateRange)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton.icon(
                onPressed: _clearDateRange,
                icon: const Icon(Icons.clear, size: 20),
                label: Text(_isHebrew ? 'נקה טווח' : 'Clear range'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _gameRow(Map<String, dynamic> game, {required bool isLast}) {
    final isPaid = game['_is_paid'] == true;
    final color = isPaid ? AppTheme.primaryGreen : AppTheme.danger;
    return Container(
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: _rowDivider)),
      ),
      child: Row(
        children: [
          _iconCircle(
            isPaid ? Icons.check_circle_outline : Icons.event_busy_outlined,
            isPaid ? AppTheme.mintTint : _unpaidTint,
            color,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _dateOnly(game['game_date']?.toString()),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  game['source'] == 'saved_game'
                      ? (_isHebrew ? 'משחק שמור' : 'Saved game')
                      : (_isHebrew ? 'משחק עבר' : 'Past game'),
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _ltr(
                Text(
                  _money(game['cost']),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                isPaid
                    ? (_isHebrew ? 'שולם' : 'Paid')
                    : (_isHebrew ? 'לא שולם' : 'Unpaid'),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUnpaidGamesCard() {
    final visibleGames = _visibleGamesForRange();
    final unpaidGames =
        visibleGames.where((game) => game['_is_paid'] != true).toList();
    final balance = _intValue(_summary['balance']);
    final gamesRemaining = _intValue(_summary['gamesRemaining']);

    return Container(
      decoration: AppTheme.cardDecoration(radius: 20),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sectionHeader(
                  icon: Icons.event_note_outlined,
                  title: _hasDateRange
                      ? (_isHebrew
                          ? 'משחקים בטווח שנבחר'
                          : 'Games in Selected Range')
                      : unpaidGames.isEmpty
                          ? (_isHebrew
                              ? 'אין משחקים שלא שולמו'
                              : 'No Unpaid Games')
                          : (_isHebrew ? 'משחקים שלא שולמו' : 'Unpaid Games'),
                  subtitle: _hasDateRange
                      ? (_isHebrew
                          ? 'מוצגים התאריכים ששוחקו בטווח הזה, ואם כל אחד שולם.'
                          : 'Showing played dates in this range and whether each one is paid.')
                      : unpaidGames.isEmpty
                          ? (balance > 0
                              ? (_isHebrew
                                  ? 'הכול שולם. יש תשלום מראש לעוד $gamesRemaining משחקים.'
                                  : 'Everything is paid. You are prepaid for $gamesRemaining more games.')
                              : (_isHebrew
                                  ? 'הכול שולם בדיוק לעכשיו.'
                                  : 'Everything is paid exactly for now.'))
                          : (_isHebrew
                              ? 'התשלומים מכסים קודם את המשחקים הישנים. הרשימה היא מה שנשאר ללא תשלום.'
                              : 'Payments cover the oldest games first. This list is what remains unpaid.'),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: _showShareUnpaidDialog,
                  icon: const Icon(Icons.copy),
                  label: Text(
                    _isHebrew ? 'העתק לוואטסאפ' : 'Copy for WhatsApp',
                  ),
                  style: _primaryButtonStyle(),
                ),
                const SizedBox(height: 12),
                _buildDateRangePicker(),
              ],
            ),
          ),
          const Divider(height: 1, color: _rowDivider),
          if (visibleGames.isEmpty)
            _emptyState(
              icon: Icons.check_circle_outline,
              message: _hasDateRange
                  ? (_isHebrew
                      ? 'אין משחקים בטווח הזה'
                      : 'No games in this range')
                  : balance > 0
                      ? (_isHebrew
                          ? 'יתרה בתשלום מראש: ${_money(balance)}'
                          : 'Prepaid balance: ${_money(balance)}')
                      : (_isHebrew
                          ? 'אין חוב פתוח לאולם'
                          : 'No open hall debt'),
            )
          else
            Column(
              children: [
                for (var i = 0; i < visibleGames.length; i++)
                  _gameRow(visibleGames[i], isLast: i == visibleGames.length - 1),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildAddPayment() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(radius: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionHeader(
            icon: Icons.add_card_outlined,
            title: _isHebrew ? 'הוספת תשלום לאולם' : 'Add Hall Payment',
            subtitle: _isHebrew
                ? 'רושמים כאן רק כסף ששילמת לאולם. משחקים נספרים אוטומטית כשהם נשמרים.'
                : 'Record only money you paid to the hall. Games are counted automatically when you save them.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _paymentAmountController,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            decoration: InputDecoration(
              labelText: _isHebrew ? 'סכום' : 'Amount',
              prefixText: '₪ ',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _paymentDateController,
            style: const TextStyle(fontSize: 17),
            decoration: InputDecoration(
              labelText: _isHebrew ? 'תאריך התשלום' : 'Payment date',
              hintText: 'YYYY-MM-DD',
              suffixIcon: const Icon(Icons.calendar_today_outlined),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _paymentNotesController,
            style: const TextStyle(fontSize: 17),
            decoration: InputDecoration(
              labelText: _isHebrew ? 'הערות' : 'Notes',
              hintText: _isHebrew
                  ? 'לדוגמה: העברה לחודש הבא'
                  : 'Example: transfer for next month',
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _isSaving ? null : _addPayment,
            icon: _isSaving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.payment),
            label: Text(_isHebrew ? 'שמור תשלום' : 'Save Payment'),
            style: _primaryButtonStyle(),
          ),
        ],
      ),
    );
  }

  Widget _paymentRow(Map<String, dynamic> payment, {required bool isLast}) {
    final startsFrom = payment['_starts_from_date']?.toString() ?? '';
    final coveredGames = _intValue(payment['_covered_games']);
    final prepaidAmount = _intValue(payment['_prepaid_amount']);
    final notes = payment['notes']?.toString() ?? '';
    final gamesText = _isHebrew
        ? '$coveredGames משחקים'
        : '$coveredGames ${coveredGames == 1 ? 'game' : 'games'}';
    final prepaidText = prepaidAmount > 0
        ? (_isHebrew
            ? ' • מקדמה ${_money(prepaidAmount)}'
            : ' • prepaid ${_money(prepaidAmount)}')
        : '';

    return Container(
      constraints: const BoxConstraints(minHeight: 72),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 6, 10),
      decoration: BoxDecoration(
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: _rowDivider)),
      ),
      child: Row(
        children: [
          _iconCircle(
            Icons.payments_outlined,
            AppTheme.mintTint,
            AppTheme.primaryGreen,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _ltr(
                      Text(
                        _money(payment['amount']),
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.primaryGreen,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _dateOnly(payment['date']?.toString()),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${_isHebrew ? 'מכסה מתאריך' : 'Covers from'}: ${startsFrom.isEmpty ? '-' : startsFrom}',
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppTheme.textSecondary,
                  ),
                ),
                Text(
                  '$gamesText$prepaidText',
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppTheme.textSecondary,
                  ),
                ),
                if (notes.isNotEmpty)
                  Text(
                    notes,
                    style: const TextStyle(
                      fontSize: 15,
                      color: AppTheme.textPrimary,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: _isHebrew ? 'מחק תשלום' : 'Delete payment',
            icon: const Icon(Icons.delete_outline, color: AppTheme.danger),
            onPressed: _isSaving
                ? null
                : () => _deletePayment(
                      payment['hall_payment_id'],
                    ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentsTable() {
    final payments = _paymentsWithCoverage();

    return Container(
      decoration: AppTheme.cardDecoration(radius: 20),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: _sectionHeader(
              icon: Icons.history,
              title: _isHebrew ? 'היסטוריית תשלומים' : 'Payment History',
            ),
          ),
          const Divider(height: 1, color: _rowDivider),
          if (payments.isEmpty)
            _emptyState(
              icon: Icons.receipt_long_outlined,
              message:
                  _isHebrew ? 'עדיין אין תשלומים לאולם' : 'No hall payments yet',
            )
          else
            Column(
              children: [
                for (var i = 0; i < payments.length; i++)
                  _paymentRow(payments[i], isLast: i == payments.length - 1),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;

    if (_isLoading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_errorMessage != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _iconCircle(
                Icons.error_outline,
                _unpaidTint,
                AppTheme.danger,
                size: 56,
              ),
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.danger,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _loadSummary,
                icon: const Icon(Icons.refresh),
                label: Text(_isHebrew ? 'נסה שוב' : 'Retry'),
                style: _primaryButtonStyle().copyWith(
                  minimumSize: const WidgetStatePropertyAll(Size(160, 54)),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      final openingNote = _settings['opening_note']?.toString() ?? '';
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        children: [
          _buildHeader(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _isHebrew
                      ? 'תהליך פשוט: שומרים משחקים כרגיל, מוסיפים כאן תשלומים לאולם, ועוקבים אחרי היתרה.'
                      : 'Simple flow: save games as usual, add hall payments here, and watch the balance.',
                  style: const TextStyle(
                    fontSize: 15,
                    height: 1.4,
                    color: AppTheme.textSecondary,
                  ),
                ),
                if (openingNote.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    openingNote,
                    style: const TextStyle(
                      fontSize: 15,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                _buildSummary(),
                const SizedBox(height: 14),
                _buildUnpaidGamesCard(),
                const SizedBox(height: 14),
                _buildAddPayment(),
                const SizedBox(height: 14),
                _buildPaymentsTable(),
              ],
            ),
          ),
        ],
      );
    }

    return Directionality(
      textDirection: _textDir,
      child: Material(
        color: AppTheme.backgroundLight,
        child: Stack(
          children: [
            AppTheme.background(),
            body,
          ],
        ),
      ),
    );
  }
}
