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
final _mail = Uri(scheme: 'mailto', path: 'info@heart-of.me');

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
            style: textTheme.labelSmall?.copyWith(color: colorScheme.onTertiaryContainer),
          ),
        ),
      ),
    );
    return switch (_answers) {
      false => mark,
      true => Tooltip(
        message: l.betaTitle,
        child: InkWell(
          key: AppKeys.betaTag,
          customBorder: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
          onTap: () => showBeta(context),
          child: ConstrainedBox(
            // drawn small, answering over a full target
            constraints: const BoxConstraints(
              minWidth: kMinInteractiveDimension,
              minHeight: kMinInteractiveDimension,
            ),
            child: Center(widthFactor: 1, heightFactor: 1, child: mark),
          ),
        ),
      ),
    };
  }
}

/// What beta means here, and the two ways to say something about it: the
/// app's own feedback, for whoever has an account, and a letter.
Future<void> showBeta(BuildContext context) {
  final l = L.of(context);
  final colorScheme = Theme.of(context).colorScheme;
  void close() => Navigator.of(context, rootNavigator: true).pop();
  return showBrandedDialog<void>(
    context,
    icon: const Icon(Icons.science_outlined),
    title: Text(l.betaTitle, textAlign: .center),
    content: Text(l.betaBody, textAlign: .center),
    // a quiet button draws 8 inside the band that takes its taps
    actionsPadding: const .fromLTRB(16, 0, 16, 8),
    actions: [
      QuietButton(onPressed: close, child: Text(l.close)),
      IconButton(
        key: AppKeys.betaMail,
        tooltip: l.betaMail,
        color: colorScheme.primary,
        onPressed: () => launchUrl(_mail, mode: .externalApplication),
        icon: const Icon(Icons.mail_outline_rounded),
      ),
      if (takesFeedback(context))
        PrimaryButton.shrunk(
          key: AppKeys.betaFeedback,
          hitHeight: kMinInteractiveDimension,
          onPressed: () {
            close();
            openFeedback(context);
          },
          child: Text(l.leaveFeedback),
        ),
    ],
  );
}

/// Whether the app's own feedback runs here: it goes through the server, so
/// it wants an account, and a build may leave it out altogether.
bool takesFeedback(BuildContext context) {
  return AppConfig.of(context).allowsFeedbackFeature && !Auth.of(context).isAnonymous;
}

/// Opens the app's feedback: a screenshot to draw on and a note, sent when
/// the person is done with it.
void openFeedback(BuildContext context) {
  final L(:feedbackReceived, :feedbackFailed) = L.of(context);
  final heart = AppTheme.of(context).heart();
  final messenger = ScaffoldMessenger.of(context);

  BetterFeedback.of(context).show(
    (feedback) {
      Api.instance
          .submitFeedback(
            feedback: feedback.text,
            screenshot: feedback.screenshot,
            mimeType: 'image/jpg',
          )
          .then(
            (success) {
              if (success) {
                messenger.showSnackBar(
                  SnackBar(content: Text('$feedbackReceived $heart')),
                );
              }
            },
            // what the user wrote did not arrive: said so, and reported
            onError: (Object error, StackTrace stacktrace) {
              messenger.snack(feedbackFailed);
              reportToSentry(error, stacktrace: stacktrace);
            },
          );
    },
  );
}
