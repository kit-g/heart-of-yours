import 'dart:async';

import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter/services.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/menu.dart' show MenuValue;
import 'package:heart/presentation/widgets/exercises/movement_copy.dart';
import 'package:heart/presentation/widgets/exercises/muscle_picker.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/selection_controls.dart';
import 'package:heart_api/heart_api.dart' show ExerciseNameTaken;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

// A name is display copy in any script, with the punctuation real names carry
// ("T-bar row", "Farmer's walk", "Жим лёжа"): only control characters, such
// as a pasted tab or line break, stay out (#527).
final _formatter = FilteringTextInputFormatter.deny(RegExp(r'\p{Cc}', unicode: true));

// the server's limit on a name, created or renamed (heart-api#429)
final _length = _CodeUnits(200);

// and on instructions (#621), which keep their line breaks and tabs but no
// other control character: the database refuses a NUL
final _instructionsLength = _CodeUnits(10000);
final _instructionsFormatter = FilteringTextInputFormatter.deny(RegExp(r'[\x00-\x08\x0B-\x1F\x7F]'));

/// A length limit counted the way the server counts it: UTF-16 code units,
/// not the characters [LengthLimitingTextInputFormatter] counts, so an emoji
/// can't take a text over the server's limit while it looks under the field's.
class _CodeUnits extends TextInputFormatter {
  final int max;

  new(this.max);

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    return newValue.text.length <= max ? newValue : oldValue;
  }
}

/// Whether [written] would remove [editable]'s instructions from an account,
/// which can't be done yet: the server keeps instructions an edit leaves out
/// and refuses empty ones, so a removal would come back on the next sync.
/// Until it can (heart-api#443), the dialog says so rather than pretend.
bool _removesFromAccount(BuildContext context, Exercise? editable, String? written) {
  // the account last: only a removal needs to know of one
  return written == null && _written(editable?.instructions) != null && RemoteAccess.of(context).account;
}

