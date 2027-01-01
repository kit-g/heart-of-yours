part of 'coaching.dart';

/// What a coach's invitation link opens (#553): who sent it, what accepting
/// means, and the answer. This page is Your coach's ask (`docs/opt-in.md`):
/// accepting is the yes; Not now, Block or closing the page is a no, owed the
/// one "you can turn this on in Settings" notice, unless Your coach was
/// already answered, by an earlier coach.
///
/// [fingerprint] is the link's fragment: the coach's key fingerprint, kept on
/// this device for #555 to check their keys against.
///
/// Keyed by its token where it is built: a second link opened over the first
/// is a new page, never the first one's preview answering for the second.
class InvitationPage extends StatefulWidget {
  final String token;
  final String? fingerprint;

  /// Leaves the page, however it was answered.
  final VoidCallback onDone;

  /// To making an account; the link is kept, and opens again once there is one.
  final VoidCallback onMakeAccount;

  const new({
    super.key,
    required this.token,
    this.fingerprint,
    required this.onDone,
    required this.onMakeAccount,
  });

  @override
  State<InvitationPage> createState() => _InvitationPageState();
}

class _InvitationPageState extends State<InvitationPage> {
  /// The preview, again on a retry.
  late final _preview = ValueNotifier(_read());

  /// What the person opens beyond the workouts logged from now on: nothing
  /// unless they say so.
  final _shares = ValueNotifier<Set<ConnectionShare>>(const {});

  /// An answer on its way, so a second tap doesn't send another.
  final _busy = ValueNotifier(false);

  /// The link stopped being good while the page was open.
  final _gone = ValueNotifier(false);

  /// The ask was on screen: closing the page is then an answer.
  var _asked = false;

  @override
  void dispose() {
    _preview.dispose();
    _shares.dispose();
    _busy.dispose();
    _gone.dispose();
    super.dispose();
  }

  /// A failure to read is reported, and shown as one: the link may well still
  /// be good, so the page never calls it dead for an outage.
  Future<InvitationPreview?> _read() {
    final coaching = Coaching.of(context);
    return coaching.preview(widget.token).catchError((Object error, StackTrace stacktrace) {
      coaching.onError?.call(error, stacktrace: stacktrace);
      throw error;
    });
  }

  /// A no to Your coach, when it is still the question: the one notice, and
  /// then the switch is the only way on. An earlier coach's yes stays a yes.
  ///
  /// [preferences] is read before whatever was awaited: the page may be gone
  /// by now, and the no is recorded all the same (#775).
  void _no(ScaffoldMessengerState messenger, L l, Preferences preferences) {
    switch (preferences.featureAnswer(.yourCoach)) {
      case .unasked || .pending:
        preferences.answerOffer(.yourCoach, yes: false);
        preferences.acknowledgeDeclineNotice(.yourCoach);
        messenger.snack(l.featureDeclinedNotice);
      case .on || .off:
        break;
    }
  }

  Future<void> _answer(Future<void> Function() answer) async {
    if (_busy.value) return;
    _busy.value = true;
    try {
      await answer();
    } finally {
      if (mounted) _busy.value = false;
    }
  }

  Future<void> _accept(String? name) {
    return _answer(() async {
      final messenger = ScaffoldMessenger.of(context);
      final l = L.of(context);
      final preferences = Preferences.of(context);
      try {
        final accepted = await Coaching.of(context).accept(widget.token, _shares.value);
        if (accepted.connection.connectionId case final String id) {
          if (name != null) await preferences.rememberCoachName(id, name);
          if (widget.fingerprint case final String fingerprint when fingerprint.isNotEmpty) {
            await preferences.rememberCoachFingerprint(id, fingerprint);
          }
        }
        // the ask's yes; the server turned it on in the account too
        preferences.answerOffer(.yourCoach, yes: true);
        messenger.snack(switch (name) {
          final String name => l.invitationAccepted(name),
          null => l.invitationAcceptedSomeone,
        });
        // after the yes, the OS's own ask (#567): what a coach sends, and
        // what they write, reaches a student by push
        if (mounted) await askForPushes(context);
        // a page that has gone has nowhere to leave from (#775)
        if (mounted) widget.onDone();
      } catch (error) {
        switch (error) {
          case ServerRefusal(code: 'invitation_gone'):
            _gone.value = true;
          case ServerRefusal(code: 'own_invitation'):
            messenger.snack(l.invitationOwn);
          default:
            messenger.snack(l.invitationFailed);
        }
      }
    });
  }

