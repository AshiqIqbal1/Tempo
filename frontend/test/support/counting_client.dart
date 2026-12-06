import 'package:http/http.dart' as http;

/// Wraps a client and records every request and every close() call.
class CountingClient extends http.BaseClient {
  CountingClient(this._inner);

  final http.Client _inner;
  final List<http.BaseRequest> sent = [];
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent.add(request);
    return _inner.send(request);
  }

  @override
  void close() {
    closeCount++;
    _inner.close();
  }
}
