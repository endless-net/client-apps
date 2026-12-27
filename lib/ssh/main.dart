import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:file_selector_windows/file_selector_windows.dart';
import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../common/endpoint.dart';
import '../common/shell.dart';
import '../common/host_trust.dart';
import 'ssh_terminal.dart';

void main(List<String> args) => runDesktop('SSH', Colors.teal, SshPage(args));

class SshPage extends SessionPage {
  const SshPage(super.arguments, {super.key});
  @override
  State<SshPage> createState() => _SshPageState();
}

class _SshPageState extends SessionState<SshPage> {
  @override
  String get title => 'SSH';
  @override
  IconData get icon => Icons.terminal;
  @override
  int get defaultPort => 22;
  @override
  String get explanation =>
      'Откройте терминал на удалённом компьютере. Закрытый ключ остаётся на этом ПК.';
  final user = TextEditingController(), pass = TextEditingController();
  File? keyFile;
  SshTerminal? ssh;
  @override
  List<Widget> fields() => [
    TextField(
      controller: user,
      decoration: const InputDecoration(labelText: 'Имя пользователя'),
    ),
    OutlinedButton.icon(
      icon: const Icon(Icons.key),
      label: Text(
        keyFile?.uri.pathSegments.last ?? 'Выбрать закрытый ключ SSH',
      ),
      onPressed: () async {
        final file = await FileSelectorWindows().openFile();
        if (file != null && mounted && !busy) {
          setState(() => keyFile = File(file.path));
        }
      },
    ),
    TextField(
      controller: pass,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'Пароль ключа, если задан'),
      onSubmitted: (_) => connect(),
    ),
  ];
  @override
  Future<void> start(Endpoint remote, int id) async {
    final file = keyFile;
    final name = user.text.trim();
    if (file == null || name.isEmpty) {
      throw const FormatException('Укажите имя пользователя и выберите ключ.');
    }
    final secret = pass.text;
    pass.clear();
    late List<SSHKeyPair> keys;
    try {
      if (await file.length() > 1048576) throw const FormatException();
      keys = SSHKeyPair.fromPem(
        await file.readAsString(),
        secret.isEmpty ? null : secret,
      );
      if (keys.isEmpty) throw const FormatException();
    } catch (_) {
      throw const FormatException(
        'Не удалось открыть ключ. Проверьте формат и пароль.',
      );
    }
    if (!live(id)) return;
    final session = SshTerminal(
      remote,
      (result) => report(id, result),
      WindowsRemotePins(),
      (algorithm, fp, old) => confirm(id, algorithm, fp, old),
      () {
        if (live(id)) finish();
      },
    );
    setState(() => ssh = session);
    await session.start(name, keys);
  }

  @override
  Widget connected() => status == 'Подключено' && ssh != null
      ? TerminalView(
          ssh!.terminal,
          autofocus: true,
          padding: const EdgeInsets.all(14),
        )
      : const Center(child: CircularProgressIndicator());
  @override
  void disconnect() {
    pass.clear();
    ssh?.dispose();
    ssh = null;
  }

  @override
  void dispose() {
    super.dispose();
    user.dispose();
    pass.dispose();
  }
}
