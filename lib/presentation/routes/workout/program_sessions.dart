part of 'workout.dart';

/// A session joining a running program, and leaving it (#489): picked on the
/// program's page, or one tap from a template sitting in its folder.

extension on Templates {
  /// The folder [program]'s sessions are filed in, when they are: where a
  /// template that may join it is looked for first.
  String? programFolderOf(Program program) {
    return sessionsOf(program).map((session) => session.folderId).nonNulls.firstOrNull;
  }

  /// The user's templates that could join [program], those in its folder
  /// first: every one but its own sessions. One that is another program's
  /// session is among them, to be shown and not picked.
  List<Template> candidatesFor(Program program) {
    final folder = programFolderOf(program);
    final others = where((template) => !program.sessions.contains(template.id)).toList();
    return [
      ...others.where((template) => folder != null && template.folderId == folder),
      ...others.where((template) => folder == null || template.folderId != folder),
    ];
  }
}

/// Opens the one template picker over [program]'s page, its folder first,
/// and adds what is picked. Its own sessions aren't offered; another
/// program's session is greyed, with whose it is: a template is one program's
/// session at most.
Future<void> _pickSession(BuildContext context, Program program) async {
  final copy = L.of(context);
  final programs = Programs.of(context);
  final picked = await pickTemplate(
    context,
    title: copy.programAddSession,
    candidates: (templates) => templates.candidatesFor(program),
    taken: (template) => switch (template.programId) {
      final String id => switch (programs.lookup(id)) {
        final Program other => copy.programAddSessionTaken(other.name),
        null => null,
      },
      null => null,
    },
    keyOf: AppKeys.programSessionCandidate,
    firstFolder: Templates.of(context).programFolderOf(program),
  );
  if (picked != null && context.mounted) await _joinProgram(context, program, picked);
}

/// Adds [session] to [program], and gives its lifts their starting weights as
/// starting a program does: from the user's own sets, said in the notice, and
/// changed on the program's page. One with nothing to go on takes its weight
/// from its first session. Undo takes back all of it.
Future<void> _joinProgram(BuildContext context, Program program, Template session) async {
  final copy = L.of(context);
  final programs = Programs.of(context);
  final exercises = Exercises.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final before = programs.lookup(program.id!) ?? program;

  final joined = await programs.join(before, session);
  final seeded = await programs.seedBases(
    joined,
    setsOf: (id) async => switch (exercises.lookup(id)) {
      final Exercise exercise => [
        for (final act in await exercises.getExerciseHistory(exercise, pageSize: 10)) ...act,
      ],
      null => const <ExerciseSet>[],
    },
  );
  final name = _sessionName(copy, session);
  // the page under the picker may have been rebuilt by the join: the
  // messenger is held from before it, and only the units need the context
  final lifts = [
    if (context.mounted)
      for (final base in seeded)
        if (exercises.lookup(base.exerciseId) case final Exercise exercise)
          '${exercise.name} ${GrowthMeasure.of(context, exercise, joined.rules[base.exerciseId]).format(base.value)}',
  ];
  messenger
    ..clearSnackBars()
    ..snack(
      switch (lifts) {
        [] => copy.programSessionAdded(name, program.name),
        _ => copy.programSessionAddedSeeded(name, program.name, lifts.join(', ')),
      },
      duration: actionSnackDuration,
      action: SnackBarAction(
        label: copy.undo,
        onPressed: () async {
          for (final base in seeded) {
            await programs.deleteBase(base);
          }
          final current = programs.lookup(program.id!);
          if (current == null) return;
          final left = await programs.leave(current, session);
          // the rules and phases it brought, back as they were
          if (left.rules.length != before.rules.length || before.phases.isNotEmpty) {
            await programs.update(left.copyWith(rules: before.rules, phases: before.phases));
          }
        },
      ),
    );
}

/// Takes [session] out of [program], leaving it a plain template. Undo puts
/// it back as it was, joined when it first joined.
Future<void> _leaveProgram(BuildContext context, Program program, Template session) async {
  final copy = L.of(context);
  final programs = Programs.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final current = programs.lookup(program.id!) ?? program;
  final joined = current.joined[session.id];

  await programs.leave(current, session);
  messenger
    ..clearSnackBars()
    ..snack(
      copy.programSessionRemoved(_sessionName(copy, session), program.name),
      duration: actionSnackDuration,
      action: SnackBarAction(
        label: copy.undo,
        onPressed: () async {
          if (programs.lookup(program.id!) case final Program program) {
            await programs.join(program, session, at: joined);
          }
        },
      ),
    );
}
