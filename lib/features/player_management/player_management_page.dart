import 'package:flutter/material.dart';
import '../../config/theme.dart';
import '../../services/api_service.dart';
import '../../services/pending_changes.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../widgets/basketball_spinner.dart';
import 'dart:async';
import 'dart:convert';
import 'package:socket_io_client/socket_io_client.dart' as IO;

enum PlayerSortMode {
  nameAsc,
  nameDesc,
  enlistedFirst,
  notEnlistedFirst,
  managerFirst,
  guestFirst,
}

enum PlayerRoleFilter {
  all,
  noGuests,
  guestsOnly,
}

class PlayerManagementPage extends StatefulWidget {
  @override
  _PlayerManagementPageState createState() => _PlayerManagementPageState();
}

class _PlayerManagementPageState extends State<PlayerManagementPage> {
  List<dynamic> players = [];
  bool isLoading = true;
  final ApiService apiService = ApiService();

  String? user;
  bool accessDenied = false;
  static const String kUserKey = 'user';
  static const String kEnlistedPlayersKey = 'enlistedPlayers';

  // For game enlistment
  List<String> selectedUsernames = [];
  Map<String, bool> initialSelections = {};

  // For role management (manager promotion)
  Map<String, String> playerRoles = {}; // Current roles
  Map<String, String> initialRoles = {}; // Original roles for change detection

  // For sorting
  PlayerSortMode _sortMode = PlayerSortMode.nameAsc;
  PlayerRoleFilter _roleFilter = PlayerRoleFilter.noGuests;
  bool _playersFromCache = false;
  String _preloadStatus = 'idle';
  String? _preloadUpdatedAt;

  StreamSubscription<bool>? _syncSub;
  StreamSubscription<void>? _queueSub;
  StreamSubscription<Map<String, dynamic>>? _syncedSub;
  StreamSubscription<Map<String, dynamic>>? _rejectedSub;
  bool _isSyncing = false;
  bool _isHebrew = false;

  // Last player list from the server or cache, before pending players are
  // added on top.
  Map<String, dynamic>? _lastPlayersData;

  @override
  void initState() {
    super.initState();
    _loadLanguage();
    _checkAccess();
    _startSyncListener();
  }

