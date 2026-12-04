import 'package:flutter/material.dart';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/sound_service.dart';
import '../config/theme.dart';

class ScoreboardPage extends StatefulWidget {
  @override
  _ScoreboardPageState createState() => _ScoreboardPageState();
}

// Colors of one team card: solid header + soft tint.
class _TeamPalette {
  final Color main;
  final Color tint;
  const _TeamPalette(this.main, this.tint);
}

class _ScoreboardPageState extends State<ScoreboardPage> {
  // Language flag
  bool _isHebrew = false;

  static const _TeamPalette _homePalette =
      _TeamPalette(AppTheme.primaryGreen, AppTheme.mintTint);
  static const _TeamPalette _awayPalette =
      _TeamPalette(Color(0xFF2B5C9E), Color(0xFFE6EEF8));
  static const Color _amber = Color(0xFFC26A00);
  static const Color _amberTint = Color(0xFFFFF3E0);

  // Team Names
  String homeTeam = 'HOME';
  String awayTeam = 'AWAY';
  // Scores
  int homeScore = 0;
  int awayScore = 0;
  
  // Fouls
  int homeFouls = 0;
  int awayFouls = 0;
  
  // Timeouts
  int homeTimeouts = 5;
  int awayTimeouts = 5;
  
  // Game State
  int quarter = 1;
  bool isOvertime = false;
  
  // Clocks
  int gameClockSeconds = 10 * 60; // Starts at countdown time (10 min default)
  int shotClockSeconds = 24;
  bool isRunning = false;
  Timer? gameTimer;
  
  // Possession (true = home, false = away)
  bool homePossession = true;
  
  // Undo History
  List<Map<String, dynamic>> history = [];
  
  // Track if warning was already played
  bool _warningPlayed = false;
  
  // === CONFIGURABLE SETTINGS ===
  // Clock settings
  bool settingCountUp = false; // false = countdown (default), true = stopwatch
  int settingCountdownMinutes = 10; // Default countdown time
  int settingQuarterMinutes = 10;
  int settingShotClock = 24;
  int settingShotClockReset = 14;
  int settingOvertimeMinutes = 5;
  
  // Sound settings
  bool settingEnableSounds = true; // Enable all sounds
  int settingWarningSeconds = 60; // Warning sound X seconds before end
  
  // Feature toggles (defaults for street basketball)
  bool settingEnableQuarters = false; // OFF by default
  bool settingEnableShotClock = false; // OFF by default
  bool settingEnableTimeouts = false; // OFF by default
  bool settingEnablePossession = false; // OFF by default
  
  // Fouls settings
  int settingMaxFouls = 3; // Max fouls per team (default 3)
  int settingTimeoutsPerTeam = 5;
  
  // Sound options
  static const List<String> buzzerNames = ['Long Buzzer', 'Short Buzzer', 'Triple Beep'];
  static const List<String> warningNames = ['Single Beep', 'Double Beep', 'Whistle'];
  static const List<String> buzzerNamesHe = ['זמזם ארוך', 'זמזם קצר', 'שלושה צפצופים'];
  static const List<String> warningNamesHe = ['צפצוף יחיד', 'צפצוף כפול', 'שריקה'];
  
  int settingBuzzerIndex = 0;
  int settingWarningIndex = 0;
  
  // Sound service
  final SoundService _soundService = SoundService();
  
  @override
  void initState() {
    super.initState();
    _loadLanguage();
    _soundService.setSoundEnabled(settingEnableSounds);
  }

