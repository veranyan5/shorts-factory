import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shorts_factory/shorts_factory.dart';

import 'batch_store.dart';
import 'home_screen.dart';
import 'log_sink.dart';
import 'pipeline_runner.dart';
import 'project_root.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final root = ProjectRoot.resolve();
  runApp(ShortsFactoryApp(projectRoot: root));
}

class ShortsFactoryApp extends StatelessWidget {
  const ShortsFactoryApp({super.key, required this.projectRoot});

  final String? projectRoot;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3B5BDB),
      brightness: Brightness.dark,
    );

    return MaterialApp(
      title: 'Shorts Factory',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: scheme, useMaterial3: true),
      home: projectRoot == null
          ? const _NoProject()
          : _Loaded(projectRoot: projectRoot!),
    );
  }
}

class _Loaded extends StatefulWidget {
  const _Loaded({required this.projectRoot});

  final String projectRoot;

  @override
  State<_Loaded> createState() => _LoadedState();
}

class _LoadedState extends State<_Loaded> {
  late final LogSink _logSink;
  late final BatchStore _store;
  late final PipelineRunner _runner;

  @override
  void initState() {
    super.initState();
    _logSink = LogSink();
    _store = BatchStore(
      projectRoot: widget.projectRoot,
      log: Logger(useColor: false, sink: _logSink.write),
    )..refresh();
    _runner = PipelineRunner(
      projectRoot: widget.projectRoot,
      logSink: _logSink,
    );
  }

  @override
  void dispose() {
    _store.dispose();
    _runner.dispose();
    _logSink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HomeScreen(
        store: _store,
        logSink: _logSink,
        runner: _runner,
      );
}

/// Shown when the app cannot tell which project it belongs to.
class _NoProject extends StatelessWidget {
  const _NoProject();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'No project found',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              const Text(
                'This app reads a Shorts Factory project — the folder holding '
                'config/config.yaml and output/. Start it from inside that '
                'folder, or point it at one:',
              ),
              const SizedBox(height: 12),
              const SelectableText(
                'SHORTS_FACTORY_ROOT=/path/to/shorts_factory flutter run',
                style: TextStyle(fontFamily: 'Menlo', fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
