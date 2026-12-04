import 'package:flutter/material.dart';
import '../../config/theme.dart';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/api_service.dart';
import '../../services/rankings_service.dart';
import '../../widgets/basketball_spinner.dart';

class LoginPage extends StatefulWidget {
  @override
  _LoginPageState createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  // משתנה לבחירת שפה: true - עברית, false - אנגלית
  bool _isHebrew = false;

  // בקרי טקסט לשדות המשתמש (כניסה ורישום)
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();

  // בקרי טקסט עבור פרטי הקבוצה בתהליך הרישום
  final TextEditingController _teamPasswordController = TextEditingController();

  // בקרי טקסט עבור דיאלוג יצירת קבוצה (ללא controller לסוג קבוצה)
  final TextEditingController _createTeamNameController =
      TextEditingController();
  final TextEditingController _createTeamPasswordController =
      TextEditingController();
  // הסרנו: final TextEditingController _createTeamTypeController = TextEditingController();

  // משתנה לבחירת סוג קבוצה: "fb" עבור כדורגל, "bb" עבור כדורסל
  String? _selectedTeamType;

  // משתני סטייט נוספים
  bool _isRegister = false;
  bool _isCreatingTeam = false; // New flag for "Create Team" mode
  String _errorMessage = "";
  bool _isLoading = false;
  final ApiService _apiService = ApiService();

  // מפה של טקסטים בהתאם לשפה
  Map<String, String> get texts => _isHebrew
      ? {
          'titleLogin': 'כניסה',
          'titleRegister': 'רישום',
          'username': 'שם משתמש',
          'password': 'סיסמה',
          'email': 'אימייל',
          'teamName': 'שם קבוצה',
          'teamPassword': 'סיסמת קבוצה',
          'createNewTeam': 'צור קבוצה ',
          'cancel': 'ביטול',
          'create': 'צור',
          'alreadyHaveAccount': 'כבר יש לך חשבון? התחבר',
          'dontHaveAccount': 'אין לך חשבון? הירשם',
          'fillAllFields': 'אנא מלא את כל השדות הנדרשים.',
          'fillTeamCredentials': 'אנא מלא את פרטי הקבוצה (שם קבוצה וסיסמה).',
          'fillTeamType': 'אנא בחר סוג קבוצה.',
          'teamCreatedSuccessfully': 'הקבוצה נוצרה בהצלחה!',
          'teamCreationFailed': 'יצירת הקבוצה נכשלה',
          'teamTooltip': 'אם אינך יודע את שם הקבוצה , שאל את מנהל הקבוצה.',
          'teamPasswordTooltip':
              ' אם אינך יודע את סיסמת הקבוצה , שאל את מנהל הקבוצה.',
          'selectTeamHint': 'בחר ',
        }
      : {
          'titleLogin': 'Login',
          'titleRegister': 'Register',
          'username': 'Username',
          'password': 'Password',
          'email': 'Email',
          'teamName': 'Team Name',
          'teamPassword': 'Team Password',
          'createNewTeam': 'New Team',
          'cancel': 'Cancel',
          'create': 'Create',
          'alreadyHaveAccount': 'Already have an account? Login',
          'dontHaveAccount': 'Don\'t have an account? Register',
          'fillAllFields': 'Please fill in all required fields.',
          'fillTeamCredentials':
              'Please fill in team credentials (Team Name & Team Password).',
          'fillTeamType': 'Please select a team type.',
          'teamCreatedSuccessfully': 'Team created successfully!',
          'teamCreationFailed': 'Team creation failed',
          'teamTooltip':
              'If you don\'t know your team name, ask your team manager.',
          'teamPasswordTooltip':
              ' If you don\'t know Your team password, ask your team manager.',
          'selectTeamHint': ' select',
        };
  List<String> _teams = [];
  String? _selectedTeam;

  Future<void> _fetchTeams() async {
    try {
      final data = await _apiService.get('teams');
      if (data['success']) {
        setState(() {
          _teams =
              List<String>.from(data['teams'].map((team) => team['team_name']));
          _teams.sort((a, b) => a.compareTo(b));
        });
      }
    } catch (error) {
      print('Error fetching teams: $error');
    }
  }

  @override
  void initState() {
    super.initState();
    _loadLanguagePreference();
    _fetchTeams();
  }

