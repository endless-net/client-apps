import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:client_apps/common/endpoint.dart';
import 'package:client_apps/common/host_trust.dart';
import 'package:client_apps/rdp/rdp_desktop.dart';
import 'package:client_apps/rdp/rdp_engine.dart';
import 'package:client_apps/ssh/ssh_terminal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart' show PhysicalKeyboardKey;

class _TestKeyBytes implements SSHSignature, SSHHostKey {
  @override
  Uint8List encode() => Uint8List.fromList([1, 2, 3]);
}

class _Engine implements RdpEngine {
  @override
  RdpPhase phase = RdpPhase.negotiating;
  @override
  String get fingerprint => 'ab' * 32;
  final pins = <bool>[];
  final users = <String>[];
  final events = <(bool, int, int, int)>[];
  bool closed = false;
  RdpFrame? next;
  @override
  bool pin(bool accept) {
    pins.add(accept);
    return true;
  }

  @override
  bool login(String user, String password) {
    users.add(user);
    return validLocalLogin(user, password);
  }

  bool full = false;
  final received = <int>[];
  @override
  FeedResult feed(Uint8List bytes) {
    if (closed) return FeedResult.closed;
    if (full) return FeedResult.full;
    received.addAll(bytes);
    return FeedResult.accepted;
  }

  @override
  Uint8List read() => Uint8List(0);
  @override
  RdpFrame? frame() {
    final f = next;
    next = null;
    return f;
  }

  @override
  bool input(bool mouse, int flags, int x, int y) {
    events.add((mouse, flags, x, y));
    return true;
  }

  @override
  void dispose() {
    closed = true;
  }
}

class _Pins implements RemotePins {
  final values = <String, String>{};
  @override
  Future<String?> read(String scope) async => values[scope];
  @override
  Future<bool> replace(String scope, String? previous, String next) async {
    if (values[scope] != previous) return false;
    values[scope] = next;
    return true;
  }
}

