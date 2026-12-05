import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../pages/welcome_page.dart';
import '../../pages/login_page.dart';
import '../../pages/player_management_page.dart';
import '../../pages/grade_page.dart';
import '../../pages/settings.dart';
import '../../pages/playground_page.dart';
import '../../pages/interactive_playground_page.dart';
import '../../pages/financial_summary_page.dart';
import '../../pages/hall_payments_page.dart';
import '../../pages/wallet_page.dart';
import '../../pages/scoreboard_page.dart';
import '../../pages/draw_page.dart';
import '../../pages/coach_board_page.dart';
import '../../services/api_service.dart';
import '../../config/theme.dart';

class HomePage extends StatefulWidget {
  @override
  _HomePageState createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  // Default page and title in English
  Widget _currentPage = WelcomePage();
  String _currentUsername = 'Guest';
  String _appBarTitle = 'Teams and Averages';
  String _currentPageKey = 'welcome';
  // Loaded once and refreshed after an email edit, so the drawer does not
  // rebuild its whole list on every page change.
  late Future<Map<String, String>> _userInfoFuture = _getUserInfo();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _isHebrew = false;
  bool _isAdmin = false;
  final ApiService _apiService = ApiService();
  static const String _lastPageKeyPref = 'home_last_page_key_v1';
  // Fallback only. Workspace tasks and GitHub Pages deploy pass APP_ENV explicitly.
  static const String _appEnv =
      String.fromEnvironment('APP_ENV', defaultValue: 'PROD');
  static const String _deploymentTarget =
      String.fromEnvironment('DEPLOY_TARGET', defaultValue: 'local');
  bool get _showEnvBadge => _deploymentTarget != 'github_pages';

  @override
  void initState() {
    super.initState();
    _initializeHomeState();
  }

  Future<void> _initializeHomeState() async {
    final prefs = await SharedPreferences.getInstance();
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    final isAdmin = prefs.getBool('is_admin') ?? false;
    final username = prefs.getString('user') ?? 'Guest';
    final savedPage = prefs.getString(_lastPageKeyPref) ?? 'welcome';

    if (!mounted) return;
    setState(() {
      _isHebrew = isHebrew;
      _isAdmin = isAdmin;
      _currentUsername = username;
    });
    await _setPage(savedPage, persist: false);
  }

  String _normalizePageKey(String pageKey) {
    // The old team-split screen is no longer in the menu; its users land on
    // the interactive builder.
    if (pageKey == 'playground') return 'interactive_builder';
    const adminOnlyPages = <String>{
      'player_management',
      'financial_summary',
      'hall_payments',
      'settings',
    };
    if (!_isAdmin && adminOnlyPages.contains(pageKey)) {
      return 'welcome';
    }
    return pageKey;
  }

  Widget _pageForKey(String pageKey) {
    switch (pageKey) {
      case 'login':
        return LoginPage();
      case 'grade':
        return GradePage();
      case 'wallet':
        return MyWalletPage();
      case 'playground':
        return PlayGround();
      case 'interactive_builder':
        return InteractivePlaygroundPage();
      case 'scoreboard':
        return ScoreboardPage();
      case 'player_management':
        return PlayerManagementPage();
      case 'financial_summary':
        return FinancialSummaryPage();
      case 'hall_payments':
        return HallPaymentsPage();
      case 'settings':
        return SettingsPage();
      case 'coach_board':
        return CoachBoardPage();
      case 'draw':
        return DrawPage();
      case 'welcome':
      default:
        return WelcomePage();
    }
  }

  String _titleForPageKey(String pageKey) {
    switch (pageKey) {
      case 'login':
        return _isHebrew ? 'התחברות/רישום' : 'Login';
      case 'grade':
        return _isHebrew ? 'הציונים שלי' : 'My grades';
      case 'wallet':
        return _isHebrew ? 'הארנק שלי' : 'My Wallet';
      case 'playground':
        return _isHebrew ? 'חלוקת קבוצות' : 'Team split';
      case 'interactive_builder':
        return _isHebrew ? 'בנייה אינטראקטיבית' : 'Interactive Builder';
      case 'scoreboard':
        return _isHebrew ? 'סקורבורד' : 'Scoreboard';
      case 'player_management':
        return _isHebrew ? 'ניהול שחקנים' : 'Player Management';
      case 'financial_summary':
        return _isHebrew ? 'סיכום פיננסי' : 'Financial Summary';
      case 'hall_payments':
        return _isHebrew ? 'תשלומי אולם' : 'Hall Payments';
      case 'settings':
        return _isHebrew ? 'הגדרות' : 'Settings';
      case 'coach_board':
        return _isHebrew ? 'לוח מאמן' : 'Coach Board';
      case 'draw':
        return _isHebrew ? 'הגרלה' : 'Draw';
      case 'welcome':
      default:
        return _isHebrew ? 'רשימת נרשמים' : 'Enlisted players';
    }
  }

