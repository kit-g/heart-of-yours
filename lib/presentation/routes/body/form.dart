part of 'body.dart';

/// Where a field's number starts in a form: the value, and, when it came from
/// the health store rather than the person, where and how old.
typedef _BodyStart = ({double? value, String? source, bool onDay});

/// Whether [field] is a total for one day: one of Heart's that [_bodyDaily]
/// says is.
bool _dailyField(BodyField field) => field is KnownField && _bodyDaily(field.metric);

/// Whether [metric] is a total for one day, not a state that holds from one
/// reading to the next.
bool _bodyDaily(BodyMetric metric) => BodyMetric.nutrition.contains(metric) || metric == .activeEnergy;

/// Where each of [fields] starts on [day]: what that day already says; else,
/// for the two numbers Apple Health and Health Connect hold, a reading there
/// newer than anything logged here, saying where it came from; else the last
/// value given.
///
/// A health reading is only ever a starting value in a form the person sees,
/// and nothing is kept or sent until they save it
/// (`docs/2026-09-05.health-data.md`, rule 1).
Map<BodyField, _BodyStart> _bodyStarts(BuildContext context, List<BodyField> fields, DateTime day) {
  final body = Body.of(context);
  final health = Health.of(context);
  final l = L.of(context);
  final platform = Theme.of(context).platform;

  _BodyStart start(BodyField field) {
    if (body.on(field, day) case final BodyValue logged) return (value: logged.value, source: null, onDay: true);
    // a day's total says nothing of another day's: food and calories spent
    // start from that day alone, or the health store's own total for it
    // a state holds from one reading to the next: on a past day, what held
    // then, never anything since
    final latest = switch (field) {
      KnownField(:final metric) when _bodyDaily(metric) => null,
      _ => body.before(field, day),
    };
    final dayEnd = DateTime(day.year, day.month, day.day + 1);
    final reading = switch (field) {
      // the latest weighing by that day, however old: a weight holds from one
      // to the next
      KnownField(metric: .bodyWeight) => health[.bodyMass].where((each) => each.day.isBefore(dayEnd)).lastOrNull,
      // the day's own total: yesterday's says nothing of today
      KnownField(metric: .activeEnergy) =>
        health[.activeEnergy].where((each) => bodyDay(each.day) == bodyDay(day)).lastOrNull,
      // nothing the health store reads for these
      KnownField(
        metric: .waist ||
            .hips ||
            .chest ||
            .arm ||
            .thigh ||
            .calf ||
            .neck ||
            .calories ||
            .protein ||
            .carbs ||
            .fat,
      ) ||
      CustomField() => null,
    };
    return switch ((reading, latest)) {
      ((day: final read, :final value), final latest) when latest == null || read.isAfter(latest.day) => (
        value: value,
        source: _bodyFromHealth(l, platform, read),
        onDay: bodyDay(read) == bodyDay(day),
      ),
      (_, final BodyValue latest) => (value: latest.value, source: null, onDay: false),
      (_, null) => (value: null, source: null, onDay: false),
    };
  }

  return {for (final field in fields) field: start(field)};
}

/// A number of [field] as typed in [locale]: for a field typed in thousands,
/// those as the locale groups them (2,150 in English, 2.150 in Spanish);
/// else digits and at most one decimal mark, a comma or a point, as the field
/// takes them, so 62,5 and 62.5 are the same weight. Null for nothing, or
/// nothing that reads as a number.
double? _parseBodyNumber(String text, String locale, BodyField field) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final symbols = NumberFormat.decimalPattern(locale).symbols;
  final (group, decimal) = (symbols.GROUP_SEP, symbols.DECIMAL_SEP);
  final grouped = RegExp('^[1-9]\\d{0,2}(${RegExp.escape(group)}\\d{3})+(${RegExp.escape(decimal)}\\d+)?\$');
  final plain = switch (field._grouped && grouped.hasMatch(trimmed)) {
    true => trimmed.replaceAll(group, ''),
    false => trimmed,
  };
  if (RegExp('[.,]').allMatches(plain).length > 1) return null;
  return switch (double.tryParse(plain.replaceAll(',', '.'))) {
    final double value when value.isFinite && value >= 0 => value,
    _ => null,
  };
}

/// Whether [text] is something a body field can't take: not empty, and not a
/// number.
bool _bodyNumberInvalid(String text, String locale, BodyField field) {
  return text.trim().isNotEmpty && _parseBodyNumber(text, locale, field) == null;
}

/// One field of a body form: its name, the number with its unit, and under it
/// how it moved since last time and where a starting value came from.
class _BodyFieldInput extends StatelessWidget {
  final BodyField field;
  final TextEditingController controller;

  /// The last value given, in the stored unit: what the change is read from.
  final double? before;

  /// Where the starting value came from, when it wasn't the person.
  final String? source;

  final bool autofocus;

  /// A number shown as a hint in the empty field: what it was before, not
  /// written into it.
  final String? hint;

