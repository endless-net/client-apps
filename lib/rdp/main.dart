import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../common/endpoint.dart';
import '../common/shell.dart';
import '../common/host_trust.dart';
import 'rdp_engine.dart';
import 'rdp_desktop.dart';

void main(List<String> args) => runDesktop('RDP', Colors.indigo, RdpPage(args));

class RdpPage extends SessionPage {
  const RdpPage(super.arguments, {super.key});
  @override
  State<RdpPage> createState() => _RdpPageState();
}

class _RdpPageState extends SessionState<RdpPage> {
  @override
  String get title => 'RDP';
  @override
  IconData get icon => Icons.desktop_windows_outlined;
  @override
  int get defaultPort => 3389;
  @override
  String get explanation =>
      'Укажите имя целевого компьютера из сертификата RDP. Для входа используется локальная учётная запись Windows.';
  final machine = TextEditingController(),
      user = TextEditingController(),
      pass = TextEditingController();
  Socket? socket;
  RdpDesktop? desktop;
  @override
  List<Widget> fields() => [
    TextField(
      controller: machine,
      decoration: const InputDecoration(
        labelText: 'Имя компьютера',
        hintText: 'WORKSTATION',
      ),
    ),
    TextField(
      controller: user,
      decoration: const InputDecoration(labelText: 'Локальный пользователь'),
    ),
    TextField(
      controller: pass,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'Пароль Windows'),
      onSubmitted: (_) => connect(),
    ),
  ];
  @override
  Future<void> start(Endpoint remote, int id) async {
    final name = machine.text.trim();
    final login = user.text.trim();
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$').hasMatch(name) ||
        InternetAddress.tryParse(name) != null) {
      throw const FormatException('Проверьте имя компьютера из сертификата.');
    }
    if (!validLocalLogin(login, pass.text)) {
      throw const FormatException('Нужны локальное имя без домена и пароль.');
    }
    final wire = await Socket.connect(
      remote.host,
      remote.port,
      timeout: const Duration(seconds: 12),
    );
    if (!live(id)) {
      wire.destroy();
      return;
    }
    socket = wire;
    unawaited(
      wire.done.then<void>((_) {
        fail(id);
      }, onError: (Object _) => fail(id)),
    );
    wire.setOption(SocketOption.tcpNoDelay, true);
    final view = RdpDesktop(
      WindowsRdpEngine(name, remote.port),
      (digest) => verifyRemoteFingerprint(
        pins: WindowsRemotePins(),
        scope: remotePinScope('rdp/${name.toLowerCase()}', remote),
        sha256Hex: digest,
        confirm: (old) => confirm(id, '$name · SHA-256', digest, old),
        current: () => live(id),
      ),
      () {
        final secret = pass.text;
        pass.clear();
        return (login, secret);
      },
      wire.add,
      (result) => report(id, result),
      () {
        if (live(id)) finish();
      },
    );
    setState(() => desktop = view);
    view.open(boundedChunks(wire));
  }

  @override
  Widget connected() => desktop == null
      ? const Center(child: CircularProgressIndicator())
      : RemoteDesktopView(desktop!);
  @override
  void disconnect() {
    pass.clear();
    final d = desktop;
    desktop = null;
    d?.stop();
    if (d != null) scheduleMicrotask(d.dispose);
    socket?.destroy();
    socket = null;
  }

  @override
  void dispose() {
    super.dispose();
    machine.dispose();
    user.dispose();
    pass.dispose();
  }
}