  Future<void> _decline() {
    return _answer(() async {
      final messenger = ScaffoldMessenger.of(context);
      final l = L.of(context);
      final preferences = Preferences.of(context);
      try {
        await Coaching.of(context).decline(widget.token);
        _no(messenger, l, preferences);
        if (mounted) widget.onDone();
      } catch (_) {
        messenger.snack(l.invitationFailed);
      }
    });
  }

  Future<void> _block() {
    return _answer(() async {
      final messenger = ScaffoldMessenger.of(context);
      final l = L.of(context);
      final preferences = Preferences.of(context);
      try {
        await Coaching.of(context).blockInviter(widget.token);
        messenger.snack(l.invitationBlocked);
        _no(messenger, l, preferences);
        if (mounted) widget.onDone();
      } catch (_) {
        messenger.snack(l.invitationFailed);
      }
    });
  }

  /// Closed with the ask on screen: a dismissal, which the contract reads as no.
  void _close() {
    if (_asked) _no(ScaffoldMessenger.of(context), L.of(context), Preferences.of(context));
    widget.onDone();
  }

  void _makeAccount() {
    Preferences.of(context).setPendingInvitation((token: widget.token, fingerprint: widget.fingerprint));
    widget.onMakeAccount();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: CloseButton(onPressed: _close),
        // said before the answer: what is being offered is still early
        actions: const [BetaTag(), SizedBox(width: 8)],
      ),
      body: Align(
        alignment: .topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: readableWidth),
          child: ValueListenableBuilder<Future<InvitationPreview?>>(
            valueListenable: _preview,
            builder: (context, preview, _) => FutureBuilder<InvitationPreview?>(
              future: preview,
              builder: (context, snapshot) {
                return ValueListenableBuilder<bool>(
                  valueListenable: _gone,
                  builder: (context, gone, _) {
                    return switch ((snapshot.connectionState, snapshot.hasError, snapshot.data, gone)) {
                      (.waiting, _, _, _) => const Center(child: CircularProgressIndicator()),
                      (_, true, _, _) => _Empty(
                        icon: Icons.cloud_off_rounded,
                        title: l.invitationLoadFailed,
                        body: l.invitationLoadFailedBody,
                        action: PrimaryButton.shrunk(
                          key: AppKeys.invitationRetry,
                          hitHeight: kMinInteractiveDimension,
                          onPressed: () => _preview.value = _read(),
                          child: Text(l.retry),
                        ),
                      ),
                      (_, false, InvitationPreview(good: true) && final preview, false) => _ask(context, preview),
                      _ => _Empty(icon: Icons.link_off_rounded, title: l.invitationGone, body: l.invitationGoneBody),
                    };
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _ask(BuildContext context, InvitationPreview preview) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final name = switch (preview.inviterName?.trim()) {
      final String name when name.isNotEmpty => name,
      _ => null,
    };
    final anonymous = Auth.watch(context).isAnonymous;
    _asked = true;

    Widget heading(String text) => Padding(
      padding: const .only(top: 24, bottom: 8),
      child: Text(text, style: textTheme.titleSmall?.copyWith(color: colorScheme.onSurfaceVariant)),
    );
    Widget line(IconData icon, String text) => Padding(
      padding: const .symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: .start,
        spacing: 12,
        children: [
          Icon(icon, size: 20, color: colorScheme.onSurfaceVariant),
          Expanded(child: Text(text, style: textTheme.bodyLarge)),
        ],
      ),
    );

    // the explanation scrolls, and the answers stay in reach under it
    return Column(
      key: AppKeys.invitationPage,
      children: [
        Expanded(
          child: ListView(
            padding: const .fromLTRB(16, 0, 16, 24),
            children: [
              Center(child: Avatar(remote: preview.inviterAvatar, radius: 40)),
              const SizedBox(height: 16),
              Text(
                switch (name) {
                  final String name => l.invitationFrom(name),
                  null => l.invitationFromSomeone,
                },
                style: textTheme.titleLarge,
                textAlign: .center,
              ),
              heading(l.invitationSees),
              line(Icons.fitness_center_rounded, l.invitationSeesWorkouts),
              line(Icons.event_repeat_rounded, l.invitationSeesProgram),
              line(Icons.redo_rounded, l.invitationSeesSkips),
              heading(l.invitationCan),
              line(Icons.edit_calendar_rounded, l.invitationCanPrograms),
              line(Icons.forum_outlined, l.invitationCanMessage),
              heading(l.invitationNever),
              // a check-in is health data the client sends: only where Body
              // runs, on and with its keys here
              line(
                Icons.visibility_off_outlined,
                bodyRuns(context, listen: true) ? l.invitationNeverListCheckIns : l.invitationNeverList,
              ),
              heading(l.invitationAlsoShare),
              ValueListenableBuilder<Set<ConnectionShare>>(
                valueListenable: _shares,
                builder: (context, shares, _) {
                  Widget share(ConnectionShare share, String title, Key key) => SwitchListTile(
                    key: key,
                    contentPadding: .zero,
                    title: Text(title),
                    value: shares.contains(share),
                    onChanged: (on) => _shares.value = switch (on) {
                      true => {...shares, share},
                      false => {...shares}..remove(share),
                    },
                  );
                  return Column(
                    children: [
                      share(.history, l.invitationShareHistory, AppKeys.invitationShareHistory),
                      share(.goals, l.invitationShareGoals, AppKeys.invitationShareGoals),
                    ],
                  );
                },
              ),
              Text(l.invitationSharesNote, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const .fromLTRB(16, 8, 16, 8),
            child: ValueListenableBuilder<bool>(
              valueListenable: _busy,
              builder: (context, busy, _) {
                return Column(
                  crossAxisAlignment: .stretch,
                  spacing: 8,
                  children: switch (anonymous) {
                    // coaching needs an account: the one way forward is to make one
                    true => [
                      Text(l.invitationNeedsAccount, style: textTheme.bodyMedium, textAlign: .center),
                      PrimaryButton.wide(
                        key: AppKeys.invitationMakeAccount,
                        margin: tallButtonPadding,
                        onPressed: _makeAccount,
                        child: Center(child: Text(l.invitationMakeAccount)),
                      ),
                    ],
                    false => [
                      PrimaryButton.wide(
                        key: AppKeys.invitationAccept,
                        margin: tallButtonPadding,
                        onPressed: switch (busy) {
                          true => null,
                          false => () => _accept(name),
                        },
                        child: Center(child: Text(l.invitationAccept)),
                      ),
                      PrimaryButton.wide(
                        key: AppKeys.invitationDecline,
                        backgroundColor: colorScheme.secondaryContainer,
                        margin: tallButtonPadding,
                        onPressed: switch (busy) {
                          true => null,
                          false => _decline,
                        },
                        child: Center(
                          child: Text(
                            l.invitationDecline,
                            style: switch (busy) {
                              true => null,
                              false => TextStyle(color: colorScheme.onSecondaryContainer),
                            },
                          ),
                        ),
                      ),
                      QuietButton(
                        key: AppKeys.invitationBlock,
                        danger: true,
                        plain: true,
                        onPressed: switch (busy) {
                          true => null,
                          false => _block,
                        },
                        child: Text(l.invitationBlock),
                      ),
                    ],
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