void main() {
  test(
    'RDP pauses TCP and retries the same chunk once when space returns',
    () async {
      final engine = _Engine()..full = true;
      final input = StreamController<Uint8List>(sync: true);
      final desktop = RdpDesktop(
        engine,
        (_) async => false,
        () => ('', ''),
        (_) {},
        (_) => fail('unexpected failure'),
        () {},
      );
      desktop.open(input.stream);
      input.add(Uint8List.fromList([1, 2]));
      input.add(Uint8List.fromList([3]));
      expect(input.isPaused, isTrue);
      desktop.poll();
      expect(engine.received, isEmpty);
      engine.full = false;
      desktop.poll();
      await Future<void>.delayed(Duration.zero);
      desktop.poll();
      expect(engine.received, [1, 2, 3]);
      desktop.dispose();
      await input.close();
    },
  );
  test('SSH startup distinguishes host trust, rejected login and unavailable service', () {
    const denied = LoginResult.denied;
    const untrusted = LoginResult.untrusted;
    const unavailable = LoginResult.unavailable;
    for (final (error, expected) in <(Object, LoginResult)>[
      (SSHAuthFailError('all methods refused'), denied),
      (SSHDisconnectError(14, ''), denied),
      (SSHAuthAbortError('', SSHDisconnectError(15, '')), denied),
      (SSHHostkeyError('signature'), untrusted),
      (SSHAuthAbortError('', SSHHostkeyError('signature')), untrusted),
      (SSHAuthAbortError('timeout'), unavailable),
      (SSHAuthAbortError('', SSHSocketError('lost')), unavailable),
      (SSHHandshakeError('protocol version'), unavailable),
      (SSHDisconnectError(10, 'authentication failed'), unavailable),
      (SSHChannelRequestError('PTY refused'), unavailable),
    ]) {
      expect(sshStartupFailure(error, hostRejected: false), expected);
    }
    expect(
      sshStartupFailure(SSHSocketError('closed'), hostRejected: true),
      untrusted,
    );
  });

  test('SSH signs only with the selected identity after host verification and discards a signature on close', () async {
    var live = true;
    final signed = <List<int>>[], result = Completer<SSHSignature>();
    final public = _TestKeyBytes();
    final key = SSHIdentity.custom(
      type: 'ssh-ed25519',
      publicKey: public,
      signer: (data) {
        signed.add(data.toList());
        return result.future;
      },
    );
    final login = SshKeyLogin('operator', [key], () => live);
    final selected = login.identities.single,
        message = Uint8List.fromList([7, 8]);
    expect(login.username, 'operator');
    expect(selected.toPublicKey(), same(public));
    expect(selected.shouldProbe, isTrue);
    await expectLater(selected.sign(message), throwsStateError);
    expect(signed, isEmpty);
    expect(await login.verify(() async => true), isTrue);
    final pending = selected.sign(message);
    live = false;
    result.complete(_TestKeyBytes());
    await expectLater(pending, throwsStateError);
    expect(signed, [
      [7, 8],
    ]);
    expect(login.authenticatedByKey, isFalse);
    live = true;
    await login.verify(() async => true);
    expect(await selected.sign(message), isA<SSHSignature>());
    expect(login.authenticatedByKey, isTrue);
    await login.verify(() async => false);
    await expectLater(selected.sign(message), throwsStateError);
    expect(login.authenticatedByKey, isFalse);
  });
  test('SSH PTY preserves terminal UTF-8, forwards input and resize, and releases both readers', () async {
    final pty = TerminalPty(),
        stdout = StreamController<Uint8List>(),
        stderr = StreamController<Uint8List>();
    final writes = <int>[], sizes = <(int, int, int, int)>[];
    pty.terminal.resize(92, 30, 700, 480);
    pty.attach(
      stdout.stream,
      stderr.stream,
      writes.addAll,
      (w, h, x, y) => sizes.add((w, h, x, y)),
      () => fail('unexpected stream failure'),
    );
    final text = utf8.encode('Привет');
    stdout.add(Uint8List.fromList(text.sublist(0, 1)));
    stdout.add(Uint8List.fromList(text.sublist(1)));
    await Future<void>.delayed(Duration.zero);
    expect(pty.terminal.buffer.getText(), contains('Привет'));
    pty.terminal.onOutput!('ls\r');
    pty.terminal.resize(110, 36, 900, 600);
    expect(writes, utf8.encode('ls\r'));
    expect(sizes, [(92, 30, 700, 480), (110, 36, 900, 600)]);
    pty.dispose();
    expect(pty.terminal.onOutput, isNull);
    expect(stdout.hasListener, isFalse);
    expect(stderr.hasListener, isFalse);
    await stdout.close();
    await stderr.close();
  });
  test('RDP waits for fingerprint decision, requests local credentials once and fences input', () async {
    final native = _Engine(), decision = Completer<bool>();
    final states = <LoginResult>[];
    final desktop = RdpDesktop(
      native,
      (_) => decision.future,
      () => ('operator', 'temporary'),
      (_) {},
      states.add,
      () {},
    );
    native.phase = RdpPhase.fingerprint;
    desktop.poll();
    desktop.send(false, 0, 30, 0);
    native.phase = RdpPhase.credentials;
    desktop.poll();
    expect(native.users, isEmpty);
    expect(native.events, isEmpty);
    decision.complete(true);
    await Future<void>.delayed(Duration.zero);
    desktop.poll();
    desktop.poll();
    expect(native.users, ['operator']);
    expect(native.pins, [true]);
    native.phase = RdpPhase.desktop;
    native.next = RdpFrame(
      2,
      1,
      Uint8List.fromList([10, 20, 30, 255, 40, 50, 60, 255]),
    );
    final drawn = Completer<void>();
    desktop.addListener(() {
      if (desktop.image != null && !drawn.isCompleted) drawn.complete();
    });
    desktop.poll();
    await drawn.future.timeout(const Duration(seconds: 5));
    expect((desktop.image!.width, desktop.image!.height), (2, 1));
    expect(states, [LoginResult.connected]);
    expect(rdpKey(PhysicalKeyboardKey.arrowLeft, true), (0x8100, 0x4b));
    desktop.send(false, 0x8100, 0x4b, 0);
    desktop.send(true, 0x9000, 1, 0);
    desktop.stop();
    desktop.send(true, 0x800, 0, 0);
    expect(native.events, [(false, 0x8100, 0x4b, 0), (true, 0x9000, 1, 0)]);
    expect(native.closed, isTrue);
    desktop.dispose();
  });
  test('RDP rejects a changed certificate before accessing credentials; close cancels a pending decision', () async {
    for (final close in [false, true]) {
      final native = _Engine()..phase = RdpPhase.fingerprint;
      final decision = Completer<bool>(), states = <LoginResult>[];
      final desktop = RdpDesktop(
        native,
        (_) => decision.future,
        () => throw StateError('credentials requested'),
        (_) {},
        states.add,
        () {},
      );
      desktop.poll();
      if (close) desktop.stop();
      decision.complete(close);
      await Future<void>.delayed(Duration.zero);
      expect(native.pins, close ? isEmpty : [false]);
      expect(states, close ? isEmpty : [LoginResult.untrusted]);
      expect(native.users, isEmpty);
      desktop.dispose();
    }
  });
  test('RDP propagates target login rejection and accepts only local account names', () {
    for (final user in [
      'DOMAIN\\alice',
      'user@example.org',
      'a/b',
      'u\x00ser',
    ]) {
      expect(validLocalLogin(user, 'pass'), isFalse);
    }
    final native = _Engine()..phase = RdpPhase.credentials;
    final states = <LoginResult>[];
    final desktop = RdpDesktop(
      native,
      (_) async => false,
      () => ('local', 'password'),
      (_) {},
      states.add,
      () {},
    );
    desktop.poll();
    native.phase = RdpPhase.loginFailed;
    desktop.poll();
    expect(states, [LoginResult.denied]);
    expect(native.closed, isTrue);
    desktop.dispose();
  });
  test('fingerprint confirmation is scoped to address and service and survives cancellation', () async {
    final pins = _Pins();
    final target = Endpoint('100.64.1.2', 22);
    final a = remotePinScope('ssh', target);
    final first = sha256.convert([1]).toString(),
        next = sha256.convert([2]).toString();
    final displayed =
        'SHA256:${base64.encode(sha256.convert([1]).bytes).replaceAll('=', '')}';
    expect(normalizeHostFingerprint(displayed), first);
    expect(normalizeHostFingerprint('fingerprint'), isNull);
    int prompted = 0;
    Future<bool> check(String value, bool accept) => verifyRemoteFingerprint(
      pins: pins,
      scope: a,
      sha256Hex: value,
      current: () => true,
      confirm: (old) async {
        prompted++;
        expect(old, value == first ? isNull : first);
        return accept;
      },
    );
    expect(await check(first, true), isTrue);
    expect(await check(first, false), isTrue);
    expect(prompted, 1);
    expect(await check(next, false), isFalse);
    expect(await pins.read(a), first);
    expect(await check(next, true), isTrue);
    expect(await pins.read(a), next);
    expect(remotePinScope('ssh', Endpoint('100.64.1.3', 22)), isNot(a));
    expect(await pins.read(remotePinScope('rdp', target)), isNull);
    expect(
      await pins.read(remotePinScope('ssh', Endpoint(target.host, 2222))),
      isNull,
    );
    final other = sha256.convert([3]).toString();
    expect(
      await verifyRemoteFingerprint(
        pins: pins,
        scope: a,
        sha256Hex: first,
        current: () => true,
        confirm: (_) async {
          pins.values[a] = other;
          return true;
        },
      ),
      isFalse,
    );
    expect(await pins.read(a), other);
  });
  test('corrupt or truncated pin journal cannot establish trust', () {
    final key = sha256.convert([1]).toString(),
        value = sha256.convert([2]).toString();
    final row = '$key $value', check = sha256.convert(ascii.encode(row));
    Uint8List record(String payload) =>
        Uint8List.fromList(ascii.encode('EN-REMOTE-TRUST-1\n$payload'));
    expect(
      WindowsRemotePins.decodeRemotePins(record('$row $check\n'))[key],
      value,
    );
    expect(
      () => WindowsRemotePins.decodeRemotePins(record('$row $check')),
      throwsFormatException,
    );
    expect(
      () => WindowsRemotePins.decodeRemotePins(record('$row $value\n')),
      throwsFormatException,
    );
  });
}
