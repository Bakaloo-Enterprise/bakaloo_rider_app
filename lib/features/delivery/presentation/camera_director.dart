import '../../../core/config/app_constants.dart';
import '../../../core/theme/app_motion.dart';

/// Tracks when the delivery map may fit its camera to the current route.
class CameraDirector {
  CameraDirector({
    Duration suppressionWindow = AppConstants.manualPanSuppressionWindow,
    Duration animationDuration = AppMotion.slow,
  }) : _suppressionWindow = suppressionWindow,
       _animationDuration = animationDuration;

  final Duration _suppressionWindow;

  final Duration _animationDuration;

  DateTime? _lastUserPanAt;
  bool _hasFittedForPhase = false;

  /// Latest pan timestamp recorded by [onUserPan]. Exposed for tests.
  DateTime? get lastUserPanAt => _lastUserPanAt;

  /// True iff the active route phase has been fitted at least once.
  bool get hasFittedForPhase => _hasFittedForPhase;

  /// Camera animation duration used by camera transitions.
  Duration get animationDuration => _animationDuration;

  /// Records a manual pan now. The suppression window starts from
  /// this moment (R12.6).
  void onUserPan() {
    _lastUserPanAt = DateTime.now();
  }

  /// Records a manual pan at an explicit instant. Used by tests so
  /// they don't need to clock-skew via [DateTime.now].
  void onUserPanAt(DateTime now) {
    _lastUserPanAt = now;
  }

  /// Whether the map is currently free to auto-fit at [now]. Returns
  /// `false` while inside the manual-pan suppression window.
  bool shouldAutoFit(DateTime now) {
    final DateTime? last = _lastUserPanAt;
    if (last == null) return true;
    return now.difference(last) >= _suppressionWindow;
  }

  /// Resets the phase-fit flag so the next update performs
  /// a fresh bounds animation. Called by the map controller when the
  /// active route phase switches (`ACCEPTED` → `IN_TRANSIT`).
  void resetPhaseFit() {
    _hasFittedForPhase = false;
    _lastUserPanAt = null;
  }

  void recordFit({required bool recenter}) {
    if (recenter) _lastUserPanAt = null;
    _hasFittedForPhase = true;
  }
}
