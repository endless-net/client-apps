import 'dart:io';
import 'dart:typed_data';

enum LoginResult { connected, untrusted, denied, unavailable }

final class Endpoint {
  Endpoint(String address, this.port) : host = validAddress(address) {
    if (port < 1 || port > 65535) throw const FormatException('Проверьте порт');
  }
  final String host;
  final int port;
  static String validAddress(String input) {
    final ip = InternetAddress.tryParse(input.trim());
    if (ip == null ||
        ip.isLoopback ||
        ip.isMulticast ||
        ip.isLinkLocal ||
        ip.address.contains('%') ||
        ip == InternetAddress.anyIPv4 ||
        ip == InternetAddress.anyIPv6 ||
        ip.address.toLowerCase().startsWith('::ffff:') ||
        ip.address == '255.255.255.255') {
      throw const FormatException('Введите сетевой IP-адрес устройства');
    }
    return ip.address;
  }

  static String initial(List<String> args) {
    if (args.isEmpty) return '';
    if (args.length != 2 || args.first != 'connect') {
      throw const FormatException('Неизвестное действие');
    }
    return validAddress(args.last);
  }

  @override
  String toString() => host.contains(':') ? '[$host]:$port' : '$host:$port';
}

Stream<Uint8List> boundedChunks(Stream<Uint8List> stream) async* {
  await for (final bytes in stream) {
    for (var i = 0; i < bytes.length; i += 65536) {
      yield Uint8List.sublistView(bytes, i, (i + 65536).clamp(0, bytes.length));
    }
  }
}
