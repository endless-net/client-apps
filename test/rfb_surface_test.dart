import 'dart:async';

import 'package:client_apps/vnc/rfb_surface.dart';
import 'package:client_apps/vnc/rfb_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('deadline interrupts waiting for a handshake', (tester) async {
    final input = StreamController<Uint8List>();
    final viewer = RfbViewer(input.stream, (_) => fail('write'), control: true);
    var ends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RfbSurface(
            viewer: viewer,
            until: DateTime.now().add(const Duration(seconds: 1)),
            onEnd: () => ends++,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(ends, 1);
    expect(viewer.isClosed, isTrue);
    expect(input.hasListener, isFalse);
    unawaited(input.close());
    await tester.pump();
  });
}
