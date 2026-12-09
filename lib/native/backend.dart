import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// what the host reports about itself beside the language server
enum BackendEventKind { error, log }

/// a line the host wrote that the ui has to show: a log message, or an error
/// that stopped a command
@immutable
class BackendEvent {
  const BackendEvent.log(this.message)
    : kind = BackendEventKind.log,
      code = null;

  const BackendEvent.error(this.message, {this.code = 'error'})
    : kind = BackendEventKind.error;

  final BackendEventKind kind;
  final String message;

  /// the reason the host names in an error, when it names one
  final String? code;
}

/// the C# backend, a child process spoken to in json lines over stdio; every
/// call does nothing while it is not running
class Backend {
  Backend._(this._process);

  final Process? _process;
  Future<void>? _shutdown;
  bool _closing = false;

  /// `NYAXIS_HOST` overrides the host's path, for running from the backend's
  /// build output
  static Future<Backend> start() async {
    final path =
        Platform.environment['NYAXIS_HOST'] ??
        '${File(Platform.resolvedExecutable).parent.path}\\host\\Nyaxis.Host.exe';
    if (!File(path).existsSync()) {
      final backend = Backend._(null);
      backend._emit(
        BackendEvent.error('Backend unavailable: $path', code: 'unavailable'),
      );
      return backend;
    }
    try {
      final process = await Process.start(path, const []);
      final backend = Backend._(process);
      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(backend._onLine);
      process.stderr.transform(utf8.decoder).listen(debugPrint);
      process.exitCode.then((code) {
        if (backend._closing) {
          return;
        }
        backend._emit(
          BackendEvent.error(
            'The backend exited with code $code.',
            code: 'exited',
          ),
        );
      });
      return backend;
    } catch (e) {
      final backend = Backend._(null);
      backend._emit(
        BackendEvent.error('Cannot start the backend: $e', code: 'start'),
      );
      return backend;
    }
  }

  /// a backend that runs nothing, which the tests feed lines to
  @visibleForTesting
  Backend.detached() : _process = null;

  final _lsp = StreamController<String>.broadcast();
  final _ready = Completer<void>();
  final _events = StreamController<BackendEvent>.broadcast();
  final _history = <BackendEvent>[];
  final _lastError = ValueNotifier<BackendEvent?>(null);

  /// what the language server sends, one json-rpc message to an event
  Stream<String> get lspMessages => _lsp.stream;

  /// every error and log line the host sent, including the ones from before
  /// the listener was attached
  Stream<BackendEvent> get events {
    final controller = StreamController<BackendEvent>();
    for (final event in _history) {
      controller.add(event);
    }
    final subscription = _events.stream.listen(
      controller.add,
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = () => subscription.cancel();
    return controller.stream;
  }

  /// the latest error, which stays until another one replaces it or
  /// [clearError] forgets it
  ValueListenable<BackendEvent?> get lastError => _lastError;

  /// completes when the backend says it is licensed and ready, before which it
  /// refuses what the language server is sent
  Future<void> get ready => _ready.future;

  @visibleForTesting
  void handleLine(String line) => _onLine(line);

  void clearError() => _lastError.value = null;

  void _emit(BackendEvent event) {
    _history.add(event);
    if (_history.length > 100) {
      _history.removeAt(0);
    }
    if (event.kind == BackendEventKind.error) {
      _lastError.value = event;
    }
    debugPrint('backend ${event.kind.name}: ${event.message}');
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  void _onLine(String line) {
    try {
      final reply = jsonDecode(line);
      if (reply is! Map) {
        debugPrint('backend: $line');
        return;
      }
      // the host names the event `evt`; `type` is accepted as well so a log
      // drawn from an older protocol still reaches the window
      final kind = reply['evt'] ?? reply['type'];
      final detail = reply['detail'] ?? reply['message'];
      switch (kind) {
        case 'lsp':
          if (detail is String) {
            _lsp.add(detail);
            return;
          }
        case 'state':
          if (detail == 'Ready' && !_ready.isCompleted) {
            _ready.complete();
          }
          return;
        case 'error':
          _emit(
            BackendEvent.error(
              detail is String ? detail : 'The backend reported an error.',
              code: reply['code'] is String ? reply['code'] as String : 'error',
            ),
          );
          return;
        case 'log':
          _emit(BackendEvent.log(detail is String ? detail : line));
          return;
      }
    } on FormatException {
      // not a reply; it is logged like any other line
    }
    debugPrint('backend: $line');
  }

  void _send(Map<String, Object?> command) =>
      _process?.stdin.writeln(jsonEncode(command));

  /// starts the backend's language server, which it refuses until licensed
  void lspStart() => _send({'cmd': 'lsp_start'});

  /// one json-rpc message for the language server
  void lspSend(String message) => _send({'cmd': 'lsp', 'payload': message});

  void inject() => _send({'cmd': 'inject'});

  void execute(String script) => _send({'cmd': 'execute', 'script': script});

  /// the name of the script being edited, or null when there is none
  void presence(String? file) => _send({'cmd': 'presence', 'file': file});

  /// closes the backend's stdin so it can clear its discord presence and exit,
  /// killing it only if it has not exited after a second
  Future<void> shutdown() => _shutdown ??= _stop();

  Future<void> _stop() async {
    final process = _process;
    if (process == null) return;
    _closing = true;
    process.stdin.close().ignore();
    await process.exitCode.timeout(
      const Duration(seconds: 1),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
  }

  void dispose() {
    _closing = true;
    shutdown().ignore();
    _lsp.close().ignore();
    _events.close().ignore();
    _lastError.dispose();
  }
}
