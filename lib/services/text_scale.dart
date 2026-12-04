import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _kTextScalePrefsKey = 'app_text_scale';

/// Allowed text sizes, as a multiplier of the normal size.
const double kTextScaleMin = 0.9;
const double kTextScaleMax = 1.6;

/// The text size used by the whole app. Changing it redraws every screen.
final ValueNotifier<double> appTextScale = ValueNotifier<double>(1.0);

double _clamp(double v) => v.clamp(kTextScaleMin, kTextScaleMax).toDouble();

/// Read the saved text size. Call once before the app starts.
Future<void> loadTextScale() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble(_kTextScalePrefsKey);
    if (saved != null) appTextScale.value = _clamp(saved);
  } catch (_) {
    // Keep the normal size.
  }
}

/// Change the text size at once and remember it on this device.
Future<void> setTextScale(double value) async {
  appTextScale.value = _clamp(value);
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kTextScalePrefsKey, appTextScale.value);
  } catch (_) {
    // The size still applies until the app closes.
  }
}

/// A slider that changes the text size of the whole app, with a live sample.
class TextSizeControl extends StatelessWidget {
  const TextSizeControl({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: appTextScale,
      builder: (context, scale, _) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('גודל טקסט',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              Row(
                children: [
                  const Text('א', style: TextStyle(fontSize: 13)),
                  Expanded(
                    child: Slider(
                      value: scale,
                      min: kTextScaleMin,
                      max: kTextScaleMax,
                      divisions: 7,
                      label: '${(scale * 100).round()}%',
                      onChanged: (v) => setTextScale(v),
                    ),
                  ),
                  const Text('א', style: TextStyle(fontSize: 24)),
                ],
              ),
              Row(
                children: [
                  Text('${(scale * 100).round()}%'),
                  const SizedBox(width: 12),
                  if ((scale - 1.0).abs() > 0.001)
                    TextButton(
                      onPressed: () => setTextScale(1.0),
                      child: const Text('איפוס'),
                    ),
                ],
              ),
              const Text('כך נראה הטקסט באפליקציה'),
            ],
          ),
        );
      },
    );
  }
}
