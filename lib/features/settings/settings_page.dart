// lib/settings_page.dart

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../config/theme.dart';
import '../../services/api_service.dart';
import '../../services/text_scale.dart';

class SettingsPage extends StatefulWidget {
  @override
  _SettingsPageState createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String _selectedSport = 'bb';
  bool _isHebrew = false;
  bool accessDenied = false;
  bool _accessChecked = false;
  bool _didLoadPlayersOnce = false;
  final TextEditingController _costController = TextEditingController();
  final TextEditingController _hallCostController = TextEditingController();
  Map<String, dynamic> _hallSettings = {};
  final ApiService apiService = ApiService();
  bool _isLoading = false;
  bool _teamSettingsCached = false;
  static const String _appVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: 'dev');
  static const String _deployedAtRaw =
      String.fromEnvironment('DEPLOYED_AT', defaultValue: '');
  static const String _buildGitSha =
      String.fromEnvironment('BUILD_GIT_SHA', defaultValue: '');

  @override
  void initState() {
    super.initState();
    _initializeAccess();
  }

  @override
  void dispose() {
    _costController.dispose();
    _hallCostController.dispose();
    super.dispose();
  }

  Future<void> _initializeAccess() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final isAdmin = prefs.getBool('is_admin') ?? false;

    if (!isAdmin) {
      if (!mounted) return;
      setState(() {
        accessDenied = true;
        _accessChecked = true;
        _isHebrew = prefs.getBool('isHebrew') ?? false;
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      accessDenied = false;
      _accessChecked = true;
    });
    _loadSettings();
    _loadTeamSettings();
    _loadHallSettings();
    if (!_didLoadPlayersOnce) {
      _didLoadPlayersOnce = true;
      _loadPlayers();
    }
  }

  Future<void> _loadSettings() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    setState(() {
      String storedSport = prefs.getString('team_type') ?? 'bb';
      if (storedSport != 'bb' && storedSport != 'fb') {
        storedSport = 'bb';
      }
      _selectedSport = storedSport;
      _isHebrew = prefs.getBool('isHebrew') ?? false;
    });
  }

  Future<void> _loadTeamSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final teamId = prefs.getInt('team_id');
      final cacheKey = teamId == null
          ? 'cache_team_settings'
          : 'cache_team_settings_$teamId';
      final response = await apiService.getWithCache(
        'finance/team-settings',
        cacheKey: cacheKey,
      );
      if (response['success'] == true) {
        setState(() {
          _costController.text = response['defaultGameCost'].toString();
          _teamSettingsCached = response['_cached'] == true;
        });
      }
    } catch (e) {
      print('Error loading team settings: $e');
    }
  }

  Future<void> _loadHallSettings() async {
    try {
      final response = await apiService.get('finance/hall/summary');
      if (response['success'] == true) {
        final settings = Map<String, dynamic>.from(response['settings'] ?? {});
        setState(() {
          _hallSettings = settings;
          _hallCostController.text =
              (settings['default_game_cost'] ?? 200).toString();
        });
      }
    } catch (e) {
      print('Error loading hall settings: $e');
    }
  }

  Future<void> _saveSettings() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('team_type', _selectedSport);
    await prefs.setBool('isHebrew', _isHebrew);
  }

  Future<void> _saveCost() async {
    int cost = int.tryParse(_costController.text) ?? 0;

    setState(() => _isLoading = true);
    try {
      final response = await apiService.putQueued(
          'finance/update-team-settings', {'default_game_cost': cost});
      if (response['success']) {
        final queued = response['queued'] == true;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(queued
                ? _t('נשמר ללא חיבור. יסונכרן כשיהיה אינטרנט.',
                    'Saved offline. Will sync when online.')
                : _t('העלות עודכנה', 'Cost updated')),
            backgroundColor: queued ? AppTheme.warning : AppTheme.primaryGreen));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(response['message']),
            backgroundColor: AppTheme.danger));
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_t('שגיאה: $e', 'Error: $e')),
          backgroundColor: AppTheme.danger));
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _saveHallCost() async {
    final cost = int.tryParse(_hallCostController.text.trim()) ?? 200;

    setState(() => _isLoading = true);
    try {
      final response = await apiService.putQueued('finance/hall/settings', {
        'default_game_cost': cost,
        'tracking_start_date':
            _hallSettings['tracking_start_date']?.toString() ?? '2025-10-05',
        'opening_note': _hallSettings['opening_note']?.toString() ?? '',
      });
      if (response['success'] == true) {
        final queued = response['queued'] == true;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(queued
                ? _t('נשמר ללא חיבור. יסונכרן כשיהיה אינטרנט.',
                    'Saved offline. Will sync when online.')
                : _t('עלות האולם עודכנה', 'Hall cost updated')),
            backgroundColor: queued ? AppTheme.warning : AppTheme.primaryGreen));
        if (!queued) await _loadHallSettings();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                response['message'] ?? _t('השמירה נכשלה', 'Save failed')),
            backgroundColor: AppTheme.danger));
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_t('שגיאה: $e', 'Error: $e')),
          backgroundColor: AppTheme.danger));
    } finally {
      setState(() => _isLoading = false);
    }
  }

  String _formatDeployedAt() {
    if (_deployedAtRaw.isEmpty) {
      return _t('לא זמין (גרסת פיתוח מקומית)', 'Not available (local/dev build)');
    }
    final parsed = DateTime.tryParse(_deployedAtRaw);
    if (parsed == null) {
      return _deployedAtRaw;
    }
    final local = parsed.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  // ---------- UI helpers (visual only) ----------

  static const Color _trackColor = Color(0xFFE6ECE8);
  static const Color _rowDivider = Color(0xFFEDF2EE);

  String _t(String he, String en) => _isHebrew ? he : en;

  TextDirection get _dir => _isHebrew ? TextDirection.rtl : TextDirection.ltr;

  Widget _iconCircle(IconData icon,
      {Color bg = AppTheme.mintTint,
      Color fg = AppTheme.primaryGreen,
      double size = 40}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Icon(icon, color: fg, size: size * 0.5),
    );
  }

  /// White rounded section card with a bold title (and optional icon).
  Widget _sectionCard({
    String? title,
    IconData? icon,
    String? subtitle,
    required List<Widget> children,
    EdgeInsetsGeometry padding = const EdgeInsets.all(18),
  }) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Row(
              children: [
                if (icon != null) ...[
                  _iconCircle(icon, size: 40),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          if (subtitle != null) ...[
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 15,
                height: 1.4,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
          if (title != null) const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  /// Large two-option segmented control (same look as the wallet tabs).
  Widget _segmented<T>({
    required List<MapEntry<T, String>> options,
    required T selected,
    required void Function(T) onChanged,
    List<IconData?>? icons,
  }) {
    return Container(
      height: 56,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _trackColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          for (int i = 0; i < options.length; i++)
            Expanded(
              child: Semantics(
                button: true,
                selected: options[i].key == selected,
                label: options[i].value,
                child: Material(
                  color: options[i].key == selected
                      ? Colors.white
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => onChanged(options[i].key),
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icons != null && icons[i] != null) ...[
                            Icon(
                              icons[i],
                              size: 20,
                              color: options[i].key == selected
                                  ? AppTheme.primaryGreen
                                  : AppTheme.textSecondary,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              options[i].value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: options[i].key == selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: options[i].key == selected
                                    ? AppTheme.primaryGreen
                                    : AppTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _primaryButton({
    required String label,
    required VoidCallback? onPressed,
    required bool loading,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: loading
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                    strokeWidth: 2.4, color: Colors.white),
              )
            : Text(label, style: const TextStyle(fontSize: 17)),
      ),
    );
  }

  Widget _versionRow(String label, String value, {bool isLast = false}) {
    return Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: _rowDivider)),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: SelectableText(
                value,
                textAlign: _isHebrew ? TextAlign.left : TextAlign.right,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_accessChecked) {
      return Center(child: CircularProgressIndicator());
    }

    if (accessDenied) {
      // Text size is for everyone, even without admin access.
      return Directionality(
        textDirection: _dir,
        child: Stack(
          children: [
            AppTheme.background(),
            SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionCard(children: [TextSizeControl()]),
                  _sectionCard(
                    children: [
                      Column(
                        children: [
                          const SizedBox(height: 8),
                          _iconCircle(Icons.lock_outline,
                              bg: const Color(0xFFFDECEA),
                              fg: AppTheme.danger,
                              size: 64),
                          const SizedBox(height: 14),
                          Text(
                            _t('אין הרשאת גישה', 'Access Denied'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.danger,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _t('ההגדרות זמינות למנהלים בלבד.',
                                'Settings are available to admins only.'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 15,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Directionality(
      textDirection: _dir,
      child: Stack(
        children: [
          AppTheme.background(),
          SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1. Text size (always first)
                _sectionCard(children: [TextSizeControl()]),

                // 2. App version (moved up so it is easy to find)
                _sectionCard(
                  title: _t('גרסת האפליקציה', 'App version'),
                  icon: Icons.info_outline,
                  children: [
                    _versionRow(_t('גרסה', 'Version'), _appVersion,
                        isLast: false),
                    _versionRow(
                      _t('פריסה אחרונה', 'Last Deploy'),
                      _formatDeployedAt(),
                      isLast: _buildGitSha.isEmpty,
                    ),
                    if (_buildGitSha.isNotEmpty)
                      _versionRow(_t('מזהה בנייה', 'Build SHA'), _buildGitSha,
                          isLast: true),
                  ],
                ),

                // 3. Language
                _sectionCard(
                  title: _t('שפה', 'Language'),
                  icon: Icons.language,
                  children: [
                    _segmented<bool>(
                      options: [
                        MapEntry(true, 'עברית'),
                        MapEntry(false, 'English'),
                      ],
                      selected: _isHebrew,
                      onChanged: (value) {
                        setState(() {
                          _isHebrew = value;
                        });
                        _saveSettings();
                      },
                    ),
                  ],
                ),

                // 4. Sport type
                _sectionCard(
                  title: _t('סוג קבוצה', 'Team sport type'),
                  icon: Icons.sports,
                  children: [
                    _segmented<String>(
                      options: [
                        MapEntry('bb', _t('כדורסל', 'Basketball')),
                        MapEntry('fb', _t('כדורגל', 'Football')),
                      ],
                      icons: const [
                        Icons.sports_basketball,
                        Icons.sports_soccer,
                      ],
                      selected: _selectedSport,
                      onChanged: (value) {
                        setState(() {
                          _selectedSport = value;
                        });
                        _saveSettings();
                      },
                    ),
                  ],
                ),

                // 5. Default game cost
                _sectionCard(
                  title: _t('עלות משחק ברירת מחדל', 'Default game cost'),
                  icon: Icons.payments_outlined,
                  subtitle: _t('סכום לכל שחקן עבור כל משחק',
                      'Amount per player per game'),
                  children: [
                    if (_teamSettingsCached)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          _t('מוצגים נתונים שמורים (ללא חיבור)',
                              'Showing cached data (offline)'),
                          style: const TextStyle(
                              color: AppTheme.warning,
                              fontSize: 14,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    TextField(
                      controller: _costController,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 17),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.attach_money),
                        labelText: _t('עלות', 'Cost'),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _primaryButton(
                      label: _t('שמירת עלות', 'Save Cost'),
                      onPressed: _isLoading ? null : _saveCost,
                      loading: _isLoading,
                    ),
                  ],
                ),

                // 6. Default hall cost
                _sectionCard(
                  title: _t('עלות אולם ברירת מחדל', 'Default hall cost'),
                  icon: Icons.home_work_outlined,
                  subtitle: _t('הסכום שמשולם לאולם עבור כל משחק',
                      'Amount paid to the hall per game'),
                  children: [
                    TextField(
                      controller: _hallCostController,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 17),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.home_work),
                        labelText: _t('עלות אולם', 'Hall Cost'),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _primaryButton(
                      label: _t('שמירת עלות אולם', 'Save Hall Cost'),
                      onPressed: _isLoading ? null : _saveHallCost,
                      loading: _isLoading,
                    ),
                  ],
                ),

                // 7. Player cost overrides
                _sectionCard(
                  title: _t('עלויות מותאמות לשחקנים', 'Player cost overrides'),
                  icon: Icons.group_outlined,
                  subtitle: _t(
                      'קביעת עלות משחק ייחודית לשחקן (גוברת על ברירת המחדל). השאר ריק או 0 כדי להשתמש בברירת המחדל.',
                      'Set specific game cost for individual players (overrides default). Leave empty/0 to use default.'),
                  children: [
                    _isLoadingPlayers
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 20),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        : _buildPlayersTable(),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Players Management Logic
  List<dynamic> _players = [];
  bool _isLoadingPlayers = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_accessChecked && !accessDenied && !_didLoadPlayersOnce) {
      _didLoadPlayersOnce = true;
      _loadPlayers();
    }
  }

  Future<void> _loadPlayers() async {
    setState(() => _isLoadingPlayers = true);
    try {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      final teamId = prefs.getInt('team_id');
      if (teamId == null) {
        return;
      }
      final response = await apiService.getWithCache(
        'finance/team-financial-summary/$teamId',
        cacheKey: 'cache_team_summary_$teamId',
      );

      if (response['success'] == true) {
        setState(() {
          _players = response['summary'];
          // Note: team-financial-summary returns {username, balance, debt, paid}
          // It DOES NOT currently return 'custom_game_cost'.
          // We need to update the backend or use a different endpoint.
          // For now, let's assume we update backend to include it.
        });
      }
    } catch (e) {
      print('Error loading players: $e');
    } finally {
      if (mounted) setState(() => _isLoadingPlayers = false);
    }
  }

  Widget _buildPlayersTable() {
    if (_players.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          _t('אין שחקנים להצגה', 'No players to show'),
          style: const TextStyle(fontSize: 16, color: AppTheme.textSecondary),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int index = 0; index < _players.length; index++)
            _buildPlayerRow(_players[index], isLast: index == _players.length - 1),
        ],
      ),
    );
  }

  Widget _buildPlayerRow(dynamic player, {required bool isLast}) {
    final username = player['username'];
    // Placeholder for custom cost until backend is updated
    final customCost = player['custom_game_cost'] ?? '';
    final hasCustom = customCost.toString().isNotEmpty;

    return InkWell(
      onTap: () => _showEditCostDialog(username, customCost),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
        decoration: BoxDecoration(
          border: isLast
              ? null
              : const Border(bottom: BorderSide(color: _rowDivider)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                username.toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: hasCustom ? AppTheme.mintTint : AppTheme.surfaceMuted,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                hasCustom
                    ? customCost.toString()
                    : _t('ברירת מחדל', 'Default'),
                maxLines: 1,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: hasCustom
                      ? AppTheme.primaryGreen
                      : AppTheme.textSecondary,
                ),
              ),
            ),
            IconButton(
              tooltip: _t('עריכה', 'Edit'),
              icon: const Icon(Icons.edit_outlined,
                  size: 24, color: AppTheme.primaryGreen),
              onPressed: () => _showEditCostDialog(username, customCost),
            ),
          ],
        ),
      ),
    );
  }

  void _showEditCostDialog(String username, dynamic currentCost) {
    TextEditingController editController =
        TextEditingController(text: currentCost?.toString() ?? '');

    showDialog(
      context: context,
      builder: (context) => Directionality(
        textDirection: _dir,
        child: AlertDialog(
          title: Text(_t('עריכת עלות עבור $username', 'Edit Cost for $username')),
          content: TextField(
            controller: editController,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 17),
            decoration:
                InputDecoration(labelText: _t('עלות למשחק', 'Cost per game')),
          ),
          actions: [
            TextButton(
              child: Text(_t('ביטול', 'Cancel')),
              onPressed: () => Navigator.pop(context),
            ),
            ElevatedButton(
              child: Text(_t('שמירה', 'Save')),
              onPressed: () {
                _updatePlayerCost(username, editController.text);
                Navigator.pop(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _updatePlayerCost(String username, String costStr) async {
    int? cost = int.tryParse(costStr);

    try {
      final response =
          await apiService.putQueued('finance/update-user-financial-settings', {
        'username': username,
        'custom_game_cost': cost // null sends null to DB (resets to default)
      });

      if (response['success']) {
        final queued = response['queued'] == true;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(queued
                ? _t('נשמר ללא חיבור. יסונכרן כשיהיה אינטרנט.',
                    'Saved offline. Will sync when online.')
                : _t('עודכן: $username', 'Updated $username')),
            backgroundColor: queued ? AppTheme.warning : AppTheme.primaryGreen));
        _loadTeamSettings(); // Refresh
        _loadPlayers();
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_t('שגיאה: $e', 'Error: $e')),
          backgroundColor: AppTheme.danger));
    }
  }
}
