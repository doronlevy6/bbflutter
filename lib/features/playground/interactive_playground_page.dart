import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import '../../models/player.dart';
import '../../services/local_guests.dart';
import '../../utils/calc.dart';
import '../../config/theme.dart';

class InteractivePlaygroundPage extends StatefulWidget {
  const InteractivePlaygroundPage({Key? key}) : super(key: key);

  @override
  _InteractivePlaygroundPageState createState() =>
      _InteractivePlaygroundPageState();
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
  // Admin can hide every team's average (kept on this device).
  bool _isAdmin = false;
  bool _hideTeamAverages = false;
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

  // UI only: page scroll + auto-scroll while a player chip is being dragged.
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _scrollAreaKey = GlobalKey();
  Timer? _autoScrollTimer;
  bool _settingsExpanded = false; // UI only
  double? _dragDy;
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
      _isAdmin = prefs.getBool('is_admin') ?? false;
      _hideTeamAverages =
          _isAdmin && (prefs.getBool('hide_team_averages') ?? false);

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
      _isHebrew = prefs.getBool('isHebrew') ?? false;
      _numberOfTeams = prefs.getInt('numberOfTeams') ?? 3;
      _playersPerTeam = prefs.getInt('playersPerTeam') ?? 5;
      _balanceMode = prefs.getString('balanceMode') ?? 'sum';
    });
  }

  void _setBalanceMode(String mode) {
    setState(() => _balanceMode = mode);
    SharedPreferences.getInstance()
        .then((p) => p.setString('balanceMode', mode));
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
        var match = _allPlayers.firstWhere((ap) => ap.username == p.username,
            orElse: () => p);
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
      for (final list in [
        _overallPlayers,
        _userPlayers,
        _allPlayers,
        ..._teams
      ]) {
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

  void _toggleHideTeamAverages() {
    setState(() => _hideTeamAverages = !_hideTeamAverages);
    SharedPreferences.getInstance().then(
        (p) => p.setBool('hide_team_averages', _hideTeamAverages));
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
      final teamScoped = prefs.getStringList('${_kEnlistedPlayersKey}_$teamId');
      if (teamScoped != null && teamScoped.isNotEmpty) {
        return List<String>.from(teamScoped);
      }
    }
    return List<String>.from(
        prefs.getStringList(_kEnlistedPlayersKey) ?? <String>[]);
  }

  Future<void> _saveSelection() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    prefs.setStringList(
        'interactive_selection', _selectedPlayerUsernames.toList());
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
        SnackBar(
            content: Text(
                _isHebrew ? 'נרשמים נטענו בהצלחה' : 'Enlisted players loaded')),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(_isHebrew
                ? 'שגיאה בטעינת הנרשמים: $e'
                : 'Error loading enlisted: $e')),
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
        _teams[i]
            .removeWhere((p) => !_manuallyPlacedPlayers.contains(p.username));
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
          content: Text(_isHebrew ? 'כל הקבוצות נוקו' : 'All teams cleared'),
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
        bool isInTeam =
            _teams.any((team) => team.any((tp) => tp.username == p.username));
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
      return _isAscending ? aName.compareTo(bName) : bName.compareTo(aName);
    });
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  // ---- Drag auto-scroll (UI only) ----
  // The page is one scrolling list, so while a chip is dragged near the top or
  // bottom edge we scroll it, letting the player reach a team that is off-screen.
  void _onDragStarted() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _autoScrollTick(),
    );
  }

  void _onDragUpdate(DragUpdateDetails details) {
    _dragDy = details.globalPosition.dy;
  }

  void _onDragEnd(DraggableDetails details) {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _dragDy = null;
  }

  void _autoScrollTick() {
    final double? dy = _dragDy;
    if (dy == null || !_scrollController.hasClients) return;
    final RenderObject? ro = _scrollAreaKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached) return;
    final double top = ro.localToGlobal(Offset.zero).dy;
    final double bottom = top + ro.size.height;
    const double topZone = 90;
    const double bottomZone = 130; // includes the bottom navigation bar overlap
    double delta = 0;
    if (dy < top + topZone) {
      delta = -(((top + topZone) - dy) / topZone).clamp(0.0, 1.5) * 14;
    } else if (dy > bottom - bottomZone) {
      delta = ((dy - (bottom - bottomZone)) / bottomZone).clamp(0.0, 1.5) * 14;
    }
    if (delta == 0) return;
    final ScrollPosition pos = _scrollController.position;
    final double target =
        (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (target != pos.pixels) _scrollController.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final TextDirection dir = _isHebrew ? TextDirection.rtl : TextDirection.ltr;
    return Material(
      color: Colors.transparent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AppTheme.background(),
          // Players always sit in a narrow column on the LEFT, teams on the
          // right, so a player is dragged sideways into a team (as before).
          Row(
            textDirection: TextDirection.ltr,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 140,
                child: Directionality(
                  textDirection: dir,
                  child: _buildPlayersColumn(),
                ),
              ),
              Expanded(
                child: Directionality(
                  textDirection: dir,
                  child: Container(
                    key: _scrollAreaKey,
                    child: ListView(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(8, 10, 10, 100),
                      children: [
                        _buildControlsCard(),
                        const SizedBox(height: 10),
                        _buildTeamsSection(),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_isAdmin)
            Positioned(
              left: 148,
              right: 12,
              bottom: 14,
              child: Directionality(
                textDirection: dir,
                child: Center(child: _buildHideAveragesButton()),
              ),
            ),
        ],
      ),
    );
  }

  // Admin only: hides or shows the average of every team.
  Widget _buildHideAveragesButton() {
    final hidden = _hideTeamAverages;
    return Material(
      color: hidden ? AppTheme.primaryGreen : Colors.white,
      elevation: 4,
      shadowColor: Colors.black38,
      shape: StadiumBorder(
        side: hidden
            ? BorderSide.none
            : const BorderSide(color: AppTheme.outlineSoft),
      ),
      child: InkWell(
        onTap: _toggleHideTeamAverages,
        customBorder: const StadiumBorder(),
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                size: 26,
                color: hidden ? Colors.white : AppTheme.primaryGreen,
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  hidden
                      ? (_isHebrew ? 'הצג ממוצעים' : 'Show averages')
                      : (_isHebrew ? 'הסתר ממוצעים' : 'Hide averages'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: hidden ? Colors.white : AppTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Controls card: selection summary, team settings, balance mode, actions
  // ---------------------------------------------------------------------------

  Widget _buildControlsCard() {
    final String summary = _isHebrew
        ? '$_numberOfTeams קבוצות · $_playersPerTeam שחקנים · ${_balanceMode == 'coverage' ? 'כוחות משלימים' : 'סכום'}'
        : '$_numberOfTeams teams · $_playersPerTeam players · ${_balanceMode == 'coverage' ? 'Coverage' : 'Sum'}';

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isLoading)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(
                  minHeight: 4,
                  color: AppTheme.primaryGreen,
                  backgroundColor: AppTheme.mintTint,
                ),
              ),
            ),
          Row(
            children: [
              Expanded(child: _buildAutoFillButton()),
              const SizedBox(width: 8),
              Expanded(child: _buildClearTeamsButton()),
            ],
          ),
          const SizedBox(height: 6),
          // Settings: collapsed to one summary line, tap to open.
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _settingsExpanded = !_settingsExpanded),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  const Icon(Icons.tune,
                      size: 20, color: AppTheme.primaryGreen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summary,
                      maxLines: 2,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                  Icon(
                    _settingsExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: AppTheme.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (_settingsExpanded) ...[
            const Divider(height: 12, color: AppTheme.outlineSoft),
            _buildInlineStepper(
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
            const SizedBox(height: 6),
            _buildInlineStepper(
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
            const SizedBox(height: 10),
            _buildModeToggle(),
            const SizedBox(height: 8),
            Text(
              _isHebrew
                  ? 'נקה קבוצות: לחיצה מוחקת רק שחקנים אוטומטיים, לחיצה כפולה או ארוכה מוחקת הכל'
                  : 'Clear teams: tap removes auto-placed players only; double tap or long press clears all',
              style: const TextStyle(
                fontSize: 13,
                color: AppTheme.textSecondary,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // One-line stepper: label, then [-] value [+] (44px buttons).
  Widget _buildInlineStepper({
    required String label,
    required int value,
    required int min,
    required int max,
    required Function(int) onChanged,
  }) {
    final bool canInc = value < max;
    final bool canDec = value > min;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: AppTheme.mintTint,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          _buildStepButton(
            icon: Icons.remove,
            onTap: canDec ? () => onChanged(value - 1) : null,
          ),
          SizedBox(
            width: 30,
            child: Text(
              '$value',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: AppTheme.primaryDark,
              ),
            ),
          ),
          _buildStepButton(
            icon: Icons.add,
            onTap: canInc ? () => onChanged(value + 1) : null,
          ),
        ],
      ),
    );
  }

  // Primary action: distributes the selected players (same handler as before).
  Widget _buildAutoFillButton() {
    return Material(
      color: AppTheme.primaryGreen,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: _smartBalance,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.auto_fix_high, size: 22, color: Colors.white),
                const SizedBox(width: 8),
                Text(
                  _isHebrew ? 'מלא אוטומטי' : 'Auto Fill',
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Tap = clear auto-placed, double tap / long press = clear all (unchanged).
  Widget _buildClearTeamsButton() {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.warning, width: 1.5),
      ),
      child: InkWell(
        onTap: _clearAutoPlayers,
        onDoubleTap: _clearAllTeams,
        onLongPress: _clearAllTeams,
        customBorder: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        child: Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cleaning_services,
                    size: 20, color: Color(0xFFC26A00)),
                const SizedBox(width: 8),
                Text(
                  _isHebrew ? 'נקה קבוצות' : 'Clear teams',
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF7A4300),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Balance mode: Sum (existing) vs Coverage (per-category), as two pill chips.
  Widget _buildModeToggle() {
    final bool isCoverage = _balanceMode == 'coverage';
    final String tip = isCoverage
        ? (_isHebrew
            ? 'איזון לפי כיסוי תפקידים - כל קטגוריה בנפרד'
            : 'Balance by role coverage - each category separately')
        : (_isHebrew
            ? 'איזון לפי סכום הציונים הכולל'
            : 'Balance by total score sum');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _isHebrew ? 'שיטת איזון' : 'Balance mode',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: AppTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildModeChip(
              icon: Icons.functions,
              label: _isHebrew ? 'סכום' : 'Sum',
              selected: !isCoverage,
              onPressed: () => _setBalanceMode('sum'),
            ),
            _buildModeChip(
              icon: Icons.hub,
              label: _isHebrew ? 'כוחות משלימים' : 'Coverage',
              selected: isCoverage,
              onPressed: () => _setBalanceMode('coverage'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          tip,
          style: const TextStyle(
            fontSize: 13,
            color: AppTheme.textSecondary,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  Widget _buildModeChip({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onPressed,
  }) {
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
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 18,
                color: selected ? Colors.white : AppTheme.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? Colors.white : AppTheme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepButton({required IconData icon, VoidCallback? onTap}) {
    final bool enabled = onTap != null;
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 52,
          height: 52,
          child: Icon(
            icon,
            size: 26,
            color: enabled ? AppTheme.primaryGreen : AppTheme.outlineSoft,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Teams (drop targets)
  // ---------------------------------------------------------------------------

  Widget _buildTeamsSection() {
    final int teamCount =
        _numberOfTeams < _teams.length ? _numberOfTeams : _teams.length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final int columns = constraints.maxWidth >= 330 ? 2 : 1;
        final List<Widget> rows = [];
        for (int i = 0; i < teamCount; i += columns) {
          rows.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (int j = 0; j < columns; j++) ...[
                      if (j > 0) const SizedBox(width: 12),
                      Expanded(
                        child: i + j < teamCount
                            ? _buildTeamColumn(i + j)
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: AppTheme.mintTint,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  const Icon(Icons.touch_app,
                      size: 22, color: AppTheme.primaryGreen),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _isHebrew
                          ? 'גרור שחקן נבחר מהרשימה משמאל לקבוצה. לחיצה על שחקן בקבוצה מסירה אותו.'
                          : 'Drag a selected player from the list on the left into a team. Tap a player in a team to remove.',
                      style: const TextStyle(
                        fontSize: 14,
                        color: AppTheme.primaryDark,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ...rows,
          ],
        );
      },
    );
  }

  Widget _buildTeamColumn(int index) {
    List<Player> team = _teams[index];
    double avg = _getTeamAverage(team);
    final _InteractiveTeamPalette palette =
        _kInteractiveTeamPalettes[index % _kInteractiveTeamPalettes.length];
    final String teamName =
        _isHebrew ? 'קבוצה ${index + 1}' : 'Team ${index + 1}';
    final String avgLabel = _isHebrew ? 'ממוצע' : 'Avg';

    return DragTarget<Player>(
      onWillAccept: (data) => team.length < _playersPerTeam,
      onAccept: (player) => _onDropToTeam(player, index),
      builder: (context, candidateData, rejectedData) {
        final bool hovering = candidateData.isNotEmpty;
        final bool rejected = rejectedData.isNotEmpty;
        final Color borderColor = rejected
            ? AppTheme.danger
            : hovering
                ? palette.color
                : palette.color.withOpacity(0.35);

        return Container(
          decoration: BoxDecoration(
            color: hovering ? palette.tint : Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: borderColor, width: 2),
            boxShadow: AppTheme.softShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Colored header strip: name + fill count
              Container(
                color: palette.tint,
                constraints: const BoxConstraints(minHeight: 52),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        teamName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '${team.length}/$_playersPerTeam',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: palette.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Team players
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(minHeight: 150),
                  padding: const EdgeInsets.all(8),
                  child: team.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add_circle_outline,
                                  size: 28,
                                  color: palette.color.withOpacity(0.6)),
                              const SizedBox(height: 6),
                              Text(
                                _isHebrew
                                    ? 'גרור שחקנים לכאן'
                                    : 'Drag players here',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 15,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final p in team)
                              _buildTeamPlayerCard(p, palette),
                          ],
                        ),
                ),
              ),
              // Footer: team average
              Container(
                color: palette.tint,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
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
                      _hideTeamAverages ? '•••' : avg.toStringAsFixed(2),
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: palette.ink,
                      ),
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

  Widget _buildTeamPlayerCard(Player player, _InteractiveTeamPalette palette) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: LongPressDraggable<Player>(
        data: player,
        delay: const Duration(milliseconds: 150),
        onDragStarted: _onDragStarted,
        onDragUpdate: _onDragUpdate,
        onDragEnd: _onDragEnd,
        feedback: Directionality(
          textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
          child: Material(
            color: Colors.transparent,
            child: Opacity(
              opacity: 0.9,
              child: SizedBox(
                width: 160,
                child: _teamPlayerContent(player, palette, elevated: true),
              ),
            ),
          ),
        ),
        childWhenDragging:
            Opacity(opacity: 0.3, child: _teamPlayerContent(player, palette)),
        child: _teamPlayerContent(
          player,
          palette,
          onTap: () => _removePlayerFromTeam(player),
        ),
      ),
    );
  }

  Widget _teamPlayerContent(
    Player player,
    _InteractiveTeamPalette palette, {
    VoidCallback? onTap,
    bool elevated = false,
  }) {
    final String initial =
        player.username.isNotEmpty ? player.username[0].toUpperCase() : '?';
    return Material(
      color: Colors.white,
      elevation: elevated ? 6 : 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.color.withOpacity(0.35)),
      ),
      child: InkWell(
        onTap: onTap,
        customBorder: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: palette.color,
                child: Text(
                  initial,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  player.username,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (onTap != null)
                const Icon(Icons.close,
                    size: 18, color: AppTheme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Player pool
  // ---------------------------------------------------------------------------

  Widget _buildPlayersHeader() {
    final int selectedCount = _selectedPlayerUsernames.length;
    return Container(
      color: AppTheme.mintTint,
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _isHebrew ? 'נבחרו: $selectedCount' : 'Selected: $selectedCount',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppTheme.primaryDark,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: [
              _buildSquareIconButton(
                icon: _isAscending ? Icons.arrow_downward : Icons.arrow_upward,
                label: _isHebrew ? 'מיון א-ת' : 'Sort A-Z',
                onTap: _toggleSort,
              ),
              _buildSquareIconButton(
                icon: Icons.refresh,
                label: _isHebrew ? 'נקה בחירה' : 'Clear',
                onTap: _clearSelection,
              ),
              _buildSquareIconButton(
                icon: Icons.cloud_download,
                label: _isHebrew ? 'נרשמים' : 'Enlisted',
                filled: true,
                onTap: _isLoading ? () {} : _loadEnlistedPlayers,
              ),
              if (_isDoron)
                _buildSquareIconButton(
                  icon: _useUserRankings ? Icons.person : Icons.group,
                  label: _useUserRankings
                      ? (_isHebrew ? 'הציונים שלי' : 'My Rankings')
                      : (_isHebrew ? 'ממוצע כללי' : 'Overall Average'),
                  filled: _useUserRankings,
                  onTap: () => _toggleRankingSource(!_useUserRankings),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPlayersColumn() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 10, 0, 0),
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _allPlayers.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      _isHebrew
                          ? 'אין שחקנים זמינים.'
                          : 'No players available.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(6, 6, 6, 100),
                    itemCount: _allPlayers.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: _buildPlayersHeader(),
                          ),
                        );
                      }
                      final index = i - 1;
                      final player = _allPlayers[index];
                      return _buildPlayerListItem(
                        player,
                        _selectedPlayerUsernames.contains(player.username),
                        _teams.any(
                            (t) => t.any((p) => p.username == player.username)),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // 56x56 icon button, big enough for a thumb (no tooltip: the label is read by screen readers).
  Widget _buildSquareIconButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool filled = false,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: filled ? AppTheme.primaryGreen : Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: 56,
            height: 56,
            child: Icon(
              icon,
              size: 30,
              color: filled ? Colors.white : AppTheme.primaryGreen,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlayerListItem(Player player, bool isSelected, bool isInTeam) {
    final int teamIdx = isInTeam
        ? _teams.indexWhere((t) => t.any((p) => p.username == player.username))
        : -1;
    final bool isGuest = LocalGuests.isGuest(player.username);

    Widget content = Material(
      color: isSelected ? AppTheme.mintTint : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected ? AppTheme.primaryGreen : AppTheme.outlineSoft,
          width: isSelected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        onTap: () => _toggleSelection(player),
        onLongPress: isGuest ? () => _renameGuest(player) : null,
        customBorder: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsetsDirectional.only(start: 6, end: 6),
          child: Row(
            children: [
              if (isInTeam && teamIdx >= 0)
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: _kInteractiveTeamPalettes[
                            teamIdx % _kInteractiveTeamPalettes.length]
                        .color,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${teamIdx + 1}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                )
              else
                Icon(
                  isSelected ? Icons.check_circle : Icons.circle_outlined,
                  color: isSelected
                      ? AppTheme.primaryGreen
                      : AppTheme.textSecondary,
                  size: 18,
                ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  player.username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isInTeam
                        ? AppTheme.textSecondary
                        : AppTheme.textPrimary,
                    decoration: isInTeam ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
              if (isGuest)
                InkWell(
                  onTap: () => _renameGuest(player),
                  borderRadius: BorderRadius.circular(10),
                  child: Semantics(
                    button: true,
                    label: _isHebrew ? 'שנה שם' : 'Rename',
                    child: const SizedBox(
                      width: 30,
                      height: 40,
                      child: Icon(Icons.edit,
                          size: 18, color: AppTheme.textSecondary),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    // Only selected players can be dragged. A sideways drag starts it at
    // once; an up/down swipe still scrolls the list.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: (isSelected && !isInTeam)
          ? Draggable<Player>(
              data: player,
              affinity: Axis.horizontal,
              onDragStarted: _onDragStarted,
              onDragUpdate: _onDragUpdate,
              onDragEnd: _onDragEnd,
              feedback: Directionality(
                textDirection:
                    _isHebrew ? TextDirection.rtl : TextDirection.ltr,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    width: 170,
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppTheme.primaryGreen),
                      boxShadow: AppTheme.softShadow,
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.person,
                            size: 22, color: AppTheme.primaryGreen),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            player.username,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(opacity: 0.35, child: content),
              child: content,
            )
          : content,
    );
  }
}

class _InteractiveTeamPalette {
  final Color color;
  final Color tint;
  final Color ink;
  const _InteractiveTeamPalette(this.color, this.tint, this.ink);
}

const List<_InteractiveTeamPalette> _kInteractiveTeamPalettes = [
  _InteractiveTeamPalette(
      Color(0xFF2E7D32), Color(0xFFE8F5E9), Color(0xFF1B5E20)),
  _InteractiveTeamPalette(
      Color(0xFFC26A00), Color(0xFFFFF3E0), Color(0xFF7A4300)),
  _InteractiveTeamPalette(
      Color(0xFF2B5C9E), Color(0xFFE6EEF8), Color(0xFF1E4272)),
];
