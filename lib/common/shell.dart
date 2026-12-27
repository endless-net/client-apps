import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'endpoint.dart';

void runDesktop(String title, Color seed, Widget home) {
  WidgetsFlutterBinding.ensureInitialized();
  ThemeData theme(Brightness b) => ThemeData(
    brightness: b,
    colorSchemeSeed: seed,
    useMaterial3: true,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
    ),
  );
  runApp(
    MaterialApp(
      title: 'EndlessNet · $title',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      debugShowCheckedModeBanner: false,
      home: home,
    ),
  );
}

abstract class SessionPage extends StatefulWidget {
  const SessionPage(this.arguments, {super.key});
  final List<String> arguments;
}

abstract class SessionState<T extends SessionPage> extends State<T> {
  String get title;
  String get explanation;
  IconData get icon;
  int get defaultPort;
  late final TextEditingController host = TextEditingController();
  late final TextEditingController port = TextEditingController(
    text: defaultPort.toString(),
  );
  String? error;
  Endpoint? endpoint;
  String status = '';
  int generation = 0;
  Timer? _timer;
  bool get busy => endpoint != null;
  bool live(int id) => mounted && busy && generation == id;
  @override
  void initState() {
    super.initState();
    try {
      host.text = Endpoint.initial(widget.arguments);
    } on FormatException catch (e) {
      error = e.message;
    }
  }

  List<Widget> fields();
  Widget connected();
  Future<void> start(Endpoint remote, int id);
  void disconnect();
  String get button => 'Подключиться';
  Duration get timeout => const Duration(seconds: 90);
  String get subtitle => endpoint.toString();
  void fail(
    int id, [
    String message =
        'Соединение прервано. Проверьте адрес и доступность службы.',
  ]) {
    if (!live(id)) return;
    finish(message);
  }

  void finish([String? problem]) {
    generation++;
    _timer?.cancel();
    disconnect();
    if (mounted) {
      setState(() {
        endpoint = null;
        error = problem;
        status = '';
      });
    }
  }

  void ready(int id) {
    if (!live(id)) return;
    _timer?.cancel();
    setState(() => status = 'Подключено');
  }

  void report(int id, LoginResult result) {
    if (!live(id)) return;
    switch (result) {
      case LoginResult.connected:
        ready(id);
      case LoginResult.untrusted:
        fail(id, 'Подлинность сервера не подтверждена.');
      case LoginResult.denied:
        fail(id, 'Служба отклонила данные входа.');
      case LoginResult.unavailable:
        fail(id);
    }
  }

  Future<void> connect() async {
    if (busy) return;
    final id = ++generation;
    try {
      final remote = Endpoint(host.text, int.tryParse(port.text) ?? 0);
      setState(() {
        endpoint = remote;
        status = 'Подключение…';
        error = null;
      });
      _timer = Timer(
        timeout,
        () => fail(id, 'Истекло время ожидания подключения.'),
      );
      await start(remote, id);
    } on FormatException catch (e) {
      if (generation == id && mounted) finish(e.message);
    } catch (_) {
      fail(id);
    }
  }

  Future<bool> confirm(
    int id,
    String label,
    String fingerprint,
    String? previous,
  ) async {
    if (!live(id)) return false;
    final answer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(
          previous == null ? 'Проверка сервера' : 'Отпечаток изменился',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$endpoint · $label'),
              const SizedBox(height: 12),
              SelectableText(fingerprint),
              if (previous != null) ...[
                const SizedBox(height: 12),
                const Text('Прежний SHA-256'),
                SelectableText(previous),
              ],
              const SizedBox(height: 12),
              const Text(
                'Сверьте отпечаток с владельцем компьютера по независимому каналу.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Подтвердить'),
          ),
        ],
      ),
    );
    return answer == true && live(id);
  }

  @override
  void dispose() {
    generation++;
    _timer?.cancel();
    disconnect();
    host.dispose();
    port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: Icon(icon),
        title: Text(busy ? '$title · $subtitle' : 'EndlessNet / $title'),
        actions: [
          if (busy) ...[
            Text(status),
            const SizedBox(width: 16),
            OutlinedButton.icon(
              onPressed: finish,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Завершить'),
            ),
            const SizedBox(width: 20),
          ],
        ],
      ),
      body: busy
          ? connected()
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 510),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 16,
                        children: [
                          Text(title, style: theme.textTheme.headlineMedium),
                          Text(explanation),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: host,
                                  autofocus: host.text.isEmpty,
                                  decoration: const InputDecoration(
                                    labelText: 'IP-адрес',
                                    hintText: '100.64.1.2',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              SizedBox(
                                width: 104,
                                child: TextField(
                                  controller: port,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  decoration: const InputDecoration(
                                    labelText: 'Порт',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          ...fields(),
                          if (error != null)
                            Text(
                              error!,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          FilledButton.icon(
                            onPressed: connect,
                            icon: Icon(icon),
                            label: Text(button),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
