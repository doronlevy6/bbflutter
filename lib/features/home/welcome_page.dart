import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../managers/asset_manager.dart';
import '../../models/player.dart'; // Adjust the path accordingly
import '../../services/api_service.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import '../../config/theme.dart';

const String kUserKey = 'user';
const String kEnlistedPlayersKey = 'enlistedPlayers';
const String kOverallPlayersRankingsKey = 'overallPlayersRankings';
const String kPlayersRankingsKey = 'playersRankings';

class WelcomePage extends StatefulWidget {
  final bool showOnlyTeams;
  WelcomePage({this.showOnlyTeams = false});

  @override
  _WelcomePageState createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  final ApiService _apiService = ApiService();
  List<List<Player>> teams = [];
  List<String> enlistedPlayers = [];
  String user = '';
  List<Map<String, dynamic>> overallPlayersRankings = [];
  List<Map<String, dynamic>> playersRankings = [];

  bool _isHebrew = false;
  late IO.Socket socket;

  String _teamImagePath = 'assets/images/basketball.png';

  // Balance state
  Map<String, dynamic>? _balanceData;
  bool _loadingBalance = true;
  bool _balanceCached = false;

  @override
  void initState() {
    super.initState();
    _initializeUser();
    _loadLanguage();
    _setupSocketListener();
    _loadRankingsData();
    _loadTeamImage();
    _fetchPlayerBalance();

  }

  @override
  void dispose() {
    socket.dispose();
    super.dispose();
  }

  // Server answers and socket events can arrive after the user left this page.
  @override
  void setState(VoidCallback fn) {
    if (mounted) super.setState(fn);
  }

