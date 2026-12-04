import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import '../../config/legend_config.dart';
import '../../managers/asset_manager.dart';
import '../../models/player.dart'; // Adjust the path according to your project structure.
import '../../config/theme.dart';
import '../../utils/calc.dart';
import '../../pages/moshe_team_calculator.dart';
import '../../services/rankings_service.dart';
import '../../services/local_guests.dart';


// Define keys for SharedPreferences
const String kEnlistedPlayersKey = 'enlistedPlayers';
const String kSelectedPlayersKey = 'selectedPlayers';
const String kOverallPlayersRankingsKey = 'overallPlayersRankings';

class PlayGround extends StatefulWidget {
  const PlayGround({Key? key}) : super(key: key);

  @override
  _PlayGroundState createState() => _PlayGroundState();
}

class _PlayGroundState extends State<PlayGround> {
  // Variables to hold both user-specific and overall rankings
  String? _userName;
  String? _userSpecificCacheKey;
  List<Player> _userPlayers = [];
  List<Player> _overallPlayers = [];
  List<Player> _players = []; // This will be the active list based on user choice
  List<Player> _selectedPlayers = [];
  List<List<Player>> _teams = [];
  String _selectedMethod = '';
  String _teamType ='bb';


  // Variable to track which rankings to use
  bool _useUserRankings = true; // Default to user rankings

  // New variable to track if the user is Doron
  bool _isDoron = false;

  // Language flag
  bool _isHebrew = false;

  // ignore: unused_field
  String _teamImagePath ='assets/images/basketball.png';
  @override
  void initState() {
    super.initState();
    _loadLanguage();
    _refreshData();
    _loadTeamImage();
    _loadTeamType();
  }

  Future<void> _refreshData() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    _userName = prefs.getString('user');
    
    // Fetch latest data from server
    await RankingsService.fetchAndCacheOverallPlayerRankings();
    if (_userName != null && (_userName!.toLowerCase() == 'doron' || _userName!.toLowerCase() == 'dor')) {
      await RankingsService.fetchAndCachePlayerRankingsForUser(_userName!);
    }
    await RankingsService.getEnlisted();

