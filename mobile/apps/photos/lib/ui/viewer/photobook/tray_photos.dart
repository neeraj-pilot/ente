import "dart:collection";

import "package:material_ui/material_ui.dart" show DateUtils;
import "package:photos/models/file/file.dart";
import "package:photos/ui/viewer/photobook/deck.dart";

int? _taken(EnteFile? file) =>
    file?.pubMagicMetadata?.editedTime ?? file?.creationTime;

typedef TrayDay = ({DateTime? date, List<int> ids});

class TrayMonths {
  TrayMonths(Iterable<int> ids, this.files) {
    for (final id in ids) {
      final date = files[id]?.galleryDateTime;
      _dates[id] = date;
      final month = date?.month ?? 0;
      counts[month] = (counts[month] ?? 0) + 1;
    }
  }

  final Map<int, EnteFile> files;
  final counts = SplayTreeMap<int, int>();
  final _dates = <int, DateTime?>{};
  final _days = <int, List<TrayDay>>{};

  List<TrayDay> days(int month) => _days.putIfAbsent(month, () {
    final groups = SplayTreeMap<int, List<int>>();
    for (final MapEntry(key: id, value: date) in _dates.entries) {
      if ((date?.month ?? 0) != month) continue;
      (groups[date?.day ?? 0] ??= []).add(id);
    }
    return [
      for (final ids in groups.values)
        (date: _dates[ids.first], ids: ids..sort(_compare)),
    ];
  });

  int _compare(int a, int b) {
    final time = (_taken(files[a]) ?? 0).compareTo(_taken(files[b]) ?? 0);
    return time == 0 ? a.compareTo(b) : time;
  }

  Map<int, int> destinations(Iterable<int> selected) {
    final result = SplayTreeMap<int, int>();
    for (final id in selected) {
      final month = _dates[id]!.month;
      result[month] = (result[month] ?? 0) + 1;
    }
    return result;
  }
}

typedef ReplacementRows = ({List<int> nearby, List<int> day});

ReplacementRows replacementRows(
  Document doc,
  Map<int, EnteFile> files,
  int original,
) {
  final nearby = <int>[];
  final day = <int>[];
  final result = (nearby: nearby, day: day);
  final time = _taken(files[original]);
  if (time == null) return result;

  DateTime local(int id) =>
      doc.classic ? files[id]!.galleryDateTime : files[id]!.captureDateTime;
  final date = local(original);
  final times = {
    for (final id in doc.unused.followedBy(doc.placed.keys))
      id: ?_taken(files[id]),
  };
  int chronological(int a, int b) {
    final order = times[a]!.compareTo(times[b]!);
    return order == 0 ? a.compareTo(b) : order;
  }

  int distance(int id) => (times[id]! - time).abs();
  final ordered = times.keys.toList()..sort(chronological);
  final center = ordered.indexOf(original);
  final burst = <int>{};
  for (final step in [-1, 1]) {
    var previous = time;
    for (var i = center + step; i >= 0 && i < ordered.length; i += step) {
      final id = ordered[i];
      final instant = times[id]!;
      if ((instant - previous).abs() >= 2 * Duration.microsecondsPerSecond) {
        break;
      }
      if (doc.classic && !DateUtils.isSameDay(local(id), date)) continue;
      burst.add(id);
      previous = instant;
    }
  }
  for (final id in ordered) {
    if (doc.placed.containsKey(id)) continue;
    if (distance(id) <= Duration.microsecondsPerMinute || burst.contains(id)) {
      nearby.add(id);
    } else if (DateUtils.isSameDay(local(id), date)) {
      day.add(id);
    }
  }
  nearby.sort((a, b) {
    final order = distance(a).compareTo(distance(b));
    return order == 0 ? chronological(a, b) : order;
  });
  return result;
}
