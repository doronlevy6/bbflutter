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

  static const List<String> _gradeFields = [
    'param1',
    'param2',
    'param3',
    'param4',
    'param5',
    'param6'
  ];

  List<int> _gradesOf(Map<String, dynamic> player) => [
        for (final f in _gradeFields) ((player[f] as num?) ?? 0).round()
      ];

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
  @override
  void initState() {
    super.initState();
    _loadLanguage();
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

  Widget buildGradeButton(String username, String field, bool isRowSelected) {
    Map<String, dynamic> player = grading.firstWhere(
      (p) => p['username'] == username,
      orElse: () => {
        'username': 'Unknown',
        'param1': 0,
        'param2': 0,
        'param3': 0,
        'param4': 0,
        'param5': 0,
        'param6': 0,
      },
    );

    if (player['username'] == 'Unknown') {
      return SizedBox();
    }

    bool isSelected = _selectedGradeButtonUsername == username &&
        _selectedGradeButtonField == field;
    final definitions = getLegendDefinitions(_sport);
    final iconData = definitions[field]?['icon'];

    return GradeButton(
      grade: player[field],
      icon: iconData,
      isSelected: isSelected,
      isRowSelected: isRowSelected,
      imagePath: _teamImagePath,
      onIncrement: () {
        setState(() {
          int index = grading.indexWhere((p) => p['username'] == username);
          if (index != -1) {
            if (grading[index][field] == null || grading[index][field] == 0) {
              grading[index][field] = 5;
            } else if (grading[index][field] < 10) {
              grading[index][field]++;
            }
            _updatePlayerAverage(grading[index]);
          }
        });
      },
      onDecrement: () {
        setState(() {
          int index = grading.indexWhere((p) => p['username'] == username);
          if (index != -1) {
            if (grading[index][field] == null || grading[index][field] == 0) {
              grading[index][field] = 5;
            } else if (grading[index][field] > 1) {
              grading[index][field]--;
            }
            _updatePlayerAverage(grading[index]);
          }
        });
      },
      onTap: (link) {
        // Request focus for keyboard input
        _focusNode.requestFocus();

        setState(() {
          _selectedGradeButtonUsername = username;
          _selectedGradeButtonField = field;
          _frozenPlayerUsername = username;
        });
        _showFloatingButtons(link, username, field);
      },
    );
  }

  Widget buildPlayerRow(Map<String, dynamic> player) {
    bool isRowSelected = _frozenPlayerUsername == player['username'];
    return GestureDetector(
      onTap: () {
        _selectPlayer(player['username']);
      },
      child: Container(
        padding: EdgeInsets.symmetric(vertical: 4.0, horizontal: 8.0),
        child: Row(
          children: [
            Expanded(
              flex: 2,
              child: Card(
                elevation: 1,
                margin: EdgeInsets.symmetric(vertical: 1),
                color: Colors.white,
                child: ListTile(
                  contentPadding: EdgeInsets.only(left: 4.0),
                  horizontalTitleGap: 4.0,
                  minLeadingWidth: 0,
                  visualDensity: VisualDensity.compact,
                  dense: true,
                  onTap: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: DefaultTextStyle(
                          style: TextStyle(color: Colors.green),
                          child: Text('Full username: ${player['username']}'),
                        ),
                        duration: Duration(seconds: 2),
                        backgroundColor: Colors.white,
                      ),
                    );
                  },
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          player['username'],
                          style: TextStyle(
                            color: Colors.green[700],
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(width: 2),
                      Text(
                        player['average'] != null
                            ? player['average'].toStringAsFixed(1)
                            : '0.0',
                        style: TextStyle(
                            color: Colors.green[700],
                            fontSize: 9,
                            fontWeight: FontWeight.bold),
                      ),
                      SizedBox(width: 6),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param1', isRowSelected)),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param2', isRowSelected)),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param3', isRowSelected)),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param4', isRowSelected)),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param5', isRowSelected)),
            Expanded(
                child: buildGradeButton(
                    player['username'], 'param6', isRowSelected)),
          ],
        ),
      ),
    );
  }

  void _showEnglishExplanation() {
    showModalBottomSheet(
      context: context,
      builder: (context) => Padding(
        padding: const EdgeInsets.all(16.0),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'The selected player\'s grades will also appear above the table for easy comparison with others: ',
                      style: TextStyle(fontSize: 16),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
              // ... (Additional English explanation rows)
            ],
          ),
        ),
      ),
    );
  }

  void _showHebrewExplanation() {
    showModalBottomSheet(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'ציוני השחקן הנבחר יופיעו גם מעל הטבלה להשוואה נוחה עם אחרים: ',
                        style: TextStyle(fontSize: 16),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
                // ... (Additional Hebrew explanation rows)
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFrozenRowOrInstruction() {
    if (_frozenPlayerUsername != null) {
      return buildFrozenPlayerRow();
    } else {
      return Container(
        height: 60,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10),
          child: Center(
            child: Text(
              _isHebrew
                  ? 'הקש על הציון ודרג (1-10)'
                  : 'Tap on a grade to adjust it (1-10)',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.green,
                fontSize: MediaQuery.of(context).size.width < 400 ? 14 : 20,
              ),
            ),
          ),
        ),
      );
    }
  }

  Widget buildFrozenPlayerRow() {
    Map<String, dynamic> player = grading.firstWhere(
      (p) => p['username'] == _frozenPlayerUsername,
      orElse: () => {},
    );
    if (player.isEmpty) {
      return SizedBox();
    }
    return GestureDetector(
      onTap: () {
        _selectPlayer(player['username']);
      },
      child: Container(
        child: Row(
          children: [
            Expanded(
              flex: 2,
              child: Card(
                elevation: 1,
                margin: EdgeInsets.symmetric(vertical: 1),
                color: Colors.white,
                child: ListTile(
                  contentPadding: EdgeInsets.only(left: 4.0),
                  horizontalTitleGap: 4.0,
                  minLeadingWidth: 0,
                  visualDensity: VisualDensity.compact,
                  dense: true,
                  onTap: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: DefaultTextStyle(
                          style: TextStyle(color: Colors.green),
                          child: Text('Full username: ${player['username']}'),
                        ),
                        duration: Duration(seconds: 3),
                        backgroundColor: Colors.white,
                      ),
                    );
                  },
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          player['username'],
                          style: TextStyle(
                            color: Colors.green[700],
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(width: 4),
                      Text(
                        player['average'] != null
                            ? player['average'].toStringAsFixed(1)
                            : '0.0',
                        style: TextStyle(
                          color: Colors.green[700],
                          fontSize: 10,
                        ),
                      ),
                      SizedBox(width: 6),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param1', true)),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param2', true)),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param3', true)),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param4', true)),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param5', true)),
            Expanded(
                child:
                    buildGradeButton(_frozenPlayerUsername!, 'param6', true)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Localized text strings
    String selectedPlayersText =
        _isHebrew ? 'שחקנים שנבחרו: ' : 'Selected Players: ';
    String noPlayersText =
        _isHebrew ? 'אין שחקנים זמינים.' : 'No players available.';
    String clearText = _isHebrew ? 'נקה' : 'Clear';
    String submitText = _isHebrew ? 'שלח' : 'Submit';
    String sortText = _isHebrew ? 'מיין' : 'Sort';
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
    String helpText = _isHebrew ? 'עזרה' : 'help';
    String explanationText = _isHebrew ? 'עזרה' : 'help1';

    // Sorting players: selected first then alphabetical.
    List<Map<String, dynamic>> sortedGrading = List.from(grading);
    sortedGrading.sort((a, b) {
      bool aSelected = _selectedGradeButtonUsername == a['username'];
      bool bSelected = _selectedGradeButtonUsername == b['username'];
      if (aSelected && !bSelected) return -1;
      if (!aSelected && bSelected) return 1;
      return a['username'].toLowerCase().compareTo(b['username'].toLowerCase());
    });

    return RawKeyboardListener(
        focusNode: _focusNode,
        autofocus: true,
        onKey: _handleKeyEvent,
        child: Directionality(
            textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
            child: Scaffold(
              body: GestureDetector(
                onTap: () {
                  // Hide floating buttons and clear selection when clicking background
                  _removeFloatingButtons(resetSelection: true);
                },
                child: Container(
                  decoration: BoxDecoration(
                    image: DecorationImage(
                      image: AssetImage('assets/images/reka.webp'),
                      fit: BoxFit.cover,
                      colorFilter: ColorFilter.mode(
                        Colors.white.withOpacity(0.1),
                        BlendMode.dstATop,
                      ),
                    ),
                  ),
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          SizedBox(height: 10),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 16.0),
                            child: Legend(showTeamAverage: false),
                          ),
                          SizedBox(height: 10),
                          _buildFrozenRowOrInstruction(),
                          SizedBox(height: 10),
                          Container(
                            color: Colors.grey[200],
                            padding: EdgeInsets.symmetric(
                                vertical: 4.0, horizontal: 8.0),
                            child: Row(
                              children: [
                                Expanded(
                                  flex: 2,
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.person,
                                        color: Colors.green[700],
                                        size: 22,
                                        semanticLabel:
                                            _isHebrew ? 'שם משתמש' : 'Username',
                                      ),
                                      SizedBox(width: 6),
                                      TextButton.icon(
                                        onPressed: () {
                                          setState(() {
                                            _isAscending = !_isAscending;
                                            _sortGradingList();
                                          });
                                        },
                                        icon: Icon(
                                          Icons.swap_vert,
                                          color: Colors.green[700],
                                          size: 24,
                                        ),
                                        label: Text(
                                          sortText,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.green[700],
                                          ),
                                        ),
                                        style: TextButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          minimumSize: Size(0, 0),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          alignment: Alignment.centerLeft,
                                        ),
                                      ),
                                      SizedBox(width: 6),
                                      PopupMenuButton<GradeRoleFilter>(
                                        tooltip: _isHebrew
                                            ? 'סינון תפקידים'
                                            : 'Role Filter',
                                        onSelected: (mode) {
                                          _roleFilter = mode;
                                          _applyRoleFilter();
                                        },
                                        itemBuilder: (context) => [
                                          PopupMenuItem(
                                            value: GradeRoleFilter.all,
                                            child: Text(_isHebrew
                                                ? 'כל התפקידים'
                                                : 'All Roles'),
                                          ),
                                          PopupMenuItem(
                                            value: GradeRoleFilter.hideGuests,
                                            child: Text(_isHebrew
                                                ? 'ללא אורחים'
                                                : 'Hide Guests'),
                                          ),
                                          PopupMenuItem(
                                            value: GradeRoleFilter.guestsOnly,
                                            child: Text(_isHebrew
                                                ? 'רק אורחים'
                                                : 'Guests Only'),
                                          ),
                                        ],
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.filter_alt_outlined,
                                                color: Colors.green[700],
                                                size: 20),
                                            SizedBox(width: 2),
                                            Text(
                                              roleFilterLabel,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: Colors.green[700],
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            Icon(Icons.arrow_drop_down,
                                                color: Colors.green[700],
                                                size: 18),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                ...[
                                  'param1',
                                  'param2',
                                  'param3',
                                  'param4',
                                  'param5',
                                  'param6'
                                ]
                                    .map((param) => Expanded(
                                          child: Tooltip(
                                            message: _isHebrew
                                                ? getLegendDefinitions(
                                                    _sport)[param]!['label_he']
                                                : getLegendDefinitions(
                                                    _sport)[param]!['label_en'],
                                            child: Icon(
                                              getLegendDefinitions(
                                                  _sport)[param]!['icon'],
                                              color: Colors.green[700],
                                              size: 24,
                                            ),
                                          ),
                                        ))
                                    .toList(),
                              ],
                            ),
                          ),
                          SizedBox(height: 10),
                          Expanded(
                            child: ListView.builder(
                              itemCount: grading.length,
                              itemBuilder: (context, index) {
                                Map<String, dynamic> player = grading[index];
                                return buildPlayerRow(player);
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(8.0),
                            child: ElevatedButton(
                              onPressed: submitGrading,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.green[200],
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(30),
                                ),
                                padding: EdgeInsets.symmetric(
                                    horizontal: 32, vertical: 16),
                              ),
                              child: Text(
                                submitText,
                                style: TextStyle(
                                  color: Colors.green[700],
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          SizedBox(height: 10)
                        ],
                      ),
                      // Positioned(
                      //   bottom: 10,
                      //   left: 20,
                      //   right: 20,
                      //   child: Row(
                      //     mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      //     children: [
                      //       TextButton(
                      //         onPressed: _showEnglishExplanation,
                      //         child: Text(
                      //           _isHebrew ? explanationText : helpText,
                      //           style: TextStyle(
                      //             color: Colors.green,
                      //             fontSize: 16,
                      //           ),
                      //           textAlign: TextAlign.center,
                      //         ),
                      //       ),
                      //       // Optionally, show only one explanation button based on language.
                      //     ],
                      //   ),
                      // ),
                    ],
                  ),
                ),
              ),
            )));
  }
}

