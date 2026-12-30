part of 'body.dart';

/// Where a field's number starts in a form: the value, and, when it came from
/// the health store rather than the person, where and how old.
typedef BodyStart = ({double? value, String? source});

/// Where each of [fields] starts on [day]: what that day already says; else,
/// for the two numbers Apple Health and Health Connect hold, a reading there
/// newer than anything logged here, saying where it came from; else the last
/// value given.
///
/// A health reading is only ever a starting value in a form the person sees,
/// and nothing is kept or sent until they save it
/// (`docs/2026-09-05.health-data.md`, rule 1).
Map<BodyField, BodyStart> bodyStarts(BuildContext context, List<BodyField> fields, DateTime day) {
  final body = Body.of(context);
  final health = Health.of(context);
  final l = L.of(context);
  final platform = Theme.of(context).platform;

  BodyStart start(BodyField field) {
    if (body.on(field, day) case final BodyValue logged) return (value: logged.value, source: null);
    final latest = body.latest(field);
    final reading = switch (field) {
      // the latest weighing, however old: a weight holds from one to the next
      KnownField(metric: .bodyWeight) => health[.bodyMass].lastOrNull,
      // the day's own total: yesterday's says nothing of today
      KnownField(metric: .activeEnergy) =>
        health[.activeEnergy].where((each) => bodyDay(each.day) == bodyDay(day)).lastOrNull,
      _ => null,
    };
    return switch ((reading, latest)) {
      ((:final day, :final value), final latest) when latest == null || day.isAfter(latest.day) => (
        value: value,
        source: bodyFromHealth(l, platform, day),
      ),
      (_, final BodyValue latest) => (value: latest.value, source: null),
      (_, null) => (value: null, source: null),
    };
  }

  return {for (final field in fields) field: start(field)};
}

/// A number as typed, in the person's locale: a comma or a point for the
/// decimals. Null for nothing, or nothing that reads as a number.
double? parseBodyNumber(String text) {
  final trimmed = text.trim().replaceAll(',', '.');
  if (trimmed.isEmpty) return null;
  return switch (double.tryParse(trimmed)) {
    final double value when value.isFinite && value >= 0 => value,
    _ => null,
  };
}

/// One field of a body form: its name, the number with its unit, and under it
/// how it moved since last time and where a starting value came from.
class BodyFieldInput extends StatelessWidget {
  final BodyField field;
  final TextEditingController controller;

  /// The last value given, in the stored unit: what the change is read from.
  final double? before;

  /// Where the starting value came from, when it wasn't the person.
  final String? source;

  final bool autofocus;

  const new({
    super.key,
    required this.field,
    required this.controller,
    this.before,
    this.source,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final unit = field.unit(l, preferences);

    return Column(
      crossAxisAlignment: .stretch,
      spacing: 4,
      children: [
        TextField(
          key: AppKeys.bodyField(field.key),
          controller: controller,
          autofocus: autofocus,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
          textInputAction: .next,
          decoration: InputDecoration(
            labelText: field.label(l),
            suffixText: switch (unit) {
              '' => null,
              final unit => unit,
            },
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            final now = parseBodyNumber(value.text);
            final lines = [
              if ((before, now) case (final double before, final double now))
                switch (field.stored(now, preferences)) {
                  final stored when (stored - before).abs() < .005 => l.bodySameAsLast,
                  final stored => l.bodyChange(
                    field.number(before, preferences, l),
                    field.format(stored, preferences, l),
                  ),
                },
              ?source,
            ];
            return switch (lines) {
              [] => const SizedBox.shrink(),
              _ => Padding(
                padding: const .symmetric(horizontal: 12),
                child: Text(lines.join(' · '), style: quiet),
              ),
            };
          },
        ),
      ],
    );
  }
}

/// Logs [fields] for a day, today unless [day] says otherwise: each starts
/// where [bodyStarts] says, and Save keeps every field with a number in it.
/// No wider than a dialog on a tablet.
Future<void> showBodyLog(
  BuildContext context, {
  required String title,
  required List<BodyField> fields,
  DateTime? day,
}) {
  final now = DateTime.now();
  final start = day ?? DateTime(now.year, now.month, now.day);
  final starts = bodyStarts(context, fields, start);
  final preferences = Preferences.of(context);
  final l = L.of(context);
  final texts = {
    for (final field in fields)
      field: switch (starts[field]?.value) {
        final double value => field.number(value, preferences, l),
        null => '',
      },
  };
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _BodyLog(title: title, fields: fields, day: start, starts: starts, texts: texts),
  );
}

class _BodyLog extends StatefulWidget {
  final String title;
  final List<BodyField> fields;
  final DateTime day;
  final Map<BodyField, BodyStart> starts;

  /// What each field starts as, written as the person reads it.
  final Map<BodyField, String> texts;

  const new({required this.title, required this.fields, required this.day, required this.starts, required this.texts});

  @override
  State<_BodyLog> createState() => _BodyLogState();
}

class _BodyLogState extends State<_BodyLog> {
  late final ValueNotifier<DateTime> _day;
  late final Map<BodyField, TextEditingController> _controllers;
  final _saving = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _day = ValueNotifier(widget.day);
    _controllers = {
      for (final field in widget.fields) field: TextEditingController(text: widget.texts[field]),
    };
  }

  @override
  void dispose() {
    _day.dispose();
    _saving.dispose();
    for (final each in _controllers.values) {
      each.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await showAdaptiveDatePicker(
      context,
      initialDate: _day.value,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year, now.month, now.day),
      title: L.of(context).bodyDay,
    );
    if (picked != null) _day.value = picked;
  }

  Future<void> _save() async {
    final preferences = Preferences.of(context);
    final values = {
      for (final MapEntry(key: field, value: controller) in _controllers.entries)
        if (parseBodyNumber(controller.text) case final double shown) field: field.stored(shown, preferences),
    };
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).bodySaveFailed;
    _saving.value = true;
    try {
      await Body.of(context).logAll(_day.value, values);
      navigator.pop();
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    } finally {
      if (mounted) _saving.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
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
                    trailing: Text(bodyDayLabel(l, day), style: textTheme.bodyLarge),
                    onTap: _pickDay,
                  ),
                  for (final (index, field) in widget.fields.indexed)
                    BodyFieldInput(
                      field: field,
                      controller: _controllers[field]!,
                      before: body.before(field, day)?.value,
                      source: widget.starts[field]?.source,
                      autofocus: index == 0 && widget.fields.length == 1,
                    ),
                ],
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _saving,
              builder: (context, saving, _) => PrimaryButton.wide(
                key: AppKeys.bodySave,
                onPressed: switch (saving) {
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
