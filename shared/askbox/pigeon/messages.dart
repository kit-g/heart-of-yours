import 'package:pigeon/pigeon.dart';

// The wire between Dart and the platform. After editing:
//   dart run pigeon --input pigeon/messages.dart

@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'askbox',
    dartOut: 'lib/src/messages.g.dart',
    kotlinOut: 'android/src/main/kotlin/dev/askbox/askbox/Messages.g.kt',
    kotlinOptions: KotlinOptions(package: 'dev.askbox.askbox'),
    swiftOut: ['ios/askbox/Sources/askbox/Messages.g.swift'],
  ),
)
/// What the platform's language model can do on this device now.
class LanguageState {
  LanguageState({
    required this.state,
    required this.schemaEnforced,
    required this.images,
    this.reason,
    this.model,
    this.contextTokens,
  });

  /// `available`, `downloadable`, `downloading` or `unavailable`.
  String state;

  /// Why it is unavailable, in the platform's words: `deviceNotEligible`,
  /// `appleIntelligenceNotEnabled`, `modelNotReady`, `osTooOld`,
  /// `aicoreMissing` and so on.
  String? reason;

  /// The model's own name, such as "AFM 3 Core" or "gemini-nano".
  String? model;
  int? contextTokens;

  /// Whether the platform itself holds the output to a schema (guided
  /// generation), rather than only the prompt asking for it.
  bool schemaEnforced;

  /// Whether a prompt may carry an image.
  bool images;
}

class TextRecognitionState {
  TextRecognitionState({required this.available, this.engine});

  bool available;

  /// The engine, such as "Vision accurate" or "ML Kit Latin v2".
  String? engine;
}

class PlatformCapabilities {
  PlatformCapabilities({required this.language, required this.textRecognition});

  LanguageState language;
  TextRecognitionState textRecognition;
}

class PlatformLine {
  PlatformLine({
    required this.text,
    required this.confidence,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  String text;
  double confidence;

  /// The line's box, as a share of the image: left, top, width, height.
  double left;
  double top;
  double width;
  double height;
}

class PlatformText {
  PlatformText({required this.lines, required this.elapsedMicros});

  List<PlatformLine> lines;
  int elapsedMicros;
}

class PlatformRequest {
  PlatformRequest({
    required this.instructions,
    required this.prompt,
    this.schema,
    this.image,
    this.temperature,
    this.maxOutputTokens,
  });

  String instructions;
  String prompt;

  /// A JSON schema (the subset `Schema` writes); null for free text.
  String? schema;

  /// An encoded image (PNG or JPEG) the prompt is about.
  Uint8List? image;
  double? temperature;
  int? maxOutputTokens;
}

class PlatformAnswer {
  PlatformAnswer({required this.text, required this.elapsedMicros, required this.schemaEnforced});

  String text;
  int elapsedMicros;

  /// Whether [text] was held to the schema by the platform.
  bool schemaEnforced;
}

@HostApi()
abstract class AskboxHostApi {
  @async
  PlatformCapabilities capabilities();

  /// Starts the model's download where the platform allows one, and warms
  /// it. Returns the state after.
  @async
  LanguageState prepare();

  @async
  PlatformText recognizeText(Uint8List image);

  @async
  PlatformAnswer generate(PlatformRequest request);
}
