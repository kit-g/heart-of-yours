import 'dart:convert';
import 'dart:io';

import 'package:askbox/askbox.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'workout_task.dart';

const _fixtures = [
  '01-bench-sets',
  '02-squat-pyramid',
  '03-ohp-slashes',
  '04-pounds',
  '05-whiteboard',
  '06-rdl-commas',
  '07-three-lifts',
  '08-snell-hard',
  '09-crossed-out',
  '10-board-mixed',
];

/// Runs the eval on launch: `--dart-define=AUTORUN=true`.
const _autorun = bool.fromEnvironment('AUTORUN');

/// Only these pipelines, comma separated: `--dart-define=PIPELINES=text`.
const _only = String.fromEnvironment('PIPELINES');

void main() => runApp(const MaterialApp(home: _Home()));

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  final _askbox = Askbox();
  final _log = ValueNotifier<List<String>>([]);
  Capabilities? _capabilities;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _say(String line) {
    debugPrint('ASKBOX $line');
    _log.value = [..._log.value, line];
  }

  Future<void> _start() async {
    final capabilities = await _askbox.capabilities();
    _capabilities = capabilities;
    _say('capabilities ${jsonEncode(capabilities.toJson())}');
    if (_autorun) await _eval();
  }

  Future<void> _prepare() async {
    _say('prepare → ${(await _askbox.prepare()).name}');
    _capabilities = await _askbox.capabilities();
    _say('capabilities ${jsonEncode(_capabilities!.toJson())}');
  }

  Future<void> _eval() async {
    final capabilities = _capabilities ?? await _askbox.capabilities();
    final platform = Platform.isIOS ? 'ios' : 'android';
    final device = {'platform': platform, 'os': Platform.operatingSystemVersion, 'capabilities': capabilities.toJson()};
    final pipelines = [
      'text',
      if (capabilities.model == ModelState.available) 'text+model',
      if (capabilities.model == ModelState.available && capabilities.images) 'image+model',
    ];
    if (_only.isNotEmpty) pipelines.retainWhere(_only.split(',').contains);
    final directory = Directory('${Directory.systemTemp.path}/askbox-eval')..createSync(recursive: true);
    for (final pipeline in pipelines) {
      final cases = <CaseResult>[];
      for (final id in _fixtures) {
        cases.add(await _case(id, pipeline));
        _say('$pipeline $id ${cases.last.score.toStringAsFixed(2)} ${cases.last.failure ?? ''}');
      }
      final report = EvalReport(
        task: 'handwritten-workout',
        pipeline: pipeline,
        device: device,
        at: DateTime.now(),
        cases: cases,
      );
      final file = File('${directory.path}/$platform-$pipeline.json')..writeAsStringSync(report.encode());
      _say('REPORT $pipeline score ${report.score.toStringAsFixed(3)} exact ${report.exact} → ${file.path}');
    }
    _say('DONE');
  }

  Future<CaseResult> _case(String id, String pipeline) async {
    final image = (await rootBundle.load('assets/fixtures/$id.png')).buffer.asUint8List();
    final expected = jsonDecode(await rootBundle.loadString('assets/fixtures/$id.json')) as Map<String, Object?>;
    final timings = <String, Duration>{};
    final watch = Stopwatch()..start();
    try {
      Answer? answer;
      switch (pipeline) {
        case 'text':
          final text = await _askbox.recognizeText(image);
          timings['recognize'] = text.elapsed;
          // text recognition alone, scored by characters right
          final written = (expected['lines'] as List).join('\n');
          final error = characterErrorRate(written, text.text);
          return CaseResult(
            id: id,
            score: (1 - error).clamp(0.0, 1.0),
            exact: error == 0,
            timings: timings,
            answer: [for (final line in text.lines) '${line.text} (${line.confidence.toStringAsFixed(2)})'],
          );
        case 'text+model':
          final text = await _askbox.recognizeText(image);
          timings['recognize'] = text.elapsed;
          answer = await _askbox.generate(
            Task(
              instructions: WorkoutTask.instructions,
              prompt: WorkoutTask.fromText(text.text),
              schema: WorkoutTask.schema,
              temperature: 0,
            ),
          );
        case 'image+model':
          answer = await _askbox.generate(
            Task(
              instructions: WorkoutTask.instructions,
              prompt: WorkoutTask.fromImage,
              schema: WorkoutTask.schema,
              image: image,
              temperature: 0,
            ),
          );
      }
      timings['generate'] = answer!.elapsed;
      timings['total'] = watch.elapsed;
      final scored = WorkoutTask.score(expected, answer.value);
      return CaseResult(
        id: id,
        score: scored.score,
        exact: scored.exact,
        timings: timings,
        answer: answer.value,
        notes: scored.notes,
      );
    } on MalformedAnswer catch (error) {
      return CaseResult(
        id: id,
        score: 0,
        exact: false,
        failure: 'malformed',
        timings: timings,
        answer: error.raw,
        notes: error.problems,
      );
    } on Exception catch (error) {
      return CaseResult(id: id, score: 0, exact: false, failure: '$error', timings: timings);
    }
  }

  /// Edits from [read] to [written], over the length of [written].
  static double characterErrorRate(String written, String read) {
    String normal(String text) => text.toLowerCase().replaceAll('×', 'x').replaceAll(RegExp(r'\s+'), ' ').trim();
    final a = normal(written);
    final b = normal(read);
    var previous = List<int>.generate(b.length + 1, (index) => index);
    for (var i = 1; i <= a.length; i++) {
      final current = [i, ...List.filled(b.length, 0)];
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        current[j] = [previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      }
      previous = current;
    }
    return a.isEmpty ? 0 : previous[b.length] / a.length;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('askbox'),
        actions: [
          IconButton(tooltip: 'Prepare the model', onPressed: _prepare, icon: const Icon(Icons.download)),
          IconButton(tooltip: 'Run the eval', onPressed: _eval, icon: const Icon(Icons.play_arrow)),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: _log,
        builder: (context, lines, _) => ListView(
          padding: const EdgeInsets.all(12),
          children: [for (final line in lines) Text(line, style: const TextStyle(fontSize: 12))],
        ),
      ),
    );
  }
}
