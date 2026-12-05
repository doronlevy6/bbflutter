import 'package:bb22/services/text_scale.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  pinchTests();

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

void pinchTests() {
  testWidgets('spreading two fingers makes the text bigger and saves it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    appTextScale.value = 1.0;
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: PinchTextScale(child: SizedBox.expand()),
    ));

    final a = await tester.startGesture(const Offset(300, 400), pointer: 1);
    final b = await tester.startGesture(const Offset(400, 400), pointer: 2);
    await a.moveTo(const Offset(200, 400));
    await b.moveTo(const Offset(500, 400)); // distance 100 -> 300
    expect(appTextScale.value, greaterThan(1.3));
    await a.up();
    await b.up();
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble('app_text_scale'), appTextScale.value);
  });

  testWidgets('pinching two fingers together makes the text smaller',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    appTextScale.value = 1.0;
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: PinchTextScale(child: SizedBox.expand()),
    ));
    final a = await tester.startGesture(const Offset(200, 400), pointer: 1);
    final b = await tester.startGesture(const Offset(500, 400), pointer: 2);
    await a.moveTo(const Offset(350, 400));
    await b.moveTo(const Offset(400, 400)); // distance 300 -> 50
    expect(appTextScale.value, kTextScaleMin);
    await a.up();
    await b.up();
  });

  testWidgets('one finger does not change the size', (tester) async {
    SharedPreferences.setMockInitialValues({});
    appTextScale.value = 1.0;
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: PinchTextScale(child: SizedBox.expand()),
    ));
    final a = await tester.startGesture(const Offset(200, 400));
    await a.moveTo(const Offset(300, 500));
    await a.up();
    expect(appTextScale.value, 1.0);
  });
}
