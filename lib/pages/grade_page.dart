import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/api_service.dart';
import 'legend_page.dart';
import '../services/rankings_service.dart';
import '../services/pending_changes.dart';
import '../services/sync_hooks.dart';
import '../config/legend_config.dart';
import '../managers/asset_manager.dart';
import '../config/theme.dart';

import 'dart:async';
import 'package:flutter/services.dart';

enum GradeRoleFilter {
  all,
  hideGuests,
  guestsOnly,
}

class GradePage extends StatefulWidget {
  @override
  _GradePageState createState() => _GradePageState();
}

class _GradePageState extends State<GradePage> {
  final ApiService _apiService = ApiService();
  List<Map<String, dynamic>> grading = [];
  List<Map<String, dynamic>> _allGrading = [];
  Map<String, String> _playerRoles = {};
  GradeRoleFilter _roleFilter = GradeRoleFilter.hideGuests;
  String? user;

  // To track the currently frozen player
  String? _frozenPlayerUsername;

  // OverlayEntry for floating buttons
  OverlayEntry? _floatingButtonsOverlay;

  String? _selectedGradeButtonUsername;
  String? _selectedGradeButtonField;

  // Focus node for keyboard events
  final FocusNode _focusNode = FocusNode();
  Timer? _inputTimer;

  // True once the user changed a grade on screen; a late server refresh must
  // not overwrite those edits.
  bool _hasLocalEdits = false;

  // The grades each player had when the screen loaded (or when last saved).
  // Only players whose grades differ from this are sent to the server.
  Map<String, List<int>> _savedGrades = {};

  // Undo history for edits made on screen since the last save or reload:
  // each entry is a player and the grades he had before that edit.
  final List<MapEntry<String, List<int>>> _undoStack = [];
  // The grades each player has right now, to see what an edit changed.
  Map<String, List<int>> _lastGrades = {};
  bool _undoing = false;
  static const int _undoLimit = 100;

  bool _sameGrades(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Revert the last edit made on screen. Can be pressed again to go further
  /// back, down to what was loaded or last saved.
  void _undoLastChange() {
    if (_undoStack.isEmpty) return;
    _removeFloatingButtons(resetSelection: false);
    final last = _undoStack.removeLast();
    final index = _allGrading.indexWhere((p) => p['username'] == last.key);
    if (index == -1) return;
    final player = _allGrading[index];
    setState(() {
      _undoing = true;
      for (var i = 0; i < _gradeFields.length; i++) {
        player[_gradeFields[i]] = last.value[i];
      }
      _updatePlayerAverage(player);
      _undoing = false;
    });
  }

  static const List<String> _gradeFields = [
    'param1',
    'param2',
    'param3',
    'param4',
    'param5',
    'param6'
  ];

  List<int> _gradesOf(Map<String, dynamic> player) =>
      [for (final f in _gradeFields) ((player[f] as num?) ?? 0).round()];

  bool _changedSinceSaved(Map<String, dynamic> player) {
    final saved = _savedGrades[player['username']];
    if (saved == null) return true;
    final now = _gradesOf(player);
    for (var i = 0; i < now.length; i++) {
      if (now[i] != saved[i]) return true;
    }
    return false;
  }

  // Variable to track sorting order
  bool _isAscending = false; // Initial sorting is descending
  String _sport = 'bb'; // Default value

  // Language flag
  bool _isHebrew = false;

  String _teamImagePath = 'assets/images/basketball.png';

  // UI only: table (dense, fast entry) or cards (roomy). Remembered per device.
  static const String _viewModePref = 'grade_view_table_v1';
  bool _tableView = true;

  @override
  void initState() {
    super.initState();
    _loadLanguage();
    _loadViewMode();
    fetchInitialData();
    _loadTeamImage();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _inputTimer?.cancel();
    _removeFloatingButtons(
        resetSelection: false); // Prevent setState() during dispose
    super.dispose();
  }

  void _handleKeyEvent(RawKeyEvent event) {
    if (event is RawKeyDownEvent) {
      if (_selectedGradeButtonUsername == null ||
          _selectedGradeButtonField == null) return;

      // Keyboard navigation between cells (UI only).
      final key = event.logicalKey;
      final nextKey = _isHebrew
          ? LogicalKeyboardKey.arrowLeft
          : LogicalKeyboardKey.arrowRight;
      final prevKey = _isHebrew
          ? LogicalKeyboardKey.arrowRight
          : LogicalKeyboardKey.arrowLeft;
      if (key == LogicalKeyboardKey.tab) {
        _inputTimer?.cancel();
        _moveSelection(event.isShiftPressed ? -1 : 1, 0);
        return;
      } else if (key == nextKey) {
        _inputTimer?.cancel();
        _moveSelection(1, 0);
        return;
      } else if (key == prevKey) {
        _inputTimer?.cancel();
        _moveSelection(-1, 0);
        return;
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _inputTimer?.cancel();
        _moveSelection(0, 1);
        return;
      } else if (key == LogicalKeyboardKey.arrowUp) {
        _inputTimer?.cancel();
        _moveSelection(0, -1);
        return;
      } else if (key == LogicalKeyboardKey.escape) {
        _inputTimer?.cancel();
        setState(() {
          _selectedGradeButtonUsername = null;
          _selectedGradeButtonField = null;
        });
        return;
      }

      int? digit;
      if (event.logicalKey == LogicalKeyboardKey.digit0 ||
          event.logicalKey == LogicalKeyboardKey.numpad0)
        digit = 0;
      else if (event.logicalKey == LogicalKeyboardKey.digit1 ||
          event.logicalKey == LogicalKeyboardKey.numpad1)
        digit = 1;
      else if (event.logicalKey == LogicalKeyboardKey.digit2 ||
          event.logicalKey == LogicalKeyboardKey.numpad2)
        digit = 2;
      else if (event.logicalKey == LogicalKeyboardKey.digit3 ||
          event.logicalKey == LogicalKeyboardKey.numpad3)
        digit = 3;
      else if (event.logicalKey == LogicalKeyboardKey.digit4 ||
          event.logicalKey == LogicalKeyboardKey.numpad4)
        digit = 4;
      else if (event.logicalKey == LogicalKeyboardKey.digit5 ||
          event.logicalKey == LogicalKeyboardKey.numpad5)
        digit = 5;
      else if (event.logicalKey == LogicalKeyboardKey.digit6 ||
          event.logicalKey == LogicalKeyboardKey.numpad6)
        digit = 6;
      else if (event.logicalKey == LogicalKeyboardKey.digit7 ||
          event.logicalKey == LogicalKeyboardKey.numpad7)
        digit = 7;
      else if (event.logicalKey == LogicalKeyboardKey.digit8 ||
          event.logicalKey == LogicalKeyboardKey.numpad8)
        digit = 8;
      else if (event.logicalKey == LogicalKeyboardKey.digit9 ||
          event.logicalKey == LogicalKeyboardKey.numpad9) digit = 9;

      if (digit != null) {
        _processDigitInput(digit);
      }
    }
  }

  // Load language setting from SharedPreferences using key 'isHebrew'
  Future<void> _loadLanguage() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    bool isHebrew = prefs.getBool('isHebrew') ?? false;
    setState(() {
      _isHebrew = isHebrew;
    });
  }