  Future<void> _setPage(String pageKey, {bool persist = true}) async {
    final normalized = _normalizePageKey(pageKey);
    if (!mounted) return;
    setState(() {
      _currentPage = _pageForKey(normalized);
      _appBarTitle = _titleForPageKey(normalized);
      _currentPageKey = normalized;
    });
    if (persist) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastPageKeyPref, normalized);
    }
  }

  // Get user information (username and email) from SharedPreferences
  Future<Map<String, String>> _getUserInfo() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String? username = prefs.getString('user');
    String? email = prefs.getString('email');
    return {
      'username': username ?? 'Guest',
      'email': email ?? 'doron@gmail.com', //?
    };
  }

  bool _isValidEmail(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    final basicEmailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
    return basicEmailRegex.hasMatch(trimmed);
  }

  Future<void> _showEditEmailDialog(String currentEmail) async {
    final controller = TextEditingController(text: currentEmail);
    bool isSaving = false;
    String? localError;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocalState) {
            return AlertDialog(
              title: Text(_isHebrew ? 'עדכון אימייל' : 'Update Email'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: _isHebrew ? 'אימייל' : 'Email',
                      border: OutlineInputBorder(),
                      errorText: localError,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.pop(ctx),
                  child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final nextEmail = controller.text.trim();
                          if (!_isValidEmail(nextEmail)) {
                            setLocalState(() {
                              localError = _isHebrew
                                  ? 'כתובת אימייל לא תקינה'
                                  : 'Invalid email address';
                            });
                            return;
                          }

                          setLocalState(() {
                            isSaving = true;
                            localError = null;
                          });

                          final response =
                              await _apiService.updateMyEmail(nextEmail);
                          if (!mounted) return;

                          if (response['success'] == true) {
                            if (Navigator.of(ctx).canPop()) {
                              Navigator.of(ctx).pop();
                            }
                            setState(() {
                              _userInfoFuture = _getUserInfo();
                            });
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  _isHebrew
                                      ? 'האימייל עודכן בהצלחה'
                                      : 'Email updated successfully',
                                ),
                                backgroundColor: Colors.green[700],
                              ),
                            );
                            return;
                          }

                          setLocalState(() {
                            isSaving = false;
                            localError = (response['message']?.toString() ??
                                (_isHebrew ? 'עדכון נכשל' : 'Update failed'));
                          });
                        },
                  child: isSaving
                      ? SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_isHebrew ? 'שמור' : 'Save'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _clearSessionPrefs() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    // Regular logout: clear sensitive session only.
    await prefs.remove('token');
    await prefs.remove('refresh_token');
    await prefs.remove('token_expires_in');
    await prefs.remove('refresh_token_expires_in');
    await prefs.remove('user');
    await prefs.remove('email');
    await prefs.remove('team_id');
    await prefs.remove('is_admin');
  }

  Future<void> _clearAllLocalAppData() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  }

  Future<void> _handleDebugReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_isHebrew
            ? 'לאפס את כל הנתונים המקומיים?'
            : 'Reset all local data?'),
        content: Text(
          _isHebrew
              ? 'הפעולה מוחקת את ההתחברות, המטמון וכל הנתונים שממתינים לשליחה במכשיר הזה.'
              : 'This clears token, cache, and all offline pending data on this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_isHebrew ? 'איפוס' : 'Reset',
                style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    await _clearAllLocalAppData();
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
      context,
      '/login',
      (Route<dynamic> route) => false,
    );
  }

  Future<void> _handleLogout() async {
    final stats = await _apiService.getQueueStats();
    final pending = stats['pending'] ?? 0;

    if (pending > 0 && mounted) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
              _isHebrew ? 'עדכונים שעוד לא נשלחו' : 'Pending offline updates'),
          content: Text(
            _isHebrew
                ? 'יש $pending פעולות שעוד לא נשלחו לשרת.\n\nכדאי לסנכרן לפני ההתנתקות כדי לא לאבד עדכונים.'
                : 'You have $pending pending actions not synced yet.\n\n'
                    'Sync before logout to avoid losing updates.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: Text(
                _isHebrew ? 'מחק והתנתק' : 'Discard & Logout',
                style: TextStyle(color: Colors.red),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'sync'),
              child: Text(_isHebrew ? 'סנכרן והתנתק' : 'Sync & Logout'),
            ),
          ],
        ),
      );

      if (action == null || action == 'cancel') {
        return;
      }

      if (action == 'sync') {
        await _apiService.processQueue();
        final updatedStats = await _apiService.getQueueStats();
        final stillPending = updatedStats['pending'] ?? 0;
        if (stillPending > 0 && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _isHebrew
                    ? 'עדיין ממתינות $stillPending פעולות. נסה שוב עם חיבור, או מחק אותן.'
                    : '$stillPending items are still pending. Try again with connection or discard.',
              ),
            ),
          );
          return;
        }
      } else if (action == 'discard') {
        await _apiService.clearQueue();
      }
    }

    await _apiService.logout();
    await _apiService.clearFailedQueue();
    await _apiService.clearUserScopedLocalState();
    await _clearSessionPrefs();
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
      context,
      '/login',
      (Route<dynamic> route) => false,
    );
  }

  // Switch the UI language and rebuild every screen with it.
  Future<void> _setLanguage(bool hebrew) async {
    if (hebrew == _isHebrew) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isHebrew', hebrew);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => HomePage(),
        transitionDuration: const Duration(milliseconds: 200),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  // Build a drawer item with tooltip and navigation functionality
  Widget _buildDrawerIcon(
    BuildContext context, {
    required IconData icon,
    required Color? color,
    required String tooltip,
    required String pageKey,
    required String title,
  }) {
    final bool selected = _currentPageKey == pageKey;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Semantics(
        hint: tooltip,
        child: Material(
          color: selected ? AppTheme.mintTint : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: () {
              Navigator.pop(context); // Close the drawer
              _setPage(pageKey);
            },
            child: Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Icon(
                    icon,
                    color: selected ? AppTheme.primaryGreen : color,
                    size: 24,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w500,
                        color: selected
                            ? AppTheme.primaryDark
                            : AppTheme.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLanguageToggle() {
    Widget option(String label, bool hebrew) {
      final bool active = _isHebrew == hebrew;
      return Expanded(
        child: Material(
          color: active ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _setLanguage(hebrew),
            child: SizedBox(
              height: 44,
              child: Center(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active ? AppTheme.primaryGreen : Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      label: _isHebrew ? 'שפה' : 'Language',
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.18),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            option('עברית', true),
            const SizedBox(width: 4),
            option('English', false),
          ],
        ),
      ),
    );
  }

  Widget _buildDrawerHeader(String username, String email) {
    final initial =
        username.isNotEmpty ? username.characters.first.toUpperCase() : '?';
    return Container(
      color: AppTheme.appBarGreen,
      padding: EdgeInsets.fromLTRB(
          18, MediaQuery.of(context).padding.top + 18, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 28,
                backgroundColor: Colors.white,
                child: Text(
                  initial,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.primaryGreen,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      email,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        color: AppTheme.mintTint,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                // No tooltip here: tooltips inside the drawer clash with the
                // page switch while the drawer closes (Flutter overlay bug).
                onPressed: () => _showEditEmailDialog(email),
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white.withOpacity(0.15),
                  foregroundColor: Colors.white,
                ),
                icon: Icon(Icons.edit_outlined,
                    size: 20,
                    semanticLabel: _isHebrew ? 'עריכת אימייל' : 'Edit email'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildLanguageToggle(),
        ],
      ),
    );
  }

  Widget _buildBottomNav() {
    const keys = ['welcome', 'grade', 'wallet'];
    int index = keys.indexOf(_currentPageKey);
    if (index < 0) index = 3; // any other page lives under "More"
    return NavigationBarTheme(
      data: NavigationBarThemeData(
        height: 66,
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        indicatorColor: AppTheme.mintTint,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 13,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w800
                : FontWeight.w600,
            color: states.contains(WidgetState.selected)
                ? AppTheme.primaryGreen
                : AppTheme.textSecondary,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 26,
            color: states.contains(WidgetState.selected)
                ? AppTheme.primaryGreen
                : AppTheme.textSecondary,
          ),
        ),
      ),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppTheme.outlineSoft)),
        ),
        child: NavigationBar(
          selectedIndex: index,
          onDestinationSelected: (i) {
            if (i == 3) {
              _scaffoldKey.currentState?.openDrawer();
            } else {
              _setPage(keys[i]);
            }
          },
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.home_outlined),
              selectedIcon: const Icon(Icons.home_rounded),
              label: _isHebrew ? 'בית' : 'Home',
            ),
            NavigationDestination(
              icon: const Icon(Icons.star_outline_rounded),
              selectedIcon: const Icon(Icons.star_rounded),
              label: _isHebrew ? 'ציונים' : 'Grades',
            ),
            NavigationDestination(
              icon: const Icon(Icons.account_balance_wallet_outlined),
              selectedIcon: const Icon(Icons.account_balance_wallet_rounded),
              label: _isHebrew ? 'ארנק' : 'Wallet',
            ),
            NavigationDestination(
              icon: const Icon(Icons.more_horiz_rounded),
              label: _isHebrew ? 'עוד' : 'More',
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Drawer width from the screen width (no LayoutBuilder at the app root:
    // a root LayoutBuilder clashes with overlays while the drawer closes).
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double drawerWidth = screenWidth >= 600
        ? 320
        : (screenWidth * 0.84).clamp(0.0, 330.0).toDouble();
    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          title: Text(_appBarTitle),
          // Bigger menu button: easier to hit with a thumb.
          leadingWidth: 68,
          leading: IconButton(
            tooltip: _isHebrew ? 'תפריט' : 'Menu',
            iconSize: 36,
            padding: const EdgeInsets.all(14),
            constraints: const BoxConstraints(minWidth: 56, minHeight: 56),
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
            icon: const Icon(Icons.menu_rounded, color: Colors.white),
          ),
          actions: [
            if (_showEnvBadge)
              Tooltip(
                message: 'API: ${_apiService.apiUrl}',
                child: Container(
                  margin:
                      const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.18),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    child: Text(
                      'FE: ${_appEnv.toUpperCase()}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        // No bottom bar on a phone: its buttons were too small. Pages are
        // reached from the menu button at the top.
        bottomNavigationBar: screenWidth >= 600 ? _buildBottomNav() : null,
        drawer: Drawer(
          width: drawerWidth,
          backgroundColor: Colors.white,
          child: Material(
            color: Colors.white,
            child: FutureBuilder<Map<String, String>>(
              future: _userInfoFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                String username = snapshot.data?['username'] ?? 'Guest';
                String email = snapshot.data?['email'] ?? 'doron@gmail.com';

                final loginTitle = _isHebrew ? 'התחברות/רישום' : 'Login';
                final loginTooltip =
                    _isHebrew ? 'התחברות/רישום' : 'Login/Register';
                final homeTitle =
                    _isHebrew ? 'רשימת נרשמים' : 'Enlisted players';
                final gradeTitle = _isHebrew ? 'הציונים שלי' : 'My grades';
                final gradeTooltip = _isHebrew ? 'ציונים' : 'Grade Page';
                final walletTitle = _isHebrew ? 'הארנק שלי' : 'My Wallet';
                final walletTooltip =
                    _isHebrew ? 'ארנק אישי' : 'Personal Wallet';
                final settingsTitle = _isHebrew ? 'הגדרות' : 'Settings';
                final drawTitle = _isHebrew ? 'הגרלה' : 'Draw';
                final drawTooltip =
                    _isHebrew ? 'הגרלת כדורסל' : 'Basketball Draw';
                final coachBoardTitle = _isHebrew ? 'לוח מאמן' : 'Coach Board';
                final coachBoardTooltip =
                    _isHebrew ? 'לוח טקטי לתרגילים' : 'Tactical Coach Board';
                final logoutTitle = _isHebrew ? 'התנתק' : 'Logout';
                final resetTitle = _isHebrew
                    ? 'איפוס נתונים מקומיים (דיבוג)'
                    : 'Reset Local Data (Debug)';

                return Column(
                  children: [
                    _buildDrawerHeader(username, email),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        children: [
                          _buildDrawerIcon(
                            context,
                            icon: Icons.home_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: homeTitle,
                            pageKey: 'welcome',
                            title: homeTitle,
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.star_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: gradeTooltip,
                            pageKey: 'grade',
                            title: gradeTitle,
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.account_balance_wallet_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: walletTooltip,
                            pageKey: 'wallet',
                            title: walletTitle,
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.drag_indicator_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: _isHebrew
                                ? 'בנייה אינטראקטיבית'
                                : 'Interactive Builder',
                            pageKey: 'interactive_builder',
                            title: _isHebrew
                                ? 'בנייה אינטראקטיבית'
                                : 'Interactive Builder',
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.sports_basketball_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: _isHebrew ? 'סקורבורד' : 'Scoreboard',
                            pageKey: 'scoreboard',
                            title: _isHebrew ? 'סקורבורד' : 'Scoreboard',
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.co_present_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: coachBoardTooltip,
                            pageKey: 'coach_board',
                            title: coachBoardTitle,
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.casino_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: drawTooltip,
                            pageKey: 'draw',
                            title: drawTitle,
                          ),
                          _buildDrawerIcon(
                            context,
                            icon: Icons.login_rounded,
                            color: AppTheme.textSecondary,
                            tooltip: loginTooltip,
                            pageKey: 'login',
                            title: loginTitle,
                          ),
                          // ADMIN SECTION - at the bottom
                          if (_isAdmin)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
                              child: Text(
                                _isHebrew ? 'ניהול' : 'Admin',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ),
                          if (_isAdmin)
                            _buildDrawerIcon(
                              context,
                              icon: Icons.manage_accounts_rounded,
                              color: AppTheme.textSecondary,
                              tooltip: _isHebrew
                                  ? 'ניהול שחקנים'
                                  : 'Player Management',
                              pageKey: 'player_management',
                              title: _isHebrew
                                  ? 'ניהול שחקנים'
                                  : 'Player Management',
                            ),
                          if (_isAdmin)
                            _buildDrawerIcon(
                              context,
                              icon: Icons.insights_rounded,
                              color: AppTheme.textSecondary,
                              tooltip: _isHebrew
                                  ? 'סיכום פיננסי'
                                  : 'Financial Summary',
                              pageKey: 'financial_summary',
                              title: _isHebrew
                                  ? 'סיכום פיננסי'
                                  : 'Financial Summary',
                            ),
                          if (_isAdmin)
                            _buildDrawerIcon(
                              context,
                              icon: Icons.account_balance_rounded,
                              color: AppTheme.textSecondary,
                              tooltip:
                                  _isHebrew ? 'תשלומי אולם' : 'Hall Payments',
                              pageKey: 'hall_payments',
                              title:
                                  _isHebrew ? 'תשלומי אולם' : 'Hall Payments',
                            ),
                          if (_isAdmin)
                            _buildDrawerIcon(
                              context,
                              icon: Icons.settings_rounded,
                              color: AppTheme.textSecondary,
                              tooltip: settingsTitle,
                              pageKey: 'settings',
                              title: settingsTitle,
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                        child: Column(
                          children: [
                            if (_showEnvBadge)
                              ListTile(
                                leading: Icon(Icons.cleaning_services,
                                    color: Colors.orange[700]),
                                title: Text(
                                  resetTitle,
                                  style: const TextStyle(fontSize: 15),
                                ),
                                onTap: () async {
                                  await _handleDebugReset();
                                },
                              ),
                            SizedBox(
                              width: double.infinity,
                              height: 50,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  backgroundColor: const Color(0xFFFDECEC),
                                  foregroundColor: const Color(0xFFB3261E),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppTheme.radiusMd),
                                  ),
                                ),
                                onPressed: () async {
                                  await _handleLogout();
                                },
                                icon: const Icon(Icons.logout_rounded),
                                label: Text(
                                  logoutTitle,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        body: _currentPage,
      ),
    );
  }
}