class GradeButton extends StatefulWidget {
  final int? grade;
  final IconData? icon;
  final bool isSelected;
  final bool isRowSelected;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;
  final Function(LayerLink link) onTap; // Changed to accept LayerLink
  final String imagePath;

  GradeButton({
    required this.grade,
    required this.icon,
    required this.isSelected,
    required this.isRowSelected,
    required this.onIncrement,
    required this.onDecrement,
    required this.onTap,
    required this.imagePath,
  });

  @override
  _GradeButtonState createState() => _GradeButtonState();
}

class _GradeButtonState extends State<GradeButton> {
  final LayerLink _layerLink = LayerLink();

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior:
          HitTestBehavior.translucent, // Ensure the whole cell is tappable
      onTap: () {
        widget.onTap(_layerLink);
      },
      child: Center(
        child: CompositedTransformTarget(
          link: _layerLink,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.isSelected
                  ? Colors.green[100]
                  : (widget.isRowSelected
                      ? Colors.green[50]
                      : (widget.grade != null && widget.grade! > 0)
                          ? Colors.white
                          : Colors.white),
            ),
            alignment: Alignment.center,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                widget.grade != null && widget.grade! > 0
                    ? Text(
                        '${widget.grade}',
                        style: TextStyle(
                          color: Colors.green,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                        textAlign: TextAlign.center,
                      )
                    : CircleAvatar(
                        radius: 10,
                        backgroundImage: AssetImage(widget.imagePath),
                        backgroundColor: Colors.transparent,
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
