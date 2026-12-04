import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/player.dart';

/// Default names of the two ready-made guests. They live only in the app:
/// never saved to the server, no wallet and no payments. They exist so a coach
/// with no reception can still add two extra players to the teams.
const List<String> kLocalGuestNames = ['אורח 1', 'אורח 2'];

/// Average grade given to a local guest in every parameter.
const double kLocalGuestGrade = 5.0;

const String _kGuestNamesPrefsKey = 'localGuestNames';
const int kLocalGuestNameMaxLength = 20;

class LocalGuests {
  /// Current names of the two guests (renamed by the user, kept on the device).
  static List<String> names = List<String>.of(kLocalGuestNames);

  /// Read the saved names. Call before building a player list.
  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_kGuestNamesPrefsKey);
      if (saved != null &&
          saved.length == kLocalGuestNames.length &&
          saved.every((n) => n.trim().isNotEmpty)) {
        names = List<String>.of(saved);
      }
    } catch (_) {
      // Keep the defaults.
    }
  }

  static bool isGuest(String username) => names.contains(username);

  /// Returns an error text for a bad new name, or null when it is fine.
  /// [takenNames] are the names of all other players on the screen.
  static String? validate(
    String newName,
    String oldName,
    Iterable<String> takenNames, {
    bool hebrew = true,
  }) {
    final name = newName.trim();
    if (name.isEmpty) return hebrew ? 'יש להזין שם' : 'Enter a name';
    if (name.length > kLocalGuestNameMaxLength) {
      return hebrew ? 'השם ארוך מדי' : 'Name is too long';
    }
    if (name == oldName) return null;
    if (takenNames.contains(name) || names.contains(name)) {
      return hebrew ? 'השם כבר קיים' : 'Name already exists';
    }
    return null;
  }

  /// Rename a guest on this device. Returns false if [oldName] is not a guest.
  static Future<bool> rename(String oldName, String newName) async {
    final index = names.indexOf(oldName);
    if (index == -1) return false;
    final updated = List<String>.of(names);
    updated[index] = newName.trim();
    names = updated;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kGuestNamesPrefsKey, updated);
    } catch (_) {
      // The new name still applies until the app closes.
    }
    return true;
  }
}

/// Returns [players] followed by the local guests, skipping any guest whose
/// name a real player already uses.
List<Player> withLocalGuests(List<Player> players) {
  final taken = {for (final p in players) p.username};
  return [
    ...players,
    for (final name in LocalGuests.names)
      if (!taken.contains(name))
        Player(
          username: name,
          param1: kLocalGuestGrade,
          param2: kLocalGuestGrade,
          param3: kLocalGuestGrade,
          param4: kLocalGuestGrade,
          param5: kLocalGuestGrade,
          param6: kLocalGuestGrade,
        ),
  ];
}

/// Asks for a new guest name. Returns the trimmed name, or null if cancelled.
Future<String?> askGuestName(
  BuildContext context, {
  required String current,
  required Iterable<String> takenNames,
  required bool isHebrew,
}) {
  final controller = TextEditingController(text: current);
  String? error;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        void submit() {
          final problem = LocalGuests.validate(
              controller.text, current, takenNames,
              hebrew: isHebrew);
          if (problem != null) {
            setLocal(() => error = problem);
          } else {
            Navigator.of(ctx).pop(controller.text.trim());
          }
        }

        return Directionality(
          textDirection: isHebrew ? TextDirection.rtl : TextDirection.ltr,
          child: AlertDialog(
            title: Text(isHebrew ? 'שינוי שם אורח' : 'Rename guest'),
            content: TextField(
              controller: controller,
              autofocus: true,
              maxLength: kLocalGuestNameMaxLength,
              decoration: InputDecoration(
                labelText: isHebrew ? 'שם' : 'Name',
                helperText: isHebrew
                    ? 'נשמר במכשיר בלבד, לא נשלח לשרת'
                    : 'Saved on this device only, not sent to the server',
                errorText: error,
              ),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(isHebrew ? 'ביטול' : 'Cancel'),
              ),
              TextButton(
                onPressed: submit,
                child: Text(isHebrew ? 'שמור' : 'Save'),
              ),
            ],
          ),
        );
      },
    ),
  );
}
