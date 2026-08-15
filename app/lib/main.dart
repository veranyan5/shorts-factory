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

  runApp(ShortsFactoryApp(projectRoot: ProjectRoot.resolve()));
}

class ShortsFactoryApp extends StatefulWidget {
  const ShortsFactoryApp({super.key, required this.projectRoot});

  final String? projectRoot;

  @override
  State<ShortsFactoryApp> createState() => _ShortsFactoryAppState();
}

class _ShortsFactoryAppState extends State<ShortsFactoryApp> {
  String? _root;
  String? _error;

  @override
  void initState() {
    super.initState();
    _root = widget.projectRoot;
  }

  Future<void> _choose() async {
    final chosen = await ProjectRoot.choose();
    setState(() {
      if (chosen == null) {
        _error = 'That folder has no config/config.yaml in it, so it is not '
            'a Shorts Factory project.';
      } else {
        _root = chosen;
        _error = null;
      }
    });
  }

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
      home: _root == null
          ? _NoProject(onChoose: _choose, error: _error)
          : _Loaded(key: ValueKey(_root), projectRoot: _root!),
    );
  }
}

class _Loaded extends StatefulWidget {
  const _Loaded({super.key, required this.projectRoot});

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
  const _NoProject({required this.onChoose, this.error});

  final VoidCallback onChoose;
  final String? error;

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
                'This app works on a Shorts Factory project — the folder '
                'holding config/config.yaml and output/. Pick it once and it '
                'will be remembered.',
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onChoose,
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose project folder'),
              ),
              if (error != null) ...[
                const SizedBox(height: 16),
                Text(
                  error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