  // קריאה לבחירת השפה ששמרנו ב-shared preferences
  Future<void> _loadLanguagePreference() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    setState(() {
      _isHebrew = prefs.getBool('isHebrew') ?? false;
    });
  }

  // עדכון הבחירה ב-shared preferences בעת שינוי
  Future<void> _updateLanguagePreference(bool isHebrew) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isHebrew', isHebrew);
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _emailController.dispose();
    _teamPasswordController.dispose();
    _createTeamNameController.dispose();
    _createTeamPasswordController.dispose();
    super.dispose();
  }

  // בדיקת תקינות הקלט (לכניסה ולרישום)
  bool _validateInputs() {
    if (_usernameController.text.isEmpty ||
        _passwordController.text.isEmpty ||
        (_isRegister && _emailController.text.isEmpty)) {
      setState(() {
        _errorMessage = texts['fillAllFields']!;
      });
      return false;
    }
    if (_isRegister) {
      if (_isCreatingTeam) {
        if (_createTeamNameController.text.isEmpty ||
            _teamPasswordController.text.isEmpty ||
            _selectedTeamType == null) {
          setState(() {
            _errorMessage = texts['fillAllFields']!;
          });
          return false;
        }
      } else {
        if (_selectedTeam == null ||
            _selectedTeam!.isEmpty ||
            _teamPasswordController.text.isEmpty) {
          setState(() {
            _errorMessage = texts['fillTeamCredentials']!;
          });
          return false;
        }
      }
    }
    return true;
  }

  // טיפול ברישום משתמש
  Future<void> _handleRegister() async {
    if (!_validateInputs()) return;
    setState(() {
      _isLoading = true;
      _errorMessage = "";
    });

    try {
      // Send all data to register endpoint.
      // If _isCreatingTeam is true, we send team_type.
      // The backend will handle atomic creation.
      final data = await _apiService.post('register', {
        'username': _usernameController.text,
        'password': _passwordController.text,
        'email': _emailController.text,
        'teamName':
            _isCreatingTeam ? _createTeamNameController.text : _selectedTeam,
        'teamPassword': _teamPasswordController.text,
        'teamType': _isCreatingTeam
            ? _selectedTeamType
            : null, // Send teamType only if creating
      });

      if (data['success']) {
        await _handleLogin();
      } else {
        setState(() {
          _errorMessage = data['message'] ?? texts['teamCreationFailed']!;
        });
      }
    } catch (error) {
      setState(() {
        _errorMessage = error.toString();
      });
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  // טיפול בהתחברות משתמש
  Future<void> _handleLogin() async {
    if (!_validateInputs()) return;
    setState(() {
      _isLoading = true;
      _errorMessage = "";
    });
    try {
      final data = await _apiService.post('login', {
        'username': _usernameController.text,
        'password': _passwordController.text,
      });

      if (data['success']) {
        SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setString('token', data['token']);
        if (data['refresh_token'] is String) {
          await prefs.setString('refresh_token', data['refresh_token']);
        }
        if (data['token_expires_in'] is String) {
          await prefs.setString('token_expires_in', data['token_expires_in']);
        }
        if (data['refresh_token_expires_in'] is String) {
          await prefs.setString(
              'refresh_token_expires_in', data['refresh_token_expires_in']);
        }
        await prefs.setString('user', data['user']['username']);
        if (data['user']['email'] is String) {
          await prefs.setString('email', data['user']['email']);
        }
        if (data['user']['team_type'] != null) {
          await prefs.setString('team_type', data['user']['team_type']);
        }
        if (data['user']['team_id'] != null) {
          await prefs.setInt('team_id', data['user']['team_id']);
        }
        if (data['is_admin'] != null) {
          await prefs.setBool('is_admin', data['is_admin']);
        }

        String username = data['user']['username'];
        await RankingsService.fetchAndCachePlayerRankingsForUser(username);
        await RankingsService.fetchAndCacheOverallPlayerRankings();
        await RankingsService.getEnlisted();
        final int? teamId = data['user']['team_id'];
        final bool isAdmin = data['is_admin'] == true;

        // Do not block login on sync/preload.
        unawaited(_apiService.processQueue());
        unawaited(_apiService.preloadAll(
          username: username,
          teamId: teamId,
          isAdmin: isAdmin,
        ));

        Navigator.pushReplacementNamed(context, '/home');
      } else {
        setState(() {
          _errorMessage = data['message'] ?? texts['teamCreationFailed']!;
        });
      }
    } catch (error) {
      setState(() {
        _errorMessage = error.toString();
      });
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  // טיפול בדיאלוג יצירת קבוצה עם בחירת סוג קבוצה באמצעות כפתורים
  Future<void> _handleCreateTeam() async {
    if (_createTeamNameController.text.isEmpty ||
        _createTeamPasswordController.text.isEmpty ||
        _selectedTeamType == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(texts['fillAllFields']!)),
      );
      return;
    }

    Navigator.of(context).pop();
    setState(() {
      _isLoading = true;
    });
    try {
      final data = await _apiService.post('create-team', {
        'team_name': _createTeamNameController.text,
        'team_password': _createTeamPasswordController.text,
        'team_type': _selectedTeamType, // "fb" עבור כדורגל, "bb" עבור כדורסל
      });

      if (data['success']) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(texts['teamCreatedSuccessfully']!)),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(data['message'] ?? texts['teamCreationFailed']!)),
        );
      }
    } catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString())),
      );
    } finally {
      setState(() {
        _isLoading = false;
      });
      _createTeamNameController.clear();
      _createTeamPasswordController.clear();
      _selectedTeamType = null;
    }
  }

  // מתודה לפתיחת דיאלוג יצירת קבוצה עם בחירת סוג קבוצה באמצעות כפתורים
  void _openCreateTeamDialog() {
    setState(() {
      _isRegister = true;
      _isCreatingTeam = true;
      _errorMessage = "";
    });
  }

  Widget _buildLanguageToggle() {
    Widget option(String label, bool hebrew) {
      final bool active = _isHebrew == hebrew;
      return Material(
        color: active ? AppTheme.primaryGreen : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() {
              _isHebrew = hebrew;
            });
            _updateLanguagePreference(hebrew);
          },
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 16,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: active ? Colors.white : AppTheme.textPrimary,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.88),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option('עברית', true),
          const SizedBox(width: 2),
          option('English', false),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
      backgroundColor: AppTheme.backgroundLight,
      body: Container(
        decoration: BoxDecoration(
          image: DecorationImage(
            image: AssetImage('assets/images/reka.webp'),
            fit: BoxFit.cover,
            colorFilter: ColorFilter.mode(
              Colors.black.withOpacity(0.5),
              BlendMode.dstATop,
            ),
          ),
        ),
        width: double.infinity,
        height: double.infinity,
        child: SafeArea(
          child: Column(
            children: [
              // השורה קבועה בראש העמוד
              Container(
                padding: EdgeInsets.symmetric(horizontal: 20.0, vertical: 12.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _buildLanguageToggle(),
                    // כפתור "צור קבוצה חדשה" בצד ימין
                    TextButton.icon(
                      onPressed: _openCreateTeamDialog,
                      icon: Icon(Icons.add_circle_outline, color: Colors.white),
                      label: Text(
                        texts['createNewTeam']!,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        backgroundColor: AppTheme.appBarGreen,
                        minimumSize: Size(0, 48),
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // תוכן הגלילה מתחת לשורה הקבועה
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(horizontal: 24.0),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 550),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Image.asset('assets/images/basketball.png',
                                width: 44, height: 44),
                            SizedBox(width: 10),
                            Text(
                              'Baller',
                              style: TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.w800,
                                color: AppTheme.primaryDark,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 2),
                        Center(
                          child: Text(
                            _isRegister
                                ? texts['titleRegister']!
                                : texts['titleLogin']!,
                            style: TextStyle(
                              fontSize: 19,
                              color: AppTheme.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        SizedBox(height: 16),
                        // כרטיס הטופס
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(26),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.14),
                                blurRadius: 30,
                                offset: Offset(0, 10),
                              ),
                            ],
                          ),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(20, 22, 20, 14),
                            child: Column(
                              children: [
                                TextField(
                                  controller: _usernameController,
                                  decoration: InputDecoration(
                                    labelText: texts['username'],
                                    prefixIcon: Icon(Icons.person),
                                  ),
                                ),
                                SizedBox(height: 16),
                                TextField(
                                  controller: _passwordController,
                                  obscureText: true,
                                  decoration: InputDecoration(
                                    labelText: texts['password'],
                                    prefixIcon: Icon(Icons.lock),
                                  ),
                                ),
                                SizedBox(height: 16),
                                if (_isRegister) ...[
                                  TextField(
                                    controller: _emailController,
                                    decoration: InputDecoration(
                                      labelText: texts['email'],
                                      prefixIcon: Icon(Icons.email),
                                    ),
                                  ),
                                  SizedBox(height: 16),
                                  if (_isCreatingTeam) ...[
                                    TextField(
                                      controller: _createTeamNameController,
                                      decoration: InputDecoration(
                                        labelText: texts['teamName'],
                                        prefixIcon: Icon(Icons.group),
                                      ),
                                    ),
                                    SizedBox(height: 16),
                                    TextField(
                                      controller: _teamPasswordController,
                                      decoration: InputDecoration(
                                        labelText: texts['teamPassword'],
                                        prefixIcon: Icon(Icons.lock_outline),
                                      ),
                                      obscureText: true,
                                    ),
                                    SizedBox(height: 16),
                                    Text(
                                      _isHebrew
                                          ? "בחר סוג קבוצה:"
                                          : "Select Team Type:",
                                      style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold),
                                    ),
                                    SizedBox(height: 10),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Flexible(
                                          child: ElevatedButton.icon(
                                            onPressed: () {
                                              setState(() {
                                                _selectedTeamType = "fb";
                                              });
                                            },
                                            icon: Container(
                                              width: 24,
                                              height: 24,
                                              child: Transform.scale(
                                                scale: 1.3,
                                                child: ClipOval(
                                                  child: Image.asset(
                                                    'assets/images/fb.png',
                                                    fit: BoxFit.cover,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            label: Text(
                                              _isHebrew ? "כדורגל" : "Soccer",
                                              style: TextStyle(fontSize: 15),
                                            ),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  _selectedTeamType == "fb"
                                                      ? Colors.green[400]
                                                      : Colors.green[100],
                                            ),
                                          ),
                                        ),
                                        SizedBox(width: 5),
                                        Flexible(
                                          child: ElevatedButton.icon(
                                            onPressed: () {
                                              setState(() {
                                                _selectedTeamType = "bb";
                                              });
                                            },
                                            icon: Container(
                                              width: 24,
                                              height: 24,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                image: DecorationImage(
                                                  image: AssetImage(
                                                      'assets/images/basketball.png'),
                                                  fit: BoxFit.cover,
                                                ),
                                              ),
                                            ),
                                            label: Text(
                                              _isHebrew
                                                  ? "כדורסל"
                                                  : "Basketball",
                                              style: TextStyle(fontSize: 15),
                                            ),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  _selectedTeamType == "bb"
                                                      ? Colors.green[400]
                                                      : Colors.green[100],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    SizedBox(height: 16),
                                  ] else ...[
                                    DropdownButtonFormField<String>(
                                      value: _selectedTeam,
                                      decoration: InputDecoration(
                                        labelText: texts['teamName'],
                                        prefixIcon: Icon(Icons.group),
                                        suffixIcon: Builder(
                                          builder: (context) => Tooltip(
                                            message: texts['teamTooltip']!,
                                            waitDuration:
                                                Duration(milliseconds: 500),
                                            child: Icon(Icons.help_outline,
                                                size: 20,
                                                color: Colors.blueAccent),
                                          ),
                                        ),
                                      ),
                                      hint: Text(texts['selectTeamHint']!),
                                      items: _teams.map((team) {
                                        return DropdownMenuItem(
                                          value: team,
                                          child: Text(team),
                                        );
                                      }).toList(),
                                      onChanged: (newValue) {
                                        setState(() {
                                          _selectedTeam = newValue;
                                        });
                                      },
                                    ),
                                    SizedBox(height: 16),
                                    TextField(
                                      controller: _teamPasswordController,
                                      decoration: InputDecoration(
                                        labelText: texts['teamPassword'],
                                        prefixIcon: Icon(Icons.lock_outline),
                                      ),
                                      obscureText: true,
                                    ),
                                    SizedBox(height: 16),
                                  ],
                                ],
                                if (_errorMessage.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 8.0),
                                    child: Text(
                                      _errorMessage,
                                      style: TextStyle(
                                        fontSize: 15,
                                        color: AppTheme.danger,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                SizedBox(
                                  width: double.infinity,
                                  child: ElevatedButton(
                                    onPressed: _isLoading
                                        ? null
                                        : _isRegister
                                            ? _handleRegister
                                            : _handleLogin,
                                    style: ElevatedButton.styleFrom(
                                      minimumSize: Size(0, 56),
                                      padding:
                                          EdgeInsets.symmetric(vertical: 14.0),
                                      shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(18.0),
                                      ),
                                      backgroundColor: AppTheme.primaryGreen,
                                      foregroundColor: Colors.white,
                                    ),
                                    child: _isLoading
                                        ? SizedBox(
                                            child: BasketballSpinner(size: 24),
                                          )
                                        : Text(
                                            _isRegister
                                                ? texts['titleRegister']!
                                                : texts['titleLogin']!,
                                            style: TextStyle(
                                              fontSize: 19,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.white,
                                            ),
                                          ),
                                  ),
                                ),
                                SizedBox(height: 8),
                                TextButton(
                                  onPressed: () {
                                    setState(() {
                                      _isRegister = !_isRegister;
                                      _isCreatingTeam =
                                          false; // Reset create team mode when switching
                                      _errorMessage = "";
                                      _usernameController.clear();
                                      _passwordController.clear();
                                      _emailController.clear();
                                      _selectedTeam = null;
                                      _teamPasswordController.clear();
                                      _createTeamNameController.clear();
                                      _selectedTeamType = null;
                                    });
                                  },
                                  child: Text(
                                    _isRegister
                                        ? texts['alreadyHaveAccount']!
                                        : texts['dontHaveAccount']!,
                                    style: TextStyle(
                                      color: AppTheme.primaryDark,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(height: 20),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}
