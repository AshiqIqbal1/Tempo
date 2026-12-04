import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/api/api_client.dart';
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
  test(
    'a server answering /health is accepted without other requests',
    () async {
      final log = <String>[];
      final probe = _probe({
        '/health': http.Response('{"status":"ok"}', 200),
      }, log: log);
      final result = await probe.check(_url);
      expect(result, isA<ServerReachable>());
      expect((result as ServerReachable).url, _url);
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
      result.describe(),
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
      result.describe(),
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
    expect(result.describe(), contains('HTTP 500'));
  });

  test('a refused connection is unreachable', () async {
    final probe = ServerProbe(
      MockClient((req) async => throw http.ClientException('refused', req.url)),
    );
    final result = await probe.check(_url);
    expect(result, isA<ServerUnreachable>());
    expect(result.describe(), 'Could not reach http://192.168.1.10:8081');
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

  group('redirects', () {
    http.Response redirect(String location) =>
        http.Response('', 308, headers: {'location': location});

    test(
      'an http to https redirect on the same host saves https and keeps the sub-path',
      () async {
        final seen = <Uri>[];
        final probe = ServerProbe(
          MockClient((req) async {
            seen.add(req.url);
            if (req.url.scheme == 'http') {
              return redirect('https://music.example.com${req.url.path}');
            }
            return http.Response('{"status":"ok"}', 200);
          }),
        );
        final typed = Uri.parse('http://music.example.com/tempo');
        final result = await probe.check(typed);
        expect(result, isA<ServerReachable>());
        expect(
          (result as ServerReachable).url,
          Uri.parse('https://music.example.com/tempo'),
        );
        expect(
          result.describe(),
          'Connected to https://music.example.com/tempo',
        );
        expect(seen.map((u) => '$u'), [
          'http://music.example.com/tempo/health',
          'https://music.example.com/tempo/health',
        ]);
      },
    );

    test('a redirect to another host is reported, not followed', () async {
      final seen = <Uri>[];
      final probe = ServerProbe(
        MockClient((req) async {
          seen.add(req.url);
          return redirect('https://music.example.com/health');
        }),
      );
      final result = await probe.check(_url);
      expect(result, isA<ServerRedirected>());
      expect(
        result.describe(),
        'The server at http://192.168.1.10:8081 redirects to '
        'https://music.example.com. Enter that address instead.',
      );
      expect(seen.map((u) => u.host).toSet(), {'192.168.1.10'});
    });

    group('when the https address then fails, it is the one named', () {
      ServerProbe probe(MockClientHandler https, {Duration? timeout}) =>
          ServerProbe(
            MockClient((req) async {
              if (req.url.scheme == 'http') {
                return redirect('https://music.example.com${req.url.path}');
              }
              return https(req);
            }),
            timeout: timeout ?? ServerProbe.defaultTimeout,
          );
      final typed = Uri.parse('http://music.example.com');

      test('a TLS handshake failure', () async {
        final result = await probe(
          (_) async => throw const HandshakeException('untrusted certificate'),
        ).check(typed);
        expect(result, isA<ServerUnreachable>());
        expect(result.describe(), 'Could not reach https://music.example.com');
      });

      test('a proxy error', () async {
        final result = await probe(
          (_) async => http.Response('Bad Gateway', 502),
        ).check(typed);
        expect(
          result.describe(),
          'The server at https://music.example.com returned an error '
          '(HTTP 502)',
        );
      });

      test('no answer before the timeout', () async {
        final result = await probe(
          (_) => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 100),
        ).check(typed);
        expect(result.describe(), 'Could not reach https://music.example.com');
      });
    });

    test('an https to http downgrade is reported, not saved', () async {
      final seen = <Uri>[];
      final probe = ServerProbe(
        MockClient((req) async {
          seen.add(req.url);
          if (req.url.scheme == 'https') {
            return redirect('http://music.example.com${req.url.path}');
          }
          return http.Response('{"status":"ok"}', 200);
        }),
      );
      final typed = Uri.parse('https://music.example.com');
      final result = await probe.check(typed);
      expect(result, isA<ServerRedirected>());
      expect(
        result.describe(),
        'The server at https://music.example.com redirects to '
        'http://music.example.com. Enter that address instead.',
      );
      expect(seen.map((u) => u.scheme).toSet(), {'https'});
    });

    test(
      'an http to https redirect that also changes the port is reported',
      () async {
        final seen = <Uri>[];
        final probe = ServerProbe(
          MockClient((req) async {
            seen.add(req.url);
            if (req.url.scheme == 'http') {
              return redirect('https://music.example.com${req.url.path}');
            }
            return http.Response('{"status":"ok"}', 200);
          }),
        );
        final typed = Uri.parse('http://music.example.com:8081');
        final result = await probe.check(typed);
        expect(result, isA<ServerRedirected>());
        expect(
          (result as ServerRedirected).to,
          Uri.parse('https://music.example.com'),
        );
        expect(seen, hasLength(1));
      },
    );

    Future<HttpServer> serve(void Function(HttpRequest request) handle) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen(handle);
      return server;
    }

    test(
      'a real server moving to another port is reported, not followed',
      () async {
        var targetRequests = 0;
        final target = await serve((request) {
          targetRequests++;
          request.response.write('{"status":"ok"}');
          request.response.close();
        });
        final origin = await serve((request) {
          request.response
            ..statusCode = 308
            ..headers.set(
              'location',
              'http://127.0.0.1:${target.port}${request.uri.path}',
            );
          request.response.close();
        });
        final client = createHttpClient();
        addTearDown(client.close);

        final result = await ServerProbe(
          client,
        ).check(Uri.parse('http://127.0.0.1:${origin.port}'));
        expect(result, isA<ServerRedirected>());
        expect(
          (result as ServerRedirected).to,
          Uri.parse('http://127.0.0.1:${target.port}'),
        );
        expect(targetRequests, 0);
      },
    );

    test('a real redirect to another host is never requested', () async {
      var targetRequests = 0;
      final target = await serve((request) {
        targetRequests++;
        request.response.write('{"status":"ok"}');
        request.response.close();
      });
      final origin = await serve((request) {
        request.response
          ..statusCode = 301
          ..headers.set(
            'location',
            'http://localhost:${target.port}${request.uri.path}',
          );
        request.response.close();
      });
      final client = createHttpClient();
      addTearDown(client.close);

      final result = await ServerProbe(
        client,
      ).check(Uri.parse('http://127.0.0.1:${origin.port}'));
      expect(result, isA<ServerRedirected>());
      expect(
        (result as ServerRedirected).to,
        Uri.parse('http://localhost:${target.port}'),
      );
      expect(targetRequests, 0);
    });
  });
}
