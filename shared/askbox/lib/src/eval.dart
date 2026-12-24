import 'dart:convert';

/// One case's result: how much of what was expected came back right, and what
/// happened on the way.
final class CaseResult {
  final String id;

  /// 0 to 1: the share of expected fields the answer got right, less what it
  /// added that was never there.
  final double score;

  /// Whether the answer matched exactly.
  final bool exact;

  /// Null when an answer came back; otherwise why there was none
  /// ("malformed", "unavailable", an error).
  final String? failure;
  final Map<String, Duration> timings;
  final Object? answer;
  final List<String> notes;

  const CaseResult({
    required this.id,
    required this.score,
    required this.exact,
    this.failure,
    this.timings = const {},
    this.answer,
    this.notes = const [],
  });

  Map<String, Object?> toJson() => {
    'id': id,
    'score': double.parse(score.toStringAsFixed(3)),
    'exact': exact,
    'failure': ?failure,
    'timingsMs': {for (final MapEntry(:key, :value) in timings.entries) key: value.inMicroseconds / 1000},
    'answer': ?answer,
    if (notes.isNotEmpty) 'notes': notes,
  };
}

/// A run of every case, on one device, one way: what's kept in the repo so a
/// change of model or prompt that makes things worse is seen.
final class EvalReport {
  final String task;
  final String pipeline;
  final Map<String, Object?> device;
  final DateTime at;
  final List<CaseResult> cases;

  const EvalReport({
    required this.task,
    required this.pipeline,
    required this.device,
    required this.at,
    required this.cases,
  });

  double get score => cases.isEmpty ? 0 : cases.map((each) => each.score).reduce((a, b) => a + b) / cases.length;

  int get exact => cases.where((each) => each.exact).length;

  int get failed => cases.where((each) => each.failure != null).length;

  Map<String, double> get medianMs {
    final keys = {for (final each in cases) ...each.timings.keys};
    return {
      for (final key in keys)
        key: _median([
          for (final each in cases)
            if (each.timings[key] case final Duration time) time.inMicroseconds / 1000,
        ]),
    };
  }

  static double _median(List<double> values) {
    if (values.isEmpty) return 0;
    final sorted = [...values]..sort();
    final middle = sorted.length ~/ 2;
    return sorted.length.isOdd ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
  }

  Map<String, Object?> toJson() => {
    'task': task,
    'pipeline': pipeline,
    'device': device,
    'at': at.toUtc().toIso8601String(),
    'score': double.parse(score.toStringAsFixed(3)),
    'exact': '$exact/${cases.length}',
    'failed': failed,
    'medianMs': medianMs,
    'cases': [for (final each in cases) each.toJson()],
  };

  String encode() => const JsonEncoder.withIndent(' ').convert(toJson());
}