  const new({
    required this.field,
    required this.controller,
    this.before,
    this.source,
    this.autofocus = false,
    this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final unit = field.unit(l, preferences);

    // the field, its error and the lines under it read the text as it is
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final now = _parseBodyNumber(value.text, l.localeName, field);
        final lines = [
          if ((before, now) case (final double before, final double now))
            // the same as it reads, in the unit and to the places shown
            switch ((field.number(before, preferences, l), field.stored(now, preferences))) {
              (final was, final stored) when was == field.number(stored, preferences, l) => l.bodySameAsLast,
              (final was, final stored) => l.bodyChange(was, field.format(stored, preferences, l)),
            },
          ?source,
        ];
        return Column(
          crossAxisAlignment: .stretch,
          spacing: 4,
          children: [
            TextField(
              key: AppKeys.bodyField(field.key),
              controller: controller,
              autofocus: autofocus,
              keyboardType: const .numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              textInputAction: .next,
              decoration: InputDecoration(
                labelText: field.label(l),
                hintText: hint,
                errorText: switch (_bodyNumberInvalid(value.text, l.localeName, field)) {
                  true => l.bodyNotANumber,
                  false => null,
                },
                suffixText: switch (unit) {
                  '' => null,
                  final unit => unit,
                },
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (lines.isNotEmpty)
              Padding(
                padding: const .symmetric(horizontal: 12),
                child: Text(lines.join(' · '), style: quiet),
              ),
          ],
        );
      },
    );
  }
}

/// What a form's fields start as on [day], written as the person reads them.
Map<BodyField, ({_BodyStart start, String text, String? hint})> _bodyFormStarts(
  BuildContext context,
  List<BodyField> fields,
  DateTime day,
) {
  final starts = _bodyStarts(context, fields, day);
  final preferences = Preferences.of(context);
  final l = L.of(context);
  // only that day's own number is written in: an older one, logged or read
  // from the health store, is a hint, never saved unless written again
  return {
    for (final field in fields)
      field: switch (starts[field]!) {
        (value: final double value, source: _, onDay: true) => (
          start: starts[field]!,
          text: field.input(value, preferences, l),
          hint: null,
        ),
        (value: final double value, source: _, onDay: false) => (
          start: starts[field]!,
          text: '',
          hint: field.input(value, preferences, l),
        ),
        (value: null, source: _, onDay: _) => (start: starts[field]!, text: '', hint: null),
      },
  };
}

/// Whether a Body form keeps [field] as the person's own, [text] as it now
/// reads: written or changed there; or that day's own health reading kept as
/// it started, a weight or a measurement. A day's total so far, like today's
/// calories spent, is never frozen by an untouched form. One rule for the log
/// sheet and the check-in form.
bool _bodyKeeps(
  BodyField field,
  ({_BodyStart start, String text, String? hint})? start,
  String text, {
  required DateTime day,
}) {
  if (text != start?.text) return true;
  // today's total so far moves on; a past day's is whole
  final now = clock.now();
  final soFar = _dailyField(field) && day == DateTime(now.year, now.month, now.day);
  return switch (start?.start) {
    (value: _, source: String _, onDay: true) => !soFar,
    _ => false,
  };
}

/// Logs [fields] for a day, today unless [day] says otherwise. Each starts
/// where [_bodyStarts] says; Save keeps only what the person wrote or changed,
/// and a starting value from the health store they kept, so an untouched
/// field is never logged again. Picking another day starts every field over
/// from that day. No wider than a dialog on a tablet.
Future<void> _showBodyLog(
  BuildContext context, {
  required String title,
  required List<BodyField> fields,
  DateTime? day,
}) {
  final now = clock.now();
  final start = day ?? DateTime(now.year, now.month, now.day);
  // read once, from the page as it opens the sheet: never again from a page
  // that may be gone while the sheet is up
  final starts = _bodyFormStarts(context, fields, start);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    // health values, on the root navigator, outside the page's own redaction
    builder: (_) => RedactedInCapture(
      child: _BodyLog(title: title, fields: fields, day: start, starts: starts),
    ),
  );
}

class _BodyLog extends StatefulWidget {
  final String title;
  final List<BodyField> fields;
  final DateTime day;
  final Map<BodyField, ({_BodyStart start, String text, String? hint})> starts;

  const new({required this.title, required this.fields, required this.day, required this.starts});

  @override
  State<_BodyLog> createState() => _BodyLogState();
}

class _BodyLogState extends State<_BodyLog> {
  late final ValueNotifier<DateTime> _day;
  late final ValueNotifier<Map<BodyField, ({_BodyStart start, String text, String? hint})>> _starts;
  late final Map<BodyField, TextEditingController> _controllers;

