import 'dart:convert';
import 'dart:typed_data';

import 'messages.g.dart';
import 'schema.dart';

/// Where the device's language model stands.
enum ModelState {
  /// Ready now.
  available,

  /// The device can run it once the platform downloads it ([Askbox.prepare]).
  downloadable,

  /// Downloading.
  downloading,

  /// Not on this device, for [Capabilities.reason].
  unavailable;

  static ModelState of(String wire) {
    return values.firstWhere((each) => each.name == wire, orElse: () => unavailable);
  }
}

/// What this device can do, on device, now.
final class Capabilities {
  final ModelState model;

  /// Why the model is unavailable, in the platform's words.
  final String? reason;

  /// The model's own name ("AFM 3 Core", "gemini-nano").
  final String? modelName;
  final int? contextTokens;

  /// Whether the platform holds an answer to its schema while generating.
  /// Either way, [Askbox.generate] checks it again.
  final bool schemaEnforced;

  /// Whether a task may hand the model an image.
  final bool images;

  /// Whether text can be read from an image.
  final bool textRecognition;
  final String? textEngine;

  const Capabilities({
    required this.model,
    this.reason,
    this.modelName,
    this.contextTokens,
    required this.schemaEnforced,
    required this.images,
    required this.textRecognition,
    this.textEngine,
  });

  factory Capabilities._of(PlatformCapabilities wire) {
    final language = wire.language;
    return Capabilities(
      model: ModelState.of(language.state),
      reason: language.reason,
      modelName: language.model,
      contextTokens: language.contextTokens,
      schemaEnforced: language.schemaEnforced,
      images: language.images,
      textRecognition: wire.textRecognition.available,
      textEngine: wire.textRecognition.engine,
    );
  }

  Map<String, Object?> toJson() => {
    'model': model.name,
    'reason': ?reason,
    'modelName': ?modelName,
    'contextTokens': ?contextTokens,
    'schemaEnforced': schemaEnforced,
    'images': images,
    'textRecognition': textRecognition,
    'textEngine': ?textEngine,
  };
}

/// One line of text read from an image.
final class TextLine {
  final String text;
  final double confidence;

  /// The line's box, as shares of the image.
  final ({double left, double top, double width, double height}) box;

  const TextLine(this.text, {required this.confidence, required this.box});
}

final class RecognizedText {
  final List<TextLine> lines;
  final Duration elapsed;

  const RecognizedText(this.lines, this.elapsed);

  /// The lines top to bottom, one to a row.
  String get text => lines.map((line) => line.text).join('\n');
}

/// One thing asked of the model: what it is for ([instructions]), what to
/// work on ([prompt], with any user words in it quoted by the caller), and the
/// shape of the answer.
final class Task {
  final String instructions;
  final String prompt;
  final Schema schema;
  final Uint8List? image;
  final double? temperature;
  final int? maxOutputTokens;

  const Task({
    required this.instructions,
    required this.prompt,
    required this.schema,
    this.image,
    this.temperature,
    this.maxOutputTokens,
  });
}

/// A model's answer that fits its task's schema.
final class Answer {
  final Object? value;

  /// The answer as the model wrote it.
  final String raw;
  final Duration elapsed;

  /// Whether the platform held it to the schema, or only the check after did.
  final bool schemaEnforced;

  const Answer(this.value, {required this.raw, required this.elapsed, required this.schemaEnforced});
}

sealed class AskboxException implements Exception {
  const AskboxException();
}

/// The model answered, but not in the task's shape. Never patched up: the
/// caller treats it as no answer.
final class MalformedAnswer extends AskboxException {
  final String raw;
  final List<String> problems;

  const MalformedAnswer(this.raw, this.problems);

  @override
  String toString() => 'MalformedAnswer(${problems.take(5).join('; ')})';
}

/// The device can't do it now, for [reason].
final class Unavailable extends AskboxException {
  final String reason;

  const Unavailable(this.reason);

  @override
  String toString() => 'Unavailable($reason)';
}

/// On-device text recognition and language models, behind one door. Nothing
/// here leaves the device: every call runs on the platform's own models.
final class Askbox {
  final AskboxHostApi _host;

  Askbox({AskboxHostApi? host}) : _host = host ?? AskboxHostApi();

  Future<Capabilities> capabilities() async => Capabilities._of(await _host.capabilities());

  /// Downloads the model where the platform allows it, and warms it.
  Future<ModelState> prepare() async => ModelState.of((await _host.prepare()).state);

  Future<RecognizedText> recognizeText(Uint8List image) async {
    final read = await _host.recognizeText(image);
    return RecognizedText([
      for (final line in read.lines)
        TextLine(
          line.text,
          confidence: line.confidence,
          box: (left: line.left, top: line.top, width: line.width, height: line.height),
        ),
    ], Duration(microseconds: read.elapsedMicros));
  }

  /// [task]'s answer, checked against its schema.
  ///
  /// Throws [MalformedAnswer] when the answer isn't JSON of that shape, and
  /// [Unavailable] when the model can't run.
  Future<Answer> generate(Task task) async {
    final PlatformAnswer answer;
    try {
      answer = await _host.generate(
        PlatformRequest(
          instructions: task.instructions,
          prompt: task.prompt,
          schema: jsonEncode(task.schema.toJson()),
          image: task.image,
          temperature: task.temperature,
          maxOutputTokens: task.maxOutputTokens,
        ),
      );
    } on Exception catch (error) {
      if (error.toString().contains('unavailable')) throw Unavailable(error.toString());
      rethrow;
    }
    final Object? value;
    try {
      value = jsonDecode(_unfenced(answer.text));
    } on FormatException catch (error) {
      throw MalformedAnswer(answer.text, ['not JSON: ${error.message}']);
    }
    final problems = task.schema.validate(value);
    if (problems.isNotEmpty) throw MalformedAnswer(answer.text, problems);
    return Answer(
      value,
      raw: answer.text,
      elapsed: Duration(microseconds: answer.elapsedMicros),
      schemaEnforced: answer.schemaEnforced,
    );
  }

  /// [text] without a Markdown code fence around it: a model asked for JSON
  /// in its prompt alone often fences it.
  static String _unfenced(String text) {
    final trimmed = text.trim();
    final fenced = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$').firstMatch(trimmed);
    return fenced?.group(1) ?? trimmed;
  }
}