  Future<void> _loadTeamImage() async {
    String imagePath = await AssetManager.getTeamImageFromCache();
    setState(() {
      _teamImagePath = imagePath;
    });
  }

  String _normalizeRole(dynamic roleValue) {
    final role = (roleValue ?? 'player').toString().toLowerCase();
    if (role == 'manager' || role == 'guest') return role;
    return 'player';
  }

  bool _isVisibleByRole(String username) {
    final role = _playerRoles[username] ?? 'player';
    switch (_roleFilter) {
      case GradeRoleFilter.hideGuests:
        return role != 'guest';
      case GradeRoleFilter.guestsOnly:
        return role == 'guest';
      case GradeRoleFilter.all:
        return true;
    }
  }

  void _applyRoleFilter() {
    final visible = _allGrading
        .where((player) => _isVisibleByRole(player['username']))
        .toList();

    final visibleUsernames =
        visible.map((player) => player['username'] as String).toSet();
    final selectedHidden = _selectedGradeButtonUsername != null &&
        !visibleUsernames.contains(_selectedGradeButtonUsername);
    final frozenHidden = _frozenPlayerUsername != null &&
        !visibleUsernames.contains(_frozenPlayerUsername);

    if (selectedHidden) {
      _floatingButtonsOverlay?.remove();
      _floatingButtonsOverlay = null;
    }

    setState(() {
      grading = visible;
      if (selectedHidden) {
        _selectedGradeButtonUsername = null;
        _selectedGradeButtonField = null;
      }
      if (frozenHidden) {
        _frozenPlayerUsername = null;
      }
    });
  }

  Future<void> fetchInitialData() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user = prefs.getString('user');
    _sport = prefs.getString('team_type') ?? 'bb';

    if (user == null) {
      // Navigate to login page if user is not logged in
      Navigator.pushReplacementNamed(context, '/login');
      return;
    }

    // 1. Show what this device already has, without waiting for the server.
    bool shownFromCache = false;
    final cachedUsers =
        await _apiService.getFromCacheOnly(kGradeUsernamesCacheKey);
    final cachedRankings =
        await _apiService.getFromCacheOnly(gradeRankingsCacheKey(user!));
    if (cachedUsers?['success'] == true && cachedRankings?['success'] == true) {
      await _applyGradingData(cachedUsers!, cachedRankings!);
      shownFromCache = true;
    }

