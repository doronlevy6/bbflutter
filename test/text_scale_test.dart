import 'package:bb22/services/text_scale.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    appTextScale.value = 1.0;
  });

  test('the size changes at once and survives a restart', () async {
    await setTextScale(1.3);
    expect(appTextScale.value, 1.3);
    appTextScale.value = 1.0; // fresh start
    await loadTextScale();
    expect(appTextScale.value, 1.3);
  });

  test('a size outside the allowed range is limited', () async {
    await setTextScale(5);
    expect(appTextScale.value, kTextScaleMax);
    await setTextScale(0.1);
    expect(appTextScale.value, kTextScaleMin);
  });

  test('with nothing saved the size stays normal', () async {
    await loadTextScale();
    expect(appTextScale.value, 1.0);
  });
}
