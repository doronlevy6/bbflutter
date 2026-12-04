import 'package:bb22/models/player.dart';
import 'package:bb22/services/local_guests.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Player real(String name) => Player(
    username: name,
    param1: 8,
    param2: 8,
    param3: 8,
    param4: 8,
    param5: 8,
    param6: 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  renameTests();
  test('two local guests are added after the real players', () {
    final shown = withLocalGuests([real('dan'), real('avi')]);
    expect(shown.map((p) => p.username).toList(),
        ['dan', 'avi', 'אורח 1', 'אורח 2']);
    expect(shown.last.param1, kLocalGuestGrade);
  });

  test('guests are available even with no players loaded', () {
    expect(withLocalGuests([]).length, 2);
  });

  test('a real player with the same name is not duplicated', () {
    final shown = withLocalGuests([real('אורח 1')]);
    expect(shown.where((p) => p.username == 'אורח 1').length, 1);
    expect(shown.length, 2);
  });

  test('the input list is not changed', () {
    final base = [real('dan')];
    withLocalGuests(base);
    expect(base.length, 1);
  });
}

void renameTests() {
  group('renaming a guest', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      LocalGuests.names = List<String>.of(kLocalGuestNames);
    });

    test('the new name replaces the old one in the player list', () async {
      expect(await LocalGuests.rename('אורח 1', 'רוני'), isTrue);
      final shown = withLocalGuests([real('dan')]);
      expect(shown.map((p) => p.username).toList(), ['dan', 'רוני', 'אורח 2']);
      expect(LocalGuests.isGuest('רוני'), isTrue);
      expect(LocalGuests.isGuest('אורח 1'), isFalse);
    });

    test('the name is kept after the app restarts', () async {
      await LocalGuests.rename('אורח 2', 'יוסי');
      LocalGuests.names = List<String>.of(kLocalGuestNames); // fresh start
      await LocalGuests.load();
      expect(LocalGuests.names, ['אורח 1', 'יוסי']);
    });

    test('empty, too long and taken names are refused', () {
      expect(LocalGuests.validate('  ', 'אורח 1', ['dan']), isNotNull);
      expect(LocalGuests.validate('x' * 21, 'אורח 1', ['dan']), isNotNull);
      expect(LocalGuests.validate('dan', 'אורח 1', ['dan']), isNotNull);
      expect(LocalGuests.validate('אורח 2', 'אורח 1', ['dan']), isNotNull);
      expect(LocalGuests.validate('רוני', 'אורח 1', ['dan']), isNull);
      expect(LocalGuests.validate('אורח 1', 'אורח 1', ['dan']), isNull,
          reason: 'keeping the same name is allowed');
    });

    test('a real player cannot be renamed as a guest', () async {
      expect(await LocalGuests.rename('dan', 'x'), isFalse);
    });
  });
}
