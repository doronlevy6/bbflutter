import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import '../../models/player.dart';
import '../../services/local_guests.dart';
import '../../utils/calc.dart';
import '../../widgets/icon_button_with_label.dart';

class InteractivePlaygroundPage extends StatefulWidget {
  const InteractivePlaygroundPage({Key? key}) : super(key: key);

  @override
  _InteractivePlaygroundPageState createState() => _InteractivePlaygroundPageState();
}

class _InteractivePlaygroundPageState extends State<InteractivePlaygroundPage> {
  // Settings
  int _numberOfTeams = 3;
  int _playersPerTeam = 5;
  bool _isHebrew = false;
  // Auto-balance mode: 'sum' (existing behavior) or 'coverage' (per-category / role coverage).
  String _balanceMode = 'sum';
  
  // User specific settings
  bool _isDoron = false;
  bool _useUserRankings = false;
  String? _userName;

  // Data
  List<Player> _allPlayers = [];
  List<Player> _overallPlayers = [];
  List<Player> _userPlayers = [];
  
  Set<String> _selectedPlayerUsernames = {};
  List<List<Player>> _teams = List.generate(3, (_) => []);
  
  // Track manually placed players (via drag-and-drop)
  Set<String> _manuallyPlacedPlayers = {};
  
  // Loading state
  bool _isLoading = false;
  static const String _kEnlistedPlayersKey = 'enlistedPlayers';

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _refreshAndLoadData();
  }

  Future<void> _refreshAndLoadData() async {
    setState(() => _isLoading = true);
    try {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      _userName = prefs.getString('user');
      _isDoron = _userName?.toLowerCase() == 'doron';

      // 1. Load players from cache (Local Storage only)
      await _loadPlayers();

      // 2. Load selection
      await _loadInitialSelection();
    } catch (e) {
      print('Error refreshing data: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadSettings() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    setState(() {
      _isHebrew = prefs.getBool('is_hebrew') ?? false;
      _numberOfTeams = prefs.getInt('numberOfTeams') ?? 3;
      _playersPerTeam = prefs.getInt('playersPerTeam') ?? 5;
      _balanceMode = prefs.getString('balanceMode') ?? 'sum';
    });
  }

  void _setBalanceMode(String mode) {
    setState(() => _balanceMode = mode);
    SharedPreferences.getInstance().then((p) => p.setString('balanceMode', mode));
  }

  Future<void> _loadPlayers() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await LocalGuests.load();
    
    // Load Overall
    String? overallJson = prefs.getString('overallPlayersRankings');
    if (overallJson != null) {
      List<dynamic> data = jsonDecode(overallJson);
      _overallPlayers = data.map((d) => Player.fromJson(d)).toList();
    }

    // Load User Specific
    if (_isDoron) {
      String? userJson = prefs.getString('playersRankings_$_userName');
      if (userJson != null) {
        List<dynamic> data = jsonDecode(userJson);
        _userPlayers = data.map((d) => Player.fromJson(d)).toList();
      }
    }

    _updateActivePlayerList();
  }

  void _updateActivePlayerList() {
    setState(() {
      if (_useUserRankings && _isDoron && _userPlayers.isNotEmpty) {
        _allPlayers = List.from(_userPlayers);
      } else {
        _allPlayers = List.from(_overallPlayers);
      }
      // Two local guests, available even with no server connection.
      _allPlayers = withLocalGuests(_allPlayers);
      _sortPlayers();
      _refreshTeamPlayers(); // Update player objects in teams to match new stats
    });
  }

  void _refreshTeamPlayers() {
    // Replaces player objects in teams with the ones from the active list
    // to ensure stats are correct
    for (int i = 0; i < _teams.length; i++) {
      List<Player> newTeam = [];
      for (var p in _teams[i]) {
        var match = _allPlayers.firstWhere(
          (ap) => ap.username == p.username, 
          orElse: () => p
        );
        newTeam.add(match);
      }
      _teams[i] = newTeam;
    }
  }

  // Rename one of the two local guests (saved on this device only).
  Future<void> _renameGuest(Player guest) async {
    final old = guest.username;
    final newName = await askGuestName(
      context,
      current: old,
      takenNames: _allPlayers.map((p) => p.username).where((n) => n != old),
      isHebrew: _isHebrew,
    );
    if (newName == null || newName == old) return;
    await LocalGuests.rename(old, newName);
    setState(() {
      for (final list in [_overallPlayers, _userPlayers, _allPlayers, ..._teams]) {
        for (final p in list) {
          if (p.username == old) p.username = newName;
        }
      }
      if (_selectedPlayerUsernames.remove(old)) {
        _selectedPlayerUsernames.add(newName);
      }
      if (_manuallyPlacedPlayers.remove(old)) {
        _manuallyPlacedPlayers.add(newName);
      }
    });
    await _saveSelection();
  }

  void _toggleRankingSource(bool useUser) {
    setState(() {
      _useUserRankings = useUser;
      _updateActivePlayerList();
    });
  }

  Future<void> _loadInitialSelection() async {
     SharedPreferences prefs = await SharedPreferences.getInstance();
     final enlisted = _readEnlistedUsernames(prefs);
     if (enlisted.isNotEmpty) {
       setState(() {
         _selectedPlayerUsernames = enlisted.toSet();
         _initializeTeams();
       });
       await _saveSelection();
       _sortPlayers();
       return;
     }

     List<String>? saved = prefs.getStringList('interactive_selection');
     
     if (saved != null && saved.isNotEmpty) {
       setState(() {
         _selectedPlayerUsernames = saved.toSet();
         _initializeTeams();
       });
     } else {
       // Default to enlisted
       await _loadEnlistedPlayers();
     }
     _sortPlayers(); // Sort after loading selection
  }

  List<String> _readEnlistedUsernames(SharedPreferences prefs) {
    final teamId = prefs.getInt('team_id');
    if (teamId != null) {
      final teamScoped =
          prefs.getStringList('${_kEnlistedPlayersKey}_$teamId');
      if (teamScoped != null && teamScoped.isNotEmpty) {
        return List<String>.from(teamScoped);
      }
    }
    return List<String>.from(prefs.getStringList(_kEnlistedPlayersKey) ?? <String>[]);
  }

  Future<void> _saveSelection() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    prefs.setStringList('interactive_selection', _selectedPlayerUsernames.toList());
  }

  Future<void> _loadEnlistedPlayers() async {
    // setState(() => _isLoading = true); // Handled by caller or separate button
    try {
      // Load from local storage only (as requested)
      SharedPreferences prefs = await SharedPreferences.getInstance();
      List<String> enlistedUsernames = _readEnlistedUsernames(prefs);
      
      setState(() {
        _selectedPlayerUsernames.clear();
        _selectedPlayerUsernames.addAll(enlistedUsernames);
        _initializeTeams();
      });
      _saveSelection(); // Save this as the new selection
      _sortPlayers(); // Sort after loading selection
      
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isHebrew ? 'נרשמים נטענו בהצלחה' : 'Enlisted players loaded')),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error loading enlisted: $e')),
      );
    } 
    // finally { setState(() => _isLoading = false); }
  }

  void _initializeTeams() {
    List<List<Player>> newTeams = List.generate(_numberOfTeams, (_) => []);
    // Try to preserve existing players in teams if they are still selected
    for (int i = 0; i < _teams.length && i < _numberOfTeams; i++) {
      for (var player in _teams[i]) {
        if (_selectedPlayerUsernames.contains(player.username)) {
          newTeams[i].add(player);
        }
      }
    }
    _teams = newTeams;
  }

  void _toggleSelection(Player player) {
    setState(() {
      if (_selectedPlayerUsernames.contains(player.username)) {
        _selectedPlayerUsernames.remove(player.username);
        // Remove from teams if present
        for (var team in _teams) {
          team.removeWhere((p) => p.username == player.username);
        }
      } else {
        _selectedPlayerUsernames.add(player.username);
      }
      _saveSelection();
      _sortPlayers(); // Re-sort to move selected players to top
    });
  }

  void _clearSelection() {
    setState(() {
      _selectedPlayerUsernames.clear();
      _initializeTeams();
      _manuallyPlacedPlayers.clear();
      _saveSelection();
      _sortPlayers(); // Re-sort after clearing selection
    });
  }

  void _clearAutoPlayers() {
    setState(() {
      // Remove only players that are NOT in the manually placed set
      for (int i = 0; i < _teams.length; i++) {
        _teams[i].removeWhere((p) => !_manuallyPlacedPlayers.contains(p.username));
      }
      
      // Feedback
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew 
            ? 'נמחקו שחקנים שנוספו אוטומטית' 
            : 'Removed auto-balanced players'),
          duration: Duration(milliseconds: 1000),
        ),
      );
    });
  }

  void _clearAllTeams() {
    setState(() {
      // Explicitly create empty teams (don't use _initializeTeams as it preserves players)
      _teams = List.generate(_numberOfTeams, (_) => []);
      _manuallyPlacedPlayers.clear();
      
      // Feedback
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isHebrew 
            ? 'כל הקבוצות נוקו' 
            : 'All teams cleared'),
          duration: Duration(milliseconds: 1000),
        ),
      );
    });
  }

  void _removePlayerFromTeam(Player player) {
    setState(() {
      for (var team in _teams) {
        team.removeWhere((p) => p.username == player.username);
      }
      _manuallyPlacedPlayers.remove(player.username);
    });
  }

  void _onDropToTeam(Player player, int teamIndex) {
    setState(() {
      // Remove from other teams if present
      for (var team in _teams) {
        team.removeWhere((p) => p.username == player.username);
      }

      // Add to new team
      if (_teams[teamIndex].length < _playersPerTeam) {
        _teams[teamIndex].add(player);
        _manuallyPlacedPlayers.add(player.username); // Track as manually placed
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_isHebrew ? 'הקבוצה מלאה' : 'Team is full')),
        );
      }
    });
  }

  void _smartBalance() {
    setState(() {
      // Pull algorithm-placed players back out so pressing again (e.g. after
      // switching balance mode) re-shuffles them. Manually placed players stay put.
      for (final team in _teams) {
        team.removeWhere((p) => !_manuallyPlacedPlayers.contains(p.username));
      }

      // Get pool of selected players NOT currently in any team
      List<Player> pool = _allPlayers.where((p) {
        bool isSelected = _selectedPlayerUsernames.contains(p.username);
        bool isInTeam = _teams.any((team) => team.any((tp) => tp.username == p.username));
        return isSelected && !isInTeam;
      }).toList();

      // Distribute using the selected mode. Default 'sum' keeps the existing behavior.
      _teams = _balanceMode == 'coverage'
          ? distributePlayersByRoleCoverage(_teams, pool, _playersPerTeam)
          : distributePlayersWithConstraints(_teams, pool, _playersPerTeam);
      // Note: players added by smart balance are NOT marked as manually placed
    });
  }

  // ... (existing code)



  double _getTeamAverage(List<Player> team) {
    if (team.isEmpty) return 0.0;
    double total = team.fold(0.0, (sum, p) => sum + computeTotalRanking(p));
    // Average score per player (divided by 6 parameters)
    // Then average of the team
    return (total / 6) / team.length;
  }
  
  double _getPlayerAverage(Player player) {
    return computeTotalRanking(player) / 6;
  }

  // Sorting state
  bool _isAscending = true;

  void _toggleSort() {
    setState(() {
      _isAscending = !_isAscending;
      _sortPlayers();
    });
  }

  void _sortPlayers() {
    _allPlayers.sort((a, b) {
      // First, sort by selection status (selected players first)
      bool aSelected = _selectedPlayerUsernames.contains(a.username);
      bool bSelected = _selectedPlayerUsernames.contains(b.username);
      
      if (aSelected != bSelected) {
        return aSelected ? -1 : 1; // Selected players come first
      }
      
      // Within same selection status, sort alphabetically (case-insensitive)
      String aName = a.username.toLowerCase();
      String bName = b.username.toLowerCase();
      return _isAscending 
          ? aName.compareTo(bName) 
          : bName.compareTo(aName);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Calculate selected count
    int selectedCount = _selectedPlayerUsernames.length;

    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Row(
        children: [
          // Left Column: Player Selection
          Expanded(
            flex: 3,
            child: Container(
              color: Colors.grey[100],
              child: Column(
                children: [
                  // Actions Header
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 8.0),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border(bottom: BorderSide(color: Colors.grey[300]!)),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // Selected Count
                            Text(
                              _isHebrew 
                                  ? 'נבחרו: $selectedCount' 
                                  : 'Selected: $selectedCount',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.green[800],
                              ),
                            ),
                            // Sort Button
                            IconButton(
                              icon: Icon(
                                _isAscending ? Icons.arrow_downward : Icons.arrow_upward,
                                color: Colors.grey[700],
                                size: 20,
                              ),
                              tooltip: _isHebrew ? 'מיון א-ת' : 'Sort A-Z',
                              onPressed: _toggleSort,
                            ),
                            // User Rankings Toggle (Doron only)
                            if (_isDoron)
                              IconButton(
                                icon: Icon(
                                  _useUserRankings ? Icons.person : Icons.group,
                                  color: _useUserRankings ? Colors.blue : Colors.grey[700],
                                  size: 20,
                                ),
                                tooltip: _useUserRankings 
                                    ? (_isHebrew ? 'הציונים שלי' : 'My Rankings')
                                    : (_isHebrew ? 'ממוצע כללי' : 'Overall Average'),
                                onPressed: () => _toggleRankingSource(!_useUserRankings),
                              ),
                          ],
                        ),
                        SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButtonWithLabel(
                              icon: Icons.refresh,
                              label: _isHebrew ? 'נקה' : 'Clear',
                              onPressed: _clearSelection,
                            ),
                            IconButtonWithLabel(
                              icon: Icons.cloud_download,
                              label: _isHebrew ? 'נרשמים' : 'Enlisted',
                              onPressed: _isLoading ? () {} : _loadEnlistedPlayers,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  // Player List
                  Expanded(
                    child: ListView.builder(
                      itemCount: _allPlayers.length,
                      itemBuilder: (context, index) {
                        final player = _allPlayers[index];
                        final isSelected = _selectedPlayerUsernames.contains(player.username);
                        final isInTeam = _teams.any((t) => t.any((p) => p.username == player.username));
                        
                        return _buildPlayerListItem(player, isSelected, isInTeam);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          
          // Right Column: Teams & Settings
          Expanded(
            flex: 7,
            child: Column(
              children: [
                // Compact Settings Bar
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  color: Colors.green[50],
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      // Teams Control
                      _buildCompactControl(
                        label: _isHebrew ? 'קבוצות' : 'Teams',
                        value: _numberOfTeams,
                        min: 2,
                        max: 6,
                        onChanged: (val) {
                          setState(() {
                            _numberOfTeams = val;
                            _initializeTeams();
                          });
                        },
                      ),
                      // Players Control
                      _buildCompactControl(
                        label: _isHebrew ? 'שחקנים' : 'Players',
                        value: _playersPerTeam,
                        min: 2,
                        max: 11,
                        onChanged: (val) {
                          setState(() {
                            _playersPerTeam = val;
                          });
                        },
                      ),
                      // Balance mode toggle: Sum (existing) vs Coverage (per-category)
                      _buildModeToggle(),
                      // Fill Button (Magic Wand - Icon Only)
                      Tooltip(
                        message: _isHebrew ? 'מלא אוטומטי' : 'Auto Fill',
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Colors.green[400]!, Colors.green[600]!],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.green.withOpacity(0.3),
                                blurRadius: 4,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: IconButton(
                            onPressed: _smartBalance,
                            icon: Icon(Icons.auto_fix_high, size: 20),
                            color: Colors.white,
                            padding: EdgeInsets.all(8),
                            constraints: BoxConstraints(minWidth: 36, minHeight: 36),
                          ),
                        ),
                      ),
                      // Clear Teams Button (Icon Only - Orange Broom)
                      Tooltip(
                        message: _isHebrew ? 'נקה (לחץ פעמיים = נקה הכל)' : 'Clear (Double tap = Clear all)',
                        child: GestureDetector(
                          onTap: _clearAutoPlayers,
                          onDoubleTap: _clearAllTeams,
                          onLongPress: _clearAllTeams,
                          child: Container(
                            padding: EdgeInsets.all(8),
                            constraints: BoxConstraints(minWidth: 36, minHeight: 36),
                            child: Icon(
                              Icons.cleaning_services, 
                              size: 20,
                              color: Colors.orange[700],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                
                // Teams Area - Responsive & Uniform Height
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Calculate max players across all teams
                      int maxPlayersInAnyTeam = 0;
                      for (var team in _teams) {
                        if (team.length > maxPlayersInAnyTeam) {
                          maxPlayersInAnyTeam = team.length;
                        }
                      }
                      int displaySize = maxPlayersInAnyTeam > 3 ? maxPlayersInAnyTeam : 3; // Minimum 3 players
                      double uniformCardHeight = 50 + (displaySize * 42) + 60; // header + (players * card) + footer
                      
                       // Calculate responsive columns (1 or 2 based on available width)
                      double availableWidth = constraints.maxWidth - 16; // minus padding
                      // Narrower cards: minimum width for ~10 character name + padding + icons
                      double minCardWidth = 140; // Reduced from 200 to fit content better
                      double maxCardWidth = 180; // Cap the maximum width
                      
                      int columns = (availableWidth / minCardWidth).floor();
                      if (columns < 1) columns = 1;
                      if (columns > 2) columns = 2; // Maximum 2 columns
                      
                      // Calculate card width, but cap it at maxCardWidth
                      double calculatedWidth = (availableWidth - (columns - 1) * 8) / columns;
                      double cardWidth = calculatedWidth > maxCardWidth ? maxCardWidth : calculatedWidth;
                      
                      return SingleChildScrollView(
                        padding: EdgeInsets.all(8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.start, // Align cards to start
                          children: List.generate(_numberOfTeams, (index) {
                            return Container(
                              width: cardWidth,
                              height: uniformCardHeight,
                              child: _buildTeamColumn(index),
                            );
                          }),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }



  // Two-state toggle for the auto-balance mode. Styled to match the green settings bar.
  Widget _buildModeToggle() {
    final bool isCoverage = _balanceMode == 'coverage';
    final String label = isCoverage
        ? (_isHebrew ? 'כוחות משלימים' : 'Coverage')
        : (_isHebrew ? 'סכום' : 'Sum');
    final String tip = isCoverage
        ? (_isHebrew
            ? 'איזון לפי כיסוי תפקידים - כל קטגוריה בנפרד'
            : 'Balance by role coverage - each category separately')
        : (_isHebrew
            ? 'איזון לפי סכום הציונים הכולל'
            : 'Balance by total score sum');
    return Tooltip(
      message: tip,
      child: GestureDetector(
        onTap: () => _setBalanceMode(isCoverage ? 'sum' : 'coverage'),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: isCoverage ? Colors.green[600] : Colors.green[50],
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.green[300]!),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isCoverage ? Icons.hub : Icons.functions,
                size: 14,
                color: isCoverage ? Colors.white : Colors.green[900],
              ),
              SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: isCoverage ? Colors.white : Colors.green[900],
                ),
              ),
              SizedBox(width: 2),
              Icon(
                Icons.swap_horiz,
                size: 13,
                color: isCoverage ? Colors.white70 : Colors.green[400],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactControl({
    required String label,
    required int value,
    required int min,
    required int max,
    required Function(int) onChanged,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.green[900])),
        SizedBox(width: 6),
        // Value display
        Container(
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.green[50],
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: Colors.green[200]!),
          ),
          child: Text('$value', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green[900], fontSize: 14)),
        ),
        SizedBox(width: 2),
        // Vertical arrows - minimal design
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: value < max ? () => onChanged(value + 1) : null,
              child: Icon(
                Icons.keyboard_arrow_up,
                size: 16,
                color: value < max ? Colors.green[700] : Colors.grey[400],
              ),
            ),
            GestureDetector(
              onTap: value > min ? () => onChanged(value - 1) : null,
              child: Icon(
                Icons.keyboard_arrow_down,
                size: 16,
                color: value > min ? Colors.green[700] : Colors.grey[400],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPlayerListItem(Player player, bool isSelected, bool isInTeam) {
    Widget content = Container(
      margin: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: isSelected ? Colors.green[50] : Colors.white,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isSelected ? Colors.green[200]! : Colors.grey[200]!,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            isSelected ? Icons.check_circle : Icons.circle_outlined,
            color: isSelected ? Colors.green : Colors.grey[400],
            size: 16,
          ),
          SizedBox(width: 4),
          Expanded(
            child: Text(
              player.username,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isInTeam ? Colors.grey : Colors.black,
                decoration: isInTeam ? TextDecoration.lineThrough : null,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (isSelected)
            Text(
              _getPlayerAverage(player).toStringAsFixed(1),
              style: TextStyle(fontSize: 10, color: Colors.green[800], fontWeight: FontWeight.bold),
            ),
          if (LocalGuests.isGuest(player.username))
            InkWell(
              onTap: () => _renameGuest(player),
              child: Padding(
                padding: EdgeInsets.only(left: 6),
                child: Icon(Icons.edit, size: 16, color: Colors.grey[600]),
              ),
            ),
        ],
      ),
    );

    // Only selected players can be dragged
    if (isSelected && !isInTeam) {
      return Draggable<Player>(
        data: player,
        feedback: Material(
          color: Colors.transparent,
          child: Container(
            width: 150,
            padding: EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              boxShadow: [BoxShadow(blurRadius: 4, color: Colors.black26)],
            ),
            child: Row(
              children: [
                Icon(Icons.person, color: Colors.green),
                SizedBox(width: 8),
                Text(player.username, style: TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ),
        child: InkWell(
          onTap: () => _toggleSelection(player),
          child: content,
        ),
      );
    } else {
      return InkWell(
        onTap: () => _toggleSelection(player),
        child: content,
      );
    }
  }

  Widget _buildTeamColumn(int index) {
    List<Player> team = _teams[index];
    double avg = _getTeamAverage(team);
    
    return DragTarget<Player>(
      onWillAccept: (data) => team.length < _playersPerTeam,
      onAccept: (player) => _onDropToTeam(player, index),
      builder: (context, candidateData, rejectedData) {
        return Container(
          margin: EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(
              color: candidateData.isNotEmpty ? Colors.green : Colors.grey[300]!,
              width: candidateData.isNotEmpty ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: Colors.black12,
                blurRadius: 2,
                offset: Offset(0, 1),
              ),
            ],
          ),
          child: Column(
            children: [
              // Team Header
              Container(
                padding: EdgeInsets.symmetric(vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.green[100],
                  borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
                ),
                child: Center(
                  child: Text(
                    '${index + 1}',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.green[900]),
                  ),
                ),
              ),
              // Team Players
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.all(4),
                  itemCount: team.length,
                  itemBuilder: (context, playerIndex) {
                    return _buildTeamPlayerCard(team[playerIndex]);
                  },
                ),
              ),
              // Team Footer (Average)
              Container(
                padding: EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.grey[50],
                  border: Border(top: BorderSide(color: Colors.grey[200]!)),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(8)),
                ),
                child: Column(
                  children: [
                    Text(
                      'Avg: ${avg.toStringAsFixed(2)}',
                      style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green[800], fontSize: 12),
                    ),
                    Text(
                      '${team.length}/$_playersPerTeam',
                      style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTeamPlayerCard(Player player) {
    return Draggable<Player>(
      data: player,
      feedback: Material(
        color: Colors.transparent,
        child: Opacity(
          opacity: 0.7,
          child: Container(
            width: 100,
            padding: EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              boxShadow: [BoxShadow(blurRadius: 4, color: Colors.black26)],
            ),
            child: Text(player.username),
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: _teamPlayerContent(player)),
      child: InkWell(
        onTap: () => _removePlayerFromTeam(player),
        child: _teamPlayerContent(player),
      ),
    );
  }
  
  Widget _teamPlayerContent(Player player) {
    return Container(
      margin: EdgeInsets.symmetric(vertical: 2),
      padding: EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.green[100]!),
        boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 1)],
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: Colors.green[200],
            child: Text(player.username[0].toUpperCase(), style: TextStyle(fontSize: 10, color: Colors.white)),
          ),
          SizedBox(width: 4),
          Expanded(
            child: Text(
              player.username,
              style: TextStyle(fontSize: 11),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