  Future<void> _loadLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    if (!mounted) return;
    setState(() => _isHebrew = isHebrew);
  }

  void _startSyncListener() {
    _syncSub = apiService.isSyncing.listen((isSyncing) {
      if (mounted) {
        setState(() {
          _isSyncing = isSyncing;
        });
      }
    });
    // Show queue changes (new pending player, cancelled one) at once.
    _queueSub = apiService.onQueueChanged.listen((_) {
      final data = _lastPlayersData;
      if (data != null) _processPlayersData(data);
    });
    // Once the server has (or refused) a new player, show the server's list.
    void refreshOnPlayerSync(Map<String, dynamic> item) {
      if (item['endpoint'] == 'add-player' && mounted) {
        fetchPlayers(cacheFirst: false);
      }
    }

    _syncedSub = apiService.onSynced.listen(refreshOnPlayerSync);
    _rejectedSub = apiService.onRejected.listen(refreshOnPlayerSync);
  }

  Future<void> _checkAccess() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user = prefs.getString(kUserKey);
    bool isAdmin = prefs.getBool('is_admin') ?? false;

    if (!isAdmin) {
      setState(() {
        accessDenied = true;
        isLoading = false;
      });
    } else {
      await fetchPlayers();
      await _loadEnlistedPlayers();
    }
  }

  Future<void> _saveEnlistedPlayers(List<String> players) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    // Keep legacy/global key for pages that still read it,
    // and team-scoped key for correct multi-team isolation.
    await prefs.setStringList(kEnlistedPlayersKey, players);
    if (teamId != null) {
      await prefs.setStringList('${kEnlistedPlayersKey}_$teamId', players);
    }
    // Keep Interactive Builder in sync immediately after manager update.
    await prefs.setStringList('interactive_selection', players);
  }

  Future<void> _invalidateTeamSummaryCache() async {
    final prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    if (teamId == null) return;
    await apiService.clearCache('cache_team_summary_$teamId');
  }

  Future<void> _loadEnlistedPlayers() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    final key =
        teamId == null ? kEnlistedPlayersKey : '${kEnlistedPlayersKey}_$teamId';
    List<String> savedPlayers = prefs.getStringList(key) ??
        prefs.getStringList(kEnlistedPlayersKey) ??
        [];
    setState(() {
      selectedUsernames = savedPlayers;
      // Initialize initialSelections after players are loaded
      if (players.isNotEmpty) {
        initialSelections = {
          for (var player in players)
            player['username']: savedPlayers.contains(player['username'])
        };
      }
      _sortPlayersInternal();
    });
  }

  Future<void> fetchPlayers({bool cacheFirst = true}) async {
    if (accessDenied) return;

    final prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    final cacheKey =
        teamId == null ? 'cache_players' : 'cache_players_team_$teamId';

    // 1. Try Cache Immediately
    if (cacheFirst) {
      final cached = await apiService.getFromCacheOnly(cacheKey);
      if (cached != null && cached['success'] == true && mounted) {
        await _processPlayersData(cached);
        if (mounted) setState(() => isLoading = false);
      } else if (mounted) {
        setState(() => isLoading = true);
      }
    }

    // 2. Fetch Network (Background update)
    try {
      final response =
          await apiService.getWithCache('players', cacheKey: cacheKey);
      if (mounted && response['success'] == true) {
        await _processPlayersData(response);
      } else if (mounted && players.isEmpty) {
        _showError(response['message']);
      }
    } catch (e) {
      if (mounted && players.isEmpty) _showError(_isHebrew
          ? 'טעינת השחקנים נכשלה: $e'
          : 'Failed to fetch players: $e');
    } finally {
      if (mounted) {
        setState(() {
          isLoading = false;
        });
      }
      _loadPreloadStatus();
    }
  }

  /// Show [data] (server or cache) with players still waiting to be synced
  /// added on top.
  Future<void> _processPlayersData(Map<String, dynamic> data) async {
    _lastPlayersData = data;
    final queue = await apiService.getQueueItems();
    if (!mounted) return;
    setState(() {
      players = applyPendingPlayers(
        data['users'] as List<dynamic>? ?? const [],
        queue,
      );
      _playersFromCache = data['_cached'] == true;
      // Initialize role maps
      playerRoles.clear();
      initialRoles.clear();
      for (var player in players) {
        String username = player['username'];
        String role = (player['role'] ?? 'player').toString().toLowerCase();
        if (role != 'manager' && role != 'guest') {
          role = 'player';
        }
        playerRoles[username] = role;
        initialRoles[username] = role;
      }
      _sortPlayersInternal();
      // Refresh initial selections if needed
      _loadEnlistedPlayers();
    });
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

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: _snackText(message, color: Colors.white),
          backgroundColor: Colors.red),
    );
  }

  void _showSuccess(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: _snackText(message), backgroundColor: Colors.green),
    );
  }

  Future<void> handleEnlistUsers() async {
    try {
      List<String> usernamesToEnlist = [];
      List<String> usernamesToUnenlist = [];
      List<Map<String, String>> roleUpdates = [];

      // Determine which users to enlist and unenlist based on changes
      for (var player in players) {
        String username = player['username'];
        bool initial = initialSelections[username] ?? false;
        bool current = selectedUsernames.contains(username);
        if (current != initial) {
          if (current) {
            usernamesToEnlist.add(username);
          } else {
            usernamesToUnenlist.add(username);
          }
        }

        // Check for role changes
        String initialRole = (initialRoles[username] ?? 'player').toLowerCase();
        String currentRole = _roleOf(username);
        if (initialRole != currentRole) {
          roleUpdates.add({'username': username, 'role': currentRole});
        }
      }

      // Reorder usernamesToEnlist based on selectedUsernames to preserve selection order
      usernamesToEnlist.sort((a, b) =>
          selectedUsernames.indexOf(a).compareTo(selectedUsernames.indexOf(b)));

      if (usernamesToEnlist.isNotEmpty || usernamesToUnenlist.isNotEmpty) {
        // Queued variants: sent directly when nothing is pending, otherwise
        // queued behind earlier changes (for example a player that was just
        // added) so the server receives them in order.
        if (usernamesToEnlist.isNotEmpty) {
          await apiService.postQueued('enlist-users', {
            'usernames': usernamesToEnlist,
            'isTierMethod': false,
          });
        }

        if (usernamesToUnenlist.isNotEmpty) {
          await apiService.postQueued('delete-enlist', {
            'usernames': usernamesToUnenlist,
            'isTierMethod': false,
          });
        }
      }

      // Update roles if there are changes
      if (roleUpdates.isNotEmpty) {
        await apiService.putQueued('update-player-roles', {
          'roleUpdates': roleUpdates,
        });
        await _invalidateTeamSummaryCache();
      }

      _showSuccess(_isHebrew
          ? 'הרישום והתפקידים של השחקנים עודכנו בהצלחה!'
          : 'Players enlistment and roles updated successfully!');

      // Update initialSelections and initialRoles to reflect current state
      setState(() {
        for (var username in usernamesToEnlist) {
          initialSelections[username] = true;
        }
        for (var username in usernamesToUnenlist) {
          initialSelections[username] = false;
        }
        for (var update in roleUpdates) {
          initialRoles[update['username']!] = update['role']!;
        }
      });

      // Save the updated enlisted players to SharedPreferences
      await _saveEnlistedPlayers(selectedUsernames);
    } catch (e) {
      _showError(_isHebrew
          ? 'שגיאה בעדכון רישום השחקנים: $e'
          : 'Error updating players enlistment: $e');
    }
  }

  String _playerName(Map player) {
    return (player['username'] ?? '').toString().toLowerCase();
  }

  String _roleOf(String username) {
    final raw = (playerRoles[username] ?? 'player').toLowerCase();
    if (raw == 'manager' || raw == 'guest') return raw;
    return 'player';
  }

  bool _isGuest(String username) => _roleOf(username) == 'guest';

  List<dynamic> _visiblePlayers() {
    if (_roleFilter == PlayerRoleFilter.all) return players;
    return players.where((p) {
      final map = p as Map;
      final username = (map['username'] ?? '').toString();
      final isGuest = _isGuest(username);
      if (_roleFilter == PlayerRoleFilter.noGuests) return !isGuest;
      return isGuest;
    }).toList();
  }

  bool _areAllVisibleSelected() {
    final visible = _visiblePlayers();
    if (visible.isEmpty) return false;
    for (final p in visible) {
      final map = p as Map;
      final username = (map['username'] ?? '').toString();
      if (!selectedUsernames.contains(username)) {
        return false;
      }
    }
    return true;
  }

  void _toggleSelectAllVisible() {
    final visible = _visiblePlayers();
    final allSelected = _areAllVisibleSelected();
    setState(() {
      if (allSelected) {
        for (final p in visible) {
          final map = p as Map;
          final username = (map['username'] ?? '').toString();
          selectedUsernames.remove(username);
        }
      } else {
        for (final p in visible) {
          final map = p as Map;
          final username = (map['username'] ?? '').toString();
          if (!selectedUsernames.contains(username)) {
            selectedUsernames.add(username);
          }
        }
      }
      _sortPlayersInternal();
    });
  }

  int _compareByName(Map a, Map b) {
    return _playerName(a).compareTo(_playerName(b));
  }

  void _sortPlayersInternal() {
    players.sort((a, b) {
      final first = a as Map;
      final second = b as Map;
      final firstName = _compareByName(first, second);

      switch (_sortMode) {
        case PlayerSortMode.nameAsc:
          return firstName;
        case PlayerSortMode.nameDesc:
          return -firstName;
        case PlayerSortMode.enlistedFirst:
          final firstEnlisted = selectedUsernames.contains(first['username']);
          final secondEnlisted = selectedUsernames.contains(second['username']);
          if (firstEnlisted != secondEnlisted) {
            return firstEnlisted ? -1 : 1;
          }
          return firstName;
        case PlayerSortMode.notEnlistedFirst:
          final firstEnlisted = selectedUsernames.contains(first['username']);
          final secondEnlisted = selectedUsernames.contains(second['username']);
          if (firstEnlisted != secondEnlisted) {
            return firstEnlisted ? 1 : -1;
          }
          return firstName;
        case PlayerSortMode.managerFirst:
          final firstManager =
              _roleOf((first['username'] ?? '').toString()) == 'manager';
          final secondManager =
              _roleOf((second['username'] ?? '').toString()) == 'manager';
          if (firstManager != secondManager) {
            return firstManager ? -1 : 1;
          }
          return firstName;
        case PlayerSortMode.guestFirst:
          final firstGuest =
              _roleOf((first['username'] ?? '').toString()) == 'guest';
          final secondGuest =
              _roleOf((second['username'] ?? '').toString()) == 'guest';
          if (firstGuest != secondGuest) {
            return firstGuest ? -1 : 1;
          }
          return firstName;
      }
    });
  }

  // ---------- Shared dialog styling / direction helpers ----------

  TextDirection get _dir => _isHebrew ? TextDirection.rtl : TextDirection.ltr;

  Widget _withDir(Widget child) =>
      Directionality(textDirection: _dir, child: child);

  Widget _snackText(String message, {Color? color}) => Directionality(
        textDirection: _dir,
        child: Text(message,
            style: color == null ? null : TextStyle(color: color)),
      );

  /// Primary dialog action: height 52, radius 16, green (or [color]).
  ButtonStyle _dlgPrimaryStyle({Color? color}) => ElevatedButton.styleFrom(
        backgroundColor: color ?? AppTheme.primaryGreen,
        foregroundColor: Colors.white,
        minimumSize: Size(110, 52),
        padding: EdgeInsets.symmetric(horizontal: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      );

  /// Secondary dialog action (plain text button).
  ButtonStyle _dlgSecondaryStyle({Color? color}) => TextButton.styleFrom(
        foregroundColor: color ?? AppTheme.textSecondary,
        minimumSize: Size(88, 52),
        textStyle: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      );

  Widget _dlgTitle(IconData icon, String text, {Color? color}) {
    final c = color ?? AppTheme.primaryGreen;
    return Row(
      children: [
        Container(
          padding: EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: c, size: 26),
        ),
        SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 21),
          ),
        ),
      ],
    );
  }

  InputDecoration _dlgField(String label, IconData icon) => InputDecoration(
        labelText: label,
        labelStyle: TextStyle(fontSize: 16),
        prefixIcon: Icon(icon, color: AppTheme.primaryGreen),
      );

  List<DropdownMenuItem<String>> _roleDropdownItems() => [
        DropdownMenuItem(value: 'player', child: Text(_roleLabel('player'))),
        DropdownMenuItem(value: 'guest', child: Text(_roleLabel('guest'))),
        DropdownMenuItem(value: 'manager', child: Text(_roleLabel('manager'))),
      ];

  Future<void> _addPlayer() async {
    final usernameController = TextEditingController();
    final emailController = TextEditingController();
    final passwordController = TextEditingController();
    String selectedRole = 'player';

    await showDialog(
      context: context,
      builder: (context) => _withDir(StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
                title: _dlgTitle(Icons.person_add_rounded,
                    _isHebrew ? 'הוספת שחקן חדש' : 'Add New Player'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: usernameController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'שם משתמש' : 'Username', Icons.person),
                      ),
                      SizedBox(height: 16),
                      TextField(
                        controller: emailController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'אימייל (אופציונלי)' : 'Email (Optional)',
                            Icons.email),
                      ),
                      SizedBox(height: 16),
                      TextField(
                        controller: passwordController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'סיסמה' : 'Password',
                            Icons.lock).copyWith(
                          helperText: _isHebrew
                              ? 'ברירת מחדל: 123456'
                              : 'Default: 123456',
                        ),
                        obscureText: true,
                      ),
                      SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        value: selectedRole,
                        decoration:
                            _dlgField(_isHebrew ? 'תפקיד' : 'Role', Icons.badge),
                        items: _roleDropdownItems(),
                        onChanged: (value) {
                          setDialogState(() {
                            selectedRole = value ?? 'player';
                          });
                        },
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    style: _dlgSecondaryStyle(),
                    onPressed: () => Navigator.pop(context),
                    child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
                  ),
                  ElevatedButton(
                    style: _dlgPrimaryStyle(),
                    onPressed: () async {
                      final username = usernameController.text.trim();
                      final email = emailController.text.trim();
                      final password = passwordController.text.trim();

                      if (username.isEmpty) {
                        _showError(_isHebrew
                            ? 'יש להזין שם משתמש'
                            : 'Username is required');
                        return;
                      }
                      if (players.any((p) =>
                          (p['username'] ?? '').toString() == username)) {
                        _showError(_isHebrew
                            ? 'שם המשתמש כבר קיים בקבוצה'
                            : 'Username already exists in the team');
                        return;
                      }

                      try {
                        // Shown in the list at once; sent to the server in
                        // the background. If the server refuses (for example
                        // the name is taken in another team) a message appears
                        // and the player is removed from the list.
                        await apiService.enqueueWrite('POST', 'add-player', {
                          'username': username,
                          'email': email,
                          'password': password.isNotEmpty ? password : null,
                          'role': selectedRole,
                        });
                        if (!mounted) return;
                        Navigator.pop(context);
                        _showSuccess(_isHebrew
                            ? 'השחקן נוסף. הסנכרון לשרת מתבצע ברקע.'
                            : 'Player added. Syncing to the server in the background.');
                        await _invalidateTeamSummaryCache();
                      } catch (e) {
                        _showError(_isHebrew
                            ? 'שגיאה בהוספת שחקן: $e'
                            : 'Error adding player: $e');
                      }
                    },
                    child: Text(_isHebrew ? 'הוספה' : 'Add'),
                  ),
                ],
              ))),
    );
  }

  /// A player added on this device that the server does not have yet.
  bool _isPendingPlayer(String username) => players.any((p) =>
      p is Map && p['username'] == username && p['_pending'] == true);

  void _showPendingPlayerNotice() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: _snackText(_isHebrew
            ? 'השחקן עדיין נשמר בשרת. אפשר לנסות שוב בעוד רגע.'
            : 'This player is still being saved on the server. Try again in a moment.'),
        backgroundColor: Colors.orange,
      ),
    );
  }

  Future<void> _editPlayer(Map<String, dynamic> player) async {
    if (_isPendingPlayer((player['username'] ?? '').toString())) {
      _showPendingPlayerNotice();
      return;
    }
    final usernameController = TextEditingController(text: player['username']);
    final emailController = TextEditingController(text: player['email']);
    final passwordController =
        TextEditingController(text: player['password'] ?? '');
    String selectedRole = _roleOf((player['username'] ?? '').toString());

    await showDialog(
      context: context,
      builder: (context) => _withDir(StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
                title: _dlgTitle(
                    Icons.edit_rounded, _isHebrew ? 'עריכת שחקן' : 'Edit Player'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: usernameController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'שם משתמש' : 'Username', Icons.person),
                      ),
                      SizedBox(height: 16),
                      TextField(
                        controller: emailController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'אימייל' : 'Email', Icons.email),
                      ),
                      SizedBox(height: 16),
                      TextField(
                        controller: passwordController,
                        style: TextStyle(fontSize: 16),
                        decoration: _dlgField(
                            _isHebrew ? 'סיסמה' : 'Password', Icons.lock),
                        obscureText: false,
                      ),
                      SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        value: selectedRole,
                        decoration:
                            _dlgField(_isHebrew ? 'תפקיד' : 'Role', Icons.badge),
                        items: _roleDropdownItems(),
                        onChanged: (value) {
                          setDialogState(() {
                            selectedRole = value ?? 'player';
                          });
                        },
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    style: _dlgSecondaryStyle(),
                    onPressed: () => Navigator.pop(context),
                    child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
                  ),
                  ElevatedButton(
                    style: _dlgPrimaryStyle(),
                    onPressed: () async {
                      Navigator.pop(context);
                      try {
                        final updateData = {
                          'newUsername': usernameController.text,
                          'newEmail': emailController.text,
                        };

                        if (passwordController.text.isNotEmpty) {
                          updateData['newPassword'] = passwordController.text;
                        }

                        final response = await apiService.put(
                            'update-player/${player['username']}', updateData);
                        if (response['success']) {
                          final usernameToUse = usernameController.text.trim();
                          if (usernameToUse.isNotEmpty) {
                            await apiService.put('update-player-roles', {
                              'roleUpdates': [
                                {
                                  'username': usernameToUse,
                                  'role': selectedRole
                                }
                              ],
                            });
                          }
                          await _invalidateTeamSummaryCache();
                          _showSuccess(_isHebrew
                              ? 'השחקן עודכן בהצלחה'
                              : 'Player updated successfully');
                          fetchPlayers();
                        } else {
                          _showError(response['message']);
                        }
                      } catch (e) {
                        _showError(_isHebrew
                            ? 'שגיאה בעדכון שחקן: $e'
                            : 'Error updating player: $e');
                      }
                    },
                    child: Text(_isHebrew ? 'שמירה' : 'Save'),
                  ),
                ],
              ))),
    );
  }

  Future<void> _deletePlayer(String username) async {
    if (_isPendingPlayer(username)) {
      _showPendingPlayerNotice();
      return;
    }
    // Confirmation Logic Removed for Brevity in this specific edit, assuming standard delete flow
    // ... (Keeping it simple for this file overwrite to focus on new features)
    // Actually, safer to keep user confirmation.

    bool? confirm = await showDialog<bool>(
        context: context,
        builder: (context) => _withDir(AlertDialog(
                title: _dlgTitle(Icons.delete_outline_rounded,
                    _isHebrew ? 'למחוק את השחקן?' : 'Delete Player?',
                    color: AppTheme.danger),
                content: Text(
                    _isHebrew
                        ? 'פעולה זו תמחק את $username ואת כל ההיסטוריה שלו.'
                        : 'This will delete $username and all their history.',
                    style: TextStyle(fontSize: 16)),
                actions: [
                  TextButton(
                      style: _dlgSecondaryStyle(),
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(_isHebrew ? 'ביטול' : 'Cancel')),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(_isHebrew ? 'מחיקה' : 'Delete'),
                    style: _dlgPrimaryStyle(color: AppTheme.danger),
                  ),
                ])));

    if (confirm != true) return;

    try {
      final response = await apiService.delete('delete-player/$username');
      if (response['success']) {
        _showSuccess(_isHebrew
            ? 'השחקן נמחק בהצלחה'
            : 'Player deleted successfully');
        await _invalidateTeamSummaryCache();
        fetchPlayers();
      } else {
        _showError(response['message']);
      }
    } catch (e) {
      _showError(_isHebrew
          ? 'שגיאה במחיקת שחקן: $e'
          : 'Error deleting player: $e');
    }
  }

  // ==========================================
  // NEW: FINANCIAL FEATURES
  // ==========================================

  Future<void> _showSaveGameDialog() async {
    if (selectedUsernames.isEmpty) {
      _showError(_isHebrew
          ? 'לא נבחרו שחקנים לשמירה!'
          : 'No players selected to save!');
      return;
    }

    DateTime selectedDate = DateTime.now();
    TimeOfDay selectedTime =
        TimeOfDay(hour: 19, minute: 30); // Default: 7:30 PM
    TextEditingController notesController = TextEditingController();
    TextEditingController costController = TextEditingController();
    TextEditingController hallCostController = TextEditingController();
    bool forceOverrideAll = false;

    // Map to store individual cost overrides: { 'username': custom_cost }
    Map<String, int> individualCostOverrides = {};
    // Map to store per-player override notes
    Map<String, String> individualCostNotes = {};

    // Game session selection
    String sessionMode = 'new'; // 'new' or 'existing'
    String? selectedSessionId;
    List<Map<String, dynamic>> availableSessions = [];
    bool loadingSessions = false;

    await showDialog(
      context: context,
      builder: (BuildContext context) {
        return _withDir(StatefulBuilder(
          builder: (context, setState) {
            String _formatDate(DateTime d) {
              List<String> days = _isHebrew
                  ? ['ב׳', 'ג׳', 'ד׳', 'ה׳', 'ו׳', 'ש׳', 'א׳']
                  : ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
              return "${days[d.weekday - 1]}, ${d.day}/${d.month}/${d.year}";
            }

            String _formatTime(TimeOfDay t) {
              final hour = t.hour.toString().padLeft(2, '0');
              final minute = t.minute.toString().padLeft(2, '0');
              return "$hour:$minute";
            }

            Future<void> _loadGameSessions() async {
              setState(() => loadingSessions = true);
              try {
                final response = await apiService.get('finance/game-sessions');
                if (response['success']) {
                  setState(() {
                    availableSessions =
                        List<Map<String, dynamic>>.from(response['sessions']);
                    loadingSessions = false;
                  });
                }
              } catch (e) {
                print('Error loading sessions: $e');
                setState(() => loadingSessions = false);
              }
            }

            return AlertDialog(
              title: _dlgTitle(
                  Icons.save, _isHebrew ? 'שמירת משחק' : 'Save Game'),
              content: Container(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // SESSION MODE SELECTION
                      Text(_isHebrew ? 'מפגש משחק' : 'Game Session',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: RadioListTile<String>(
                              title: Text(_isHebrew ? 'מפגש חדש' : 'New Session',
                                  style: TextStyle(fontSize: 15)),
                              value: 'new',
                              groupValue: sessionMode,
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              onChanged: (val) =>
                                  setState(() => sessionMode = val!),
                            ),
                          ),
                          Expanded(
                            child: RadioListTile<String>(
                              title: Text(_isHebrew ? 'קיים' : 'Existing',
                                  style: TextStyle(fontSize: 15)),
                              value: 'existing',
                              groupValue: sessionMode,
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              onChanged: (val) {
                                setState(() => sessionMode = val!);
                                if (availableSessions.isEmpty &&
                                    !loadingSessions) {
                                  _loadGameSessions();
                                }
                              },
                            ),
                          ),
                        ],
                      ),

                      SizedBox(height: 12),

                      // EXISTING SESSION SELECTION
                      if (sessionMode == 'existing') ...[
                        if (loadingSessions)
                          Center(child: CircularProgressIndicator())
                        else if (availableSessions.isEmpty)
                          Text(
                              _isHebrew
                                  ? 'לא נמצאו מפגשים קיימים'
                                  : 'No existing sessions found',
                              style: TextStyle(
                                  fontSize: 14, color: AppTheme.textSecondary))
                        else
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText:
                                  _isHebrew ? 'בחירת מפגש' : 'Select Session',
                              labelStyle: TextStyle(fontSize: 16),
                            ),
                            value: selectedSessionId,
                            menuMaxHeight: 120, // Limit height to show ~2 items
                            items: availableSessions.map((session) {
                              final sessionId =
                                  session['game_session_id'] as String;
                              final playerCount = session['player_count'] ?? 0;
                              final notes = session['notes'] ?? '';
                              return DropdownMenuItem(
                                value: sessionId,
                                child: Text(
                                  '$sessionId ($playerCount ${_isHebrew ? 'שחקנים' : 'players'}) ${notes.isNotEmpty ? "- $notes" : ""}',
                                  style: TextStyle(fontSize: 14),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              );
                            }).toList(),
                            onChanged: (val) {
                              setState(() => selectedSessionId = val);
                              // Parse selected session to populate date and time
                              if (val != null) {
                                try {
                                  final parts = val.split('_');
                                  if (parts.length == 2) {
                                    final dateParts = parts[0].split('-');
                                    final timeParts = parts[1].split(':');
                                    setState(() {
                                      selectedDate = DateTime(
                                        int.parse(dateParts[0]),
                                        int.parse(dateParts[1]),
                                        int.parse(dateParts[2]),
                                      );
                                      selectedTime = TimeOfDay(
                                        hour: int.parse(timeParts[0]),
                                        minute: int.parse(timeParts[1]),
                                      );
                                    });
                                  }
                                } catch (e) {
                                  print('Error parsing session ID: $e');
                                }
                              }
                            },
                          ),
                        SizedBox(height: 8),
                        // MANAGE SESSION BUTTON
                        if (selectedSessionId != null)
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              _showManageSessionDialog(selectedSessionId!);
                            },
                            icon: Icon(Icons.edit, size: 18),
                            label: Text(
                                _isHebrew
                                    ? 'ניהול שחקנים במפגש'
                                    : 'Manage Players in Session',
                                style: TextStyle(fontSize: 15)),
                            style: _dlgSecondaryStyle(
                                color: AppTheme.primaryGreen),
                          ),
                        SizedBox(height: 12),
                      ],

                      // DATE & TIME SELECTION (for new sessions or display for existing)
                      if (sessionMode == 'new') ...[
                        Text(_isHebrew ? 'תאריך ושעה' : 'Date & Time',
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: AppTheme.primaryGreen)),
                        SizedBox(height: 8),
                        Row(
                          children: [
                            // DATE PICKER
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: Icon(Icons.calendar_today, size: 16),
                                label: Text(_formatDate(selectedDate),
                                    style: TextStyle(fontSize: 14)),
                                style: OutlinedButton.styleFrom(
                                  padding: EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 12),
                                ),
                                onPressed: () async {
                                  final DateTime? picked = await showDatePicker(
                                    context: context,
                                    initialDate: selectedDate,
                                    firstDate: DateTime(2020),
                                    lastDate: DateTime(2030),
                                  );
                                  if (picked != null &&
                                      picked != selectedDate) {
                                    setState(() => selectedDate = picked);
                                  }
                                },
                              ),
                            ),
                            SizedBox(width: 8),
                            // TIME PICKER
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: Icon(Icons.access_time, size: 16),
                                label: Text(_formatTime(selectedTime),
                                    style: TextStyle(fontSize: 14)),
                                style: OutlinedButton.styleFrom(
                                  padding: EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 12),
                                ),
                                onPressed: () async {
                                  final TimeOfDay? picked =
                                      await showTimePicker(
                                    context: context,
                                    initialTime: selectedTime,
                                    builder:
                                        (BuildContext context, Widget? child) {
                                      return MediaQuery(
                                        data: MediaQuery.of(context).copyWith(
                                            alwaysUse24HourFormat: true),
                                        child: child!,
                                      );
                                    },
                                  );
                                  if (picked != null) {
                                    // Round to nearest 15 minutes
                                    int roundedMinute =
                                        ((picked.minute / 15).round() * 15) %
                                            60;
                                    final roundedTime = TimeOfDay(
                                        hour: picked.hour,
                                        minute: roundedMinute);
                                    setState(() => selectedTime = roundedTime);
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 12),
                      ] else ...[
                        // Display selected session date & time (read-only)
                        Container(
                          padding: EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.mintTint,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline,
                                  size: 18, color: AppTheme.primaryGreen),
                              SizedBox(width: 8),
                              Text(
                                _isHebrew
                                    ? '${_formatDate(selectedDate)} בשעה ${_formatTime(selectedTime)}'
                                    : '${_formatDate(selectedDate)} at ${_formatTime(selectedTime)}',
                                style: TextStyle(
                                    fontSize: 15, color: AppTheme.primaryDark),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: 12),
                      ],

                      // NOTES - COMPACT
                      TextField(
                        controller: notesController,
                        style: TextStyle(fontSize: 16),
                        decoration: InputDecoration(
                          labelText:
                              _isHebrew ? 'הערות (אופציונלי)' : 'Notes (optional)',
                          labelStyle: TextStyle(fontSize: 16),
                        ),
                      ),
                      SizedBox(height: 12),

                      // HALL COST SECTION
                      Text(_isHebrew ? 'עלות אולם' : 'Hall Cost',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 6),
                      TextField(
                        controller: hallCostController,
                        keyboardType: TextInputType.number,
                        style: TextStyle(fontSize: 16),
                        decoration: InputDecoration(
                          hintText: _isHebrew
                              ? 'ברירת המחדל של האולם'
                              : 'Use hall default',
                          helperText: _isHebrew
                              ? 'למלא רק אם הערב הזה עלה סכום אחר.'
                              : 'Only fill this if this specific night cost differently.',
                          helperMaxLines: 2,
                          helperStyle: TextStyle(
                              fontSize: 13, color: AppTheme.textSecondary),
                          prefixIcon: Icon(Icons.home_work, size: 22),
                        ),
                      ),
                      SizedBox(height: 12),

                      // COST SECTION
                      Text(_isHebrew ? 'עלות' : 'Cost',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 6),
                      TextField(
                          controller: costController,
                          keyboardType: TextInputType.number,
                          style: TextStyle(fontSize: 16),
                          decoration: InputDecoration(
                            hintText:
                                _isHebrew ? 'ברירת מחדל' : 'Use default',
                            prefixIcon: Icon(Icons.attach_money, size: 22),
                          )),

                      // FORCE OVERRIDE - COMPACT
                      CheckboxListTile(
                        title: Text(_isHebrew ? 'אכיפה על כולם' : 'Force for all',
                            style: TextStyle(fontSize: 15)),
                        subtitle: Text(
                            _isHebrew
                                ? 'להתעלם מהנחות אישיות'
                                : 'Ignore individual discounts',
                            style: TextStyle(
                                fontSize: 13, color: AppTheme.textSecondary)),
                        value: forceOverrideAll,
                        onChanged: (val) =>
                            setState(() => forceOverrideAll = val!),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        activeColor: AppTheme.primaryGreen,
                      ),

                      // INDIVIDUAL COSTS - COLLAPSED BY DEFAULT
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                            _isHebrew ? 'עלות לכל שחקן' : 'Per-player costs',
                            style: TextStyle(
                                fontSize: 15, color: AppTheme.textSecondary)),
                        leading: Icon(Icons.group,
                            size: 22, color: AppTheme.textSecondary),
                        children: [
                          Container(
                            height: 200,
                            child: ListView.builder(
                              shrinkWrap: true,
                              itemCount: selectedUsernames.length,
                              itemBuilder: (ctx, idx) {
                                String username = selectedUsernames[idx];
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 4, horizontal: 4),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(username,
                                          style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600)),
                                      SizedBox(height: 6),
                                      Row(
                                        children: [
                                          SizedBox(
                                            width: 80,
                                            child: TextField(
                                              style: TextStyle(fontSize: 14),
                                              decoration: InputDecoration(
                                                hintText: '-',
                                                hintStyle:
                                                    TextStyle(fontSize: 13),
                                                isDense: true,
                                                contentPadding:
                                                    EdgeInsets.all(8),
                                                border: OutlineInputBorder(),
                                                labelText:
                                                    _isHebrew ? 'עלות' : 'Cost',
                                                labelStyle:
                                                    TextStyle(fontSize: 13),
                                              ),
                                              keyboardType:
                                                  TextInputType.number,
                                              onChanged: (val) {
                                                int? v = int.tryParse(val);
                                                if (v != null) {
                                                  individualCostOverrides[
                                                      username] = v;
                                                } else {
                                                  individualCostOverrides
                                                      .remove(username);
                                                }
                                              },
                                            ),
                                          ),
                                          SizedBox(width: 8),
                                          Expanded(
                                            child: TextField(
                                              style: TextStyle(fontSize: 14),
                                              decoration: InputDecoration(
                                                hintText: _isHebrew
                                                    ? 'מה סיבת השינוי?'
                                                    : 'Why was it changed?',
                                                hintStyle: TextStyle(
                                                    fontSize: 13,
                                                    color: Colors.grey),
                                                isDense: true,
                                                contentPadding:
                                                    EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 10),
                                                border: OutlineInputBorder(),
                                                labelText: _isHebrew
                                                    ? 'הערה'
                                                    : 'Note',
                                                labelStyle:
                                                    TextStyle(fontSize: 13),
                                              ),
                                              onChanged: (val) {
                                                if (val.trim().isNotEmpty) {
                                                  individualCostNotes[
                                                      username] = val.trim();
                                                } else {
                                                  individualCostNotes
                                                      .remove(username);
                                                }
                                              },
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          )
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    style: _dlgSecondaryStyle(),
                    onPressed: () => Navigator.pop(context),
                    child: Text(_isHebrew ? 'ביטול' : 'Cancel')),
                ElevatedButton(
                  onPressed: () async {
                    Navigator.pop(context);
                    // Call Backend
                    try {
                      int? baseCost = int.tryParse(costController.text);
                      int? hallCost =
                          int.tryParse(hallCostController.text.trim());

                      // Format date and time
                      final timeStr = _formatTime(selectedTime);

                      final response =
                          await apiService.postQueued('finance/record-game', {
                        'date': selectedDate.toIso8601String(),
                        'time': timeStr,
                        'enlistedPlayers': selectedUsernames,
                        'notes': notesController.text,
                        'base_cost': baseCost,
                        if (hallCost != null) 'hall_cost': hallCost,
                        'force_base_cost': forceOverrideAll,
                        'specific_player_costs':
                            individualCostOverrides.isNotEmpty
                                ? individualCostOverrides
                                : null,
                        'specific_player_notes': individualCostNotes.isNotEmpty
                            ? individualCostNotes
                            : null,
                      });

                      if (response['success']) {
                        final queued = response['queued'] == true;
                        _showSuccess(queued
                            ? (_isHebrew
                                ? 'נשמר במצב לא מקוון. יסונכרן כשיהיה חיבור.'
                                : 'Saved offline. Will sync when online.')
                            : (_isHebrew
                                ? 'המשחק נשמר בהצלחה!'
                                : 'Game saved successfully!'));
                      } else {
                        _showError(response['message']);
                      }
                    } catch (e) {
                      _showError(_isHebrew
                          ? 'שגיאה בשמירת המשחק: $e'
                          : 'Error saving game: $e');
                    }
                  },
                  child: Text(_isHebrew ? 'שמירת משחק' : 'Save Game'),
                  style: _dlgPrimaryStyle(),
                ),
              ],
            );
          },
        ));
      },
    );
  }

  Future<void> _showManageSessionDialog(String gameSessionId) async {
    // Load session data
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => Center(child: CircularProgressIndicator()),
    );

    try {
      final response =
          await apiService.get('finance/game-session-players/$gameSessionId');
      Navigator.of(context).pop(); // Close loading

      if (!mounted) return;

      if (response['success'] != true) {
        _showError(_isHebrew
            ? 'טעינת המפגש נכשלה: ${response['message']}'
            : 'Failed to load session: ${response['message']}');
        return;
      }

      final game = response['game'];
      final sessionPlayers =
          List<Map<String, dynamic>>.from(response['players']);
      final notesController =
          TextEditingController(text: (game['notes'] ?? '').toString());
      final baseCostController =
          TextEditingController(text: (game['base_cost'] ?? '').toString());
      String? addPlayerUsername;
      bool isAddingPlayer = false;
      String? addPlayerSaveStatus;
      bool addPlayerSaved = false;
      final addCostController = TextEditingController();
      final addNoteController = TextEditingController();

      // Show management dialog
      showDialog(
        context: context,
        builder: (context) => _withDir(StatefulBuilder(
          builder: (context, setState) {
            final activeUsernames =
                sessionPlayers.map((p) => p['username'].toString()).toSet();
            final availablePlayers = players
                .where((p) => !activeUsernames.contains(p['username']))
                .map((p) => p['username'].toString())
                .toList()
              ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

            Future<void> saveGameDetails() async {
              try {
                final parsedCost = int.tryParse(baseCostController.text.trim());
                final updateData = {
                  'notes': notesController.text.trim(),
                  if (parsedCost != null) 'base_cost': parsedCost,
                };
                final updateRes = await apiService.put(
                  'finance/game-sessions/$gameSessionId',
                  updateData,
                );
                if (updateRes['success'] == true) {
                  final updatedGame = updateRes['game'];
                  if (updatedGame is Map<String, dynamic>) {
                    game['notes'] = updatedGame['notes'];
                    game['base_cost'] = updatedGame['base_cost'];
                  }
                  await _invalidateTeamSummaryCache();
                  _showSuccess(_isHebrew
                      ? 'פרטי המשחק עודכנו'
                      : 'Game details updated');
                  setState(() {});
                } else {
                  _showError(updateRes['message'] ??
                      (_isHebrew ? 'העדכון נכשל' : 'Update failed'));
                }
              } catch (e) {
                _showError(_isHebrew
                    ? 'שגיאה בעדכון המשחק: $e'
                    : 'Error updating game: $e');
              }
            }

            Future<void> addPlayerToSession() async {
              final username = addPlayerUsername;
              if (username == null || username.isEmpty) {
                _showError(_isHebrew
                    ? 'יש לבחור שחקן קודם'
                    : 'Choose a player first');
                return;
              }

              try {
                setState(() {
                  isAddingPlayer = true;
                  addPlayerSaved = false;
                  addPlayerSaveStatus = _isHebrew
                      ? 'שומר במסד הנתונים...'
                      : 'Saving to database...';
                });
                final parsedCost = int.tryParse(addCostController.text.trim());
                final addRes = await apiService.post(
                  'finance/game-sessions/$gameSessionId/players',
                  {
                    'username': username,
                    if (parsedCost != null) 'applied_cost': parsedCost,
                    'adjustment_note': addNoteController.text.trim(),
                  },
                );
                if (addRes['success'] == true) {
                  final newPlayer = addRes['player'];
                  if (newPlayer is Map<String, dynamic>) {
                    sessionPlayers.add(newPlayer);
                  }
                  addPlayerUsername = null;
                  addCostController.clear();
                  addNoteController.clear();
                  await _invalidateTeamSummaryCache();
                  setState(() {
                    isAddingPlayer = false;
                    addPlayerSaved = true;
                    addPlayerSaveStatus = _isHebrew
                        ? '$username נשמר במסד הנתונים ונוסף למשחק הזה'
                        : '$username saved in database and added to this game';
                  });
                } else {
                  setState(() {
                    isAddingPlayer = false;
                    addPlayerSaved = false;
                    addPlayerSaveStatus = addRes['message']?.toString() ??
                        (_isHebrew ? 'השמירה נכשלה' : 'Save failed');
                  });
                  _showError(addRes['message'] ??
                      (_isHebrew ? 'ההוספה נכשלה' : 'Add failed'));
                }
              } catch (e) {
                setState(() {
                  isAddingPlayer = false;
                  addPlayerSaved = false;
                  addPlayerSaveStatus =
                      _isHebrew ? 'השמירה נכשלה' : 'Save failed';
                });
                _showError(_isHebrew
                    ? 'שגיאה בהוספת שחקן: $e'
                    : 'Error adding player: $e');
              }
            }

            Future<void> editSessionPlayer(
              Map<String, dynamic> player,
              int index,
            ) async {
              final costController = TextEditingController(
                text: (player['applied_cost'] ?? '').toString(),
              );
              final noteController = TextEditingController(
                text: (player['adjustment_note'] ?? '').toString(),
              );

              final shouldSave = await showDialog<bool>(
                context: context,
                builder: (ctx) => _withDir(AlertDialog(
                  title: _dlgTitle(Icons.edit_rounded,
                      _isHebrew ? 'עריכת חיוב שחקן' : 'Edit Player Charge'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: costController,
                        keyboardType: TextInputType.number,
                        style: TextStyle(fontSize: 16),
                        decoration: InputDecoration(
                          labelText: _isHebrew ? 'עלות' : 'Cost',
                          labelStyle: TextStyle(fontSize: 16),
                        ),
                      ),
                      SizedBox(height: 12),
                      TextField(
                        controller: noteController,
                        style: TextStyle(fontSize: 16),
                        decoration: InputDecoration(
                          labelText: _isHebrew ? 'הערה' : 'Note',
                          labelStyle: TextStyle(fontSize: 16),
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      style: _dlgSecondaryStyle(),
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(_isHebrew ? 'ביטול' : 'Cancel'),
                    ),
                    ElevatedButton(
                      style: _dlgPrimaryStyle(),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(_isHebrew ? 'שמירה' : 'Save'),
                    ),
                  ],
                )),
              );

              if (shouldSave != true) return;

              try {
                final parsedCost = int.tryParse(costController.text.trim());
                if (parsedCost == null) {
                  _showError(_isHebrew
                      ? 'העלות חייבת להיות מספר'
                      : 'Cost must be a number');
                  return;
                }

                final updateRes = await apiService.put(
                  'finance/game-attendance/${player['attendance_id']}',
                  {
                    'applied_cost': parsedCost,
                    'adjustment_note': noteController.text.trim(),
                  },
                );
                if (updateRes['success'] == true) {
                  final updatedPlayer = updateRes['player'];
                  if (updatedPlayer is Map<String, dynamic>) {
                    sessionPlayers[index] = updatedPlayer;
                  }
                  await _invalidateTeamSummaryCache();
                  _showSuccess(_isHebrew
                      ? 'חיוב השחקן עודכן'
                      : 'Player charge updated');
                  setState(() {});
                } else {
                  _showError(updateRes['message'] ??
                      (_isHebrew ? 'העדכון נכשל' : 'Update failed'));
                }
              } catch (e) {
                _showError(_isHebrew
                    ? 'שגיאה בעדכון שחקן: $e'
                    : 'Error updating player: $e');
              }
            }

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.people, color: AppTheme.primaryGreen, size: 26),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            _isHebrew
                                ? 'ניהול מפגש (${sessionPlayers.length})'
                                : 'Manage Session (${sessionPlayers.length})',
                            style: TextStyle(
                                fontSize: 21, fontWeight: FontWeight.w700)),
                        Text(gameSessionId,
                            style: TextStyle(
                                fontSize: 14, color: AppTheme.textSecondary)),
                        Text(
                            _isHebrew
                                ? '${sessionPlayers.length} שחקנים מחויבים'
                                : '${sessionPlayers.length} charged players',
                            style: TextStyle(
                                fontSize: 14, color: AppTheme.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              content: Container(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_isHebrew ? 'פרטי המשחק' : 'Game Details',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 8),
                      Row(
                        children: [
                          SizedBox(
                            width: 120,
                            child: TextField(
                              controller: baseCostController,
                              keyboardType: TextInputType.number,
                              style: TextStyle(fontSize: 15),
                              decoration: InputDecoration(
                                labelText:
                                    _isHebrew ? 'עלות בסיס' : 'Base Cost',
                                labelStyle: TextStyle(fontSize: 15),
                                isDense: true,
                              ),
                            ),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: notesController,
                              style: TextStyle(fontSize: 15),
                              decoration: InputDecoration(
                                labelText: _isHebrew ? 'הערות' : 'Notes',
                                labelStyle: TextStyle(fontSize: 15),
                                isDense: true,
                              ),
                            ),
                          ),
                          SizedBox(width: 8),
                          IconButton(
                            tooltip:
                                _isHebrew ? 'שמירת פרטים' : 'Save details',
                            onPressed: saveGameDetails,
                            icon: Icon(Icons.save, color: AppTheme.primaryGreen),
                          ),
                        ],
                      ),
                      SizedBox(height: 16),
                      Text(_isHebrew ? 'הוספת שחקן' : 'Add Player',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: addPlayerUsername,
                        decoration: InputDecoration(
                          labelText: _isHebrew ? 'שחקן' : 'Player',
                          labelStyle: TextStyle(fontSize: 15),
                          isDense: true,
                        ),
                        items: availablePlayers
                            .map(
                              (username) => DropdownMenuItem(
                                value: username,
                                child: Text(username),
                              ),
                            )
                            .toList(),
                        onChanged: availablePlayers.isEmpty
                            ? null
                            : (value) {
                                setState(() {
                                  addPlayerUsername = value;
                                  addPlayerSaveStatus = null;
                                  addPlayerSaved = false;
                                });
                              },
                      ),
                      SizedBox(height: 8),
                      Row(
                        children: [
                          SizedBox(
                            width: 110,
                            child: TextField(
                              controller: addCostController,
                              keyboardType: TextInputType.number,
                              style: TextStyle(fontSize: 15),
                              decoration: InputDecoration(
                                labelText: _isHebrew ? 'עלות' : 'Cost',
                                labelStyle: TextStyle(fontSize: 15),
                                isDense: true,
                              ),
                            ),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: addNoteController,
                              style: TextStyle(fontSize: 15),
                              decoration: InputDecoration(
                                labelText: _isHebrew ? 'הערה' : 'Note',
                                labelStyle: TextStyle(fontSize: 15),
                                isDense: true,
                              ),
                            ),
                          ),
                          SizedBox(width: 8),
                          IconButton(
                            tooltip: _isHebrew ? 'הוספת שחקן' : 'Add player',
                            onPressed:
                                availablePlayers.isEmpty || isAddingPlayer
                                    ? null
                                    : addPlayerToSession,
                            icon: isAddingPlayer
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(Icons.person_add,
                                    color: AppTheme.primaryGreen),
                          ),
                        ],
                      ),
                      if (addPlayerSaveStatus != null) ...[
                        SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding:
                              EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: addPlayerSaved
                                ? Colors.green[50]
                                : isAddingPlayer
                                    ? Colors.blue[50]
                                    : Colors.red[50],
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: addPlayerSaved
                                  ? Colors.green.shade200
                                  : isAddingPlayer
                                      ? Colors.blue.shade200
                                      : Colors.red.shade200,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                addPlayerSaved
                                    ? Icons.check_circle
                                    : isAddingPlayer
                                        ? Icons.sync
                                        : Icons.error,
                                color: addPlayerSaved
                                    ? Colors.green[700]
                                    : isAddingPlayer
                                        ? Colors.blue[700]
                                        : Colors.red[700],
                                size: 18,
                              ),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  addPlayerSaveStatus!,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: addPlayerSaved
                                        ? Colors.green[800]
                                        : isAddingPlayer
                                            ? Colors.blue[800]
                                            : Colors.red[800],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      SizedBox(height: 16),
                      Text(_isHebrew ? 'שחקנים' : 'Players',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppTheme.primaryGreen)),
                      SizedBox(height: 8),
                      if (sessionPlayers.isEmpty)
                        Text(
                            _isHebrew
                                ? 'אין שחקנים במפגש הזה'
                                : 'No players in this session',
                            style: TextStyle(fontSize: 15))
                      else
                        SizedBox(
                          height: 320,
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: sessionPlayers.length,
                            itemBuilder: (ctx, idx) {
                              final player = sessionPlayers[idx];
                              return Card(
                                margin: EdgeInsets.symmetric(vertical: 4),
                                child: ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: AppTheme.mintTint,
                                    child: Text(
                                      player['username'][0].toUpperCase(),
                                      style: TextStyle(
                                          color: AppTheme.primaryDark),
                                    ),
                                  ),
                                  title: Text(player['username'],
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold)),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(_isHebrew
                                          ? 'עלות: ${player['applied_cost']}₪'
                                          : 'Cost: ${player['applied_cost']}₪'),
                                      if (player['adjustment_note'] != null &&
                                          player['adjustment_note']
                                              .toString()
                                              .isNotEmpty)
                                        Text(
                                            _isHebrew
                                                ? 'הערה: ${player['adjustment_note']}'
                                                : 'Note: ${player['adjustment_note']}',
                                            style: TextStyle(
                                                fontSize: 13,
                                                fontStyle: FontStyle.italic)),
                                    ],
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: Icon(Icons.edit,
                                            color: AppTheme.primaryGreen),
                                        onPressed: () =>
                                            editSessionPlayer(player, idx),
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.delete,
                                            color: AppTheme.danger),
                                        onPressed: () async {
                                          bool? confirm =
                                              await showDialog<bool>(
                                            context: context,
                                            builder: (ctx) =>
                                                _withDir(AlertDialog(
                                              title: _dlgTitle(
                                                  Icons.person_remove_rounded,
                                                  _isHebrew
                                                      ? 'להסיר את השחקן?'
                                                      : 'Remove Player?',
                                                  color: AppTheme.danger),
                                              content: Text(
                                                  _isHebrew
                                                      ? 'להסיר את ${player['username']} מהמפגש הזה? החיוב שלו יבוטל.'
                                                      : 'Remove ${player['username']} from this game session? This will cancel their charge.',
                                                  style:
                                                      TextStyle(fontSize: 16)),
                                              actions: [
                                                TextButton(
                                                    style:
                                                        _dlgSecondaryStyle(),
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            ctx, false),
                                                    child: Text(_isHebrew
                                                        ? 'ביטול'
                                                        : 'Cancel')),
                                                ElevatedButton(
                                                  onPressed: () =>
                                                      Navigator.pop(ctx, true),
                                                  style: _dlgPrimaryStyle(
                                                      color: AppTheme.danger),
                                                  child: Text(_isHebrew
                                                      ? 'הסרה'
                                                      : 'Remove'),
                                                ),
                                              ],
                                            )),
                                          );

                                          if (confirm == true) {
                                            try {
                                              final deleteRes =
                                                  await apiService.delete(
                                                      'finance/delete-attendance/${player['attendance_id']}');
                                              if (deleteRes['success']) {
                                                _showSuccess(_isHebrew
                                                    ? 'השחקן הוסר מהמפגש'
                                                    : 'Player removed from session');
                                                await _invalidateTeamSummaryCache();
                                                setState(() {
                                                  sessionPlayers.removeAt(idx);
                                                });
                                              } else {
                                                _showError(
                                                    deleteRes['message']);
                                              }
                                            } catch (e) {
                                              _showError(_isHebrew
                                                  ? 'שגיאה בהסרת שחקן: $e'
                                                  : 'Error removing player: $e');
                                            }
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  style: _dlgSecondaryStyle(),
                  onPressed: () => Navigator.pop(context),
                  child: Text(_isHebrew ? 'סגור' : 'Close'),
                ),
              ],
            );
          },
        )),
      );
    } catch (e) {
      Navigator.of(context).pop(); // Close loading
      if (!mounted) return;
      _showError(_isHebrew
          ? 'שגיאה בטעינת המפגש: $e'
          : 'Error loading session: $e');
    }
  }

  Future<void> _showPlayerFinancials(Map<String, dynamic> player) async {
    // Show loading first?
    // We will load data inside the dialog or before.
    // Let's load inside a StatefulBuilder in the dialog.

    showDialog(
      context: context,
      builder: (context) => PlayerFinancialDialog(
          username: player['username'], apiService: apiService),
    );
  }

  void _showPendingQueueDialog() async {
    final items = await apiService.getQueueItems();
    final stats = await apiService.getQueueStats();

    showDialog(
      context: context,
      builder: (ctx) => _withDir(StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: _dlgTitle(
              Icons.cloud_off,
              _isHebrew
                  ? 'פעולות ממתינות (${items.length})'
                  : 'Pending Actions (${items.length})',
              color: AppTheme.warning),
          content: SizedBox(
            width: double.maxFinite,
            height: 300,
            child: items.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.check_circle, color: Colors.green, size: 48),
                        SizedBox(height: 8),
                        Text(
                            _isHebrew
                                ? 'אין פעולות ממתינות'
                                : 'No pending actions',
                            style: TextStyle(fontSize: 16)),
                        Text(_isHebrew ? 'הכול מסונכרן!' : 'All synced!',
                            style: TextStyle(color: Colors.grey)),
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

                      String description =
                          _getActionDescription(method, endpoint, item['body']);

                      return Card(
                        child: ListTile(
                          leading: Icon(
                            method == 'DELETE'
                                ? Icons.delete
                                : Icons.cloud_upload,
                            color:
                                method == 'DELETE' ? Colors.red : Colors.blue,
                          ),
                          title:
                              Text(description, style: TextStyle(fontSize: 13)),
                          subtitle: Text(
                            _isHebrew
                                ? 'ניסיונות: $attempts | ${_formatTime(createdAt)}'
                                : 'Attempts: $attempts | ${_formatTime(createdAt)}',
                            style: TextStyle(fontSize: 11),
                          ),
                          trailing: IconButton(
                            icon: Icon(Icons.delete_outline, color: Colors.red),
                            onPressed: () async {
                              await apiService.removeFromQueue(item['id']);
                              final newItems = await apiService.getQueueItems();
                              setDialogState(() => items
                                ..clear()
                                ..addAll(newItems));
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              style: _dlgSecondaryStyle(),
              onPressed: () => Navigator.pop(ctx),
              child: Text(_isHebrew ? 'סגור' : 'Close'),
            ),
            if (items.isNotEmpty) ...[
              TextButton(
                style: _dlgSecondaryStyle(color: AppTheme.danger),
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => _withDir(AlertDialog(
                      title: _dlgTitle(Icons.delete_sweep_rounded,
                          _isHebrew ? 'לנקות הכול?' : 'Clear All?',
                          color: AppTheme.danger),
                      content: Text(
                          _isHebrew
                              ? 'למחוק את כל ${items.length} הפעולות הממתינות? לא ניתן לבטל פעולה זו.'
                              : 'Are you sure you want to delete all ${items.length} pending actions? This cannot be undone.',
                          style: TextStyle(fontSize: 16)),
                      actions: [
                        TextButton(
                            style: _dlgSecondaryStyle(),
                            onPressed: () => Navigator.pop(ctx, false),
                            child: Text(_isHebrew ? 'ביטול' : 'Cancel')),
                        ElevatedButton(
                          style: _dlgPrimaryStyle(color: AppTheme.danger),
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(_isHebrew ? 'מחיקה' : 'Delete'),
                        ),
                      ],
                    )),
                  );
                  if (confirmed == true) {
                    await apiService.clearQueue();
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                          content: _snackText(
                              _isHebrew ? 'התור נוקה' : 'Queue cleared')),
                    );
                  }
                },
                child: Text(_isHebrew ? 'ניקוי הכול' : 'Clear All'),
              ),
              ElevatedButton(
                style: _dlgPrimaryStyle(),
                onPressed: () async {
                  Navigator.pop(ctx);
                  await apiService.processQueue();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                        content: _snackText(
                            _isHebrew ? 'מסנכרן...' : 'Syncing...')),
                  );
                },
                child: Text(_isHebrew ? 'סנכרן עכשיו' : 'Sync Now'),
              ),
            ],
          ],
        ),
      )),
    );
  }

  String _getActionDescription(String method, String endpoint, dynamic body) {
    final bodyMap = body is Map<String, dynamic> ? body : <String, dynamic>{};
    final amount = bodyMap['amount'];
    final username = bodyMap['username'] ?? bodyMap['player_username'] ?? '';

    if (endpoint.contains('add-payment')) {
      return '${_isHebrew ? 'תשלום' : 'Payment'}: ${amount != null ? "₪$amount" : ""} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('record-game')) {
      final fee = bodyMap['game_fee'] ?? bodyMap['fee'];
      return '${_isHebrew ? 'משחק' : 'Game'}: ${fee != null ? "₪$fee" : ""} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('delete-payment')) {
      return '${_isHebrew ? 'מחיקת תשלום' : 'Delete Payment'} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('delete-attendance')) {
      return '${_isHebrew ? 'מחיקת נוכחות' : 'Delete Attendance'} ${username.isNotEmpty ? "($username)" : ""}';
    }
    if (endpoint.contains('enlist')) {
      return '${_isHebrew ? 'רישום שחקן' : 'Enlist Player'} ${username.isNotEmpty ? "($username)" : ""}';
    }
    return '$method: $endpoint';
  }

  String _formatTime(String isoString) {
    try {
      final d = DateTime.parse(isoString);
      return '${d.day}/${d.month} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return isoString;
    }
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    _queueSub?.cancel();
    _syncedSub?.cancel();
    _rejectedSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final direction = _isHebrew ? TextDirection.rtl : TextDirection.ltr;
    if (accessDenied) {
      return Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Center(
            child: Text(_isHebrew ? 'הגישה נדחתה' : 'Access Denied',
                style: TextStyle(color: AppTheme.danger, fontSize: 24)),
          ),
        ),
      );
    }

    return Directionality(
      textDirection: direction,
      child: Scaffold(
        backgroundColor: AppTheme.backgroundLight,
        body: isLoading
            ? Center(child: CircularProgressIndicator())
            : _buildContent(),
      ),
    );
  }

  void _toggleEnlist(String username, bool shouldEnlist) {
    setState(() {
      if (shouldEnlist) {
        if (!selectedUsernames.contains(username)) {
          selectedUsernames.add(username);
        }
      } else {
        selectedUsernames.remove(username);
      }
      _sortPlayersInternal();
    });
  }

  /// Opens a big, scrollable list to pick the player's role.
  Future<void> _pickRole(String username) async {
    final current = _roleOf(username);
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => _withDir(SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.fromLTRB(16, 0, 16, 20),
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text(
                  _isHebrew
                      ? 'תפקיד של $username'
                      : 'Role of $username',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                ),
              ),
              for (final role in const ['player', 'guest', 'manager'])
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: Material(
                    color: role == current
                        ? AppTheme.mintTint
                        : AppTheme.backgroundLight,
                    borderRadius: BorderRadius.circular(18),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => Navigator.pop(ctx, role),
                      child: Container(
                        constraints: BoxConstraints(minHeight: 68),
                        padding:
                            EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                        child: Row(
                          children: [
                            Icon(
                              role == 'manager'
                                  ? Icons.emoji_events
                                  : (role == 'guest'
                                      ? Icons.visibility_outlined
                                      : Icons.sports_basketball),
                              size: 30,
                              color: AppTheme.primaryGreen,
                            ),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                _roleLabel(role),
                                style: TextStyle(
                                    fontSize: 20, fontWeight: FontWeight.w700),
                              ),
                            ),
                            if (role == current)
                              Icon(Icons.check_circle,
                                  size: 28, color: AppTheme.primaryGreen),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      )),
    );
    if (chosen == null || chosen == current || !mounted) return;
    setState(() {
      playerRoles[username] = chosen;
      _sortPlayersInternal();
    });
  }

  void _showFullPlayerName(String username) {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
          title: Text(_isHebrew ? 'שם השחקן' : 'Player Name'),
          content: SelectableText(
            username,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(_isHebrew ? 'סגור' : 'Close'),
            ),
          ],
        ),
      ),
    );
  }

  String _roleLabel(String role) {
    switch (role) {
      case 'manager':
        return _isHebrew ? 'מנהל' : 'Manager';
      case 'guest':
        return _isHebrew ? 'אורח' : 'Guest';
      default:
        return _isHebrew ? 'שחקן' : 'Player';
    }
  }

  String _sortLabelLocalized() {
    switch (_sortMode) {
      case PlayerSortMode.nameAsc:
        return _isHebrew ? 'א-ת' : 'A-Z';
      case PlayerSortMode.nameDesc:
        return _isHebrew ? 'ת-א' : 'Z-A';
      case PlayerSortMode.enlistedFirst:
        return _isHebrew ? 'רשומים קודם' : 'Enlisted';
      case PlayerSortMode.notEnlistedFirst:
        return _isHebrew ? 'לא רשומים קודם' : 'Not enlisted';
      case PlayerSortMode.managerFirst:
        return _isHebrew ? 'מנהלים קודם' : 'Managers';
      case PlayerSortMode.guestFirst:
        return _isHebrew ? 'אורחים קודם' : 'Guests';
    }
  }

  String _roleFilterLabelLocalized() {
    switch (_roleFilter) {
      case PlayerRoleFilter.noGuests:
        return _isHebrew ? 'ללא אורחים' : 'No Guests';
      case PlayerRoleFilter.guestsOnly:
        return _isHebrew ? 'אורחים בלבד' : 'Guests Only';
      case PlayerRoleFilter.all:
        return _isHebrew ? 'כל התפקידים' : 'All Roles';
    }
  }

  /// Menu entry with a check mark on the active choice.
  PopupMenuItem<T> _checkedMenuItem<T>(T value, String text, bool selected) {
    return PopupMenuItem<T>(
      value: value,
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 16,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          if (selected)
            Icon(Icons.check, size: 20, color: AppTheme.primaryGreen),
        ],
      ),
    );
  }

  /// Outlined 44px control used as the face of the sort / role menus.
  Widget _controlFace(String label) {
    return Container(
      height: 44,
      padding: EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          SizedBox(width: 4),
          Icon(Icons.keyboard_arrow_down,
              size: 18, color: AppTheme.textPrimary),
        ],
      ),
    );
  }

  Widget _countPill(String text, {required bool filled}) {
    return Container(
      height: 36,
      padding: EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: filled ? Colors.white : Colors.white.withOpacity(0.16),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 15,
          fontWeight: filled ? FontWeight.w800 : FontWeight.w600,
          color: filled ? AppTheme.primaryGreen : Colors.white,
        ),
      ),
    );
  }

  Widget _buildPlayerRow(Map<String, dynamic> player, {required bool isLast}) {
    final username = (player['username'] ?? '').toString();
    final isEnlisted = selectedUsernames.contains(username);
    final role = _roleOf(username);
    final isManager = role == 'manager';
    final isGuest = role == 'guest';
    final isPending = player['_pending'] == true;
    final roleLabel = _roleLabel(role);

    final checkbox = Semantics(
      checked: isEnlisted,
      label: username,
      child: InkResponse(
        radius: 28,
        onTap: () => _toggleEnlist(username, !isEnlisted),
        child: SizedBox(
          width: 56,
          height: 56,
          child: Center(
            child: AnimatedContainer(
              duration: Duration(milliseconds: 120),
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: isEnlisted ? AppTheme.primaryGreen : Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color:
                      isEnlisted ? AppTheme.primaryGreen : Color(0xFF8A9A91),
                  width: 2,
                ),
              ),
              child: isEnlisted
                  ? Icon(Icons.check, size: 18, color: Colors.white)
                  : null,
            ),
          ),
        ),
      ),
    );

    final nameBlock = Expanded(
      child: Tooltip(
        message: username,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _showFullPlayerName(username),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
                if (isPending)
                  Row(
                    children: [
                      Icon(Icons.cloud_upload_outlined,
                          size: 16, color: Colors.orange[800]),
                      SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          _isHebrew
                              ? 'נשמר במכשיר, מסתנכרן עם השרת'
                              : 'Saved on this device, syncing',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14, color: Colors.orange[800]),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final badge = (isManager || isGuest)
        ? Container(
            margin: EdgeInsetsDirectional.only(end: 8),
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            decoration: BoxDecoration(
              color: isManager ? Color(0xFFFFF3E0) : AppTheme.surfaceMuted,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              roleLabel,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: isManager ? Color(0xFF7A4300) : AppTheme.textSecondary,
              ),
            ),
          )
        : SizedBox.shrink();

    final walletButton = Tooltip(
      message: _isHebrew ? 'ארנק השחקן' : 'Player wallet',
      child: Material(
        color: AppTheme.backgroundLight,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _showPlayerFinancials(player),
          child: SizedBox(
            width: 56,
            height: 56,
            child: Icon(Icons.account_balance_wallet_outlined,
                size: 30, color: AppTheme.primaryGreen),
          ),
        ),
      ),
    );

    final moreMenu = PopupMenuButton<String>(
      tooltip: _isHebrew ? 'עוד פעולות' : 'More actions',
      padding: EdgeInsets.all(14),
      iconSize: 32,
      constraints: BoxConstraints(minWidth: 56, minHeight: 56),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      icon: Icon(Icons.more_vert, size: 32, color: AppTheme.textSecondary),
      onSelected: (action) {
        switch (action) {
          case 'role':
            _pickRole(username);
            break;
          case 'edit':
            _editPlayer(player);
            break;
          case 'delete':
            _deletePlayer(username);
            break;
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'role',
          height: 60,
          child: Row(
            children: [
              Icon(
                isManager
                    ? Icons.emoji_events
                    : (isGuest
                        ? Icons.visibility_outlined
                        : Icons.sports_basketball),
                size: 26,
                color: AppTheme.warning,
              ),
              SizedBox(width: 12),
              Flexible(
                child: Text(
                  _isHebrew
                      ? 'שינוי תפקיד (כעת: $roleLabel)'
                      : 'Change role (now: $roleLabel)',
                  style: TextStyle(fontSize: 18),
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'edit',
          height: 60,
          child: Row(
            children: [
              Icon(Icons.edit_outlined,
                  size: 26, color: AppTheme.primaryGreen),
              SizedBox(width: 12),
              Text(_isHebrew ? 'עריכה' : 'Edit',
                  style: TextStyle(fontSize: 18)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          height: 60,
          child: Row(
            children: [
              Icon(Icons.delete_outline, size: 26, color: AppTheme.danger),
              SizedBox(width: 12),
              Text(_isHebrew ? 'מחיקה' : 'Delete',
                  style: TextStyle(fontSize: 18, color: AppTheme.danger)),
            ],
          ),
        ),
      ],
    );

    return Container(
      constraints: BoxConstraints(minHeight: 76),
      padding: EdgeInsetsDirectional.only(start: 4, end: 4, top: 2, bottom: 2),
      decoration: BoxDecoration(
        color: _playersFromCache ? Colors.orange[50] : null,
        border: isLast
            ? null
            : Border(bottom: BorderSide(color: AppTheme.surfaceMuted)),
      ),
      child: Row(
        children: [
          checkbox,
          SizedBox(width: 6),
          nameBlock,
          badge,
          walletButton,
          SizedBox(width: 4),
          moreMenu,
        ],
      ),
    );
  }

  Widget _buildPlayersList() {
    final visiblePlayers = _visiblePlayers();
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        if (_playersFromCache)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Icon(Icons.cloud_off, color: Colors.orange[800], size: 18),
                SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _isHebrew
                        ? 'מוצגים שחקנים שמורים (לא מקוון)'
                        : 'Showing cached players (offline)',
                    style: TextStyle(color: Colors.orange[800], fontSize: 15),
                  ),
                ),
              ],
            ),
          ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppTheme.outlineSoft),
          ),
          child: visiblePlayers.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Text(
                      _isHebrew ? 'אין שחקנים להצגה' : 'No players to show',
                      style: TextStyle(
                          fontSize: 16, color: AppTheme.textSecondary),
                    ),
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < visiblePlayers.length; i++)
                      _buildPlayerRow(
                        Map<String, dynamic>.from(visiblePlayers[i] as Map),
                        isLast: i == visiblePlayers.length - 1,
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildContent() {
    final visibleCount = _visiblePlayers().length;
    final totalCount = players.length;
    final allVisibleSelected = _areAllVisibleSelected();

    return Stack(
      children: [
        AppTheme.background(),
        Column(
          children: [
            // SINGLE CACHE INDICATOR - only when there are pending items
            FutureBuilder<Map<String, dynamic>>(
              future: apiService.getQueueStats(),
              builder: (context, snapshot) {
                final pending = snapshot.data?['pending'] ?? 0;
                if (pending == 0 && !_isSyncing) return SizedBox.shrink();
                return GestureDetector(
                  onTap: _showPendingQueueDialog,
                  child: Container(
                    width: double.infinity,
                    color: Colors.orange[50],
                    constraints: BoxConstraints(minHeight: 44),
                    padding: EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_isSyncing) ...[
                          BasketballSpinner(size: 18),
                          SizedBox(width: 8),
                          Text(_isHebrew ? 'מסנכרן...' : 'Syncing...',
                              style: TextStyle(
                                  fontSize: 15, color: Colors.blue[800])),
                        ] else ...[
                          Icon(Icons.cloud_off, color: Colors.orange, size: 20),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _isHebrew
                                  ? '$pending ממתינים (לחץ לצפייה)'
                                  : '$pending pending (tap to view)',
                              style: TextStyle(
                                  fontSize: 15, color: Colors.orange[800]),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
            // HEADER STRIP: counts + add player
            Container(
              width: double.infinity,
              color: AppTheme.appBarGreen,
              padding: EdgeInsetsDirectional.fromSTEB(16, 0, 8, 10),
              child: Row(
                children: [
                  _countPill(
                    _isHebrew
                        ? 'משחקים: ${selectedUsernames.length}'
                        : 'Playing: ${selectedUsernames.length}',
                    filled: true,
                  ),
                  SizedBox(width: 8),
                  _countPill(
                    _isHebrew
                        ? 'מוצגים $visibleCount/$totalCount'
                        : 'Show: $visibleCount/$totalCount',
                    filled: false,
                  ),
                  Spacer(),
                  IconButton(
                    tooltip: _isHebrew ? 'הוספת שחקן' : 'Add Player',
                    onPressed: _addPlayer,
                    icon: Icon(Icons.person_add_alt_1,
                        color: Colors.white, size: 26),
                  ),
                ],
              ),
            ),
            // CONTROLS: sort, role filter, select all
            Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: PopupMenuButton<PlayerSortMode>(
                      tooltip: _isHebrew ? 'מיון שחקנים' : 'Sort Players',
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      onSelected: (mode) {
                        setState(() {
                          _sortMode = mode;
                          _sortPlayersInternal();
                        });
                      },
                      itemBuilder: (context) => [
                        _checkedMenuItem(
                            PlayerSortMode.nameAsc,
                            _isHebrew ? 'שם א-ת' : 'Name A-Z',
                            _sortMode == PlayerSortMode.nameAsc),
                        _checkedMenuItem(
                            PlayerSortMode.nameDesc,
                            _isHebrew ? 'שם ת-א' : 'Name Z-A',
                            _sortMode == PlayerSortMode.nameDesc),
                        _checkedMenuItem(
                            PlayerSortMode.enlistedFirst,
                            _isHebrew ? 'רשומים קודם' : 'Enlisted First',
                            _sortMode == PlayerSortMode.enlistedFirst),
                        _checkedMenuItem(
                            PlayerSortMode.notEnlistedFirst,
                            _isHebrew
                                ? 'לא רשומים קודם'
                                : 'Not Enlisted First',
                            _sortMode == PlayerSortMode.notEnlistedFirst),
                        _checkedMenuItem(
                            PlayerSortMode.managerFirst,
                            _isHebrew ? 'מנהלים קודם' : 'Managers First',
                            _sortMode == PlayerSortMode.managerFirst),
                        _checkedMenuItem(
                            PlayerSortMode.guestFirst,
                            _isHebrew ? 'אורחים קודם' : 'Guests First',
                            _sortMode == PlayerSortMode.guestFirst),
                      ],
                      child: _controlFace(
                        (_isHebrew ? 'מיון: ' : 'Sort: ') +
                            _sortLabelLocalized(),
                      ),
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: PopupMenuButton<PlayerRoleFilter>(
                      tooltip: _isHebrew ? 'סינון לפי תפקיד' : 'Role Filter',
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      onSelected: (mode) {
                        setState(() {
                          _roleFilter = mode;
                        });
                      },
                      itemBuilder: (context) => [
                        _checkedMenuItem(
                            PlayerRoleFilter.all,
                            _isHebrew ? 'כל התפקידים' : 'All Roles',
                            _roleFilter == PlayerRoleFilter.all),
                        _checkedMenuItem(
                            PlayerRoleFilter.noGuests,
                            _isHebrew ? 'ללא אורחים' : 'Hide Guests',
                            _roleFilter == PlayerRoleFilter.noGuests),
                        _checkedMenuItem(
                            PlayerRoleFilter.guestsOnly,
                            _isHebrew ? 'אורחים בלבד' : 'Guests Only',
                            _roleFilter == PlayerRoleFilter.guestsOnly),
                      ],
                      child: _controlFace(_roleFilterLabelLocalized()),
                    ),
                  ),
                  SizedBox(width: 8),
                  Material(
                    color: AppTheme.mintTint,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: _toggleSelectAllVisible,
                      child: Container(
                        height: 44,
                        padding: EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        child: Text(
                          allVisibleSelected
                              ? (_isHebrew ? 'בטל הכל' : 'Deselect All')
                              : (_isHebrew ? 'בחר הכל' : 'Select All'),
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryDark,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // PLAYERS LIST
            Expanded(
              child: isLoading
                  ? Center(child: CircularProgressIndicator())
                  : _buildPlayersList(),
            ),
          ],
        ),
        // PINNED ACTIONS
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: Row(
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: Color(0xFF0C3D26).withOpacity(0.25),
                        blurRadius: 20,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ElevatedButton(
                    onPressed: _showSaveGameDialog,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryGreen,
                      foregroundColor: Colors.white,
                      minimumSize: Size(64, 56),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18)),
                      textStyle:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                    child: Text(
                      _isHebrew
                          ? 'שמור משחק (${selectedUsernames.length})'
                          : 'Save Game (${selectedUsernames.length})',
                    ),
                  ),
                ),
              ),
              SizedBox(width: 10),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(
                      color: Color(0xFF0C3D26).withOpacity(0.12),
                      blurRadius: 20,
                      offset: Offset(0, 8),
                    ),
                  ],
                ),
                child: ElevatedButton(
                  onPressed: handleEnlistUsers,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: AppTheme.primaryGreen,
                    minimumSize: Size(64, 56),
                    padding: EdgeInsets.symmetric(horizontal: 18),
                    side: BorderSide(color: AppTheme.outlineSoft),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    textStyle:
                        TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  child: Text(_isHebrew ? 'עדכון' : 'Update'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ==========================================
// SEPARATE CLASS FOR FINANCIAL DIALOG
// ==========================================

class PlayerFinancialDialog extends StatefulWidget {
  final String username;
  final ApiService apiService;

  const PlayerFinancialDialog(
      {required this.username, required this.apiService});

  @override
  _PlayerFinancialDialogState createState() => _PlayerFinancialDialogState();
}

class _PlayerFinancialDialogState extends State<PlayerFinancialDialog> {
  bool loading = true;
  bool _isRefreshingData = false;
  // What is shown: server/cache data with pending changes applied on top.
  Map<String, dynamic>? data;
  // Last data from the server or cache, before pending changes.
  Map<String, dynamic>? _baseData;
  StreamSubscription<void>? _queueSub;
  String errorMessage = '';
  bool fromCache = false;
  int pendingQueue = 0;
  int failedQueue = 0;
  int lastSyncedCount = 0;
  String? lastSyncedAt;
  String? lastServerRefreshAt;
  bool _isSyncing = false;
  StreamSubscription<bool>? _syncSub;
  IO.Socket? _socket;
  Timer? _liveRefreshTimer;
  int? _teamId;
  DateTime? _lastLiveRefreshAt;
  static int _paymentSequence = 0;
  static const String _lastPaymentDebugKeyPrefix = 'last_payment_debug_';
  bool _isSubmittingPayment = false;
  String? _lastPaymentStatus;
  String? _lastPaymentTraceId;
  String? _lastPaymentEmailStatus;
  String? _lastPaymentMessage;
  String? _lastPaymentAtIso;
  bool _isDeletingRecord = false;
  bool _isHebrew = false;

  // Filter State: 'all', 'games', 'payments'
  String _filter = 'all';

  // For Adding Payment
  final amountController = TextEditingController();
  final notesController = TextEditingController();
  String paymentMethod = 'bit'; // Default

  @override
  void initState() {
    super.initState();
    _loadLanguage();
    _startSyncListener();
    _loadLastPaymentDebug();
    _initLiveUpdates();
    _fetchData();
  }

  Future<void> _loadLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    if (!mounted) return;
    setState(() => _isHebrew = isHebrew);
  }

  String get _lastPaymentDebugKey =>
      '$_lastPaymentDebugKeyPrefix${widget.username}';

  Future<void> _persistLastPaymentDebug({
    required String status,
    required String message,
    bool? queued,
    String? traceId,
    String? emailStatus,
  }) async {
    final payload = <String, dynamic>{
      'status': status,
      'message': message,
      'queued': queued,
      'trace_id': traceId,
      'email_status': emailStatus,
      'updated_at': DateTime.now().toIso8601String(),
    };
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastPaymentDebugKey, jsonEncode(payload));
    if (!mounted) return;
    setState(() {
      _lastPaymentStatus = status;
      _lastPaymentMessage = message;
      _lastPaymentTraceId = traceId;
      _lastPaymentEmailStatus = emailStatus;
      _lastPaymentAtIso = payload['updated_at'] as String;
    });
  }

  Future<void> _loadLastPaymentDebug() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_lastPaymentDebugKey);
      if (raw == null || raw.isEmpty) return;
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return;
      if (!mounted) return;
      setState(() {
        _lastPaymentStatus = parsed['status'] as String?;
        _lastPaymentMessage = parsed['message'] as String?;
        _lastPaymentTraceId = parsed['trace_id'] as String?;
        _lastPaymentEmailStatus = parsed['email_status'] as String?;
        _lastPaymentAtIso = parsed['updated_at'] as String?;
      });
    } catch (_) {
      // Keep UI stable even if debug payload is malformed.
    }
  }

  void _startSyncListener() {
    _syncSub = widget.apiService.isSyncing.listen((isSyncing) {
      if (!mounted) return;
      setState(() {
        _isSyncing = isSyncing;
      });
      if (!isSyncing) {
        _loadQueueStats();
        _fetchData(preferCache: false, keepDialogVisible: true);
      }
    });
    // Re-apply pending changes whenever the queue changes (added, sent,
    // cancelled, refused), without waiting for the server.
    _queueSub = widget.apiService.onQueueChanged.listen((_) {
      _reapplyPending();
      _loadQueueStats();
    });
  }

  /// Show [base] (server or cache data) with this player's pending payments
  /// and deletes applied on top.
  Future<void> _applyFinancialData(Map<String, dynamic> base) async {
    _baseData = base;
    final queue = await widget.apiService.getQueueItems();
    if (!mounted) return;
    setState(() {
      data = applyPendingFinancials(base, widget.username, queue);
      fromCache = base['_cached'] == true;
      lastServerRefreshAt = base['_cache_updated_at'] as String?;
    });
  }

  Future<void> _reapplyPending() async {
    final base = _baseData;
    if (base != null) await _applyFinancialData(base);
  }

  Future<void> _initLiveUpdates() async {
    final prefs = await SharedPreferences.getInstance();
    _teamId = prefs.getInt('team_id');
    _startRealtimeListener();
    _startPeriodicRefresh();
  }

  void _startRealtimeListener() {
    final teamId = _teamId;
    if (teamId == null) return;

    _socket?.dispose();
    final socket = IO.io(widget.apiService.apiUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
    });
    _socket = socket;

    socket.on('connect', (_) {
      socket.emit('joinTeam', {'team_id': teamId});
    });

    socket.on('financeSummaryUpdated', (payload) {
      if (!_belongsToMyTeam(payload)) return;
      _handlePaymentEmailStatus(payload);
      _handleRealtimeUpdate();
    });

    socket.connect();
  }

  bool _belongsToMyTeam(dynamic payload) {
    final teamId = _teamId;
    if (teamId == null) return true;
    if (payload is Map) {
      final raw = payload['team_id'];
      if (raw is int) return raw == teamId;
      if (raw is String) return int.tryParse(raw) == teamId;
    }
    return true;
  }

  void _handlePaymentEmailStatus(dynamic payload) {
    if (payload is! Map) return;
    if (payload['source'] != 'payment-email-status') return;
    if (payload['username']?.toString() != widget.username) return;

    final traceId = payload['trace_id']?.toString();
    if (_lastPaymentTraceId != null &&
        traceId != null &&
        traceId != _lastPaymentTraceId) {
      return;
    }

    final emailStatus = payload['email_status']?.toString() ?? 'unknown';
    final emailReason = payload['email_reason']?.toString();
    String message;

    if (emailStatus == 'sent') {
      message = _isHebrew
          ? 'התשלום נשמר במסד הנתונים. אימייל אישור נשלח.'
          : 'Payment saved in database. Confirmation email sent.';
    } else if (emailStatus == 'skipped') {
      message = _isHebrew
          ? 'התשלום נשמר במסד הנתונים. אימייל האישור דולג.'
          : 'Payment saved in database. Confirmation email skipped.';
      if (emailReason != null && emailReason.isNotEmpty) {
        message = _isHebrew
            ? '$message סיבה: $emailReason.'
            : '$message Reason: $emailReason.';
      }
    } else if (emailStatus == 'failed') {
      message = _isHebrew
          ? 'התשלום נשמר במסד הנתונים. שליחת אימייל האישור נכשלה.'
          : 'Payment saved in database. Confirmation email failed.';
    } else {
      message = _isHebrew
          ? 'התשלום נשמר במסד הנתונים. סטטוס אימייל: $emailStatus.'
          : 'Payment saved in database. Email status: $emailStatus.';
    }

    _persistLastPaymentDebug(
      status: 'success',
      message: message,
      queued: false,
      traceId: traceId,
      emailStatus: emailStatus,
    );

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: _snackText(message),
        backgroundColor:
            emailStatus == 'sent' ? Colors.green : Colors.orange[700],
      ),
    );
  }

  void _startPeriodicRefresh() {
    _liveRefreshTimer?.cancel();
    _liveRefreshTimer = Timer.periodic(const Duration(seconds: 35), (_) {
      _handleRealtimeUpdate();
    });
  }

  Future<void> _handleRealtimeUpdate() async {
    if (!mounted) return;
    final now = DateTime.now();
    if (_lastLiveRefreshAt != null &&
        now.difference(_lastLiveRefreshAt!) < const Duration(seconds: 1)) {
      return;
    }
    _lastLiveRefreshAt = now;
    await _fetchData(preferCache: false, keepDialogVisible: true);
  }

  Future<void> _fetchData(
      {bool preferCache = true, bool keepDialogVisible = false}) async {
    final hasCurrentData = data != null;
    final shouldKeepVisible = keepDialogVisible || hasCurrentData;
    setState(() {
      if (shouldKeepVisible) {
        _isRefreshingData = true;
      } else {
        loading = true;
      }
      errorMessage = '';
    });

    final cacheKey = 'cache_player_financials_${widget.username}';
    if (preferCache) {
      final cached = await widget.apiService.getFromCacheOnly(cacheKey);
      if (cached != null && cached['success'] == true && mounted) {
        await _applyFinancialData(cached);
        if (mounted && !shouldKeepVisible) {
          setState(() => loading = false);
        }
      }
    }

    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final response = await widget.apiService.getWithCache(
          'finance/player-financials/${widget.username}?ts=$ts',
          cacheKey: cacheKey);
      if (response['success'] == true) {
        await _applyFinancialData(response);
      } else {
        if (data == null) {
          setState(() {
            errorMessage = response['message'];
          });
        }
      }
    } catch (e) {
      if (data == null) {
        setState(() {
          errorMessage = e.toString();
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
          _isRefreshingData = false;
        });
      }
    }
    _loadQueueStats();
  }

  Future<void> _loadQueueStats() async {
    try {
      final stats = await widget.apiService.getQueueStats();
      setState(() {
        pendingQueue = stats['pending'] ?? 0;
        failedQueue = stats['failed'] ?? 0;
        lastSyncedCount = stats['last_synced_count'] ?? 0;
        lastSyncedAt = stats['last_synced_at'] as String?;
      });
    } catch (_) {}
  }

  String _generateClientPaymentId() {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final seq = _paymentSequence++;
    return '${widget.username}_${ts}_$seq';
  }

  Future<void> _addPayment() async {
    if (amountController.text.isEmpty ||
        _isSubmittingPayment ||
        _isDeletingRecord) {
      return;
    }
    final amount = int.tryParse(amountController.text.trim());
    if (amount == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: _snackText(_isHebrew
              ? 'יש להזין סכום במספר שלם'
              : 'Enter the amount as a whole number'),
          backgroundColor: Colors.red));
      return;
    }
    setState(() {
      _isSubmittingPayment = true;
      _lastPaymentStatus = 'saving';
      _lastPaymentMessage =
          _isHebrew ? 'שומר תשלום...' : 'Saving payment...';
      _lastPaymentTraceId = null;
      _lastPaymentEmailStatus = null;
      _lastPaymentAtIso = DateTime.now().toIso8601String();
    });
    try {
      final paymentPayload = {
        'username': widget.username,
        'client_payment_id': _generateClientPaymentId(),
        'amount': amount,
        'method': paymentMethod,
        'notes': notesController.text,
      };
      debugPrint(
        '[payment:add] queueing payload for ${widget.username}: $paymentPayload',
      );
      // Saved on this device and shown in the balance at once; sent to the
      // server in the background. client_payment_id makes a resend safe.
      await widget.apiService
          .enqueueWrite('POST', 'finance/add-payment', paymentPayload);
      amountController.clear();
      notesController.clear();
      await _persistLastPaymentDebug(
        status: 'queued',
        message: _isHebrew
            ? 'נשמר במכשיר, מסתנכרן עם השרת'
            : 'Saved on this device, syncing to the server',
        queued: true,
      );
      await _reapplyPending();
      await _loadQueueStats();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: _snackText(_isHebrew
              ? 'התשלום נשמר. הסנכרון לשרת מתבצע ברקע.'
              : 'Payment saved. Syncing to the server in the background.'),
          backgroundColor: Colors.green));
    } catch (e) {
      await _persistLastPaymentDebug(
        status: 'error',
        message: e.toString(),
        queued: false,
      );
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: _snackText(_isHebrew ? 'שגיאה: $e' : 'Error: $e'),
              backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isSubmittingPayment = false);
    }
  }

  Future<void> _deleteInfo(Map<String, dynamic> item) async {
    final String type = item['type'] as String;
    final String? queueId = item['queue_id'] as String?;
    final int? id = item['id'] as int?;
    // Confirm
    bool? confirm = await showDialog(
        context: context,
        builder: (ctx) => Directionality(
            textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
            child: AlertDialog(
                title: Row(children: [
                  Container(
                    padding: EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.danger.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.delete_outline_rounded,
                        color: AppTheme.danger, size: 26),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                        _isHebrew ? 'למחוק את הרשומה?' : 'Delete Record?',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 21)),
                  ),
                ]),
                content: Text(
                    _isHebrew
                        ? 'למחוק את ${type == 'payment' ? 'התשלום' : 'חיוב המשחק'}? הדבר ישפיע על היתרה.'
                        : 'Are you sure you want to delete this $type? This affects the balance.',
                    style: TextStyle(fontSize: 16)),
                actions: [
                  TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.textSecondary,
                        minimumSize: Size(88, 52),
                        textStyle:
                            TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(_isHebrew ? 'ביטול' : 'Cancel')),
                  ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(_isHebrew ? 'מחיקה' : 'Delete'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.danger,
                        foregroundColor: Colors.white,
                        minimumSize: Size(110, 52),
                        padding: EdgeInsets.symmetric(horizontal: 24),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                        textStyle:
                            TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ))
                ])));

    if (confirm != true) return;

    // A payment that has not reached the server yet: just cancel it locally.
    if (queueId != null) {
      final removed = await widget.apiService.removeFromQueue(queueId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: _snackText(removed
              ? (_isHebrew
                  ? 'התשלום הממתין בוטל'
                  : 'Pending payment cancelled')
              : (_isHebrew
                  ? 'התשלום נשלח כעת לשרת. אפשר לנסות שוב בעוד רגע.'
                  : 'This payment is being sent to the server right now. Try again in a moment.')),
          backgroundColor: removed ? Colors.green : Colors.orange));
      return;
    }
    if (id == null) return;

    try {
      setState(() {
        _isDeletingRecord = true;
        _lastPaymentStatus = 'deleting';
        _lastPaymentMessage = type == 'payment'
            ? (_isHebrew ? 'מוחק תשלום...' : 'Deleting payment...')
            : (_isHebrew ? 'מוחק חיוב משחק...' : 'Deleting game charge...');
        _lastPaymentTraceId = null;
        _lastPaymentEmailStatus = null;
        _lastPaymentAtIso = DateTime.now().toIso8601String();
      });
      String endpoint = type == 'payment'
          ? 'finance/delete-payment/$id'
          : 'finance/delete-attendance/$id';

      // Removed from the balance at once; sent to the server in the background.
      await widget.apiService.enqueueWrite('DELETE', endpoint, null,
          meta: {'username': widget.username});
      await _persistLastPaymentDebug(
        status: 'queued',
        message: _isHebrew
            ? 'המחיקה נשמרה במכשיר, מסתנכרנת עם השרת'
            : 'Delete saved on this device, syncing to the server',
        queued: true,
      );
      await _reapplyPending();
      await _loadQueueStats();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: _snackText(type == 'payment'
              ? (_isHebrew
                  ? 'התשלום נמחק. הסנכרון לשרת מתבצע ברקע.'
                  : 'Payment deleted. Syncing to the server in the background.')
              : (_isHebrew
                  ? 'חיוב המשחק נמחק. הסנכרון לשרת מתבצע ברקע.'
                  : 'Game charge deleted. Syncing to the server in the background.')),
          backgroundColor: Colors.green));
    } catch (e) {
      await _persistLastPaymentDebug(
        status: 'error',
        message: e.toString(),
        queued: false,
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(
              content: _snackText(_isHebrew ? 'שגיאה: $e' : 'Error: $e')));
    } finally {
      if (mounted) {
        setState(() => _isDeletingRecord = false);
      }
    }
  }

  Widget _snackText(String message) => Directionality(
        textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
        child: Text(message),
      );

  String _paymentMethodLabel(String method) {
    switch (method) {
      case 'bit':
        return _isHebrew ? 'ביט' : 'BIT';
      case 'cash':
        return _isHebrew ? 'מזומן' : 'CASH';
      case 'paybox':
        return _isHebrew ? 'פייבוקס' : 'PAYBOX';
      case 'other':
        return _isHebrew ? 'אחר' : 'OTHER';
      default:
        return method.toUpperCase();
    }
  }

  String _formatDate(String isoString) {
    try {
      DateTime d = DateTime.parse(isoString);
      List<String> days = _isHebrew
          ? ['ב׳', 'ג׳', 'ד׳', 'ה׳', 'ו׳', 'ש׳', 'א׳']
          : ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return "${days[d.weekday - 1]}, ${d.day}/${d.month}/${d.year}";
    } catch (e) {
      return isoString;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: _buildDialogBody(context),
    );
  }

  Widget _buildDialogBody(BuildContext context) {
    if (loading && data == null)
      return AlertDialog(
          content: SizedBox(
              height: 100, child: Center(child: CircularProgressIndicator())));
    if (errorMessage.isNotEmpty && data == null)
      return AlertDialog(
          content: Text(
              _isHebrew ? 'שגיאה: $errorMessage' : 'Error: $errorMessage'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(_isHebrew ? 'סגור' : 'Close'))
          ]);

    final financialData = data!;
    final balance = financialData['balance'] ?? 0;
    // history is an object { games: [...], payments: [...] }
    final historyObj = financialData['history'] as Map<String, dynamic>? ?? {};
    final history = historyObj['games'] as List<dynamic>? ?? [];
    final payments = historyObj['payments'] as List<dynamic>? ?? [];

    // Combine for 'all' or filtered
    List<Map<String, dynamic>> displayedList = [];

    if (_filter == 'all' || _filter == 'games') {
      for (var g in history) {
        displayedList.add({
          'type': 'game',
          'date': g['date'],
          'amount': -1 * ((g['applied_cost'] as num?) ?? 0),
          'desc': _isHebrew
              ? 'משחק (${g['notes'] ?? ''})'
              : 'Game (${g['notes'] ?? ''})',
          'id': g['attendance_id'] // Ensure ID available
        });
      }
    }
    if (_filter == 'all' || _filter == 'payments') {
      for (var p in payments) {
        displayedList.add({
          'type': 'payment',
          'date': p['date'],
          'amount': p['amount'],
          'desc': _isHebrew
              ? 'תשלום (${p['method']})'
              : 'Payment (${p['method']})',
          'id': p['payment_id'],
          // Set for payments saved on this device but not on the server yet.
          'queue_id': p['_queue_id'],
          'pending': p['_pending'] == true,
        });
      }
    }

    // Sort by date desc
    displayedList.sort((a, b) =>
        DateTime.parse(b['date']).compareTo(DateTime.parse(a['date'])));

    final balanceNum = balance as num;
    final balanceColor =
        balanceNum >= 0 ? AppTheme.primaryGreen : AppTheme.danger;
    final busy = _isSubmittingPayment || _isDeletingRecord;

    return AlertDialog(
      backgroundColor: Colors.white,
      insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      titlePadding: EdgeInsets.fromLTRB(20, 20, 20, 8),
      contentPadding: EdgeInsets.fromLTRB(20, 4, 20, 8),
      actionsPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
      title: Row(children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  _isHebrew
                      ? 'הארנק של ${widget.username}'
                      : '${widget.username} Wallet',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (_isRefreshingData) ...[
                SizedBox(width: 8),
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ],
          ),
        ),
        SizedBox(width: 8),
        Container(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
                color: balanceNum >= 0 ? AppTheme.mintTint : Color(0xFFFDECEA),
                borderRadius: BorderRadius.circular(20)),
            child: Text('${balanceNum >= 0 ? '+' : ''}$balance ₪',
                style: TextStyle(
                    color: balanceColor,
                    fontSize: 18,
                    fontWeight: FontWeight.w800)))
      ]),
      content: Container(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (fromCache)
              Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Text(
                    _isHebrew
                        ? 'מוצגים נתונים שמורים (לא מקוון)'
                        : 'Showing cached data (offline)',
                    style: TextStyle(color: Colors.orange[800], fontSize: 15)),
              ),
            _buildQueueInfo(),
            // FILTER BUTTONS
            Row(
              children: [
                Expanded(
                    child: _buildFilterBtn('all', _isHebrew ? 'הכל' : 'All')),
                SizedBox(width: 8),
                Expanded(
                    child: _buildFilterBtn(
                        'games', _isHebrew ? 'משחקים' : 'Games')),
                SizedBox(width: 8),
                Expanded(
                    child: _buildFilterBtn(
                        'payments', _isHebrew ? 'תשלומים' : 'Payments')),
              ],
            ),
            SizedBox(height: 12),

            // HISTORY LIST
            Expanded(
                child: displayedList.isEmpty
                    ? Center(
                        child: Text(
                            _isHebrew ? 'לא נמצאה היסטוריה' : 'No history found',
                            style: TextStyle(
                                fontSize: 16, color: AppTheme.textSecondary)))
                    : Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: fromCache ? Colors.orange[50] : Colors.white,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: AppTheme.outlineSoft),
                        ),
                        child: ListView.separated(
                            padding: EdgeInsets.zero,
                            itemCount: displayedList.length,
                            separatorBuilder: (_, __) => Divider(
                                height: 1, color: AppTheme.surfaceMuted),
                            itemBuilder: (ctx, idx) {
                              final item = displayedList[idx];
                              bool isPayment = item['type'] == 'payment';
                              final positive = item['amount'] >= 0;
                              return Padding(
                                padding: EdgeInsetsDirectional.only(
                                    start: 12, end: 4, top: 6, bottom: 6),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: isPayment
                                            ? AppTheme.mintTint
                                            : Color(0xFFFFF3E0),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        isPayment
                                            ? Icons.payments_outlined
                                            : Icons.sports_basketball,
                                        size: 22,
                                        color: isPayment
                                            ? AppTheme.primaryGreen
                                            : AppTheme.warning,
                                      ),
                                    ),
                                    SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(item['desc'],
                                              style: TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600,
                                                  color:
                                                      AppTheme.textPrimary)),
                                          Text(
                                              item['pending'] == true
                                                  ? '${_formatDate(item['date'])} · ${_isHebrew ? 'מסתנכרן עם השרת' : 'syncing to server'}'
                                                  : _formatDate(item['date']),
                                              style: TextStyle(
                                                  fontSize: 14,
                                                  color:
                                                      AppTheme.textSecondary)),
                                        ],
                                      ),
                                    ),
                                    Text(
                                        '${item['amount'] > 0 ? '+' : ''}${item['amount']}',
                                        textDirection: TextDirection.ltr,
                                        style: TextStyle(
                                            color: positive
                                                ? AppTheme.primaryGreen
                                                : AppTheme.danger,
                                            fontWeight: FontWeight.w800,
                                            fontSize: 17)),
                                    // DELETE BUTTON
                                    IconButton(
                                      tooltip: _isHebrew ? 'מחיקה' : 'Delete',
                                      icon: Icon(Icons.delete_outline,
                                          size: 24,
                                          color: AppTheme.textSecondary),
                                      onPressed: busy
                                          ? null
                                          : () => _deleteInfo(item),
                                    )
                                  ],
                                ),
                              );
                            }))),

            SizedBox(height: 8),

            // ADD PAYMENT
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.symmetric(horizontal: 4),
                shape: Border(),
                collapsedShape: Border(),
                title: Text(_isHebrew ? 'הוספת תשלום' : 'Add Payment',
                    style: TextStyle(
                        color: AppTheme.primaryGreen,
                        fontSize: 18,
                        fontWeight: FontWeight.w700)),
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        Row(children: [
                          Expanded(
                              child: TextField(
                                  enabled: !busy,
                                  controller: amountController,
                                  keyboardType: TextInputType.number,
                                  style: TextStyle(fontSize: 17),
                                  decoration: InputDecoration(
                                      labelText: _isHebrew ? 'סכום' : 'Amount',
                                      prefixIcon: Icon(Icons.attach_money)))),
                          SizedBox(width: 8),
                          DropdownButton<String>(
                              value: paymentMethod,
                              borderRadius: BorderRadius.circular(16),
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.textPrimary),
                              items: ['bit', 'cash', 'paybox', 'other']
                                  .map((e) => DropdownMenuItem(
                                      value: e, child: Text(_paymentMethodLabel(e))))
                                  .toList(),
                              onChanged: busy
                                  ? null
                                  : (v) => setState(() => paymentMethod = v!))
                        ]),
                        SizedBox(height: 10),
                        TextField(
                            enabled: !busy,
                            controller: notesController,
                            style: TextStyle(fontSize: 17),
                            decoration: InputDecoration(
                                labelText: _isHebrew
                                    ? 'הערות (לא חובה)'
                                    : 'Notes (Optional)')),
                        SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                              onPressed: busy ? null : _addPayment,
                              child: _isSubmittingPayment
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        ),
                                        SizedBox(width: 8),
                                        Text(_isHebrew
                                            ? 'שומר תשלום...'
                                            : 'Saving Payment...'),
                                      ],
                                    )
                                  : Text(_isHebrew
                                      ? 'שמירת תשלום'
                                      : 'Submit Payment')),
                        ),
                        if (_lastPaymentStatus != null) ...[
                          SizedBox(height: 10),
                          _buildLastPaymentDebugCard(),
                        ],
                      ],
                    ),
                  )
                ],
              ),
            )
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_isHebrew ? 'סגור' : 'Close',
                style: TextStyle(fontSize: 17)))
      ],
    );
  }

  Widget _buildFilterBtn(String mode, String label) {
    bool active = _filter == mode;
    return Material(
      color: active ? AppTheme.primaryGreen : AppTheme.surfaceMuted,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _filter = mode),
        child: Container(
            height: 44,
            alignment: Alignment.center,
            child: Text(label,
                style: TextStyle(
                    fontSize: 16,
                    color: active ? Colors.white : AppTheme.textPrimary,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w600))),
      ),
    );
  }

  Widget _buildQueueInfo() {
    final queueInfo = lastSyncedAt != null
        ? (_isHebrew
            ? 'תור סונכרן: $lastSyncedCount ב-${_fmtDateTime(lastSyncedAt)}'
            : 'Queue synced: $lastSyncedCount at ${_fmtDateTime(lastSyncedAt)}')
        : (_isHebrew ? 'התור טרם סונכרן' : 'Queue not synced yet');
    final serverInfo = lastServerRefreshAt != null
        ? (_isHebrew
            ? 'נתוני שרת עודכנו: ${_fmtDateTime(lastServerRefreshAt)}'
            : 'Server data updated: ${_fmtDateTime(lastServerRefreshAt)}')
        : (_isHebrew ? 'נתוני שרת טרם נטענו' : 'Server data not loaded yet');
    final queueLine = _isHebrew
        ? 'תור: $pendingQueue ממתינים${failedQueue > 0 ? " | $failedQueue נכשלו" : ""}'
        : 'Queue: $pendingQueue pending${failedQueue > 0 ? " | $failedQueue failed" : ""}';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.backgroundLight,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (_isSyncing) ...[
                BasketballSpinner(size: 16),
                SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  queueLine,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary),
                ),
              ),
            ],
          ),
          SizedBox(height: 2),
          Text(
            queueInfo,
            style: TextStyle(fontSize: 14, color: AppTheme.textSecondary),
          ),
          Text(
            serverInfo,
            style: TextStyle(fontSize: 14, color: AppTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  String _fmtDateTime(String? iso) {
    if (iso == null) return '';
    try {
      final d = DateTime.parse(iso);
      String two(int n) => n.toString().padLeft(2, '0');
      return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
    } catch (_) {
      return iso;
    }
  }

  Widget _buildLastPaymentDebugCard() {
    Color color;
    if (_lastPaymentStatus == 'saving' || _lastPaymentStatus == 'deleting') {
      color = Colors.blue[700]!;
    } else if (_lastPaymentStatus == 'success') {
      color = Colors.green[700]!;
    } else if (_lastPaymentStatus == 'queued') {
      color = Colors.orange[800]!;
    } else {
      color = Colors.red[700]!;
    }

    final emailText = _lastPaymentEmailStatus != null
        ? '${_isHebrew ? 'אימייל' : 'Email'}: $_lastPaymentEmailStatus'
        : '${_isHebrew ? 'אימייל' : 'Email'}: ${_isHebrew ? 'לא זמין' : 'n/a'}';
    final traceText = _lastPaymentTraceId != null
        ? '${_isHebrew ? 'מזהה מעקב' : 'Trace'}: $_lastPaymentTraceId'
        : '${_isHebrew ? 'מזהה מעקב' : 'Trace'}: ${_isHebrew ? 'לא זמין' : 'n/a'}';
    final atText = _fmtDateTime(_lastPaymentAtIso);

    final titleText = _lastPaymentStatus == 'saving'
        ? (_isHebrew ? 'שמירת התשלום מתבצעת' : 'Payment Save In Progress')
        : _lastPaymentStatus == 'deleting'
            ? (_isHebrew ? 'המחיקה מתבצעת' : 'Delete In Progress')
            : _lastPaymentStatus == 'success'
                ? (_isHebrew
                    ? 'פעולת הארנק האחרונה: נשמרה'
                    : 'Last Wallet Action: SAVED')
                : _lastPaymentStatus == 'queued'
                    ? (_isHebrew
                        ? 'פעולת הארנק האחרונה: בתור'
                        : 'Last Wallet Action: QUEUED')
                    : (_isHebrew
                        ? 'פעולת הארנק האחרונה: ${_lastPaymentStatus?.toUpperCase()}'
                        : 'Last Wallet Action: ${_lastPaymentStatus?.toUpperCase()}');

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titleText,
            style: TextStyle(
                color: color, fontSize: 15, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 4),
          Row(
            children: [
              if (_lastPaymentStatus == 'saving' ||
                  _lastPaymentStatus == 'deleting') ...[
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
              ],
              Expanded(
                child: Text(_lastPaymentMessage ?? '',
                    style: TextStyle(fontSize: 14)),
              ),
            ],
          ),
          if (_lastPaymentStatus != 'saving' &&
              _lastPaymentStatus != 'deleting') ...[
            SizedBox(height: 2),
            Text(emailText, style: TextStyle(fontSize: 14)),
            SizedBox(height: 2),
            Text(traceText, style: TextStyle(fontSize: 14)),
          ],
          if (atText.isNotEmpty) ...[
            SizedBox(height: 2),
            Text('${_isHebrew ? 'עודכן' : 'Updated'}: $atText',
                style: TextStyle(fontSize: 14)),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    _queueSub?.cancel();
    _liveRefreshTimer?.cancel();
    if (_teamId != null) {
      _socket?.emit('leaveTeam', {'team_id': _teamId});
    }
    _socket?.dispose();
    amountController.dispose();
    notesController.dispose();
    super.dispose();
  }
}
