class DragTiming {
  int _latest = 0, _previous = 0, _quiet = 0;
  bool get idle => _quiet >= 3;

  void start(Duration? time) {
    _previous = _latest = time?.inMicroseconds ?? 0;
    _quiet = 0;
  }

  void move(Duration? time) {
    _previous = _latest;
    _latest = time?.inMicroseconds ?? 0;
    _quiet = 0;
  }

  double sample(Duration frame) {
    _quiet++;
    final dt = _latest - _previous;
    if (idle || dt < 2000 || dt >= 24000) return 0;
    // Limit prediction to half a 120 Hz frame and return to the measured position at rest.
    return (frame.inMicroseconds - _latest).clamp(-dt, 4000) / dt;
  }
}