  Future<void> _loadTeamImage() async {
    String imagePath = await AssetManager.getTeamImageFromCache();
    setState(() {
      _teamImagePath = imagePath;
    });
  }
  // Load the language setting from SharedPreferences using key 'isHebrew'
  Future<void> _loadLanguage() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    bool isHebrew = prefs.getBool('isHebrew') ?? false;
    setState(() {
      _isHebrew = isHebrew;
    });
  }

  // Load ranking data from SharedPreferences
  Future<void> _loadRankingsData() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    setState(() {
      String? overallPlayersRankingsString = prefs.getString(kOverallPlayersRankingsKey);
      if (overallPlayersRankingsString != null && overallPlayersRankingsString.isNotEmpty) {
        overallPlayersRankings = List<Map<String, dynamic>>.from(jsonDecode(overallPlayersRankingsString));
      } else {
        overallPlayersRankings = [];
      }
      String userPlayersRankingsKey = 'playersRankings_$user';
      String? playersRankingsString = prefs.getString(userPlayersRankingsKey);
      if (playersRankingsString != null && playersRankingsString.isNotEmpty) {
        playersRankings = List<Map<String, dynamic>>.from(jsonDecode(playersRankingsString));
      } else {
        playersRankings = [];
      }
    });
  }

  Future<void> _initializeUser() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    setState(() {
      user = prefs.getString(kUserKey) ?? '';
      enlistedPlayers = prefs.getStringList(kEnlistedPlayersKey) ?? [];
    });
    if (user.isNotEmpty) {
      _fetchPlayerBalance();
    }
  }

  Future<void> _fetchPlayerBalance() async {
    if (user.isEmpty) return;
    
    try {
      final response = await _apiService.getWithCache('finance/player-balance/$user', cacheKey: 'cache_player_balance_$user');
      if (response['success'] == true) {
        setState(() {
          _balanceData = response;
          _loadingBalance = false;
          _balanceCached = response['_cached'] == true;
        });
      }
    } catch (error) {
      print('Error fetching balance: $error');
      setState(() {
        _loadingBalance = false;
      });
    }
  }

  Future<void> _saveEnlistedPlayers(List<String> players) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(kEnlistedPlayersKey, players);
  }

  Future<void> _fetchData() async {
    try {
      final enlistResponse = await _apiService.get('enlist');
      if (enlistResponse['success']) {
        List<String> fetchedPlayers = List<String>.from(enlistResponse['usernames']);
        setState(() {
          enlistedPlayers = fetchedPlayers;
        });
        await _saveEnlistedPlayers(fetchedPlayers);
      }
      // Uncomment and adjust if teams data is needed:
      // final teamsResponse = await _apiService.get('get-teams');
      // if (teamsResponse['success']) {
      //   setState(() {
      //     teams = (teamsResponse['teams'] as List)
      //         .map<List<Player>>((team) => (team as List)
      //         .map<Player>((playerData) => Player.fromJson(playerData))
      //         .toList())
      //         .toList();
      //   });
      // }
    } catch (error) {
      print('Error fetching data: $error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isHebrew ? 'שגיאה בטעינת הנתונים. אנא נסה שוב מאוחר יותר.' : 'Error fetching data. Please try again later.')),
      );
    }
  }

  Future<void> _enlistForGame() async {
    try {
      final response = await _apiService.post('enlist-users', {
        'usernames': [user],
      });
      if (response['success']) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_isHebrew ? 'נרשמת למשחק הבא!' : 'You have been enlisted for the next game!')),
        );
        await _fetchData();
      } else {
        throw Exception('Failed to enlist');
      }
    } catch (error) {
      print('Error enlisting: $error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isHebrew ? 'נכשלת ברישום למשחק הבא.' : 'Failed to enlist for the next game.')),
      );
    }
  }

  void _setupSocketListener() {
    socket = IO.io(_apiService.apiUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
    });
    socket.connect();
    socket.on('connect', (_) {
      print('Connected to socket.io server');
    });
    socket.on('teamsUpdated', (_) {
      _fetchData();
    });
    socket.on('enlistedPlayersUpdated', (data) {
      if (data['success']) {
        List<String> updatedPlayers = List<String>.from(data['usernames']);
        setState(() {
          enlistedPlayers = updatedPlayers;
        });
        _saveEnlistedPlayers(updatedPlayers);
      }
    });
    socket.on('disconnect', (_) {
      print('Disconnected from socket.io server');
    });
  }

  static const int _kMaxPlayers = 12;

  @override
  Widget build(BuildContext context) {
    final bool isEnlisted = enlistedPlayers.contains(user);
    final int myIndex = enlistedPlayers.indexOf(user);
    final bool playing = isEnlisted && myIndex < _kMaxPlayers;
    final bool standby = isEnlisted && myIndex >= _kMaxPlayers;
    final bool listFull = enlistedPlayers.length >= _kMaxPlayers;

    final String statusText = playing
        ? (_isHebrew ? 'אתה משחק במשחק הבא!' : "You're playing in the next game!")
        : standby
            ? (_isHebrew ? 'אתה ברשימת ההמתנה. הישאר זמין לעדכונים.' : 'You are on standby. Stay available for updates.')
            : listFull
                ? (_isHebrew ? 'הרשימה מלאה. אפשר להצטרף להמתנה.' : 'The list is full. You can join the standby list.')
                : (_isHebrew ? 'עדיין לא נרשמת למשחק הבא.' : "You haven't signed up for the next game yet.");
    final IconData statusIcon = playing
        ? Icons.check_circle_rounded
        : standby
            ? Icons.hourglass_top_rounded
            : Icons.sports_basketball_rounded;

    final int totalPlayers = overallPlayersRankings.length;
    final int ratedPlayers = playersRankings.length;
    final int remaining = (totalPlayers - ratedPlayers).clamp(0, 9999);

    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Stack(
        children: [
          Positioned.fill(
            child: Opacity(
              opacity: 0.10,
              child: Image.asset('assets/images/reka.webp', fit: BoxFit.cover),
            ),
          ),
          Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              top: false,
              child: RefreshIndicator(
                color: AppTheme.primaryGreen,
                onRefresh: () async {
                  await _fetchData();
                  await _fetchPlayerBalance();
                },
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                  children: [
                    _buildHeroCard(statusText, statusIcon),
                    if (!_loadingBalance && _balanceData != null) ...[
                      const SizedBox(height: 14),
                      _buildBalanceCard(),
                    ],
                    if (!widget.showOnlyTeams) ...[
                      const SizedBox(height: 14),
                      EnlistButton(
                        onPressed: _enlistForGame,
                        buttonText: isEnlisted
                            ? (_isHebrew ? 'רשום למשחק הבא' : 'Signed up for the next game')
                            : (listFull
                                ? (_isHebrew ? 'הצטרף לרשימת ההמתנה' : 'Join the standby list')
                                : (_isHebrew ? 'שחק במשחק הבא' : 'Play Next Game')),
                        imagePath: _teamImagePath,
                        done: isEnlisted,
                      ),
                    ],
                    if (totalPlayers > 0) ...[
                      const SizedBox(height: 14),
                      _buildRatingCard(ratedPlayers, totalPlayers, remaining),
                    ],
                    if (!widget.showOnlyTeams) ...[
                      const SizedBox(height: 22),
                      _buildEnlistedHeader(),
                      const SizedBox(height: 10),
                      _buildEnlistedList(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroCard(String statusText, IconData statusIcon) {
    final name = user.isEmpty ? (_isHebrew ? 'אורח' : 'Guest') : user;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      decoration: BoxDecoration(
        color: AppTheme.primaryGreen,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg + 4),
        boxShadow: AppTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (_isHebrew ? 'שלום,' : 'Hello,'),
            style: TextStyle(
              color: Colors.white.withOpacity(0.85),
              fontSize: 18,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.16),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            ),
            child: Row(
              children: [
                Icon(statusIcon, color: AppTheme.accentGreen, size: 26),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    statusText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRatingCard(int rated, int total, int remaining) {
    final double progress = total == 0 ? 0 : (rated / total).clamp(0.0, 1.0);
    final bool done = remaining == 0;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                done ? Icons.verified_rounded : Icons.star_rounded,
                color: done ? AppTheme.primaryGreen : AppTheme.warning,
                size: 26,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  done ? (_isHebrew ? 'דירגת את כל השחקנים' : 'You rated all players') : (_isHebrew ? 'הדירוגים שלך' : 'Your ratings'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              Text(
                '$rated/$total',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.primaryGreen,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 10,
              backgroundColor: AppTheme.surfaceMuted,
              color: AppTheme.primaryGreen,
            ),
          ),
          if (!done) ...[
            const SizedBox(height: 10),
            Text(
              (_isHebrew ? 'נשארו עוד $remaining שחקנים לדירוג' : '$remaining more players to rate'),
              style: const TextStyle(
                fontSize: 15,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEnlistedHeader() {
    return Row(
      children: [
        Text(
          (_isHebrew ? 'רשימת נרשמים' : 'Enlisted players'),
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: AppTheme.textPrimary,
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: AppTheme.mintTint,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            '${enlistedPlayers.length}',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppTheme.primaryGreen,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEnlistedList() {
    if (enlistedPlayers.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        decoration: AppTheme.cardDecoration(),
        child: Center(
          child: Text(
            (_isHebrew ? 'אין עדיין שחקנים רשומים' : 'No players enlisted yet'),
            style: TextStyle(fontSize: 17, color: AppTheme.textSecondary),
          ),
        ),
      );
    }
    return Container(
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < enlistedPlayers.length; i++) ...[
            if (i == _kMaxPlayers)
              Container(
                width: double.infinity,
                color: AppTheme.surfaceMuted,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  (_isHebrew ? 'רשימת המתנה' : 'Standby'),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
            _buildEnlistedRow(i),
            if (i != enlistedPlayers.length - 1 && i != _kMaxPlayers - 1)
              const Divider(height: 1, indent: 16, endIndent: 16),
          ],
        ],
      ),
    );
  }

  Widget _buildEnlistedRow(int i) {
    final name = enlistedPlayers[i];
    final bool me = name == user;
    final bool waiting = i >= _kMaxPlayers;
    return Container(
      color: me ? AppTheme.mintTint : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: waiting ? AppTheme.surfaceMuted : AppTheme.primaryGreen,
              shape: BoxShape.circle,
            ),
            child: Text(
              '${i + 1}',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: waiting ? AppTheme.textSecondary : Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 18,
                fontWeight: me ? FontWeight.w800 : FontWeight.w500,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          if (me)
            const Icon(Icons.person_rounded,
                color: AppTheme.primaryGreen, size: 22),
        ],
      ),
    );
  }

  Widget _buildBalanceCard() {
    final balance = _balanceData!['balance'] ?? 0;
    final gamesCredit = _balanceData!['gamesCredit'] ?? 0;

    final bool isCredit = balance > 0;
    final bool isDebt = balance < 0;

    final Color tint = isCredit
        ? AppTheme.mintTint
        : (isDebt ? const Color(0xFFFDE8E8) : AppTheme.surfaceMuted);
    final Color textColor = isCredit
        ? AppTheme.primaryGreen
        : (isDebt ? AppTheme.danger : AppTheme.textSecondary);
    final IconData icon = isCredit
        ? Icons.account_balance_wallet_rounded
        : (isDebt ? Icons.warning_amber_rounded : Icons.balance_rounded);
    final String balanceText =
        isCredit ? (_isHebrew ? 'זכות' : 'Credit') : (isDebt ? (_isHebrew ? 'חוב' : 'Debt') : (_isHebrew ? 'מאזן' : 'Balance'));

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
            child: Icon(icon, color: textColor, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  balanceText,
                  style: const TextStyle(
                    fontSize: 15,
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${balance.abs()} ₪',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: textColor,
                    height: 1.15,
                  ),
                ),
                if (_balanceCached)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      (_isHebrew ? 'נתונים לא מעודכנים (ללא חיבור)' : 'Offline data'),
                      style: TextStyle(fontSize: 13, color: AppTheme.warning),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.surfaceMuted,
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            ),
            child: Text(
              (_isHebrew ? '${gamesCredit.abs()} משחקים' : '${gamesCredit.abs()} games'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Enlist Button Widget with customizable text
class EnlistButton extends StatelessWidget {
  final VoidCallback onPressed;
  final String buttonText;
  final String imagePath;
  final bool done;

  EnlistButton({
    required this.onPressed,
    required this.buttonText,
    required this.imagePath,
    this.done = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: done ? AppTheme.mintTint : AppTheme.primaryGreen,
          foregroundColor: done ? AppTheme.primaryGreen : Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundImage: AssetImage(imagePath),
              backgroundColor: Colors.transparent,
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                buttonText,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
