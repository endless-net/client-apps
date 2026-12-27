import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import '../common/endpoint.dart';
import '../common/shell.dart';
import 'assistance_consent.dart';
import 'rfb_surface.dart';
import 'rfb_viewer.dart';

void main(List<String> args) =>
    runDesktop('VNC', Colors.deepPurple, VncPage(args));

final class Invitation {
  Invitation(String value)
    : bytes = base64Url.decode(base64Url.normalize(value)) {
    if (bytes.length != 65 ||
        bytes[32] > 1 ||
        base64Url.encode(bytes).replaceAll('=', '') != value) {
      throw const FormatException('Проверьте код приглашения.');
    }
  }
  final Uint8List bytes;
  bool get control => bytes[32] == 1;
  bool accepts(List<int> certificate) {
    final digest = sha256.convert(certificate).bytes;
    for (int i = 0; i < 32; i++) {
      if (bytes[i] != digest[i]) return false;
    }
    return true;
  }
}

class VncPage extends SessionPage {
  const VncPage(super.arguments, {super.key});
  @override
  State<VncPage> createState() => _VncPageState();
}

class _VncPageState extends SessionState<VncPage> {
  @override
  String get title => 'VNC';
  @override
  IconData get icon => Icons.screen_share_outlined;
  @override
  int get defaultPort => 5900;
  @override
  Duration get timeout => const Duration(minutes: 3);
  @override
  String get explanation => hosting
      ? 'Введите адрес этого ПК в сети EndlessNet. Подключение откроется только после вашего согласия.'
      : 'Укажите адрес целевого ПК и одноразовый код из приложения VNC на нём.';
  @override
  String get button => hosting ? 'Создать приглашение' : 'Запросить доступ';
  final token = TextEditingController();
  bool hosting = false, control = false, active = false;
  String code = '', peer = '';
  DateTime until = DateTime.now();
  SecureSocket? socket;
  RfbViewer? viewer;
  Process? helper;
  @override
  List<Widget> fields() => [
    SegmentedButton<bool>(
      segments: const [
        ButtonSegment(value: false, label: Text('Подключиться')),
        ButtonSegment(value: true, label: Text('Показать экран')),
      ],
      selected: {hosting},
      onSelectionChanged: (v) => setState(() {
        hosting = v.single;
        error = null;
        host.clear();
        token.clear();
        control = false;
      }),
    ),
    if (hosting)
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Разрешить мышь и клавиатуру'),
        subtitle: const Text('По умолчанию доступен только просмотр.'),
        value: control,
        onChanged: (v) => setState(() => control = v),
      )
    else
      TextField(
        controller: token,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Код приглашения'),
        onSubmitted: (_) => connect(),
      ),
  ];
  @override
  Future<void> start(Endpoint remote, int id) async {
    until = DateTime.now().add(const Duration(hours: 1));
    if (hosting) {
      final file = File(Platform.resolvedExecutable).parent.uri
          .resolve('assist.exe')
          .toFilePath();
      final child = await Process.start(file, [
        remote.toString(),
        control ? 'control' : 'view',
      ], runInShell: false);
      if (!live(id)) {
        child.kill();
        return;
      }
      helper = child;
      unawaited(child.stderr.drain<void>());
      unawaited(
        child.stdin.done.catchError((Object _) {
          fail(id);
        }),
      );
      await for (final line
          in child.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (!live(id)) return;
        if (line.startsWith('invite ') && code.isEmpty) {
          setState(() {
            code = line.substring(7);
            status = 'Ожидаем подключения';
          });
        } else if (line.startsWith('request ') &&
            code.isNotEmpty &&
            peer.isEmpty) {
          setState(() {
            peer = line.substring(8);
            code = '';
            status = 'Запрос доступа';
          });
        } else if (line == 'active' && peer.isNotEmpty) {
          active = true;
          ready(id);
        } else {
          fail(id);
          return;
        }
      }
      if (live(id)) {
        if (active) {
          finish();
        } else {
          fail(
            id,
            'Приглашение закрыто. Проверьте адрес, порт и подтверждение доступа.',
          );
        }
      }
      return;
    }
    late final Invitation invite;
    try {
      invite = Invitation(token.text.trim());
    } on FormatException {
      throw const FormatException('Неверный код приглашения VNC.');
    } finally {
      token.clear();
    }
    final tls = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
    final wire = await SecureSocket.connect(
      remote.host,
      remote.port,
      context: tls,
      onBadCertificate: (cert) => invite.accepts(cert.der),
      timeout: const Duration(seconds: 12),
    );
    if (!live(id) ||
        wire.peerCertificate == null ||
        !invite.accepts(wire.peerCertificate!.der)) {
      wire.destroy();
      fail(id, 'Сертификат не соответствует приглашению.');
      return;
    }
    socket = wire;
    unawaited(
      wire.done.then<void>((_) {
        fail(id);
      }, onError: (Object _) => fail(id)),
    );
    wire.add(invite.bytes.sublist(32));
    await wire.flush();
    if (!live(id)) return;
    final session = RfbViewer(
      boundedChunks(wire),
      wire.add,
      control: invite.control,
      onReady: () {
        if (live(id)) {
          active = true;
          ready(id);
        }
      },
    );
    setState(() {
      viewer = session;
      status = 'Ожидаем согласия';
    });
  }

  @override
  Widget connected() {
    final id = generation;
    final view = viewer;
    if (view != null) {
      return RfbSurface(
        viewer: view,
        until: until,
        onEnd: () {
          if (live(id)) {
            if (active) {
              finish();
            } else {
              fail(id, 'Сеанс не подтверждён целевой стороной.');
            }
          }
        },
      );
    }
    if (!hosting) return const Center(child: CircularProgressIndicator());
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: peer.isNotEmpty
              ? AssistanceConsent(
                  session: '$id',
                  operatorName: 'Участник по приглашению',
                  device: peer,
                  control: control,
                  until: until,
                  active: active,
                  onAccept: () {
                    if (live(id)) {
                      helper?.stdin.writeln('accept');
                      setState(() => status = 'Подтвердите доступ в Windows');
                    }
                  },
                  onStop: () {
                    if (live(id)) finish();
                  },
                )
              : Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 16,
                      children: [
                        Text(
                          control ? 'Просмотр и управление' : 'Только просмотр',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const Text(
                          'Передайте адрес и одноразовый код доверенному человеку по защищённому каналу. Срок приглашения — 3 минуты. Запрос потребует подтверждения на этом ПК.',
                        ),
                        SelectableText(endpoint.toString()),
                        if (code.isNotEmpty)
                          SelectableText(code)
                        else
                          const LinearProgressIndicator(),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  @override
  void disconnect() {
    final child = helper;
    helper = null;
    if (child != null) unawaited(_stopHost(child));
    final old = viewer;
    viewer = null;
    if (old != null) unawaited(old.close());
    socket?.destroy();
    socket = null;
    peer = code = '';
    active = false;
    token.clear();
  }

  Future<void> _stopHost(Process child) async {
    // Let the console release held keys and mouse buttons before exiting.
    try {
      await child.stdin.close().timeout(const Duration(milliseconds: 300));
      await child.exitCode.timeout(const Duration(seconds: 1));
    } catch (_) {
      child.kill();
    }
  }

  @override
  void dispose() {
    super.dispose();
    token.dispose();
  }
}
