import 'package:feedback/feedback.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/core/env/sentry.dart' show reportToSentry;
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where a person writes to the people who make the app.
const _address = 'info@heart-of.me';

/// What the tag takes beside a title: its target, and the gap before it.
const _tagWidth = kMinInteractiveDimension;
const _tagGap = 4.0;

/// "Beta" beside what is still early, coaching and all around it. Tapped, it
/// says so in a sentence and takes what the person has to say about it.
///
/// [BetaTag.mark] is the word alone, for a row that already answers taps of
/// its own.
class BetaTag extends StatelessWidget {
  final bool _answers;

  const new({super.key}) : _answers = true;

  const new mark({super.key}) : _answers = false;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final mark = DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.tertiaryContainer,
        borderRadius: const .all(.circular(4)),
      ),
      child: Padding(
        padding: const .symmetric(horizontal: 6, vertical: 2),
        // a mark beside a title, which grows with the text: held to half
        // again, so the title it marks keeps the room
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.5,
          child: Text(
            l.beta,
            maxLines: 1,
            softWrap: false,
            style: textTheme.labelSmall?.copyWith(color: colorScheme.onTertiaryContainer),
          ),
        ),
      ),
    );
    return switch (_answers) {
      false => mark,
      // a control of its own to a screen reader, never part of the title it
      // sits beside
      true => Semantics(
        container: true,
        button: true,
        child: Tooltip(
          message: l.betaTitle,
          child: InkWell(
            key: AppKeys.betaTag,
            customBorder: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
            onTap: () => showBeta(context),
            child: ConstrainedBox(
              // drawn small, answering over a full target
              constraints: const BoxConstraints(minWidth: _tagWidth, minHeight: kMinInteractiveDimension),
              child: Center(widthFactor: 1, heightFactor: 1, child: mark),
            ),
          ),
        ),
      ),
    };
  }
}

/// A page's title with the [BetaTag] after it, where both fit: the title is
/// never cut short to make room for the tag.
class BetaTitle extends StatelessWidget {
  final String title;

  const new(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final fits = lineWidth(context, title) + _tagGap + _tagWidth <= constraints.maxWidth;
        return Row(
          mainAxisSize: .min,
          spacing: _tagGap,
          children: [
            Flexible(child: Text(title, maxLines: 1, overflow: .ellipsis)),
            if (fits) const BetaTag(),
          ],
        );
      },
    );
  }
}

/// What beta means here, and the two ways to say something about it: the
/// app's own feedback, where it runs, and a letter.
///
/// All that outlives the dialog is taken from [context] before it opens: what
/// opened it may be gone by the time it is answered.
Future<void> showBeta(BuildContext context) {
  final l = L.of(context);
  final feedback = feedbackOpener(context);
  final messenger = ScaffoldMessenger.of(context);
  Future<void> write() async {
    final opened = await launchUrl(
      Uri(scheme: 'mailto', path: _address),
      mode: .externalApplication,
    ).catchError((Object _) => false);
    // no mail app here: the address, to write to from wherever there is one
    if (!opened) messenger.snack(l.betaMailNone(_address));
  }

  return showBrandedDialog<void>(
    context,
    icon: const Icon(Icons.science_outlined),
    title: Text(l.betaTitle, textAlign: .center),
    content: Text(l.betaBody, textAlign: .center),
    // grown text scrolls under the title rather than losing its last lines
    scrollable: true,
    // a quiet button draws 8 inside the band that takes its taps
    actionsPadding: const .fromLTRB(16, 0, 16, 8),
    actions: [
      Builder(
        builder: (context) => QuietButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.close)),
      ),
      // the two ways to answer, in one form
      IconButton(
        key: AppKeys.betaMail,
        tooltip: l.betaMail,
        onPressed: write,
        icon: const _Accented(Icons.mail_outline_rounded),
      ),
      if (feedback != null)
        Builder(
          builder: (context) => IconButton(
            key: AppKeys.betaFeedback,
            tooltip: l.leaveFeedback,
            onPressed: () {
              Navigator.of(context).pop();
              feedback();
            },
            icon: const _Accented(Icons.feedback_outlined),
          ),
        ),
    ],
  );
}

/// An icon in the accent of the theme it is drawn under, which a dialog left
/// open through a theme change follows.
class _Accented extends StatelessWidget {
  final IconData icon;

  const new(this.icon);

  @override
  Widget build(BuildContext context) => Icon(icon, color: Theme.of(context).colorScheme.primary);
}

/// What opens the app's own feedback, a screenshot to draw on and a note,
/// sent when the person is done with it. Null where it doesn't run: it goes
/// through the server, so it wants an account, and a build may leave the tool
/// out altogether.
///
/// Everything is read from [context] here, so the answer can be called after
/// the widget that asked has gone.
VoidCallback? feedbackOpener(BuildContext context) {
  if (!AppConfig.of(context).allowsFeedbackFeature || Auth.of(context).isAnonymous) return null;
  final L(:feedbackReceived, :feedbackFailed) = L.of(context);
  final heart = AppTheme.of(context).heart();
  final messenger = ScaffoldMessenger.of(context);
  final controller = BetterFeedback.of(context);

  return () => controller.show((feedback) async {
    try {
      final arrived = await Api.instance.submitFeedback(
        feedback: feedback.text,
        screenshot: feedback.screenshot,
        mimeType: 'image/jpg',
      );
      messenger.snack(switch (arrived) {
        true => '$feedbackReceived $heart',
        // answered, and not taken: said, as a failure to reach it is
        false => feedbackFailed,
      });
    } catch (error, stacktrace) {
      // what the user wrote did not arrive: said so, and reported
      messenger.snack(feedbackFailed);
      reportToSentry(error, stacktrace: stacktrace);
    }
  });
}