    // Then load from local storage
    await _loadPlayersFromLocalStorage();
  }

  Future<void> _loadTeamType() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String cachedTeamType = prefs.getString('team_type') ?? 'bb';
    setState(() {
      _teamType = cachedTeamType;
    });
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
  // Load both user-specific and overall player rankings
  Future<void> _loadPlayersFromLocalStorage() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    _userName = prefs.getString('user'); // Retrieve the current username

    if (_userName != null) {
      _isDoron = _userName!.toLowerCase() == 'doron';
      if (_isDoron) {
        _userSpecificCacheKey = 'playersRankings_$_userName';
        String? userJsonString = prefs.getString(_userSpecificCacheKey!);
        if (userJsonString != null) {
          List<dynamic> userJsonData = jsonDecode(userJsonString);
          _userPlayers = userJsonData.map((data) => Player.fromJson(data)).toList();
        } else {
          print('No player rankings data found for user $_userName in local storage.');
        }
      }
    } else {
      print('No username found in SharedPreferences.');
    }

    // Load overall player rankings
    String? overallJsonString = prefs.getString(kOverallPlayersRankingsKey);
    if (overallJsonString != null) {
      List<dynamic> overallJsonData = jsonDecode(overallJsonString);
      _overallPlayers = overallJsonData.map((data) => Player.fromJson(data)).toList();
    } else {
      print('No overall player rankings data found in local storage.');
    }

    // Two local guests, available even with no server connection.
    await LocalGuests.load();
    _overallPlayers = withLocalGuests(_overallPlayers);
    if (_isDoron) _userPlayers = withLocalGuests(_userPlayers);

    setState(() {
      if (_isDoron) {
        _useUserRankings = true;
        _players = _useUserRankings ? _userPlayers : _overallPlayers;
      } else {
        _useUserRankings = false;
        _players = _overallPlayers;
      }
    });

    await _loadSelectedPlayers();
  }

  // Load selected players from SharedPreferences
  Future<void> _loadSelectedPlayers() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    List<String>? selectedPlayerUsernames = prefs.getStringList(kSelectedPlayersKey);
    if (selectedPlayerUsernames != null && selectedPlayerUsernames.isNotEmpty) {
      setState(() {
        _selectedPlayers = _players
            .where((player) => selectedPlayerUsernames.contains(player.username))
            .toList();
      });
    } else {
      await _loadEnlistedPlayers();
    }
  }

  // Load enlisted players from SharedPreferences and select them (limited to first 12)
  Future<void> _loadEnlistedPlayers() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    final teamId = prefs.getInt('team_id');
    List<String>? enlistedPlayerUsernames;
    if (teamId != null) {
      enlistedPlayerUsernames =
          prefs.getStringList('${kEnlistedPlayersKey}_$teamId');
    }
    enlistedPlayerUsernames ??= prefs.getStringList(kEnlistedPlayersKey);
    if (enlistedPlayerUsernames != null && enlistedPlayerUsernames.isNotEmpty) {
      List<String> limitedEnlisted = enlistedPlayerUsernames.length > 12
          ? enlistedPlayerUsernames.take(12).toList()
          : enlistedPlayerUsernames;

      if (enlistedPlayerUsernames.length > 12) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_isHebrew
                ? 'רק 12 השחקנים הראשונים נבחרו כברירת מחדל.'
                : 'Only the first 12 enlisted players are selected by default.'),
          ),
        );
      }

      setState(() {
        _selectedPlayers = _players
            .where((player) => limitedEnlisted.contains(player.username))
            .toList();
      });
      await _saveSelectedPlayers();
    }
  }

  // Save the current selection of players to SharedPreferences
  Future<void> _saveSelectedPlayers() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    List<String> selectedPlayerUsernames =
    _selectedPlayers.map((player) => player.username).toList();
    await prefs.setStringList(kSelectedPlayersKey, selectedPlayerUsernames);
  }

  // Rename one of the two local guests (saved on this device only).
  Future<void> _renameGuest(Player guest) async {
    final old = guest.username;
    final newName = await askGuestName(
      context,
      current: old,
      takenNames: _players.map((p) => p.username).where((n) => n != old),
      isHebrew: _isHebrew,
    );
    if (newName == null || newName == old) return;
    await LocalGuests.rename(old, newName);
    setState(() {
      for (final list in [
        _userPlayers,
        _overallPlayers,
        _players,
        _selectedPlayers,
        ..._teams
      ]) {
        for (final p in list) {
          if (p.username == old) p.username = newName;
        }
      }
    });
    await _saveSelectedPlayers();
  }

  // Toggle player selection
  void _togglePlayerSelection(Player player) {
    setState(() {
      if (_selectedPlayers.contains(player)) {
        _selectedPlayers.remove(player);
      } else {
        if (_selectedPlayers.length >= 12) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(_isHebrew
                  ? 'ניתן לבחור עד 12 שחקנים בלבד.'
                  : 'You can select up to 12 players only.'),
            ),
          );
          return;
        }
        _selectedPlayers.add(player);
      }
    });
    _saveSelectedPlayers();
  }

  // Clear all selections
  void _clearSelection() {
    setState(() {
      _selectedPlayers.clear();
      _teams.clear();
      _selectedMethod = '';
    });
    _saveSelectedPlayers();
  }

  // Select all enlisted players
  Future<void> _selectAllEnlistedPlayers() async {
    // Load from local storage only (as requested)
    await _loadEnlistedPlayers();
  }

  // Toggle between user rankings and overall rankings
  void _toggleRankings(bool? value) {
    if (!_isDoron || value == null) return;
    setState(() {
      _useUserRankings = value;
      _players = _useUserRankings ? _userPlayers : _overallPlayers;
      _selectedPlayers.clear();
      _teams.clear();
      _selectedMethod = '';
    });
    _loadSelectedPlayers();
  }

  // Create balanced teams based on selected method and rankings source
  Future<void> _createBalancedTeams({required bool isAttributeBased}) async {
    if (_selectedPlayers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'אנא בחר שחקנים ליצירת קבוצות.'
              : 'Please select players to create teams.'),
        ),
      );
      return;
    }

    int selectedCount = _selectedPlayers.length;
    List<Player> playersToUse = _selectedPlayers;

    if (selectedCount > 12) {
      playersToUse = _selectedPlayers.take(12).toList();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'רק 12 השחקנים הראשונים ייעשה בהם שימוש ליצירת הקבוצות.'
              : 'Only the first 12 selected players will be used for team creation.'),
        ),
      );
    } else if (selectedCount >= 9 && selectedCount <= 12) {
      if (selectedCount < 12) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_isHebrew
                ? 'נבחרים $selectedCount שחקנים ליצירת הקבוצות.'
                : 'Selecting the first $selectedCount players for team creation.'),
          ),
        );
      }
      playersToUse = selectedCount >= 12 ? _selectedPlayers.take(12).toList() : _selectedPlayers;
    }

    setState(() {
      int numTeams;
      if (playersToUse.length == 12) {
        numTeams = 3;
      } else if (playersToUse.length >= 9 && playersToUse.length <= 11) {
        numTeams = 3;
      } else if (playersToUse.length <= 8) {
        numTeams = playersToUse.length > 4 ? 2 : 1;
      } else {
        return;
      }
      if (isAttributeBased) {
        _teams = distributePlayers(playersToUse, numTeams: numTeams);
        _selectedMethod = _isHebrew ? 'חלוקה מבוססת פרמטרים' : 'Attribute-based Distribution';
      } else {
        _teams = distributePlayersTier(playersToUse, numTeams: numTeams);
        _selectedMethod = _isHebrew ? 'חלוקת דירוג כולל' : 'Total Average Ranking Distribution';
      }
    });
  }

  // --- הוספת הפונקציה המבוקשת ---
  Future<void> _createSmartBalancedTeams() async {
    if (_selectedPlayers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'אנא בחר שחקנים ליצירת קבוצות.'
              : 'Please select players to create teams.'),
        ),
      );
      return;
    }

    List<Player> playersToUse = _selectedPlayers.length > 12
        ? _selectedPlayers.take(12).toList()
        : _selectedPlayers;

    setState(() {
      _teams = distributePlayersSmart(playersToUse, numTeams: 3);
      _selectedMethod = _isHebrew ? 'איזון חכם' : 'Smart Balance';
    });
  }

  Future<void> _createMosheTeams() async {
    if (_selectedPlayers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'אנא בחר שחקנים ליצירת קבוצות.'
              : 'Please select players to create teams.'),
        ),
      );
      return;
    }

    List<Player> playersToUse = List<Player>.from(_selectedPlayers);
    int selectedCount = playersToUse.length;

    if (selectedCount > 12) {
      playersToUse = playersToUse.take(12).toList();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'נעשה שימוש ב-12 השחקנים הראשונים ליצירת קבוצות.'
              : 'Only the first 12 selected players will be used for team creation.'),
        ),
      );
    } else if (selectedCount >= 9 && selectedCount < 12) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'נבחרים $selectedCount שחקנים ליצירת הקבוצות.'
              : 'Selecting the first $selectedCount players for team creation.'),
        ),
      );
    }

    if (playersToUse.isEmpty) {
      return;
    }

    int numTeams;
    if (playersToUse.length >= 9) {
      numTeams = 3;
    } else if (playersToUse.length > 4) {
      numTeams = 2;
    } else {
      numTeams = 1;
    }

    try {
      final teams = await MosheTeamCalculator.generateTeams(
        playersToUse,
        desiredTeamCount: numTeams,
      );
      if (!mounted) {
        return;
      }
      if (teams.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_isHebrew
                ? 'לא ניתן היה ליצור קבוצות באמצעות משה.'
                : 'Moshe could not generate teams.'),
          ),
        );
        return;
      }
      setState(() {
        _teams = teams;
        _selectedMethod = _isHebrew ? 'משה' : 'Moshe';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew
              ? 'אירעה שגיאה בעת יצירת הקבוצות: $error'
              : 'Failed to generate teams: $error'),
        ),
      );
    }
  }

  double computeTotalRanking(Player player) {
    return player.param1 +
        player.param2 +
        player.param3 +
        player.param4 +
        player.param5 +
        player.param6;
  }

  List<List<Player>> distributePlayers(List<Player> players, {required int numTeams}) {
    List<List<Player>> teams = List.generate(numTeams, (_) => []);

    Map<String, double> averages = {
      'param1': 0.0,
      'param2': 0.0,
      'param3': 0.0,
      'param4': 0.0,
      'param5': 0.0,
      'param6': 0.0,
    };

    for (var player in players) {
      averages['param1'] = averages['param1']! + player.param1;
      averages['param2'] = averages['param2']! + player.param2;
      averages['param3'] = averages['param3']! + player.param3;
      averages['param4'] = averages['param4']! + player.param4;
      averages['param5'] = averages['param5']! + player.param5;
      averages['param6'] = averages['param6']! + player.param6;
    }

    averages.updateAll((key, value) => value / players.length);

    double teamScore(List<Player> team, String attr) {
      double score = 0.0;
      for (var player in team) {
        switch (attr) {
          case 'param1':
            score += player.param1;
            break;
          case 'param2':
            score += player.param2;
            break;
          case 'param3':
            score += player.param3;
            break;
          case 'param4':
            score += player.param4;
            break;
          case 'param5':
            score += player.param5;
            break;
          case 'param6':
            score += player.param6;
            break;
        }
      }
      return score;
    }

    for (var player in players) {
      String strongestAttr = 'param1';
      double strongestVal = player.param1;
      Map<String, double> playerAttributes = {
        'param1': player.param1,
        'param2': player.param2,
        'param3': player.param3,
        'param4': player.param4,
        'param5': player.param5,
        'param6': player.param6,
      };

      playerAttributes.forEach((attr, value) {
        if (value > strongestVal) {
          strongestAttr = attr;
          strongestVal = value;
        }
      });

      int bestTeamIndex = -1;
      double bestTeamScore = double.infinity;
      for (int i = 0; i < numTeams; i++) {
        double score = teamScore(teams[i], strongestAttr);
        if (teams[i].length < 4 && score < bestTeamScore) {
          bestTeamIndex = i;
          bestTeamScore = score;
        }
      }

      if (bestTeamIndex >= 0) {
        teams[bestTeamIndex].add(player);
      } else {
        print('No suitable team found for player ${player.username}');
      }
    }

    return teams;
  }

  List<List<Player>> distributePlayersTier(List<Player> players, {required int numTeams}) {
    List<List<Player>> teams = List.generate(numTeams, (_) => []);
    List<Player> sortedPlayers = List.from(players);
    sortedPlayers.sort((a, b) => computeTotalRanking(b).compareTo(computeTotalRanking(a)));

    for (var player in sortedPlayers) {
      int lowestTeamIndex = -1;
      double lowestTeamRanking = double.infinity;
      for (int i = 0; i < numTeams; i++) {
        double teamRanking = teamTotalRanking(teams[i]);
        if (teams[i].length < 4 && teamRanking < lowestTeamRanking) {
          lowestTeamIndex = i;
          lowestTeamRanking = teamRanking;
        }
      }

      if (lowestTeamIndex >= 0) {
        teams[lowestTeamIndex].add(player);
      } else {
        print('No suitable team found for player ${player.username}');
      }
    }

    return teams;
  }

  double teamTotalRanking(List<Player> team) {
    double total = 0.0;
    for (var player in team) {
      total += computeTotalRanking(player);
    }
    return total;
  }

  Future<void> _loadOverallPlayerRankings() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String? jsonString = prefs.getString(kOverallPlayersRankingsKey);
    if (jsonString != null) {
      List<dynamic> jsonData = jsonDecode(jsonString);
      setState(() {
        _players = jsonData.map((data) => Player.fromJson(data)).toList();
      });
      await _loadSelectedPlayers();
    } else {
      print('No overall player rankings data found in local storage.');
    }
  }

  // UI only: null = follow the default (open while there are no teams yet).
  bool? _playersExpandedOverride;
  bool _legendExpanded = false;

  Map<String, double> _teamAverages(List<Player> team) {
    final Map<String, double> averages = {
      'param1': 0.0,
      'param2': 0.0,
      'param3': 0.0,
      'param4': 0.0,
      'param5': 0.0,
      'param6': 0.0,
    };
    for (var player in team) {
      averages['param1'] = averages['param1']! + player.param1;
      averages['param2'] = averages['param2']! + player.param2;
      averages['param3'] = averages['param3']! + player.param3;
      averages['param4'] = averages['param4']! + player.param4;
      averages['param5'] = averages['param5']! + player.param5;
      averages['param6'] = averages['param6']! + player.param6;
    }
    averages.updateAll((key, value) => value / team.length);
    return averages;
  }

  // Header card: selected count out of total + Enlisted / Clear actions.
  Widget _buildSummaryCard() {
    final String selectedPlayersText =
        _isHebrew ? 'שחקנים שנבחרו' : 'Selected Players';
    final String ofText = _isHebrew ? 'מתוך' : 'of';
    final String clearText = _isHebrew ? 'נקה' : 'Clear';
    final String enlistedText = _isHebrew ? 'נרשמים' : 'Enlisted';

    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selectedPlayersText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    Text.rich(
                      TextSpan(
                        text: '${_selectedPlayers.length} ',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          height: 1.15,
                          color: AppTheme.textPrimary,
                        ),
                        children: [
                          TextSpan(
                            text: '$ofText ${_players.length}',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _PlayGroundPillButton(
                label: enlistedText,
                filled: true,
                onPressed: _selectAllEnlistedPlayers,
              ),
              const SizedBox(width: 8),
              _PlayGroundPillButton(
                label: clearText,
                filled: false,
                onPressed: _clearSelection,
              ),
            ],
          ),
          if (_isDoron) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.group, color: AppTheme.primaryGreen, size: 24),
                Switch(
                  value: _useUserRankings,
                  onChanged: _toggleRankings,
                ),
                const Icon(Icons.person, color: AppTheme.primaryGreen, size: 24),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Horizontally scrollable pills, one per distribution mode.
  Widget _buildModeChips() {
    final String parameterText = _isHebrew ? 'לפי עמדה' : 'By Position';
    final String totalText = _isHebrew ? 'לפי ממוצע' : 'By Avg';
    final String mosheText = _isHebrew ? 'משה' : 'Moshe';
    final String smartText = _isHebrew ? 'איזון חכם' : 'Smart Balance';

    final String parameterMethod =
        _isHebrew ? 'חלוקה מבוססת פרמטרים' : 'Attribute-based Distribution';
    final String totalMethod =
        _isHebrew ? 'חלוקת דירוג כולל' : 'Total Average Ranking Distribution';
    final String smartMethod = _isHebrew ? 'איזון חכם' : 'Smart Balance';
    final String mosheMethod = _isHebrew ? 'משה' : 'Moshe';

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _PlayGroundModeChip(
            label: smartText,
            selected: _selectedMethod == smartMethod,
            onPressed: _createSmartBalancedTeams,
          ),
          const SizedBox(width: 8),
          _PlayGroundModeChip(
            label: totalText,
            selected: _selectedMethod == totalMethod,
            onPressed: () => _createBalancedTeams(isAttributeBased: false),
          ),
          const SizedBox(width: 8),
          _PlayGroundModeChip(
            label: parameterText,
            selected: _selectedMethod == parameterMethod,
            onPressed: () => _createBalancedTeams(isAttributeBased: true),
          ),
          const SizedBox(width: 8),
          _PlayGroundModeChip(
            label: mosheText,
            selected: _selectedMethod == mosheMethod,
            onPressed: _createMosheTeams,
          ),
        ],
      ),
    );
  }

  // Collapsible card header (used for the player list and the legend).
  Widget _buildSectionHeader({
    required String title,
    required bool expanded,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (trailing != null) ...[
                trailing,
                const SizedBox(width: 8),
              ],
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 28,
                color: AppTheme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlayersSection(List<Player> sortedPlayers, bool expanded) {
    final String title = _isHebrew ? 'בחירת שחקנים' : 'Select Players';
    final String noPlayersText =
        _isHebrew ? 'אין שחקנים זמינים.' : 'No players available.';

    return Container(
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSectionHeader(
            title: title,
            expanded: expanded,
            onTap: () => setState(() {
              _playersExpandedOverride = !expanded;
            }),
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.mintTint,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '${_selectedPlayers.length}/${_players.length}',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.primaryDark,
                ),
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: sortedPlayers.isNotEmpty
                  ? Column(
                      children: sortedPlayers.map((player) {
                        return PlayGroundPlayerListTile(
                          player: player,
                          isSelected: _selectedPlayers.contains(player),
                          onTap: () => _togglePlayerSelection(player),
                          onEdit: LocalGuests.isGuest(player.username)
                              ? () => _renameGuest(player)
                              : null,
                        );
                      }).toList(),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: Text(
                          noPlayersText,
                          style: const TextStyle(
                            fontSize: 16,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTeamsSection() {
    final String noTeamsText =
        _isHebrew ? 'לא נוצרו קבוצות.' : 'No teams created.';
    final String selectPlayersText = _isHebrew
        ? 'בחר שחקנים וצור קבוצות מאוזנות.'
        : 'Select players and create balanced teams.';

    if (_teams.isEmpty) {
      return Container(
        decoration: AppTheme.cardDecoration(),
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            const Icon(Icons.groups_outlined,
                size: 32, color: AppTheme.primaryGreen),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _selectedMethod.isNotEmpty ? noTeamsText : selectPlayersText,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selectedMethod.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              '${_isHebrew ? 'שיטה' : 'Method'}: $_selectedMethod',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
        for (int teamIndex = 0; teamIndex < _teams.length; teamIndex++)
          Builder(builder: (context) {
            final List<Player> team = _teams[teamIndex];
            final Map<String, double> averages = _teamAverages(team);
            final double totalAverages =
                averages.values.reduce((a, b) => a + b);
            final String teamName = _isHebrew
                ? 'קבוצה ${teamIndex + 1}'
                : 'Team ${teamIndex + 1}';
            return PlayGroundTeamCard(
              teamIndex: teamIndex,
              teamName: teamName,
              players: team.map((p) => p.username).toList(),
              playerAverages:
                  team.map((p) => computeTotalRanking(p) / 6).toList(),
              averages: averages,
              totalAverages: totalAverages,
              teamType: _teamType,
            );
          }),
      ],
    );
  }

  // Compact, collapsible legend.
  Widget _buildLegendSection() {
    final legend = getLegendDefinitions(_teamType);
    final String title = _isHebrew ? 'מקרא' : 'Legend';

    return Container(
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSectionHeader(
            title: title,
            expanded: _legendExpanded,
            onTap: () => setState(() {
              _legendExpanded = !_legendExpanded;
            }),
          ),
          if (_legendExpanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                spacing: 16,
                runSpacing: 10,
                children: legend.values.map((item) {
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(item['icon'] as IconData,
                          color: AppTheme.primaryGreen, size: 20),
                      const SizedBox(width: 6),
                      Text(
                        (_isHebrew ? item['label_he'] : item['label_en'])
                            .toString()
                            .trim(),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Sorting players: selected players first, then not selected, both alphabetically.
    List<Player> sortedPlayers = List.from(_players);
    sortedPlayers.sort((a, b) {
      bool aSelected = _selectedPlayers.contains(a);
      bool bSelected = _selectedPlayers.contains(b);
      if (aSelected && !bSelected) {
        return -1;
      } else if (!aSelected && bSelected) {
        return 1;
      } else {
        return a.username.toLowerCase().compareTo(b.username.toLowerCase());
      }
    });

    final bool playersExpanded = _playersExpandedOverride ?? _teams.isEmpty;

    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Material(
        color: Colors.transparent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AppTheme.background(),
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 100),
              children: [
                _buildSummaryCard(),
                const SizedBox(height: 12),
                _buildModeChips(),
                const SizedBox(height: 12),
                _buildPlayersSection(sortedPlayers, playersExpanded),
                const SizedBox(height: 12),
                _buildTeamsSection(),
                const SizedBox(height: 12),
                _buildLegendSection(),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// Pill-shaped action button (Enlisted / Clear) used in the summary card.
class _PlayGroundPillButton extends StatelessWidget {
  final String label;
  final bool filled;
  final VoidCallback onPressed;

  const _PlayGroundPillButton({
    required this.label,
    required this.filled,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: filled ? AppTheme.mintTint : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: filled
            ? BorderSide.none
            : const BorderSide(color: AppTheme.outlineSoft),
      ),
      child: InkWell(
        onTap: onPressed,
        customBorder: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: 16,
              fontWeight: filled ? FontWeight.w700 : FontWeight.w600,
              color: filled ? AppTheme.primaryDark : AppTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

// Distribution mode pill; the active mode is filled green.
class _PlayGroundModeChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  const _PlayGroundModeChip({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTheme.primaryGreen : Colors.white,
      shape: StadiumBorder(
        side: selected
            ? BorderSide.none
            : const BorderSide(color: AppTheme.outlineSoft),
      ),
      child: InkWell(
        onTap: onPressed,
        customBorder: const StadiumBorder(),
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: 16,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: selected ? Colors.white : AppTheme.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

// Full-width selectable player row (>= 52px) with a clear checked state.
class PlayGroundPlayerListTile extends StatelessWidget {
  final Player player;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback? onEdit; // Only set for the local guests.

  const PlayGroundPlayerListTile({
    Key? key,
    required this.player,
    required this.isSelected,
    required this.onTap,
    this.onEdit,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: isSelected ? AppTheme.mintTint : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          side: BorderSide(
            color: isSelected ? AppTheme.primaryGreen : AppTheme.outlineSoft,
            width: isSelected ? 1.8 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 14, end: 6),
              child: Row(
                children: [
                  Icon(
                    isSelected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 26,
                    color: isSelected
                        ? AppTheme.primaryGreen
                        : const Color(0xFF9AA8A0),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      player.username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w600,
                        color: isSelected
                            ? AppTheme.primaryDark
                            : AppTheme.textPrimary,
                      ),
                    ),
                  ),
                  if (onEdit != null)
                    IconButton(
                      icon: const Icon(Icons.edit,
                          size: 22, color: AppTheme.textSecondary),
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: onEdit,
                    )
                  else
                    const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayGroundTeamPalette {
  final Color color;
  final Color tint;
  final Color ink;
  const _PlayGroundTeamPalette(this.color, this.tint, this.ink);
}

const List<_PlayGroundTeamPalette> _kTeamPalettes = [
  _PlayGroundTeamPalette(Color(0xFF2E7D32), Color(0xFFE8F5E9), Color(0xFF1B5E20)),
  _PlayGroundTeamPalette(Color(0xFFC26A00), Color(0xFFFFF3E0), Color(0xFF7A4300)),
  _PlayGroundTeamPalette(Color(0xFF2B5C9E), Color(0xFFE6EEF8), Color(0xFF1E4272)),
];

// Team card: colored header strip with the team average, 2-column player grid.
class PlayGroundTeamCard extends StatelessWidget {
  final int teamIndex;
  final String teamName;
  final List<String> players;
  final List<double> playerAverages;
  final Map<String, double> averages;
  final double totalAverages;
  final String teamType;

  const PlayGroundTeamCard({
    Key? key,
    this.teamIndex = 0,
    required this.teamName,
    required this.players,
    this.playerAverages = const [],
    required this.averages,
    required this.totalAverages,
    this.teamType = 'bb',
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final bool isHebrew = Directionality.of(context) == TextDirection.rtl;
    final legend = getLegendDefinitions(teamType);
    final palette = _kTeamPalettes[teamIndex % _kTeamPalettes.length];
    final String avgLabel = isHebrew ? 'ממוצע' : 'Avg';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header strip
          Container(
            color: palette.tint,
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: palette.color,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    teamName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: palette.ink,
                    ),
                  ),
                ),
                Text(
                  avgLabel,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  (totalAverages / 6).toStringAsFixed(1),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: palette.ink,
                  ),
                ),
              ],
            ),
          ),
          // Players: 2-column grid
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final double cellWidth =
                    (constraints.maxWidth / 2).floorToDouble();
                return Wrap(
                  children: [
                    for (int i = 0; i < players.length; i++)
                      SizedBox(
                        width: cellWidth,
                        height: 44,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  players[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                              if (i < playerAverages.length)
                                Text(
                                  playerAverages[i].toStringAsFixed(1),
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.textSecondary,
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
          // Per-parameter team averages (icons explained in the legend)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            height: 1,
            color: AppTheme.outlineSoft,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                for (final key in const [
                  'param1',
                  'param2',
                  'param3',
                  'param4',
                  'param5',
                  'param6',
                ])
                  PlayGroundParameterRow(
                    icon: legend[key]!['icon'] as IconData,
                    tooltip: legend[key]![isHebrew ? 'label_he' : 'label_en']
                        .toString(),
                    value: (averages[key] ?? 0).toStringAsFixed(2),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// Compact icon + value chip for a team parameter average.
class PlayGroundParameterRow extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final String value;
  final bool isTotal;

  const PlayGroundParameterRow({
    Key? key,
    required this.icon,
    required this.tooltip,
    required this.value,
    this.isTotal = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: AppTheme.primaryGreen, size: 20),
          const SizedBox(width: 4),
          Text(
            value,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontWeight: isTotal ? FontWeight.w800 : FontWeight.w600,
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }
}