    // 2. Refresh from the server in the background.
    try {
      final usernamesResponse = await _apiService.getWithCache('usernames',
          cacheKey: kGradeUsernamesCacheKey);
      final rankingsResponse = await _apiService.getWithCache('rankings/$user',
          cacheKey: gradeRankingsCacheKey(user!));
      if (!mounted || _hasLocalEdits) return;
      await _applyGradingData(usernamesResponse, rankingsResponse);
    } catch (error) {
      print('Error fetching data: $error');
      if (!shownFromCache && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_isHebrew
                ? 'שגיאה בטעינת הנתונים. אנא נסה שוב מאוחר יותר.'
                : 'Error fetching data. Please try again later.'),
          ),
        );
      }
    }
  }

  /// Build the grading table from the team usernames and this rater's saved
  /// grades, with grades still waiting to be synced shown on top.
  Future<void> _applyGradingData(
    Map<String, dynamic> usernamesResponse,
    Map<String, dynamic> rankingsResponse,
  ) async {
    final queue = await _apiService.getQueueItems();
    final pending = pendingRankingsBy(user!, queue);
    if (!mounted) return;
    if (usernamesResponse['success'] == true &&
        rankingsResponse['success'] == true) {
      final List<Map<String, dynamic>> usersWithRoles = [];
      if (usernamesResponse['users'] is List) {
        for (final raw in usernamesResponse['users']) {
          if (raw is! Map) continue;
          final username = (raw['username'] ?? '').toString();
          if (username.isEmpty) continue;
          usersWithRoles.add({
            'username': username,
            'role': _normalizeRole(raw['role']),
          });
        }
      } else if (usernamesResponse['usernames'] is List) {
        for (final raw in usernamesResponse['usernames']) {
          final username = raw.toString();
          if (username.isEmpty) continue;
          usersWithRoles.add({
            'username': username,
            'role': 'player',
          });
        }
      }

      _playerRoles = {
        for (final userEntry in usersWithRoles)
          userEntry['username'] as String: userEntry['role'] as String
      };

      // Convert the rankings into a map for easy access
      Map<String, dynamic> rankingsByUser = {};
      for (var ranking in rankingsResponse['rankings']) {
        rankingsByUser[ranking['rated_username']] = ranking;
      }
      // Grades saved on this device that the server does not have yet.
      pending.forEach((rated, values) {
        final existing = rankingsByUser[rated];
        rankingsByUser[rated] = <String, dynamic>{
          if (existing is Map) ...Map<String, dynamic>.from(existing),
          ...values,
        };
      });

      // Prepare the initial grading data, considering all the usernames
      List<Map<String, dynamic>> initialGrading = [];
      for (final userEntry in usersWithRoles) {
        final username = userEntry['username'] as String;
        // Only "doron" can see players starting with "joker"
        if (username.startsWith('joker') && user != 'doron') {
          continue;
        }
        // Allow self-ranking only for "doron" or "Moshe"
        if ((username == 'doron' || username == 'Moshe') && user == username) {
          // Allow ranking themselves
        } else if (username == user) {
          // Other users cannot rank themselves
          continue;
        }
        if (rankingsByUser.containsKey(username)) {
          // If ranking exists, use it (using new keys param1...param6)
          initialGrading.add({
            'username': username,
            'param1': rankingsByUser[username]['param1'] ?? 0,
            'param2': rankingsByUser[username]['param2'] ?? 0,
            'param3': rankingsByUser[username]['param3'] ?? 0,
            'param4': rankingsByUser[username]['param4'] ?? 0,
            'param5': rankingsByUser[username]['param5'] ?? 0,
            'param6': rankingsByUser[username]['param6'] ?? 0,
          });
        } else {
          // Initialize with default values
          initialGrading.add({
            'username': username,
            'param1': 0,
            'param2': 0,
            'param3': 0,
            'param4': 0,
            'param5': 0,
            'param6': 0,
          });
        }
      }

      // Compute average for each player
      for (var player in initialGrading) {
        double sum = 0;
        int count = 0;
        List<String> fields = [
          'param1',
          'param2',
          'param3',
          'param4',
          'param5',
          'param6'
        ];
        for (var field in fields) {
          int grade = player[field];
          if (grade != null && grade > 0) {
            sum += grade;
            count += 1;
          }
        }
        double average = count > 0 ? sum / count : 0.0;
        player['average'] = average;
      }

      // Sort the grading list according to average
      if (!_isAscending) {
        initialGrading.sort((a, b) => b['average'].compareTo(a['average']));
      } else {
        initialGrading.sort((a, b) => a['average'].compareTo(b['average']));
      }

      _savedGrades = {
        for (final p in initialGrading) p['username'] as String: _gradesOf(p)
      };
      _lastGrades = {
        for (final e in _savedGrades.entries) e.key: List<int>.of(e.value)
      };
      _undoStack.clear();
      setState(() {
        _allGrading = initialGrading;
        grading = _allGrading
            .where((player) => _isVisibleByRole(player['username']))
            .toList();
      });
    }
  }

  void _processDigitInput(int digit) {
    if (_selectedGradeButtonUsername == null ||
        _selectedGradeButtonField == null) return;

    // Hide floating buttons immediately when typing
    _removeFloatingButtons(resetSelection: false);

    if (_inputTimer != null && _inputTimer!.isActive) {
      _inputTimer!.cancel();
      if (digit == 0) {
        // Previous was 1, now 0 -> Grade 10
        _setGradeOnly(10);
        _moveToNextField();
      } else {
        // Previous was 1, now something else (e.g. 5).
        // The '1' is confirmed for current field. Move to next and process '5'.
        _moveToNextField();

        // Process the new digit for the NEXT field
        Future.delayed(Duration(milliseconds: 50), () {
          if (mounted) _processDigitInput(digit);
        });
      }
      return;
    }

    if (digit == 1) {
      // Set 1 immediately for visual indication
      _setGradeOnly(1);

      // Wait to see if next is 0
      _inputTimer = Timer(Duration(milliseconds: 400), () {
        if (mounted) _moveToNextField();
      });
    } else if (digit >= 2 && digit <= 9) {
      _setGradeOnly(digit);
      _moveToNextField();
    }
  }

  void _setGradeOnly(int grade) {
    setState(() {
      int index = grading
          .indexWhere((p) => p['username'] == _selectedGradeButtonUsername);
      if (index != -1) {
        grading[index][_selectedGradeButtonField!] = grade;
        _updatePlayerAverage(grading[index]);
      }
    });
  }

  // Deprecated: Use _setGradeOnly + _moveToNextField instead
  void _setGradeAndMove(int grade) {
    _setGradeOnly(grade);
    _moveToNextField();
  }

  void _moveToNextField() {
    List<String> fields = [
      'param1',
      'param2',
      'param3',
      'param4',
      'param5',
      'param6'
    ];
    int currentFieldIndex = fields.indexOf(_selectedGradeButtonField!);

    if (currentFieldIndex < fields.length - 1) {
      // Move to next field of same player
      setState(() {
        _selectedGradeButtonField = fields[currentFieldIndex + 1];
      });
    } else {
      // Move to first field of next player
      // We need to find the next player in the current sorted list 'grading'
      // But 'grading' might be sorted differently than display if we used _sortGradingList
      // Wait, 'grading' IS the list used for display.

      int currentPlayerIndex = grading
          .indexWhere((p) => p['username'] == _selectedGradeButtonUsername);
      if (currentPlayerIndex < grading.length - 1) {
        setState(() {
          _selectedGradeButtonUsername =
              grading[currentPlayerIndex + 1]['username'];
          _selectedGradeButtonField = fields[0];
          // Also freeze the new player row
          _frozenPlayerUsername = _selectedGradeButtonUsername;
        });
      } else {
        // End of list
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(_isHebrew
                  ? 'סיימת את כל השחקנים!'
                  : 'Finished all players!')),
        );
        setState(() {
          _selectedGradeButtonUsername = null;
          _selectedGradeButtonField = null;
          _frozenPlayerUsername = null;
        });
      }
    }
  }

  Future<void> submitGrading() async {
    try {
      List<Map<String, dynamic>> validGrading = [];
      List<String> invalidPlayers = [];
      List<String> fields = [
        'param1',
        'param2',
        'param3',
        'param4',
        'param5',
        'param6'
      ];

      // Iterate over the FULL list, not the currently-visible (filtered) one.
      // Otherwise grades entered for players hidden by the active role filter
      // (e.g. guests while "hide guests" is on) would be silently dropped from
      // the submission and never saved.
      for (var player in _allGrading) {
        bool allGradesNullish = fields
            .every((field) => player[field] == null || player[field] == 0);
        if (allGradesNullish) {
          continue;
        }
        bool allGradesSet = true;
        for (var field in fields) {
          if (player[field] == null || player[field] == 0) {
            allGradesSet = false;
            break;
          }
        }
        if (allGradesSet) {
          bool allGradesValid = fields
              .every((field) => player[field] >= 1 && player[field] <= 10);
          if (allGradesValid) {
            // Unchanged players are already on the server; skip them.
            if (_changedSinceSaved(player)) validGrading.add(player);
          } else {
            invalidPlayers.add(player['username']);
          }
        } else {
          invalidPlayers.add(player['username']);
        }
      }

      if (validGrading.isEmpty) {
        // Nothing changed since the last save, or nothing is complete yet.
        final nothingChanged = invalidPlayers.isEmpty;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(nothingChanged
                ? (_isHebrew
                    ? 'אין שינויים חדשים לשמירה.'
                    : 'No new changes to save.')
                : (_isHebrew
                    ? 'אין ציונים תקינים לשליחה.'
                    : 'No valid grades to submit.')),
            backgroundColor: nothingChanged ? Colors.blueGrey : Colors.red,
            duration: Duration(seconds: 3),
          ),
        );
        return;
      }

      // Save on this device first; the server gets it in the background.
      // Grades by the same rater replace each other, newest grade winning.
      await _apiService.enqueueWrite(
        'POST',
        'rankings',
        {
          'rater_username': user,
          'rankings': validGrading,
        },
        mergeKey: 'rankings:$user',
        mergeListField: 'rankings',
        mergeIdField: 'username',
      );
      await RankingsService.applyLocalRankings(user!, validGrading);
      for (final p in validGrading) {
        _savedGrades[p['username'] as String] = _gradesOf(p);
      }
      _hasLocalEdits = false;
      if (mounted) setState(() => _undoStack.clear());

      String successMessage = _isHebrew
          ? 'הציונים נשמרו! הם נשלחים לשרת ברקע.'
          : 'Grades saved! Sending to the server in the background.';
      if (invalidPlayers.isNotEmpty) {
        successMessage += _isHebrew
            ? '\nשחקנים שלא נשלחו בשל ציונים חלקיים: ${invalidPlayers.join(', ')}.'
            : '\nPlayers not submitted due to incomplete grades: ${invalidPlayers.join(', ')}.';
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(successMessage),
          backgroundColor:
              invalidPlayers.isNotEmpty ? Colors.orange : Colors.green,
          duration: Duration(seconds: invalidPlayers.isNotEmpty ? 6 : 3),
        ),
      );
    } catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'אירעה שגיאה בשליחה: $error'
              : 'An error occurred while submitting: $error'),
          backgroundColor: Colors.red,
          duration: Duration(seconds: 3),
        ),
      );
    }
  }

  void _removeFloatingButtons({bool resetSelection = true}) {
    _floatingButtonsOverlay?.remove();
    _floatingButtonsOverlay = null;
    if (resetSelection && mounted) {
      setState(() {
        _selectedGradeButtonUsername = null;
        _selectedGradeButtonField = null;
      });
    }
  }

  void _showFloatingButtons(LayerLink link, String username, String field) {
    _removeFloatingButtons(resetSelection: false);
    final overlay = Overlay.of(context)!;

    const double fabSize = 56.0;
    const double gap = 55.0; // Space for the grade button (40px) + padding
    const double totalHeight = fabSize * 2 + gap;
    const double totalWidth = fabSize;

    // Calculate offset to center the overlay on the button (40x40)
    const double buttonSize = 40.0;
    final double offsetX = (buttonSize - totalWidth) / 2;
    final double offsetY = (buttonSize - totalHeight) / 2;

    _floatingButtonsOverlay = OverlayEntry(
      builder: (context) => Stack(
        children: [
          CompositedTransformFollower(
            link: link,
            offset: Offset(offsetX, offsetY),
            child: Container(
              width: totalWidth,
              height: totalHeight,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  AnimatedOpacity(
                    opacity: 0.8,
                    duration: Duration(milliseconds: 300),
                    child: SizedBox(
                      width: fabSize,
                      height: fabSize,
                      child: FloatingActionButton(
                        mini: false,
                        backgroundColor: Colors.green[200],
                        onPressed: () {
                          setState(() {
                            int index = grading
                                .indexWhere((p) => p['username'] == username);
                            if (index != -1) {
                              if (grading[index][field] == null ||
                                  grading[index][field] == 0) {
                                grading[index][field] = 1;
                              } else if (grading[index][field] < 10) {
                                grading[index][field]++;
                              }
                              _updatePlayerAverage(grading[index]);
                            }
                          });
                        },
                        child: Text(
                          '+',
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            color: Colors.green,
                          ),
                        ),
                        tooltip: _isHebrew ? 'העלה ציון' : 'Increase Grade',
                      ),
                    ),
                  ),
                  AnimatedOpacity(
                    opacity: 0.8,
                    duration: Duration(milliseconds: 300),
                    child: SizedBox(
                      width: fabSize,
                      height: fabSize,
                      child: FloatingActionButton(
                        mini: false,
                        backgroundColor: Colors.red[200],
                        onPressed: () {
                          setState(() {
                            int index = grading
                                .indexWhere((p) => p['username'] == username);
                            if (index != -1) {
                              if (grading[index][field] == null ||
                                  grading[index][field] == 0) {
                                grading[index][field] = 1;
                              } else if (grading[index][field] > 1) {
                                grading[index][field]--;
                              }
                              _updatePlayerAverage(grading[index]);
                            }
                          });
                        },
                        child: Text(
                          '-',
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.bold,
                            color: Colors.red,
                          ),
                        ),
                        tooltip: _isHebrew ? 'הורד ציון' : 'Decrease Grade',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(_floatingButtonsOverlay!);
  }

  void _updatePlayerAverage(Map<String, dynamic> player) {
    // Called on every grade change made on screen.
    _hasLocalEdits = true;
    final name = player['username'] as String;
    final now = _gradesOf(player);
    final before = _lastGrades[name];
    if (!_undoing && before != null && !_sameGrades(before, now)) {
      _undoStack.add(MapEntry(name, before));
      if (_undoStack.length > _undoLimit) _undoStack.removeAt(0);
    }
    _lastGrades[name] = now;
    double sum = 0;
    int count = 0;
    List<String> fields = [
      'param1',
      'param2',
      'param3',
      'param4',
      'param5',
      'param6'
    ];
    for (var field in fields) {
      int grade = player[field];
      if (grade != null && grade > 0) {
        sum += grade;
        count += 1;
      }
    }
    double average = count > 0 ? sum / count : 0.0;
    player['average'] = average;
  }

  void _selectPlayer(String username) {
    setState(() {
      _frozenPlayerUsername =
          _frozenPlayerUsername == username ? null : username;
    });
  }

  void _sortGradingList() {
    setState(() {
      final source = _allGrading;
      if (_isAscending) {
        source.sort((a, b) => a['average'].compareTo(b['average']));
      } else {
        source.sort((a, b) => b['average'].compareTo(a['average']));
      }
      grading = source
          .where((player) => _isVisibleByRole(player['username']))
          .toList();
    });
  }

  // ---------------------------------------------------------------------------
  // UI helpers (no business logic below: grades change through the same rules
  // as before, and saving still goes through submitGrading()).
  // ---------------------------------------------------------------------------

  Future<void> _loadViewMode() async {
    final prefs = await SharedPreferences.getInstance();
    final table = prefs.getBool(_viewModePref);
    if (table != null && mounted) setState(() => _tableView = table);
  }

  Future<void> _setViewMode(bool table) async {
    setState(() => _tableView = table);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_viewModePref, table);
  }

  int _indexOfPlayer(String username) =>
      grading.indexWhere((p) => p['username'] == username);

  // Same rule as the old +/- buttons: an empty grade starts at 5.
  void _incrementGrade(String username, String field) {
    setState(() {
      int index = _indexOfPlayer(username);
      if (index != -1) {
        if (grading[index][field] == null || grading[index][field] == 0) {
          grading[index][field] = 5;
        } else if (grading[index][field] < 10) {
          grading[index][field]++;
        }
        _updatePlayerAverage(grading[index]);
      }
    });
  }

  void _decrementGrade(String username, String field) {
    setState(() {
      int index = _indexOfPlayer(username);
      if (index != -1) {
        if (grading[index][field] == null || grading[index][field] == 0) {
          grading[index][field] = 5;
        } else if (grading[index][field] > 1) {
          grading[index][field]--;
        }
        _updatePlayerAverage(grading[index]);
      }
    });
  }

  void _selectCell(String username, String field) {
    _inputTimer?.cancel();
    _focusNode.requestFocus();
    setState(() {
      _selectedGradeButtonUsername = username;
      _selectedGradeButtonField = field;
      _frozenPlayerUsername = username;
    });
  }

  // Tap on a number in the quick-pick strip: set it and go to the next cell,
  // exactly like typing that number on the keyboard.
  void _pickGrade(int grade) {
    if (_selectedGradeButtonUsername == null ||
        _selectedGradeButtonField == null) return;
    _inputTimer?.cancel();
    _setGradeOnly(grade);
    _moveToNextField();
  }

  void _moveSelection(int dField, int dPlayer) {
    if (_selectedGradeButtonUsername == null ||
        _selectedGradeButtonField == null ||
        grading.isEmpty) return;
    int p = _indexOfPlayer(_selectedGradeButtonUsername!);
    int f = _gradeFields.indexOf(_selectedGradeButtonField!);
    if (p < 0 || f < 0) return;
    f += dField;
    if (f >= _gradeFields.length) {
      f = 0;
      p += 1;
    } else if (f < 0) {
      f = _gradeFields.length - 1;
      p -= 1;
    }
    p += dPlayer;
    if (p < 0 || p >= grading.length) return;
    setState(() {
      _selectedGradeButtonUsername = grading[p]['username'];
      _selectedGradeButtonField = _gradeFields[f];
      _frozenPlayerUsername = _selectedGradeButtonUsername;
    });
  }

  int get _changedCount => _allGrading.where((p) {
        final g = _gradesOf(p);
        return g.any((v) => v > 0) && _changedSinceSaved(p);
      }).length;

  bool _fieldChanged(Map<String, dynamic> player, int fieldIndex) {
    final saved = _savedGrades[player['username']];
    final now = ((player[_gradeFields[fieldIndex]] as num?) ?? 0).round();
    if (saved == null) return now > 0;
    return now != saved[fieldIndex];
  }

  String _fieldLabel(String field) {
    final def = getLegendDefinitions(_sport)[field];
    final dynamic label = def == null
        ? field
        : (def[_isHebrew ? 'label_he' : 'label_en'] ?? field);
    return label.toString().trim();
  }

  String _fieldShortLabel(String field) {
    final words = _fieldLabel(field).split(RegExp(r'\s+'));
    return words.isEmpty ? '' : words.first;
  }

  String _avgText(Map<String, dynamic> player) {
    final avg = player['average'];
    if (avg is num && avg > 0) return avg.toStringAsFixed(1);
    return '–';
  }

  void _showLegendSheet() {
    showModalBottomSheet(
      context: context,
      builder: (context) => Directionality(
        textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _isHebrew ? 'מה כל קטגוריה אומרת' : 'What each category means',
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                _isHebrew
                    ? 'בחר תא והקלד ציון 1-10 במקלדת (1 ואז 0 = 10), או גע במספר. חצים ו-Tab עוברים בין תאים.'
                    : 'Pick a cell and type 1-10 on the keyboard (1 then 0 = 10), or tap a number. Arrows and Tab move between cells.',
                style: const TextStyle(
                    fontSize: 15, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              Legend(showTeamAverage: false),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Shared pieces
  // ---------------------------------------------------------------------------

  Widget _buildViewToggle() {
    Widget option(bool table, IconData icon, String tip) {
      final bool active = _tableView == table;
      return Tooltip(
        message: tip,
        child: Material(
          color: active ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () => _setViewMode(table),
            child: SizedBox(
              width: 44,
              height: 40,
              child: Icon(icon,
                  size: 22,
                  color: active ? AppTheme.primaryGreen : Colors.white),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.18),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(true, Icons.table_rows_rounded,
              _isHebrew ? 'תצוגת טבלה' : 'Table view'),
          const SizedBox(width: 2),
          option(false, Icons.view_agenda_rounded,
              _isHebrew ? 'תצוגת כרטיסים' : 'Card view'),
        ],
      ),
    );
  }

  Widget _buildHeaderStrip() {
    String roleFilterLabel;
    switch (_roleFilter) {
      case GradeRoleFilter.hideGuests:
        roleFilterLabel = _isHebrew ? 'ללא אורחים' : 'Hide Guests';
        break;
      case GradeRoleFilter.guestsOnly:
        roleFilterLabel = _isHebrew ? 'רק אורחים' : 'Guests Only';
        break;
      case GradeRoleFilter.all:
        roleFilterLabel = _isHebrew ? 'כל התפקידים' : 'All Roles';
        break;
    }

    return Container(
      color: AppTheme.appBarGreen,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          Flexible(
            child: PopupMenuButton<GradeRoleFilter>(
              tooltip: _isHebrew ? 'סינון תפקידים' : 'Role Filter',
              onSelected: (mode) {
                _roleFilter = mode;
                _applyRoleFilter();
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: GradeRoleFilter.all,
                  child: Text(_isHebrew ? 'כל התפקידים' : 'All Roles'),
                ),
                PopupMenuItem(
                  value: GradeRoleFilter.hideGuests,
                  child: Text(_isHebrew ? 'ללא אורחים' : 'Hide Guests'),
                ),
                PopupMenuItem(
                  value: GradeRoleFilter.guestsOnly,
                  child: Text(_isHebrew ? 'רק אורחים' : 'Guests Only'),
                ),
              ],
              child: Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.filter_alt_outlined,
                        color: AppTheme.primaryGreen, size: 20),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        roleFilterLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.primaryGreen,
                        ),
                      ),
                    ),
                    const Icon(Icons.arrow_drop_down,
                        color: AppTheme.primaryGreen, size: 20),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: _isHebrew ? 'מיין לפי ממוצע' : 'Sort by average',
            style: IconButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: AppTheme.primaryGreen,
              minimumSize: const Size(44, 42),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: () {
              setState(() {
                _isAscending = !_isAscending;
                _sortGradingList();
              });
            },
            icon: const Icon(Icons.swap_vert, size: 22),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: _isHebrew
                ? 'בטל שינוי אחרון (${_undoStack.length})'
                : 'Undo last change (${_undoStack.length})',
            style: IconButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: AppTheme.primaryGreen,
              disabledBackgroundColor: Colors.white.withOpacity(0.5),
              minimumSize: const Size(44, 42),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _undoStack.isEmpty ? null : _undoLastChange,
            icon: const Icon(Icons.undo_rounded, size: 22),
          ),
          const Spacer(),
          IconButton(
            tooltip: _isHebrew ? 'עזרה' : 'Help',
            onPressed: _showLegendSheet,
            icon: const Icon(Icons.help_outline_rounded, color: Colors.white),
          ),
          _buildViewToggle(),
        ],
      ),
    );
  }

  Widget _buildSubmitButton() {
    final changed = _changedCount;
    return SizedBox(
      height: 56,
      width: double.infinity,
      child: ElevatedButton(
        onPressed: submitGrading,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.primaryGreen,
          foregroundColor: Colors.white,
          elevation: 6,
          shadowColor: Colors.black.withOpacity(0.3),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _isHebrew ? 'שלח ציונים' : 'Submit grades',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            if (changed > 0) ...[
              const SizedBox(width: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _isHebrew
                      ? (changed == 1 ? 'שחקן אחד' : '$changed שחקנים')
                      : (changed == 1 ? '1 player' : '$changed players'),
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _gradeCell({
    required Map<String, dynamic> player,
    required int fieldIndex,
    double? width,
    double height = 52,
  }) {
    final field = _gradeFields[fieldIndex];
    final username = player['username'] as String;
    final int grade = ((player[field] as num?) ?? 0).round();
    final bool selected = _selectedGradeButtonUsername == username &&
        _selectedGradeButtonField == field;
    final bool changed = _fieldChanged(player, fieldIndex);

    Color bg;
    Color fg;
    if (selected) {
      bg = AppTheme.primaryGreen;
      fg = Colors.white;
    } else if (changed) {
      bg = const Color(0xFFFFF3E0);
      fg = const Color(0xFF8A4B00);
    } else if (grade <= 0) {
      bg = AppTheme.surfaceMuted;
      fg = const Color(0xFF8A9A91);
    } else if (grade >= 7) {
      bg = AppTheme.mintTint;
      fg = AppTheme.primaryDark;
    } else {
      bg = const Color(0xFFF1F4F2);
      fg = AppTheme.textPrimary;
    }

    return Semantics(
      button: true,
      label:
          '${_fieldLabel(field)}: ${grade > 0 ? grade : (_isHebrew ? 'ללא ציון' : 'no grade')}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _selectCell(username, field),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: width ?? double.infinity,
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: selected
                ? Border.all(color: AppTheme.primaryDark, width: 2)
                : null,
          ),
          child: Text(
            grade > 0 ? '$grade' : '–',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Table view: many players at once, quick entry (tap or keyboard)
  // ---------------------------------------------------------------------------

  static const double _cellGap = 4;
  static const double _tableSidePadding = 10;

  // The names column is only as wide as the longest visible name, so the
  // grade cells get the rest of the row and are big enough to tap.
  double _nameColumnWidth() {
    double widest = 0;
    for (final p in grading) {
      final tp = TextPainter(
        text: TextSpan(
          text: p['username']?.toString() ?? '',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      if (tp.width > widest) widest = tp.width;
    }
    return (widest + 6).clamp(56.0, 110.0).toDouble();
  }

  Widget _buildColumnHeaders(double nameWidth) {
    final defs = getLegendDefinitions(_sport);
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(
          horizontal: _tableSidePadding, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          SizedBox(
            width: nameWidth,
            child: Text(
              _isHebrew ? 'שחקן' : 'Player',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          for (int i = 0; i < _gradeFields.length; i++) ...[
            const SizedBox(width: _cellGap),
            Expanded(
              child: Semantics(
                label: _fieldLabel(_gradeFields[i]),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(defs[_gradeFields[i]]?['icon'] as IconData?,
                        size: 20, color: AppTheme.primaryGreen),
                    Text(
                      _fieldShortLabel(_gradeFields[i]),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTableRow(Map<String, dynamic> player, double nameWidth) {
    final username = player['username'] as String;
    final bool active = _frozenPlayerUsername == username;
    return Material(
      color: active ? const Color(0xFFF2F9F2) : Colors.white,
      child: InkWell(
        onTap: () => _selectPlayer(username),
        child: Container(
          height: 62,
          padding: const EdgeInsets.symmetric(horizontal: _tableSidePadding),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFFEDF2EE))),
          ),
          child: Row(
            children: [
              SizedBox(
                width: nameWidth,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: active ? FontWeight.w800 : FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    Text(
                      '${_isHebrew ? 'ממוצע' : 'Avg'} ${_avgText(player)}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              for (int i = 0; i < _gradeFields.length; i++) ...[
                const SizedBox(width: _cellGap),
                Expanded(child: _gradeCell(player: player, fieldIndex: i)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // Pinned editor for the selected cell: player, category and 1-10 strip.
  Widget _buildEditorPanel() {
    final username = _selectedGradeButtonUsername;
    final field = _selectedGradeButtonField;
    if (username == null || field == null) {
      return Container(
        width: double.infinity,
        color: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.touch_app_rounded,
                color: AppTheme.primaryGreen, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _isHebrew
                    ? 'גע בציון כדי לשנות אותו, או בחר תא והקלד 1-10'
                    : 'Tap a grade to change it, or pick a cell and type 1-10',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryDark,
                ),
              ),
            ),
          ],
        ),
      );
    }
    final index = _indexOfPlayer(username);
    if (index < 0) return const SizedBox.shrink();
    final player = grading[index];
    final int current = ((player[field] as num?) ?? 0).round();

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Color(0xFFF2F9F2),
        border: Border(bottom: BorderSide(color: AppTheme.outlineSoft)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_fieldLabel(field)} · $username',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.primaryDark,
                  ),
                ),
              ),
              IconButton(
                tooltip: _isHebrew ? 'סגור' : 'Close',
                onPressed: () => setState(() {
                  _selectedGradeButtonUsername = null;
                  _selectedGradeButtonField = null;
                }),
                icon: const Icon(Icons.close_rounded,
                    color: AppTheme.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final range in const [
            [1, 5],
            [6, 10]
          ]) ...[
            if (range[0] > 1) const SizedBox(height: 6),
            Row(
              children: [
                for (int k = range[0]; k <= range[1]; k++) ...[
                  if (k > range[0]) const SizedBox(width: 6),
                  Expanded(
                    child: Material(
                      color:
                          k == current ? AppTheme.primaryGreen : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _pickGrade(k),
                        child: Container(
                          height: 50,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: k == current
                                  ? AppTheme.primaryGreen
                                  : AppTheme.outlineSoft,
                            ),
                          ),
                          child: Text(
                            '$k',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: k == current
                                  ? Colors.white
                                  : AppTheme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTableView() {
    final double nameWidth = _nameColumnWidth();
    return Column(
      children: [
        _buildEditorPanel(),
        _buildColumnHeaders(nameWidth),
        const Divider(height: 1),
        Expanded(
          child: grading.isEmpty
              ? _buildEmpty()
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: grading.length,
                  itemBuilder: (context, index) =>
                      _buildTableRow(grading[index], nameWidth),
                ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Card view: one roomy card per player, big +/- buttons
  // ---------------------------------------------------------------------------

  Widget _buildPlayerCard(Map<String, dynamic> player) {
    final username = player['username'] as String;
    final bool expanded = _frozenPlayerUsername == username;
    final int changedFields = [
      for (int i = 0; i < _gradeFields.length; i++)
        if (_fieldChanged(player, i)) i
    ].length;
    final initial =
        username.isNotEmpty ? username.characters.first.toUpperCase() : '?';
    final avg = _avgText(player);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(
          color: expanded ? AppTheme.primaryGreen : AppTheme.outlineSoft,
          width: expanded ? 2 : 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          onTap: () => _selectPlayer(username),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 21,
                      backgroundColor:
                          expanded ? AppTheme.mintTint : AppTheme.surfaceMuted,
                      child: Text(
                        initial,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: expanded
                              ? AppTheme.primaryGreen
                              : AppTheme.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (changedFields > 0)
                      Container(
                        margin: const EdgeInsetsDirectional.only(end: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF3E0),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _isHebrew
                              ? (changedFields == 1
                                  ? 'שינוי אחד'
                                  : '$changedFields שינויים')
                              : (changedFields == 1
                                  ? '1 change'
                                  : '$changedFields changes'),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF8A4B00),
                          ),
                        ),
                      ),
                    Text(
                      avg,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: avg == '–'
                            ? const Color(0xFF8A9A91)
                            : AppTheme.primaryGreen,
                      ),
                    ),
                    Icon(
                      expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: AppTheme.textSecondary,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (!expanded)
                  Row(
                    children: [
                      for (int i = 0; i < _gradeFields.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Expanded(
                          child: Builder(builder: (context) {
                            final g = ((player[_gradeFields[i]] as num?) ?? 0)
                                .round();
                            final changed = _fieldChanged(player, i);
                            return Container(
                              height: 34,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: changed
                                    ? const Color(0xFFFFF3E0)
                                    : (g <= 0
                                        ? AppTheme.surfaceMuted
                                        : (g >= 7
                                            ? AppTheme.mintTint
                                            : const Color(0xFFF1F4F2))),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                g > 0 ? '$g' : '–',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: changed
                                      ? const Color(0xFF8A4B00)
                                      : (g <= 0
                                          ? const Color(0xFF8A9A91)
                                          : AppTheme.textPrimary),
                                ),
                              ),
                            );
                          }),
                        ),
                      ],
                    ],
                  )
                else
                  for (int i = 0; i < _gradeFields.length; i++)
                    _buildStepperRow(player, i),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStepperRow(Map<String, dynamic> player, int fieldIndex) {
    final username = player['username'] as String;
    final field = _gradeFields[fieldIndex];
    final int grade = ((player[field] as num?) ?? 0).round();
    final bool changed = _fieldChanged(player, fieldIndex);
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          Expanded(
            child: Text(
              _fieldLabel(field),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
          ),
          SizedBox(
            width: 46,
            height: 46,
            child: OutlinedButton(
              onPressed: () => _decrementGrade(username, field),
              style: OutlinedButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(46, 46),
                backgroundColor: Colors.white,
                foregroundColor: AppTheme.primaryGreen,
                side: const BorderSide(color: Color(0xFFB9C4BE), width: 1.4),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Icon(Icons.remove_rounded,
                  semanticLabel: _isHebrew ? 'הורד ציון' : 'Decrease Grade'),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              grade > 0 ? '$grade' : '–',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: changed ? const Color(0xFFB35C00) : AppTheme.textPrimary,
              ),
            ),
          ),
          SizedBox(
            width: 46,
            height: 46,
            child: ElevatedButton(
              onPressed: () => _incrementGrade(username, field),
              style: ElevatedButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(46, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Icon(Icons.add_rounded,
                  semanticLabel: _isHebrew ? 'העלה ציון' : 'Increase Grade'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCardView() {
    if (grading.isEmpty) return _buildEmpty();
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 96),
      itemCount: grading.length,
      itemBuilder: (context, index) => _buildPlayerCard(grading[index]),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          _isHebrew ? 'אין שחקנים זמינים.' : 'No players available.',
          style: const TextStyle(fontSize: 17, color: AppTheme.textSecondary),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return RawKeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKey: _handleKeyEvent,
      child: Directionality(
        textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
        child: Scaffold(
          backgroundColor: AppTheme.backgroundLight,
          body: Stack(
            children: [
              AppTheme.background(opacity: 0.12),
              Column(
                children: [
                  _buildHeaderStrip(),
                  Expanded(
                    child: _tableView ? _buildTableView() : _buildCardView(),
                  ),
                ],
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 14,
                child: SafeArea(top: false, child: _buildSubmitButton()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
