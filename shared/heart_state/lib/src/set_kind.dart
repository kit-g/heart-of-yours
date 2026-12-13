import 'package:heart_models/heart_models.dart';

/// The kinds sets are matched and paired within: a warm-up with a warm-up, a
/// drop with a drop (#614), and a working set with a working one, failure or
/// not. Previous matches last time's sets within a kind (#236), and left and
/// right pair only within one (#549). Not exported: the two read one rule.
enum SetKind {
  warmup,
  drop,
  working;

  static SetKind of(SetType type) {
    return switch (type) {
      .warmup => warmup,
      .drop => drop,
      .normal || .failure => working,
    };
  }
}
