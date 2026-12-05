import 'package:flutter/material.dart';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

// Import the pages
import 'config/theme.dart';
import 'services/api_service.dart';
import 'services/sync_hooks.dart';
import 'services/text_scale.dart';
import 'pages/login_page.dart';
import 'pages/grade_page.dart';
import 'pages/playground_page.dart';
import 'pages/home_page.dart';
import 'pages/welcome_page.dart';

Future<void> main() async {
  // Ensure that widget binding is initialized
  WidgetsFlutterBinding.ensureInitialized();

  // Load environment variables from the .env file
  try {
    await dotenv.load(fileName: "assets/.env");
  } catch (e) {
    debugPrint("Warning: Failed to load .env file: $e");
    // On Web, this might fail if not configured correctly, but we have fallbacks in EnvironmentManager
  }

  // Refresh caches after background writes reach the server, and report
  // writes the server refused.
  SyncHooks.start();

  // Text size chosen by the user in Settings.
  await loadTextScale();

  // Bundled Heebo font, ready before the first frame (no empty boxes).
  await AppTheme.preloadFonts();

  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Baller',
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: appTextScale,
        builder: (context, scale, _) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: PinchTextScale(child: child ?? const SizedBox.shrink()),
        ),
      ),
      theme: AppTheme.lightTheme,
      home: AuthCheck(),
      routes: {
        '/login': (context) => LoginPage(),
        '/grade': (context) => GradePage(),
        '/welcome': (context) => WelcomePage(),
        '/teams': (context) => PlayGround(),
        '/home': (context) => HomePage(),
      },
      onUnknownRoute: (settings) => MaterialPageRoute(
        builder: (context) => LoginPage(),
      ),
    );
  }
}

class AuthCheck extends StatefulWidget {
  @override
  _AuthCheckState createState() => _AuthCheckState();
}

class _AuthCheckState extends State<AuthCheck> {
  Future<bool> _checkLoginStatus() async {
    final api = ApiService();
    final hasSession = await api.ensureSession();
    if (hasSession) {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      final username = prefs.getString('user') ?? '';
      final teamId = prefs.getInt('team_id');
      final isAdmin = prefs.getBool('is_admin') ?? false;
      unawaited(api.processQueue());
      if (username.isNotEmpty) {
        // Fire-and-forget preload (do not block navigation)
        unawaited(api.preloadAll(
          username: username,
          teamId: teamId,
          isAdmin: isAdmin,
        ));
      }
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _checkLoginStatus(),
      builder: (BuildContext context, AsyncSnapshot<bool> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          // Show loading indicator while checking
          return Scaffold(
            body: Center(
              child: CircularProgressIndicator(),
            ),
          );
        } else {
          if (snapshot.hasError) {
            // Handle error, possibly navigate to login
            return Scaffold(
              body: Center(
                child: Text('Error: ${snapshot.error}'),
              ),
            );
          } else {
            bool isLoggedIn = snapshot.data ?? false;
            if (isLoggedIn) {
              return HomePage();
            } else {
              return LoginPage();
            }
          }
        }
      },
    );
  }
}
