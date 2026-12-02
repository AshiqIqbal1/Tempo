import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/api/server_probe.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _url = Uri.parse('http://192.168.1.10:8081');

ServerProbe _probe(
  Map<String, http.Response> routes, {
  List<String>? log,
  Duration? timeout,
}) => ServerProbe(
  MockClient((req) async {
    log?.add(req.url.path);
    return routes[req.url.path] ?? http.Response('404 page not found', 404);
  }),
  timeout: timeout ?? ServerProbe.defaultTimeout,
);

void main() {
  test('the whole check is capped at 10 s', () {
    expect(ServerProbe.defaultTimeout, const Duration(seconds: 10));
  });

  test(
    'a server answering /health is accepted without other requests',
    () async {
      final log = <String>[];
      final probe = _probe({
        '/health': http.Response('{"status":"ok"}', 200),
      }, log: log);
      expect(await probe.check(_url), isA<ServerReachable>());
      expect(log, ['/health']);
    },
  );

  test('without /health it falls back to GET /playlists', () async {
    final log = <String>[];
    final probe = _probe({
      '/playlists': http.Response(jsonEncode([]), 200),
    }, log: log);
    expect(await probe.check(_url), isA<ServerReachable>());
    expect(log, ['/health', '/playlists']);
  });

  test('the fallback accepts JSON null from an empty server', () async {
    final probe = _probe({'/playlists': http.Response('null\n', 200)});
    expect(await probe.check(_url), isA<ServerReachable>());
  });

  test(
    'a captive portal page at /health is not taken for a Tempo server',
    () async {
      final probe = ServerProbe(
        MockClient(
          (req) async => http.Response(
            '<html>Sign in to Wi-Fi</html>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      expect(await probe.check(_url), isA<ServerNotTempo>());
    },
  );

  test('another service answering "Healthy" at /health is rejected', () async {
    final log = <String>[];
    final probe = _probe({
      '/health': http.Response(
        'Healthy',
        200,
        headers: {'content-type': 'text/plain'},
      ),
    }, log: log);
    final result = await probe.check(_url);
    expect(result, isA<ServerNotTempo>());
    expect(
      result.describe(_url),
      'No Tempo server found at http://192.168.1.10:8081',
    );
    expect(log, ['/health', '/playlists']);
  });

  test('a server answering every path with an empty 200 is rejected', () async {
    final probe = ServerProbe(MockClient((_) async => http.Response('', 200)));
    expect(await probe.check(_url), isA<ServerNotTempo>());
  });

  test('a JSON object at /playlists is rejected', () async {
    final probe = _probe({'/playlists': http.Response('{"items":[]}', 200)});
    expect(await probe.check(_url), isA<ServerNotTempo>());
  });

  test('a web server that is not Tempo is rejected', () async {
    final probe = _probe({});
    final result = await probe.check(_url);
    expect(result, isA<ServerNotTempo>());
    expect(
      result.describe(_url),
      'No Tempo server found at http://192.168.1.10:8081',
    );
  });

  test('an HTML page at /playlists is rejected', () async {
    final probe = _probe({'/playlists': http.Response('<html></html>', 200)});
    expect(await probe.check(_url), isA<ServerNotTempo>());
  });

  test('a server that only returns errors reports the status', () async {
    final probe = _probe({
      '/health': http.Response('failed', 500),
      '/playlists': http.Response('failed', 500),
    });
    final result = await probe.check(_url);
    expect(result, isA<ServerNotTempo>());
    expect(result.describe(_url), contains('HTTP 500'));
  });

  test('a refused connection is unreachable', () async {
    final probe = ServerProbe(
      MockClient((req) async => throw http.ClientException('refused', req.url)),
    );
    final result = await probe.check(_url);
    expect(result, isA<ServerUnreachable>());
    expect(result.describe(_url), 'Could not reach http://192.168.1.10:8081');
  });

  test(
    'a server that never answers is unreachable once the timeout passes',
    () async {
      final probe = ServerProbe(
        MockClient((_) => Completer<http.Response>().future),
        timeout: const Duration(milliseconds: 50),
      );
      expect(await probe.check(_url), isA<ServerUnreachable>());
    },
  );

  test('the timeout covers the fallback request too', () async {
    var calls = 0;
    final probe = ServerProbe(
      MockClient((req) async {
        calls++;
        if (req.url.path == '/health') {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return http.Response('404 page not found', 404);
        }
        return Completer<http.Response>().future;
      }),
      timeout: const Duration(milliseconds: 100),
    );
    final watch = Stopwatch()..start();
    expect(await probe.check(_url), isA<ServerUnreachable>());
    expect(calls, 2);
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));
  });
}