  /// What each field showed of its day as the form started, by entry: the
  /// one a field emptied here removes, never one that opened since.
  late Map<BodyField, String?> _shown;
  final _saving = ValueNotifier(false);
  final _failed = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _day = ValueNotifier(widget.day);
    _starts = ValueNotifier(widget.starts);
    _shown = _shownOn(widget.day);
    _controllers = {
      for (final field in widget.fields) field: TextEditingController(text: widget.starts[field]?.text),
    };
  }

  @override
  void dispose() {
    _day.dispose();
    _starts.dispose();
    _saving.dispose();
    _failed.dispose();
    for (final each in _controllers.values) {
      each.dispose();
    }
    super.dispose();
  }

  Map<BodyField, String?> _shownOn(DateTime day) {
    final body = Body.of(context);
    return {
      for (final field in widget.fields)
        field: switch (_starts.value[field]?.text) {
          null || '' => null,
          _ => body.on(field, day)?.id,
        },
    };
  }

  /// Whether [field] is written or changed here.
  bool _changed(BodyField field) => _controllers[field]!.text != _starts.value[field]?.text;

  bool _saves(BodyField field) => _bodyKeeps(field, _starts.value[field], _controllers[field]!.text, day: _day.value);

  Future<void> _pickDay() async {
    final now = clock.now();
    final picked = await showAdaptiveDatePicker(
      context,
      initialDate: _day.value,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year, now.month, now.day),
      title: L.of(context).bodyDay,
    );
    // the same day again: what was typed stays
    if (picked == null || !mounted || picked == _day.value) return;
    // what that day says, not what the first day did
    final starts = _bodyFormStarts(context, widget.fields, picked);
    for (final MapEntry(key: field, value: controller) in _controllers.entries) {
      controller.text = starts[field]?.text ?? '';
    }
    _starts.value = starts;
    _shown = _shownOn(picked);
    _day.value = picked;
  }

  Future<void> _save() async {
    final preferences = Preferences.of(context);
    final locale = L.of(context).localeName;
    final body = Body.of(context);
    final starts = _starts.value;
    final day = _day.value;
    final values = {
      for (final MapEntry(key: field, value: controller) in _controllers.entries)
        if (_parseBodyNumber(controller.text, locale, field) case final double shown)
          if (_saves(field))
            field: switch (starts[field]) {
              (start: (value: final double value, source: _, onDay: _), text: _, hint: _) when !_changed(field) =>
                value,
              _ => field.stored(shown, preferences),
            },
    };
    // a field emptied of what it showed of that day: that value goes, and
    // only that one
    final emptied = [
      for (final MapEntry(key: field, value: controller) in _controllers.entries)
        if (controller.text.trim().isEmpty) ?_shown[field],
    ];
    final route = ModalRoute.of(context);
    final host = Navigator.of(context, rootNavigator: true).context;
    _saving.value = true;
    _failed.value = false;
    try {
      await body.logAll(day, values);
      for (final id in emptied) {
        await body.remove(id);
      }
      // what the device holds is worth a way back: the recovery key, once,
      // after the first save, as after a first message
      // this sheet, if it is still there, whatever is over it; never what is
      // under it
      if (mounted && route != null && route.isActive) Navigator.of(context).removeRoute(route);
      if (host.mounted && values.isNotEmpty) unawaited(offerRecoveryKey(host, onError: reportHealthFailure));
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      if (mounted) _failed.value = true;
    } finally {
      if (mounted) _saving.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final body = Body.of(context);

    return Padding(
      padding: .only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const .fromLTRB(16, 20, 16, 16),
        child: Column(
          key: AppKeys.bodyLog,
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            Semantics(header: true, child: Text(widget.title, style: textTheme.titleMedium)),
            // the day and what each number moved from on it, together
            ValueListenableBuilder<DateTime>(
              valueListenable: _day,
              builder: (context, day, _) => Column(
                crossAxisAlignment: .stretch,
                spacing: 12,
                children: [
                  ListTile(
                    contentPadding: .zero,
                    leading: const Icon(Icons.event_rounded),
                    title: Text(l.bodyDay),
                    trailing: Text(_bodyDayLabel(l, day), style: textTheme.bodyLarge),
                    onTap: _pickDay,
                  ),
                  for (final (index, field) in widget.fields.indexed)
                    _BodyFieldInput(
                      field: field,
                      controller: _controllers[field]!,
                      // a day's total says nothing of another day's
                      before: switch (field) {
                        KnownField(:final metric) when _bodyDaily(metric) => null,
                        _ => body.before(field, day)?.value,
                      },
                      source: _starts.value[field]?.start.source,
                      hint: _starts.value[field]?.hint,
                      autofocus: index == 0 && widget.fields.length == 1,
                    ),
                ],
              ),
            ),
            // in the sheet: a snack would go under it
            ValueListenableBuilder<bool>(
              valueListenable: _failed,
              builder: (context, failed, _) => switch (failed) {
                true => Text(
                  l.bodySaveFailed,
                  key: AppKeys.bodySaveFailed,
                  style: textTheme.bodyMedium?.copyWith(color: colorScheme.error),
                ),
                false => const SizedBox.shrink(),
              },
            ),
            ListenableBuilder(
              listenable: Listenable.merge([_saving, _starts, _day, ..._controllers.values]),
              builder: (context, _) => PrimaryButton.wide(
                key: AppKeys.bodySave,
                // something written or changed, and nothing that isn't a number
                onPressed: switch (_saving.value ||
                    !widget.fields.any(_saves) ||
                    _controllers.entries.any((each) => _bodyNumberInvalid(each.value.text, l.localeName, each.key))) {
                  true => null,
                  false => _save,
                },
                child: Center(child: Text(l.save)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
