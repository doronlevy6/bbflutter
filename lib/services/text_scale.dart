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

/// Change the text size on screen only, without saving (used while pinching).
void previewTextScale(double value) {
  // Steps of 5% so the screen is not redrawn for every pixel of movement.
  final stepped = (_clamp(value) * 20).round() / 20;
  if (stepped != appTextScale.value) appTextScale.value = stepped;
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

/// Wrap the whole app: spreading two fingers makes the text bigger, pinching
/// makes it smaller. The size is saved when the fingers are lifted.
class PinchTextScale extends StatefulWidget {
  final Widget child;
  const PinchTextScale({super.key, required this.child});

  @override
  State<PinchTextScale> createState() => _PinchTextScaleState();
}

class _PinchTextScaleState extends State<PinchTextScale> {
  final Map<int, Offset> _pointers = {};
  double? _startDistance;
  double _startScale = 1.0;

  double _distance() {
    final points = _pointers.values.toList();
    return (points[0] - points[1]).distance;
  }

  void _onDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 2) {
      _startDistance = _distance();
      _startScale = appTextScale.value;
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    final start = _startDistance;
    if (_pointers.length == 2 && start != null && start > 40) {
      previewTextScale(_startScale * _distance() / start);
    }
  }

  void _onUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2 && _startDistance != null) {
      _startDistance = null;
      setTextScale(appTextScale.value); // save
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onUp,
      child: widget.child,
    );
  }
}
