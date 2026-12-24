# askbox: the on-device AI spike (#912)

Run on 2026-12-24.

**What ran where.** No eligible iPhone and no Pixel were connected. The only physical device was an iPad Air 4, which is too old for Apple Intelligence. So:

- **iOS** ran on an iPhone 17 Pro simulator with iOS 27.2 (UDID 11C2FF10-CF6F-4B2C-9938-1E52EC338FC3). The simulator borrows the host Mac's model: AFM 3 Core, macOS 27.2.1, Apple silicon. The results show what the model and Vision can do. The timings are a Mac's, not a phone's.
- **Android** ran on the `framebox-phone` emulator (arm64). It has no AICore, so there was no Gemini Nano: ML Kit text recognition only.

## Scores

There are 10 fixtures: rendered handwriting in six fonts, on paper and on a whiteboard, including pounds, slashes, commas, a pyramid, a held plank and a crossed-out line (`tool/fixtures.py`). Each fixture's expected JSON is in `example/assets/fixtures`. The reports are in `eval/scores/`.

| Pipeline | Platform | Score | Exact | Median time |
|---|---|---|---|---|
| Text recognition alone (1 − character error rate) | iOS, Vision accurate | 0.955 | 5/10 | 0.6–0.8 s |
| Text recognition alone | Android, ML Kit Latin | 0.887 | 2/10 | 0.46 s (emulator) |
| Text, then the model | iOS, AFM 3 Core | **0.783** | 4/10 | 0.6 s + 4.4 s |
| Image straight to the model | iOS, AFM 3 Core | 0.731 | 5/10 | 5.5 s |
| Either model pipeline | Android | not run: no Gemini Nano on an emulator | | |

A workout score is the share of expected facts the answer got right, minus anything it made up. The facts are each exercise's name, plus each set's reps, weight, unit and seconds. No answer was malformed once the schema settled, because guided generation holds the shape.

How the score moved as the task changed. Each step was a change to the task, not to the package:

1. **0.00.** Every answer was malformed. Foundation Models leaves out an optional property rather than writing null, and the Dart check required the key. Fixed in `Schema`: a nullable property may be missing. On iOS 26.4+, the bridge also asks for nil to be written explicitly.
2. **0.34.** The model wrote one set where the page said "3x8". A 3B model doesn't repeat itself reliably.
3. **0.56.** The model writes groups as they're written (`sets: 3, reps: 8`) and Dart expands them. The model reads; the app decides.
4. **0.73.** Clearer worked examples in the instructions, the same schema.
5. **0.78.** Reps became a list as written (`[5, 5, 4]` for "5/5/4", `[8]` for "3x8").

What still fails:
- **The cursive fixture (08):** text recognition misreads "5x5" and "3x10".
- **"5x5" on the whiteboard (10):** read as "5xS" and "Sx6". The model can't recover a digit the text recognition lost.
- **The crossed-out line (09):** text recognition reads the struck line as an ordinary one. The image pipeline sees the strike, and scored 0.57 against text's 0.43 on that case.
- **Units:** the model adds "kg" where none is written, even when told not to.

Run to run, a pipeline moves by about ±0.05 at temperature 0. Production should use `samplingMode: .greedy` (not wired yet) and score three runs.

## Capabilities: what each needs

**Apple Foundation Models** (`SystemLanguageModel`)
- **What it needs:** iOS 26 or later on an Apple Intelligence device, an iPhone 15 Pro or newer. On iOS 27, Apple Intelligence is on by default.
- **Unavailable reasons:** `deviceNotEligible`, `appleIntelligenceNotEnabled`, and `modelNotReady`. The last one means downloading, which the system does on its own, so the app can't start it.
- **iOS 27 adds:** images in a prompt (`Attachment`), a `variant` (two on-device sizes: AFM Core at 3B, AFM Core Advanced at 20B), and `contextSize`. This host has 4,096 tokens.
- **Linking:** FoundationModels is weak-linked automatically (`LC_LOAD_WEAK_DYLIB`), so the package still builds for iOS 15. I didn't see it run on iOS 18: a debug build won't start on the simulator without the tool attached, and Xcode 27 wouldn't launch on the iOS 18.0 simulator.
- **Private Cloud Compute stays out.** `PrivateCloudComputeLanguageModel` is Apple's server model. Using it would break #912's on-device rule, so the package never touches it. It needs its own entitlement anyway, so it can't be switched on by accident.

