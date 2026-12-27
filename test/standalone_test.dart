import 'dart:convert';
import 'dart:typed_data';

import 'package:client_apps/common/endpoint.dart';
import 'package:client_apps/rdp/main.dart' as rdp;
import 'package:client_apps/ssh/main.dart' as ssh;
import 'package:client_apps/vnc/main.dart' as vnc;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Only connect plus a numeric destination is accepted', () {
    expect(Endpoint.initial([]), isEmpty);
    expect(Endpoint.initial(['connect', '100.64.1.2']), '100.64.1.2');
    expect(Endpoint('fd00::7', 5900).toString(), '[fd00::7]:5900');
    for (final arg in [
      'localhost',
      '127.0.0.1',
      '::1',
      '::ffff:127.0.0.1',
      '10.1.2.3 /admin',
      'fe80::1%12',
      '0.0.0.0',
    ]) {
      expect(
        () => Endpoint.initial(['connect', arg]),
        throwsFormatException,
        reason: arg,
      );
    }
    expect(
      () => Endpoint.initial(['host', '100.64.1.2']),
      throwsFormatException,
    );
    expect(
      () => Endpoint.initial(['connect', '100.64.1.2', 'extra']),
      throwsFormatException,
    );
    expect(() => Endpoint('100.64.1.2', 65536), throwsFormatException);
  });
  test('RDP preserves every byte across a 64 KiB boundary', () async {
    final data = Uint8List.fromList(List.generate(131073, (i) => i % 256));
    final pieces = await boundedChunks(Stream.value(data)).toList();
    expect(pieces.map((p) => p.length), [65536, 65536, 1]);
    expect(pieces.expand((p) => p), data);
  });
  test('Certificate, mode and invitation length are checked before VNC', () {
    final cert = [1, 2, 3];
    final data = Uint8List(65)..setAll(0, sha256.convert(cert).bytes);
    String encode() => base64Url.encode(data).replaceAll('=', '');
    final view = vnc.Invitation(encode());
    expect(view.control, isFalse);
    expect(view.accepts(cert), isTrue);
    expect(view.accepts([1, 2]), isFalse);
    data[32] = 1;
    expect(vnc.Invitation(encode()).control, isTrue);
    data[32] = 2;
    expect(() => vnc.Invitation(encode()), throwsFormatException);
    expect(() => vnc.Invitation('bad'), throwsFormatException);
  });
  for (final entry in <String, Widget Function(List<String>)>{
    'SSH': ssh.SshPage.new,
    'RDP': rdp.RdpPage.new,
    'VNC': vnc.VncPage.new,
  }.entries) {
    testWidgets(
      '${entry.key} displays the selected address without starting a session',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(home: entry.value(['connect', '100.64.1.2'])),
        );
        final field = tester.widget<TextField>(find.byType(TextField).first);
        expect(field.controller!.text, '100.64.1.2');
        expect(find.text(entry.key), findsOneWidget);
        expect(find.text('Завершить'), findsNothing);
        if (entry.key == 'VNC') {
          await tester.tap(find.text('Показать экран'));
          await tester.pumpAndSettle();
          expect(find.text('Создать приглашение'), findsOneWidget);
          expect(
            tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
            isFalse,
          );
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