  Future<void> _loadLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    final isHebrew = prefs.getBool('isHebrew') ?? false;
    if (!mounted) return;
    setState(() => _isHebrew = isHebrew);
  }

  String _t(String en, String he) => _isHebrew ? he : en;

  TextDirection get _dir => _isHebrew ? TextDirection.rtl : TextDirection.ltr;

  String _teamLabel(bool isHome) {
    final name = isHome ? homeTeam : awayTeam;
    if (name == 'HOME') return _t('HOME', 'בית');
    if (name == 'AWAY') return _t('AWAY', 'חוץ');
    if (name.trim().isEmpty) return isHome ? _t('HOME', 'בית') : _t('AWAY', 'חוץ');
    return name;
  }

  void _playBuzzer() {
    if (!settingEnableSounds) return;
    _soundService.playBuzzer(type: settingBuzzerIndex);
  }
  
  void _playWarning() {
    if (!settingEnableSounds) return;
    _soundService.playWarning(type: settingWarningIndex);
  }
  
  void _testBuzzer(int index) {
    _soundService.playBuzzer(type: index);
  }
  
  void _testWarning(int index) {
    _soundService.playWarning(type: index);
  }
  
  @override
  void dispose() {
    gameTimer?.cancel();
    super.dispose();
  }

  // ---------- Settings dialog ----------

  Widget _sectionTitle(String text) => Padding(
        padding: EdgeInsets.only(top: 4, bottom: 4),
        child: Text(text,
            style: TextStyle(
                color: AppTheme.primaryGreen,
                fontWeight: FontWeight.w800,
                fontSize: 17)),
      );

  Widget _switchTile(String title, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title,
          style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w500)),
      value: value,
      onChanged: onChanged,
    );
  }

  void _showSettingsDialog() {
    // Create temporary copies for the dialog
    bool tempCountUp = settingCountUp;
    int tempCountdownMinutes = settingCountdownMinutes;
    bool tempEnableQuarters = settingEnableQuarters;
    bool tempEnableShotClock = settingEnableShotClock;
    bool tempEnableTimeouts = settingEnableTimeouts;
    bool tempEnablePossession = settingEnablePossession;
    int tempQuarterMinutes = settingQuarterMinutes;
    int tempShotClock = settingShotClock;
    int tempShotClockReset = settingShotClockReset;
    int tempMaxFouls = settingMaxFouls;
    int tempTimeoutsPerTeam = settingTimeoutsPerTeam;
    bool tempEnableSounds = settingEnableSounds;
    int tempWarningSeconds = settingWarningSeconds;
    int tempBuzzerIndex = settingBuzzerIndex;
    int tempWarningIndex = settingWarningIndex;
    
    showDialog(
      context: context,
      builder: (ctx) {
        return Directionality(
          textDirection: _dir,
          child: StatefulBuilder(
          builder: (context, setDialogState) {
            final buzzers = _isHebrew ? buzzerNamesHe : buzzerNames;
            final warnings = _isHebrew ? warningNamesHe : warningNames;
            return AlertDialog(
              title: Text(_t('Game Settings', 'הגדרות משחק')),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // CLOCK MODE
                    _sectionTitle(_t('Clock Mode', 'מצב שעון')),
                    _switchTile(_t('Count Up (Stopwatch)', 'ספירה למעלה (סטופר)'), tempCountUp,
                        (v) => setDialogState(() => tempCountUp = v)),
                    if (!tempCountUp)
                      _settingRow(_t('Countdown Time (min)', 'זמן ספירה לאחור (דקות)'), tempCountdownMinutes, (v) => setDialogState(() => tempCountdownMinutes = v), 1, 60),
                    Divider(),
                    
                    // FEATURES
                    _sectionTitle(_t('Features', 'אפשרויות')),
                    _switchTile(_t('Enable Quarters', 'הפעל רבעים'), tempEnableQuarters,
                        (v) => setDialogState(() => tempEnableQuarters = v)),
                    if (tempEnableQuarters)
                      _settingRow(_t('Quarter Length (min)', 'אורך רבע (דקות)'), tempQuarterMinutes, (v) => setDialogState(() => tempQuarterMinutes = v), 1, 20),
                    _switchTile(_t('Enable Shot Clock', 'הפעל שעון זריקה'), tempEnableShotClock,
                        (v) => setDialogState(() => tempEnableShotClock = v)),
                    if (tempEnableShotClock) ...[
                      _settingRow(_t('Shot Clock (sec)', 'שעון זריקה (שניות)'), tempShotClock, (v) => setDialogState(() => tempShotClock = v), 14, 35),
                      _settingRow(_t('Reset to (sec)', 'איפוס ל (שניות)'), tempShotClockReset, (v) => setDialogState(() => tempShotClockReset = v), 10, 24),
                    ],
                    _switchTile(_t('Enable Timeouts', 'הפעל פסקי זמן'), tempEnableTimeouts,
                        (v) => setDialogState(() => tempEnableTimeouts = v)),
                    if (tempEnableTimeouts)
                      _settingRow(_t('Timeouts per Team', 'פסקי זמן לקבוצה'), tempTimeoutsPerTeam, (v) => setDialogState(() => tempTimeoutsPerTeam = v), 1, 7),
                    _switchTile(_t('Enable Possession Arrow', 'הפעל חץ החזקה'), tempEnablePossession,
                        (v) => setDialogState(() => tempEnablePossession = v)),
                    Divider(),
                    
                    // FOULS
                    _sectionTitle(_t('Fouls', 'עבירות')),
                    _settingRow(_t('Max Fouls per Team', 'מקסימום עבירות לקבוצה'), tempMaxFouls, (v) => setDialogState(() => tempMaxFouls = v), 1, 10),
                    Divider(),
                    
                    // SOUNDS
                    _sectionTitle(_t('Sounds', 'צלילים')),
                    _switchTile(_t('Enable Sounds', 'הפעל צלילים'), tempEnableSounds,
                        (v) => setDialogState(() => tempEnableSounds = v)),
                    if (tempEnableSounds) ...[
                      // Buzzer sound selection
                      Row(
                        children: [
                          Text(_t('End Buzzer: ', 'זמזם סיום: '), style: TextStyle(color: AppTheme.textSecondary, fontSize: 15)),
                          Expanded(
                            child: DropdownButton<int>(
                              value: tempBuzzerIndex,
                              style: TextStyle(color: AppTheme.textPrimary, fontSize: 15, fontWeight: FontWeight.w600),
                              isExpanded: true,
                              items: buzzers.asMap().entries.map((e) => 
                                DropdownMenuItem(value: e.key, child: Text(e.value))
                              ).toList(),
                              onChanged: (v) => setDialogState(() => tempBuzzerIndex = v!),
                            ),
                          ),
                          IconButton(
                            tooltip: _t('Play sample', 'השמע דוגמה'),
                            icon: Icon(Icons.play_circle_fill, color: AppTheme.primaryGreen, size: 32),
                            onPressed: () => _testBuzzer(tempBuzzerIndex),
                          ),
                        ],
                      ),
                      // Warning sound selection
                      Row(
                        children: [
                          Text(_t('Warning: ', 'אזהרה: '), style: TextStyle(color: AppTheme.textSecondary, fontSize: 15)),
                          Expanded(
                            child: DropdownButton<int>(
                              value: tempWarningIndex,
                              style: TextStyle(color: AppTheme.textPrimary, fontSize: 15, fontWeight: FontWeight.w600),
                              isExpanded: true,
                              items: warnings.asMap().entries.map((e) => 
                                DropdownMenuItem(value: e.key, child: Text(e.value))
                              ).toList(),
                              onChanged: (v) => setDialogState(() => tempWarningIndex = v!),
                            ),
                          ),
                          IconButton(
                            tooltip: _t('Play sample', 'השמע דוגמה'),
                            icon: Icon(Icons.play_circle_fill, color: AppTheme.primaryGreen, size: 32),
                            onPressed: () => _testWarning(tempWarningIndex),
                          ),
                        ],
                      ),
                      if (!tempCountUp)
                        _settingRow(_t('Warning at (sec)', 'אזהרה ב (שניות)'), tempWarningSeconds, (v) => setDialogState(() => tempWarningSeconds = v), 10, 300),
                    ],
                  ],
                ),
              ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(_t('Cancel', 'ביטול'), style: TextStyle(color: AppTheme.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: () {
                    setState(() {
                      // Apply all settings
                      settingCountUp = tempCountUp;
                      settingCountdownMinutes = tempCountdownMinutes;
                      settingEnableQuarters = tempEnableQuarters;
                      settingEnableShotClock = tempEnableShotClock;
                      settingEnableTimeouts = tempEnableTimeouts;
                      settingEnablePossession = tempEnablePossession;
                      settingQuarterMinutes = tempQuarterMinutes;
                      settingShotClock = tempShotClock;
                      settingShotClockReset = tempShotClockReset;
                      settingMaxFouls = tempMaxFouls;
                      settingTimeoutsPerTeam = tempTimeoutsPerTeam;
                      settingEnableSounds = tempEnableSounds;
                      settingWarningSeconds = tempWarningSeconds;
                      settingBuzzerIndex = tempBuzzerIndex;
                      settingWarningIndex = tempWarningIndex;
                      
                      // Reset clocks based on new settings
                      if (settingCountUp) {
                        gameClockSeconds = 0;
                      } else {
                        gameClockSeconds = settingCountdownMinutes * 60;
                      }
                      shotClockSeconds = settingShotClock;
                      homeTimeouts = settingTimeoutsPerTeam;
                      awayTimeouts = settingTimeoutsPerTeam;
                      _warningPlayed = false; // Reset warning flag
                    });
                    Navigator.pop(ctx);
                  },
                  child: Text(_t('Apply', 'החל')),
                ),
              ],
            );
          },
        ),
        );
      },
    );
  }
  
  Widget _settingRow(String label, int value, Function(int) onChanged, int min, int max) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label, style: TextStyle(color: AppTheme.textPrimary, fontSize: 15, fontWeight: FontWeight.w500))),
          Row(
            children: [
              IconButton(
                icon: Icon(Icons.remove_circle, color: value > min ? AppTheme.danger : Colors.grey[400]),
                onPressed: value > min ? () => onChanged(value - 1) : null,
                iconSize: 32,
              ),
              Container(
                width: 40,
                alignment: Alignment.center,
                child: Text('$value', style: TextStyle(color: AppTheme.textPrimary, fontSize: 20, fontWeight: FontWeight.w800)),
              ),
              IconButton(
                icon: Icon(Icons.add_circle, color: value < max ? AppTheme.primaryGreen : Colors.grey[400]),
                onPressed: value < max ? () => onChanged(value + 1) : null,
                iconSize: 32,
              ),
            ],
          ),
        ],
      ),
    );
  }
  
  void _saveState() {
    history.add({
      'homeScore': homeScore,
      'awayScore': awayScore,
      'homeFouls': homeFouls,
      'awayFouls': awayFouls,
      'homeTimeouts': homeTimeouts,
      'awayTimeouts': awayTimeouts,
      'quarter': quarter,
      'isOvertime': isOvertime,
      'gameClockSeconds': gameClockSeconds,
      'shotClockSeconds': shotClockSeconds,
      'homePossession': homePossession,
    });
    if (history.length > 50) history.removeAt(0);
  }
  
  void _undo() {
    if (history.isEmpty) return;
    final prev = history.removeLast();
    setState(() {
      homeScore = prev['homeScore'];
      awayScore = prev['awayScore'];
      homeFouls = prev['homeFouls'];
      awayFouls = prev['awayFouls'];
      homeTimeouts = prev['homeTimeouts'];
      awayTimeouts = prev['awayTimeouts'];
      quarter = prev['quarter'];
      isOvertime = prev['isOvertime'];
      gameClockSeconds = prev['gameClockSeconds'];
      shotClockSeconds = prev['shotClockSeconds'];
      homePossession = prev['homePossession'];
    });
  }
  
  void _addScore(bool isHome, int points) {
    _saveState();
    setState(() {
      if (isHome) {
        homeScore += points;
      } else {
        awayScore += points;
      }
      shotClockSeconds = settingShotClock;
      homePossession = !isHome;
    });
  }
  
  void _removeScore(bool isHome) {
    if ((isHome && homeScore <= 0) || (!isHome && awayScore <= 0)) return;
    _saveState();
    setState(() {
      if (isHome && homeScore > 0) {
        homeScore--;
      } else if (!isHome && awayScore > 0) {
        awayScore--;
      }
    });
  }
  
  void _addFoul(bool isHome) {
    _saveState();
    setState(() {
      if (isHome) {
        homeFouls++;
      } else {
        awayFouls++;
      }
    });
  }
  
  void _removeFoul(bool isHome) {
    _saveState();
    setState(() {
      if (isHome && homeFouls > 0) {
        homeFouls--;
      } else if (!isHome && awayFouls > 0) {
        awayFouls--;
      }
    });
  }
  
  void _useTimeout(bool isHome) {
    _saveState();
    setState(() {
      if (isHome && homeTimeouts > 0) {
        homeTimeouts--;
      } else if (!isHome && awayTimeouts > 0) {
        awayTimeouts--;
      }
      _pauseClock();
    });
  }
  
  void _togglePossession() {
    _saveState();
    setState(() {
      homePossession = !homePossession;
      shotClockSeconds = settingShotClock;
    });
  }
  
  void _startPauseClock() {
    if (isRunning) {
      _pauseClock();
    } else {
      _startClock();
    }
  }
  
  void _startClock() {
    setState(() => isRunning = true);
    _warningPlayed = false; // Reset warning flag when starting
    gameTimer = Timer.periodic(Duration(seconds: 1), (timer) {
      setState(() {
        // Shot clock (only if enabled)
        if (settingEnableShotClock && shotClockSeconds > 0) {
          shotClockSeconds--;
        }
        
        // Game clock
        if (settingCountUp) {
          // Count UP (stopwatch mode)
          gameClockSeconds++;
        } else {
          // Count DOWN
          if (gameClockSeconds > 0) {
            // Check for warning sound
            if (gameClockSeconds == settingWarningSeconds && !_warningPlayed) {
              _playWarning();
              _warningPlayed = true;
            }
            gameClockSeconds--;
          } else {
            // End of countdown - play buzzer
            _playBuzzer();
            _pauseClock();
            if (settingEnableQuarters) _endQuarter();
          }
        }
      });
    });
  }
  
  void _pauseClock() {
    setState(() => isRunning = false);
    gameTimer?.cancel();
  }
  
  void _resetShotClock([int seconds = 24]) {
    _saveState();
    setState(() => shotClockSeconds = seconds);
  }
  
  void _endQuarter() {
    setState(() {
      if (quarter < 4) {
        quarter++;
        gameClockSeconds = settingQuarterMinutes * 60;
        homeFouls = 0;
        awayFouls = 0;
      } else {
        isOvertime = true;
        gameClockSeconds = settingOvertimeMinutes * 60;
      }
      shotClockSeconds = settingShotClock;
    });
  }
  
  void _nextQuarter() {
    _saveState();
    _endQuarter();
  }
  
  void _resetGame() {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: _dir,
        child: AlertDialog(
        title: Text(_t('Reset Game?', 'לאפס את המשחק?')),
        content: Text(_t('This will clear all scores and start fresh.', 'פעולה זו תמחק את כל התוצאות ותתחיל משחק חדש.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t('Cancel', 'ביטול'), style: TextStyle(color: AppTheme.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () {
              Navigator.pop(ctx);
              setState(() {
                homeScore = 0;
                awayScore = 0;
                homeFouls = 0;
                awayFouls = 0;
                homeTimeouts = settingTimeoutsPerTeam;
                awayTimeouts = settingTimeoutsPerTeam;
                quarter = 1;
                isOvertime = false;
                // Start at 0 if counting up, otherwise use countdown time
                gameClockSeconds = settingCountUp ? 0 : (settingCountdownMinutes * 60);
                shotClockSeconds = settingShotClock;
                homePossession = true;
                history.clear();
                _pauseClock();
              });
            },
            child: Text(_t('Reset', 'איפוס')),
          ),
        ],
      ),
      ),
    );
  }
  
  String _formatTime(int seconds) {
    int min = seconds ~/ 60;
    int sec = seconds % 60;
    return '${min.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  // ---------- UI ----------

  // Rounded tappable block used for every button on the board.
  Widget _pressable({
    required VoidCallback? onTap,
    VoidCallback? onDoubleTap,
    required Color color,
    required Widget child,
    double? width,
    double height = 56,
    double radius = 16,
    String? tooltip,
    Border? border,
  }) {
    Widget w = Material(
      color: onTap == null ? AppTheme.surfaceMuted : color,
      borderRadius: BorderRadius.circular(radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        onDoubleTap: onDoubleTap,
        child: Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          decoration: border == null
              ? null
              : BoxDecoration(
                  borderRadius: BorderRadius.circular(radius), border: border),
          child: child,
        ),
      ),
    );
    if (tooltip != null) w = Tooltip(message: tooltip, child: w);
    return w;
  }

  Widget _toolbarIcon(IconData icon, String tooltip, VoidCallback? onTap, {Color? color}) {
    return _pressable(
      onTap: onTap,
      color: AppTheme.surfaceMuted,
      width: 48,
      height: 48,
      radius: 14,
      tooltip: tooltip,
      child: Icon(icon,
          size: 26,
          color: onTap == null
              ? Colors.grey[400]
              : (color ?? AppTheme.textPrimary)),
    );
  }

  Widget _buildToolbar() {
    return Row(
      children: [
        Expanded(
          child: Text(
            _t('Scoreboard', 'לוח תוצאות'),
            style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: AppTheme.textPrimary),
          ),
        ),
        _toolbarIcon(Icons.undo, _t('Undo', 'בטל פעולה'), history.isEmpty ? null : _undo),
        SizedBox(width: 8),
        _toolbarIcon(Icons.refresh, _t('Reset game', 'איפוס משחק'), _resetGame, color: AppTheme.danger),
        SizedBox(width: 8),
        _toolbarIcon(Icons.settings, _t('Settings', 'הגדרות'), _showSettingsDialog),
      ],
    );
  }

  Widget _buildClockCard({required bool compact}) {
    final timeColor = isRunning ? AppTheme.primaryGreen : AppTheme.textPrimary;
    final statusText = isRunning
        ? _t('Running', 'המשחק רץ')
        : _t('Paused', 'מושהה');
    final modeText = settingCountUp
        ? _t('Stopwatch', 'סטופר')
        : _t('Countdown', 'ספירה לאחור');

    return Container(
      padding: EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Period + status row
          Row(
            children: [
              if (settingEnableQuarters) ...[
                _pressable(
                  onTap: _nextQuarter,
                  color: _amberTint,
                  height: 48,
                  radius: 14,
                  tooltip: _t('Next quarter', 'הרבע הבא'),
                  border: Border.all(color: _amber.withOpacity(0.5)),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      isOvertime ? _t('OT', 'הארכה') : _t('Q$quarter', 'רבע $quarter'),
                      style: TextStyle(
                          color: _amber, fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  '$statusText  ·  $modeText',
                  style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          SizedBox(height: 4),
          // Game clock (tap to start/pause)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _startPauseClock,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _formatTime(gameClockSeconds),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: timeColor,
                      fontSize: compact ? 60 : 76,
                      fontWeight: FontWeight.w800,
                      height: 1.1,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: 8),
          // Start / pause
          _pressable(
            onTap: _startPauseClock,
            color: isRunning ? _amber : AppTheme.primaryGreen,
            height: 56,
            radius: 18,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(isRunning ? Icons.pause : Icons.play_arrow,
                    color: Colors.white, size: 30),
                SizedBox(width: 8),
                Text(
                  isRunning ? _t('Pause', 'השהה') : _t('Start', 'התחל'),
                  style: TextStyle(
                      color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
          // Shot clock (only if enabled)
          if (settingEnableShotClock) ...[
            SizedBox(height: 10),
            _pressable(
              onTap: () => _resetShotClock(settingShotClock),
              onDoubleTap: () => _resetShotClock(settingShotClockReset),
              color: shotClockSeconds <= 5 ? AppTheme.danger : Color(0xFFFDECEC),
              height: 56,
              radius: 16,
              tooltip: _t('Tap: reset to $settingShotClock, double tap: reset to $settingShotClockReset',
                  'הקשה: איפוס ל $settingShotClock, הקשה כפולה: איפוס ל $settingShotClockReset'),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.timer_outlined,
                      size: 24,
                      color: shotClockSeconds <= 5 ? Colors.white : AppTheme.danger),
                  SizedBox(width: 8),
                  Text(
                    _t('Shot clock', 'שעון זריקה'),
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: shotClockSeconds <= 5 ? Colors.white : AppTheme.danger),
                  ),
                  SizedBox(width: 12),
                  Text(
                    '$shotClockSeconds',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      color: shotClockSeconds <= 5 ? Colors.white : AppTheme.danger,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;
    final isLandscape = screenWidth > screenHeight;

    final Widget content;
    if (isLandscape) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(),
          SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildTeamPanel(true)),
                SizedBox(width: 12),
                SizedBox(width: 250, child: _buildClockCard(compact: true)),
                SizedBox(width: 12),
                Expanded(child: _buildTeamPanel(false)),
              ],
            ),
          ),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(),
          SizedBox(height: 12),
          _buildClockCard(compact: false),
          SizedBox(height: 14),
          _buildTeamPanel(true),
          SizedBox(height: 14),
          _buildTeamPanel(false),
        ],
      );
    }

    return Directionality(
      textDirection: _dir,
      child: Material(
        color: AppTheme.backgroundLight,
        child: SafeArea(
          bottom: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 96),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _countButton(IconData icon, String tooltip, VoidCallback onTap, {double size = 48, Color? color}) {
    return _pressable(
      onTap: onTap,
      color: AppTheme.surfaceMuted,
      width: size,
      height: size,
      radius: 14,
      tooltip: tooltip,
      child: Icon(icon, size: 26, color: color ?? AppTheme.textPrimary),
    );
  }
  
  Widget _buildTeamPanel(bool isHome) {
    final score = isHome ? homeScore : awayScore;
    final fouls = isHome ? homeFouls : awayFouls;
    final timeouts = isHome ? homeTimeouts : awayTimeouts;
    final palette = isHome ? _homePalette : _awayPalette;
    final isMaxFouls = fouls >= settingMaxFouls;
    final hasBall = homePossession == isHome;

    return Container(
      decoration: AppTheme.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Colored header strip: team name (tap to edit) + possession
          Container(
            color: palette.main,
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => _editTeamName(isHome),
                    borderRadius: BorderRadius.circular(12),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                _teamLabel(isHome),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800),
                              ),
                            ),
                            SizedBox(width: 8),
                            Tooltip(
                              message: _t('Edit team name', 'עריכת שם הקבוצה'),
                              child: Icon(Icons.edit, color: Colors.white70, size: 20),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (settingEnablePossession)
                  Tooltip(
                    message: _t('Possession', 'החזקה'),
                    child: InkWell(
                      onTap: hasBall ? null : _togglePossession,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        constraints: BoxConstraints(minHeight: 48, minWidth: 48),
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Container(
                          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: hasBall ? Colors.white : Colors.white24,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.sports_basketball,
                                  size: 20,
                                  color: hasBall ? palette.main : Colors.white),
                              SizedBox(width: 6),
                              Text(
                                _t('Ball', 'כדור'),
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: hasBall ? palette.main : Colors.white),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),

          Padding(
            padding: EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Score with minus button
                Container(
                  padding: EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                  decoration: BoxDecoration(
                    color: palette.tint,
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  child: Row(
                    children: [
                      _countButton(Icons.remove, _t('Remove point', 'הורד נקודה'),
                          () => _removeScore(isHome),
                          size: 56, color: palette.main),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$score',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: palette.main,
                              fontSize: 72,
                              fontWeight: FontWeight.w900,
                              height: 1.05,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: 56),
                    ],
                  ),
                ),
                SizedBox(height: 12),

                // Score buttons
                Row(
                  children: [
                    Expanded(child: _bigScoreButton('+1', palette.main, () => _addScore(isHome, 1))),
                    SizedBox(width: 8),
                    Expanded(child: _bigScoreButton('+2', palette.main, () => _addScore(isHome, 2))),
                    SizedBox(width: 8),
                    Expanded(child: _bigScoreButton('+3', palette.main, () => _addScore(isHome, 3))),
                  ],
                ),
                SizedBox(height: 14),

                // Fouls
                Row(
                  children: [
                    Text(
                      _t('Fouls', 'עבירות'),
                      style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700),
                    ),
                    SizedBox(width: 6),
                    Text(
                      '$fouls',
                      style: TextStyle(
                          color: isMaxFouls ? AppTheme.danger : AppTheme.textPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w800),
                    ),
                    if (isMaxFouls) ...[
                      SizedBox(width: 6),
                      Tooltip(
                        message: _t('Foul limit reached', 'הגעה למגבלת העבירות'),
                        child: Icon(Icons.warning_amber_rounded,
                            color: AppTheme.danger, size: 22),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: 6),
                Row(
                  children: [
                    _countButton(Icons.remove, _t('Remove foul', 'הורד עבירה'),
                        () => _removeFoul(isHome)),
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 6,
                        runSpacing: 6,
                        children: List.generate(
                          settingMaxFouls,
                          (i) => Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i < fouls ? AppTheme.danger : AppTheme.surfaceMuted,
                              border: Border.all(
                                  color: i < fouls ? AppTheme.danger : AppTheme.outlineSoft,
                                  width: 1.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                    _countButton(Icons.add, _t('Add foul', 'הוסף עבירה'),
                        () => _addFoul(isHome)),
                  ],
                ),

                // Timeouts (only if enabled)
                if (settingEnableTimeouts) ...[
                  SizedBox(height: 12),
                  _pressable(
                    onTap: () => _useTimeout(isHome),
                    color: AppTheme.surfaceMuted,
                    height: 52,
                    radius: 16,
                    tooltip: _t('Use a timeout', 'השתמש בפסק זמן'),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _t('Timeout', 'פסק זמן'),
                          style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700),
                        ),
                        SizedBox(width: 12),
                        ...List.generate(
                          settingTimeoutsPerTeam,
                          (i) => Container(
                            margin: EdgeInsets.symmetric(horizontal: 3),
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i < timeouts ? AppTheme.primaryGreen : Colors.grey[300],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
  
  Widget _bigScoreButton(String label, Color color, VoidCallback onTap) {
    return _pressable(
      onTap: onTap,
      color: color,
      height: 56,
      radius: 16,
      child: Text(
        label,
        style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800),
      ),
    );
  }
  
  void _editTeamName(bool isHome) {
    final controller = TextEditingController(text: _teamLabel(isHome));
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: _dir,
        child: AlertDialog(
        title: Text(_t('Team Name', 'שם הקבוצה')),
        content: TextField(
          controller: controller, 
          autofocus: true,
          style: TextStyle(fontSize: 18),
          cursorColor: AppTheme.primaryGreen,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t('Cancel', 'ביטול'), style: TextStyle(color: AppTheme.textSecondary))),
          ElevatedButton(
            onPressed: () {
              setState(() {
                var name = controller.text.toUpperCase();
                // Keep the language-neutral defaults so the label follows the language.
                if (isHome && (name == 'HOME' || name == 'בית')) name = 'HOME';
                if (!isHome && (name == 'AWAY' || name == 'חוץ')) name = 'AWAY';
                if (isHome) {
                  homeTeam = name;
                } else {
                  awayTeam = name;
                }
              });
              Navigator.pop(ctx);
            },
            child: Text(_t('OK', 'אישור')),
          ),
        ],
      ),
      ),
    );
  }
}