**Gemini Nano** (ML Kit GenAI Prompt API, `com.google.mlkit:genai-prompt:1.0.0`)
- **What it needs:** Android API 26 or later, plus AICore and a supported phone (Pixel 9 and later, and some recent Samsung and other flagships; check the current list). Emulators have no AICore.
- **Status:** `checkStatus()` returns AVAILABLE, DOWNLOADABLE, DOWNLOADING or UNAVAILABLE. The app starts the download with `download()`, and it reports progress. Here it returned UNAVAILABLE.
- **Limits:** input under 4,000 tokens, and per-app inference quotas. The validated languages are English and Korean, so Russian, Spanish and French aren't validated.
- **Structured output is compile-time only.** It's KSP over `@Generable` Kotlin classes, and still marked Experimental. A schema handed over at run time can only go in the prompt, so `schemaEnforced` is false and the Dart check is the only one. For production, either generate a `@Generable` Kotlin class for each task from the Dart `Schema` at build time, or accept prompt-only schemas.
- **Telemetry.** ML Kit logged `FIREBASE_ML_SDK` events to `firebaselogging.googleapis.com` (TransportRuntime) during text recognition. That's usage telemetry, not the image or the text, but it is a network call. It has to be checked against the privacy policy and switched off if it can be. See "For the user".

**Text recognition**
- **iOS:** Vision `VNRecognizeTextRequest`, accurate level, with language correction, on every iOS. It's much better on handwriting than ML Kit here (0.955 against 0.887). Its confidence was 1.00 on every line, even misread ones, so it's no signal for "unsure".
- **Android:** ML Kit's bundled Latin model (`text-recognition:16.0.1`), with no download. Its per-line confidences are real (0.16 to 0.83), and they could mark lines to check.

## The package's shape (recommended)

The spike's API holds up. Keep it:

- **`Askbox.capabilities()`:** the model's state, with its reason, name, context size, whether the schema is enforced, and whether images are allowed; plus text recognition and its engine. A feature is absent when its capability is.
- **`Askbox.prepare()`:** a download where the platform allows one (Android), and a warm-up.
- **`Askbox.recognizeText(bytes)`:** lines, each with a confidence and a box.
- **`Askbox.generate(Task)`:**
  - a `Task` carries the instructions, a prompt with any user words quoted by the caller, a `Schema`, an optional image, and options;
  - the answer comes back as JSON, checked again in Dart;
  - a malformed answer throws `MalformedAnswer` and is never patched up.
- **`Schema`:** a small JSON Schema subset (object, array, string with enum, number or integer with bounds, boolean, nullable). It crosses to `DynamicGenerationSchema` on iOS and to the prompt on Android, and validates in Dart.
- **`EvalReport` and `CaseResult`:** the score file kept in the repo.

The task-specific parts live in the app, never in the package: the schema, the instructions, `expand`, the scorer and the fixtures. `example/lib/workout_task.dart` is what that looks like.

Before production:
- **iOS:** use greedy sampling; a `Task` that asks for a model size, `general` or one of the variants, once AFM Core Advanced is common; and stream for long answers.
- **Android:** structured output (see above); a quota error mapped to `Unavailable`; and `prepare()` reporting download progress through a Pigeon event stream.
- **Abstaining:** a task-level `unsure` list (the spike's schema has one), plus Android's line confidences. iOS gives no confidence signal, so there "unsure" has to come from the model or from a check against the library.
- **Pose stays in framebox** (#912 decisions).

## What #913 needs

1. **On real phones:** an iPhone 15 Pro or newer on iOS 27, and a Pixel 9 or newer. Timings and memory on a phone are unknown. A Mac takes about 5 s per page, so expect more on a phone.
2. **Real handwriting fixtures** in several hands, photographed with the camera (tilt, glare, shadow), in English first. The rendered fonts here are cleaner than a real notebook.
3. **The pipeline:** take both routes on iOS 27, text-then-model and image-to-model, and merge them, or pick per case. They fail on different pages (crossed-out lines against misread digits). On Android: text, then Gemini Nano.
4. **Matching in Dart:** names to the library with its aliases ("OHP", "RDL", "DB") and units, and a crossed-out line's absence checked against the image route.
5. **A review screen** that marks sets drawn from low-confidence lines (Android) or from the model's `unsure` list.
6. **A floor score before shipping**, decided ahead of time. For example, 0.9 on 30 real pages, with nothing made up.

## For the user

- **ML Kit's telemetry** (`firebaselogging.googleapis.com`): does a usage ping without content fit "nothing goes to a vendor"?
- **Gemini Nano** is only on recent flagships, so Android coverage will be thin for a long time. On other phones, the feature could be text recognition plus Dart parsing with no model. That's worth measuring as a third pipeline.

## Running it

```sh
python3 tool/fixtures.py                 # regenerates the fixtures (macOS fonts)
cd example
flutter run -d <udid> --dart-define=AUTORUN=true                       # every pipeline the device has
flutter run -d <udid> --dart-define=AUTORUN=true --dart-define=PIPELINES=text
```

Reports are written to the app's temp folder (`…/tmp/askbox-eval` on iOS, `code_cache/askbox-eval` on Android, read with `adb exec-out run-as dev.askbox.askbox_example cat …`). Copy them into `eval/scores/`.