/// Instructions as stored: trimmed, and blank is none (#621).
String? _written(String? text) {
  final trimmed = text?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// A name as a library search would hear it: letters and digits only, any
/// case — "Farmer's walk" and "Farmer's Walk" are one name.
String _nameKey(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

// a pattern's label runs to "Trunk Lateral Rotation"; 56pt steps (the popup's)
const _patternMenuWidth = 280.0;

/// Edits [exercise], the user's own, in the dialog, and answers as
/// [showNewExerciseDialog] does.
///
/// Templates (and a program's sessions, which are templates) and workouts,
/// the one in progress among them, each hold the copy of an exercise they
/// were built with. After an edit to what they show of it (its name above
/// all, #616; its category and target too; how its weight counts toward
/// volume, #624) they read the mirror again, which
/// takes those from the exercise's row: History, the Live Activity and the
/// watches follow from those.
Future<Exercise?> showEditExerciseDialog(BuildContext context, Exercise exercise) async {
  final before = Exercises.of(context).lookup(exercise.id) ?? exercise;
  final (templates, workouts) = (Templates.of(context), Workouts.of(context));
  final saved = await showNewExerciseDialog(context, editable: exercise);
  if (saved case final Exercise edited
      when edited.name != before.name ||
          edited.category != before.category ||
          edited.target != before.target ||
          // how its weight counts, which every volume reads off the copy (#624)
          edited.implementCount != before.implementCount ||
          edited.oneSided != before.oneSided) {
    unawaited(templates.reread());
    unawaited(workouts.reread(edited.id, active: true));
  }
  return saved;
}

/// Creates an exercise, or edits [editable], and answers with the one saved:
/// null when the dialog was closed or the save failed. [name] fills in a new
/// exercise's name, such as a search that found nothing (#529).
Future<Exercise?> showNewExerciseDialog(BuildContext context, {Exercise? editable, String? name}) {
  // the current copy, not the one the caller holds: a page opened before an
  // edit still has the old name, and saving from it would put that back
  final current = switch (editable) {
    Exercise given => Exercises.of(context).lookup(given.id) ?? given,
    null => null,
  };
  return _showDialog(context, editable: current, name: name);
}

/// Whether another of the account's own exercises, archived ones included,
/// already goes by [typed], as the server matches names: case aside. It
/// refuses such a rename, and numbers such a create, so the dialog says so
/// before Save does (#616, #917). [editable] is the one being edited, none
/// for a create.
bool _ownNameTaken(Exercises exercises, Exercise? editable, String typed) {
  final wanted = typed.toLowerCase();
  return [...exercises, ...exercises.archived].any(
    (each) => each.isMine && each.id != editable?.id && each.name.trim().toLowerCase() == wanted,
  );
}

Future<Exercise?> _showDialog(BuildContext context, {Exercise? editable, String? name}) {
  final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
  final L(:createNewExercise, :save, name: nameCopy, category: categoryCopy, target: targetCopy) = L.of(context);
  final category = ValueNotifier<Category?>(editable?.category);
  final target = ValueNotifier<Target?>(editable?.target);
  // one of the library's patterns, or none: optional, and never asked twice
  // (#343)
  final pattern = ValueNotifier<String?>(editable?.movement.groups.firstOrNull);
  final patternKey = GlobalKey();
  // how its weight counts toward volume (#624): a weight in each hand, and
  // one side at a time
  final paired = ValueNotifier((editable?.implementCount ?? 1) > 1);
  final oneSided = ValueNotifier(editable?.oneSided ?? false);
  // tagged on the body atlas, so the muscle map counts its sets (#176)
  final initialRoles = rolesOf(editable?.muscles ?? MuscleTagging.empty());
  final roles = ValueNotifier(initialRoles);
  final loading = ValueNotifier(false);
  // an own exercise is renamable: its id is the identity, the name only copy
  // (#616); the library's names are the library's
  final renamable = editable?.isMine ?? true;
  final nameController = TextEditingController(text: editable?.name ?? name);
  // the server's 409, for a name taken since the dialog checked; cleared by
  // the next keystroke
  final refused = ValueNotifier(false);
  nameController.addListener(() => refused.value = false);
  // why the last save failed, said in the dialog, which stays for another
  // try: over a picker a snack is drawn on the page under both, out of sight
  final failure = ValueNotifier<String?>(null);
  // the user's own words on how it's done, shown on the About tab as written,
  // in every language (#621)
  final instructionsController = TextEditingController(text: editable?.instructions);
  return showDialog<Exercise>(
    barrierDismissible: true,
    context: context,
    builder: (context) {
      // A save in flight holds the dialog open: closing it under the save left
      // the save's own pop to take whatever sat beneath — on Android, the
      // shell's page — and the next Back crashed the router (#607).
      return ValueListenableBuilder<bool>(
        valueListenable: loading,
        builder: (context, saving, child) => PopScope(canPop: !saving, child: child!),
        child: Center(
          // clear of the keyboard, so the body below scrolls rather than hides
          child: Padding(
            padding: MediaQuery.viewInsetsOf(context) + const EdgeInsets.symmetric(vertical: 24),
            child: ConstrainedBox(
              // the width needs bounding or the card takes the whole screen
              constraints: const BoxConstraints(maxWidth: dialogWidth),
              child: Card(
                // shrink-wraps while it fits; past that the header with Save
                // stays put and the ten targets and ten categories scroll
                child: Column(
                  mainAxisSize: .min,
                  crossAxisAlignment: .start,
                  children: [
                    // Close, the title, Save. The title takes what the two
                    // leave and wraps; where even its longest word has no
                    // room there (large text, a 320pt phone), it goes on a
                    // line of its own under them. Side by side at their own
                    // widths the three ran off the card (#853). Its text follows
                    // the reader as far as a pinned header's does and no
                    // further: it stays put over the form, and at the largest
                    // sizes it would leave the form no room.
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: FixedHeightHeaderDelegate.pinnedTextScale,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final title = switch (editable) {
                            Exercise _ => L.of(context).editOwnExercise,
                            null => createNewExercise,
                          };
                          // what Close's target and Save leave: its label, the
                          // button's own padding and the 8 either side of it
                          final beside =
                              constraints.maxWidth -
                              kMinInteractiveDimension -
                              lineWidth(context, save) -
                              primaryButtonPadding.horizontal -
                              16;
                          final fits = title
                              .split(' ')
                              .every((word) => lineWidth(context, word, style: textTheme.titleMedium) <= beside);
                          // said first, wherever it is drawn: under the two
                          // buttons a reader would otherwise hear Close and
                          // Save before learning what they close and save
                          final heading = Semantics(
                            header: true,
                            container: true,
                            sortKey: const OrdinalSortKey(0),
                            child: Text(title, style: textTheme.titleMedium, textAlign: .center),
                          );
                          return Column(
                            mainAxisSize: .min,
                            crossAxisAlignment: .stretch,
                            children: [
                              Row(
                                children: [
                                  Semantics(
                                    container: true,
                                    sortKey: const OrdinalSortKey(1),
                                    child: IconButton(
                                      tooltip: L.of(context).close,
                                      // maybe: it asks the dialog's PopScope, which says no mid-save
                                      onPressed: () => Navigator.of(context, rootNavigator: true).maybePop(),
                                      icon: const Icon(Icons.close_rounded),
                                    ),
                                  ),
                                  Expanded(
                                    child: switch (fits) {
                                      true => heading,
                                      false => const SizedBox.shrink(),
                                    },
                                  ),
                                  Semantics(
                                    container: true,
                                    sortKey: const OrdinalSortKey(2),
                                    child: Padding(
                                      padding: const .symmetric(horizontal: 8),
                                      child: ListenableBuilder(
                                        listenable: Listenable.merge([
                                          loading,
                                          target,
                                          category,
                                          pattern,
                                          paired,
                                          oneSided,
                                          roles,
                                          nameController,
                                          instructionsController,
                                        ]),
                                        builder: (_, _) {
                                          final (l, t, c, p, r, n) = (
                                            loading.value,
                                            target.value,
                                            category.value,
                                            pattern.value,
                                            roles.value,
                                            nameController.value,
                                          );
                                          final retagged = !sameRoles(r, initialRoles);
                                          final typed = n.text.trim();
                                          final written = _written(instructionsController.text);
                                          // a category that counts no volume has neither
                                          // switch, so it carries neither answer; a count
                                          // the switch cannot say (three, from elsewhere)
                                          // stays until the switch is flipped
                                          final counted = _countsVolume(c);
                                          final implementCount = switch ((
                                            counted,
                                            paired.value,
                                            editable?.implementCount,
                                          )) {
                                            (false, _, _) => 1,
                                            (true, true, final int held) when held > 1 => held,
                                            (true, true, _) => 2,
                                            (true, false, _) => 1,
                                          };
                                          final sided = counted && oneSided.value;
                                          final enough = switch (editable) {
                                            Exercise e =>
                                              t != null &&
                                                  c != null &&
                                                  typed.isNotEmpty &&
                                                  !_ownNameTaken(Exercises.of(context), e, typed) &&
                                                  (typed != e.name.trim() ||
                                                      e.target != t ||
                                                      e.category != c ||
                                                      e.movement.groups.firstOrNull != p ||
                                                      e.implementCount != implementCount ||
                                                      e.oneSided != sided ||
                                                      (written != _written(e.instructions) &&
                                                          !_removesFromAccount(context, e, written)) ||
                                                      retagged),
                                            null =>
                                              t != null &&
                                                  c != null &&
                                                  typed.isNotEmpty &&
                                                  !_ownNameTaken(Exercises.of(context), null, typed),
                                          };
                                          final movement = _withPattern(editable?.movement ?? Movement.empty(), p);
                                          return PrimaryButton.shrunk(
                                            onPressed: switch ((enough, l)) {
                                              (_, true) => null,
                                              (false, false) => null,
                                              (true, false) => () async {
                                                if (c != null && t != null) {
                                                  final root = Navigator.of(context, rootNavigator: true);
                                                  final route = ModalRoute.of<Exercise>(context);
                                                  Exercise? saved;
                                                  // a save that failed stays open, saying why: a name
                                                  // already taken on its field, the fix a keystroke
                                                  // away; anything else above the form, to try again
                                                  var close = true;
                                                  try {
                                                    loading.value = true;
                                                    failure.value = null;
                                                    if (editable == null) {
                                                      final n = nameController.text.trim();
                                                      final exercise = Exercise(
                                                        name: n,
                                                        category: c,
                                                        target: t,
                                                        isMine: true,
                                                        movement: movement,
                                                        tags: taggingOf(r),
                                                        instructions: written,
                                                        implementCount: implementCount,
                                                        oneSided: sided,
                                                      );
                                                      await Exercises.of(context).makeExercise(exercise);
                                                      saved = exercise;
                                                    } else {
                                                      // a stored name padded with whitespace is not a rename
                                                      final named = switch (typed == editable.name.trim()) {
                                                        true => editable,
                                                        false => editable.renamed(typed),
                                                      };
                                                      final kept = written == _written(editable.instructions);
                                                      final described = kept ? named : named.withInstructions(written);
                                                      final edited = described.copyWith(
                                                        category: c,
                                                        target: t,
                                                        movement: movement,
                                                        // untouched, the tagging stays exactly as it was
                                                        tags: retagged ? taggingOf(r) : null,
                                                        implementCount: implementCount,
                                                        oneSided: sided,
                                                      );
                                                      await Exercises.of(context).editExercise(edited);
                                                      saved = edited;
                                                    }
                                                    loading.value = false;
                                                  } on ExerciseNameTaken {
                                                    close = false;
                                                    refused.value = true;
                                                  } on ArgumentError catch (e) {
                                                    close = false;
                                                    failure.value = '${e.message}';
                                                  } catch (e) {
                                                    close = false;
                                                    failure.value = '$e';
                                                  } finally {
                                                    loading.value = false;
                                                    // this dialog's route and nothing else: a bare pop
                                                    // takes whatever is on top by then
                                                    switch (route) {
                                                      case _ when !close:
                                                        break;
                                                      case ModalRoute<Exercise>(isCurrent: true):
                                                        root.pop(saved);
                                                      case final ModalRoute<Exercise> route when route.isActive:
                                                        root.removeRoute(route, saved);
                                                      default:
                                                        break;
                                                    }
                                                  }
                                                }
                                              },
                                            },
                                            child: Text(save),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (!fits) Padding(padding: const .symmetric(horizontal: 16), child: heading),
                            ],
                          );
                        },
                      ),
                    ),
                    ValueListenableBuilder<String?>(
                      valueListenable: failure,
                      builder: (_, failed, _) => switch (failed) {
                        final String failed => Padding(
                          padding: const .symmetric(horizontal: 16),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              failed,
                              key: AppKeys.newExerciseFailure,
                              style: textTheme.bodySmall?.copyWith(color: colorScheme.error),
                            ),
                          ),
                        ),
                        null => const SizedBox.shrink(),
                      },
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16.0),
                        child: Column(
                          spacing: 12,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              nameCopy,
                              style: textTheme.titleMedium,
                            ),
                            if (renamable)
                              ListenableBuilder(
                                listenable: Listenable.merge([nameController, refused]),
                                builder: (context, _) {
                                  final taken = _ownNameTaken(
                                    Exercises.of(context),
                                    editable,
                                    nameController.text.trim(),
                                  );
                                  return TextField(
                                    key: AppKeys.newExerciseName,
                                    controller: nameController,
                                    inputFormatters: [_formatter, _length],
                                    selectionControls: context.platformSpecificSelectionControls(),
                                    decoration: InputDecoration(
                                      errorText: taken || refused.value ? L.of(context).exerciseNameTaken : null,
                                    ),
                                  );
                                },
                              ),
                            // the same name in the library, told apart only by case
                            // or punctuation: said, not refused, since a machine at
                            // one gym can share a name with the library's (#529)
                            if (renamable)
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: nameController,
                                builder: (context, value, _) {
                                  final key = _nameKey(value.text);
                                  final twin = switch (key.isEmpty) {
                                    true => null,
                                    false =>
                                      Exercises.of(
                                            context,
                                          )
                                          .where((each) => each.id != editable?.id && _nameKey(each.name) == key)
                                          .firstOrNull,
                                  };
                                  return switch (twin) {
                                    Exercise twin => Text(
                                      L.of(context).exerciseAlreadyInLibrary(twin.name),
                                      style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                                    ),
                                    null => const SizedBox.shrink(),
                                  };
                                },
                              )
                            else
                              Center(
                                child: Text(
                                  nameController.text,
                                  style: textTheme.titleLarge,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            Text(
                              targetCopy,
                              style: textTheme.titleMedium,
                            ),
                            SizedBox(
                              width: double.infinity,
                              child: ValueListenableBuilder<Target?>(
                                valueListenable: target,
                                builder: (context, selected, child) {
                                  return Wrap(
                                    spacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      ...Target.values.map(
                                        (each) {
                                          return InputChip(
                                            // a label, not a shape: unlike category, it decides
                                            // no column a set is logged in, so an own exercise
                                            // can change it as freely as its name (#616)
                                            isEnabled: renamable,
                                            selected: each == selected,
                                            onSelected: (selected) {
                                              HapticFeedback.mediumImpact();
                                              target.value = selected ? each : null;
                                            },
                                            label: Text(each.label(L.of(context))),
                                          );
                                        },
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                            Text(
                              categoryCopy,
                              style: textTheme.titleMedium,
                            ),
                            SizedBox(
                              width: double.infinity,
                              child: ValueListenableBuilder<Category?>(
                                valueListenable: category,
                                builder: (context, selected, child) {
                                  return Wrap(
                                    spacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      ...Category.values.map(
                                        (each) {
                                          return InputChip(
                                            isEnabled: switch (editable) {
                                              null => true,
                                              Exercise() => selected?.canSwitchTo(each) ?? true,
                                            },
                                            selected: each == selected,
                                            onSelected: (selected) {
                                              HapticFeedback.mediumImpact();
                                              category.value = selected ? each : null;
                                            },
                                            label: Text(each.label(L.of(context))),
                                          );
                                        },
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                            // how the weight counts toward volume (#624): the
                            // user's to say of their own, and only where a
                            // weight is lifted for reps
                            if (renamable)
                              ListenableBuilder(
                                listenable: Listenable.merge([category, paired, oneSided]),
                                builder: (context, _) {
                                  final l = L.of(context);
                                  if (!_countsVolume(category.value)) return const SizedBox.shrink();
                                  return Column(
                                    children: [
                                      _CountSwitch(
                                        key: AppKeys.newExerciseWeightInEachHand,
                                        title: l.exerciseWeightInEachHand,
                                        hint: l.exerciseWeightInEachHandHint,
                                        value: paired.value,
                                        onChanged: (on) => paired.value = on,
                                      ),
                                      _CountSwitch(
                                        key: AppKeys.newExerciseOneSided,
                                        title: l.exerciseOneSideAtATime,
                                        hint: l.exerciseOneSideAtATimeHint,
                                        value: oneSided.value,
                                        onChanged: (on) => oneSided.value = on,
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ValueListenableBuilder<String?>(
                              valueListenable: pattern,
                              builder: (context, selected, _) {
                                final l = L.of(context);
                                return ListTile(
                                  key: AppKeys.newExercisePattern,
                                  contentPadding: .zero,
                                  title: Text(l.exercisePattern, style: textTheme.titleMedium),
                                  // the menu hangs off the value, not the row's far-left edge
                                  trailing: MenuValue(_patternLabel(selected, l), key: patternKey),
                                  onTap: () => _pickPattern(context, patternKey, pattern),
                                );
                              },
                            ),
                            MusclePicker(roles: roles),
                            // the user's words, so only on what is the user's
                            if (renamable)
                              ListenableBuilder(
                                listenable: instructionsController,
                                builder: (context, _) {
                                  final kept = _removesFromAccount(
                                    context,
                                    editable,
                                    _written(instructionsController.text),
                                  );
                                  return TextField(
                                    key: AppKeys.newExerciseInstructions,
                                    controller: instructionsController,
                                    minLines: 3,
                                    maxLines: 8,
                                    keyboardType: .multiline,
                                    textCapitalization: .sentences,
                                    inputFormatters: [_instructionsFormatter, _instructionsLength],
                                    selectionControls: context.platformSpecificSelectionControls(),
                                    decoration: InputDecoration(
                                      labelText: L.of(context).exerciseInstructions,
                                      hintText: L.of(context).exerciseInstructionsHint,
                                      helperText: kept ? L.of(context).exerciseInstructionsKept : null,
                                      alignLabelWithHint: true,
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// One of the two switches for how an own exercise's weight counts (#624):
/// its words with the switch beside them, as any Settings row. Where a word
/// of them has no room beside the switch (the largest text on a narrow
/// phone, in a language of long words), the switch goes under the words,
/// which then have the whole card to wrap in.
class _CountSwitch extends StatelessWidget {
  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  const new({
    super.key,
    required this.title,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  // the adaptive switch at its widest (Material's 52 + its 8 of touch slop)
  // and the tile's own gap before it
  static const _switchRoom = 60.0 + 16.0;

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final beside = constraints.maxWidth - _switchRoom;
        final fits = [
          (title, textTheme.titleMedium),
          (hint, textTheme.bodyMedium),
        ].every((line) => line.$1.split(' ').every((word) => lineWidth(context, word, style: line.$2) <= beside));
        return switch (fits) {
          true => SwitchListTile.adaptive(
            contentPadding: .zero,
            title: Text(title, style: textTheme.titleMedium),
            subtitle: Text(hint),
            value: value,
            onChanged: onChanged,
          ),
          false => MergeSemantics(
            child: InkWell(
              onTap: () => onChanged(!value),
              child: Padding(
                padding: const .symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: .stretch,
                  children: [
                    Text(title, style: textTheme.titleMedium),
                    Text(hint, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Switch.adaptive(value: value, onChanged: onChanged),
                    ),
                  ],
                ),
              ),
            ),
          ),
        };
      },
    );
  }
}

/// Whether a set of [category] has volume, weight times reps: where how the
/// weight counts is worth asking. As `ExerciseSet.volume` has it.
bool _countsVolume(Category? category) {
  return switch (category) {
    .barbell || .dumbbell || .machine || .weightedBodyWeight => true,
    .assistedBodyWeight || .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration || null => false,
  };
}

String _patternLabel(String? pattern, L l) {
  return switch (pattern) {
    String key => PatternFilter(key).label(l),
    null => l.exercisePatternNone,
  };
}

/// The library's patterns, most used first as in the filter sheet, under
/// "None": the same keys and the same labels the filters show (#343).
Future<void> _pickPattern(BuildContext context, GlobalKey key, ValueNotifier<String?> pattern) {
  final l = L.of(context);
  HapticFeedback.selectionClick();
  final (:position, :constraints) = menuUnderValue(context, key, width: _patternMenuWidth);
  return showMenu<void>(
    context: context,
    position: position,
    constraints: constraints,
    items: [
      for (final each in <String?>[null, ...Exercises.of(context).patterns])
        PopupMenuItem<void>(
          key: AppKeys.newExercisePatternOption(each),
          // on the item, not the menu's result: a dismissed menu and "None"
          // would both come back as null
          onTap: () => pattern.value = each,
          child: Text(_patternLabel(each, l)),
        ),
    ],
  );
}

/// [movement] with [pattern] as its first group, the one this dialog asks
/// about: the same movement when the answer didn't change, and otherwise
/// only that group swapped — the other groups and the load attributes are
/// facts the dialog never showed, so it keeps them.
Movement _withPattern(Movement movement, String? pattern) {
  if (movement.groups.firstOrNull == pattern) return movement;
  final rest = movement.groups.skip(1).where((group) => group != pattern);
  return Movement.fromJson({
    ...movement.toMap(),
    'groups': [?pattern, ...rest],
  });
}
