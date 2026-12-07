import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// Error code the native plugin sends when a newer load aborts one in progress.
const abortErrorCode = 10000000;

/// Stands in for the native just_audio plugin. It reports a stream that cannot
/// be opened the way the Android plugin does: as the `errorCode` of a playback
/// event, and as a failed load when the failure happens while loading.
class FakeAudioPlatform extends JustAudioPlatform {
  /// Stream URLs that cannot be opened.
  final failing = <String>{};

  /// The stream URLs of every load, in the order the player asked for them.
  final loadedUrls = <List<String>>[];

  /// The request headers of every source the player was given, in the order
  /// it asked for them: first the sources of each load, then each insert.
  final sourceHeaders = <Map<String, String>?>[];

  /// The position each load was asked to start at, in load order.
  final initialPositions = <Duration?>[];

  /// The audio attributes the player was given, in order. Each one makes
  /// Android start a new audio session, which drops the equalizer.
  final audioAttributes = <SetAndroidAudioAttributesRequest>[];

  /// While set and not completed, loads wait for it.
  Completer<void>? loadGate;

  final _players = <String, FakePlatformPlayer>{};

  /// Makes [FakeAudioPlatform] the just_audio plugin and silences the audio
  /// session plugin.
  static FakeAudioPlatform install() {
    final platform = FakeAudioPlatform();
    JustAudioPlatform.instance = platform;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
    return platform;
  }

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      _players[request.id] = FakePlatformPlayer(this, request.id);

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    await _players.remove(request.id)?.dispose(DisposeRequest());
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    for (final player in _players.values) {
      await player.dispose(DisposeRequest());
    }
    _players.clear();
    return DisposeAllPlayersResponse();
  }
}

class FakePlatformPlayer extends AudioPlayerPlatform {
  FakePlatformPlayer(this._platform, super.id);

  final FakeAudioPlatform _platform;
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  List<String> _urls = [];
  int? _index;
  var _state = ProcessingStateMessage.idle;
  int? _errorCode;
  String? _errorMessage;
  var _loads = 0;
  var _loading = false;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  void _emit() {
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: _state,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: const Duration(minutes: 3),
        icyMetadata: null,
        currentIndex: _index,
        androidAudioSessionId: null,
        errorCode: _errorCode,
        errorMessage: _errorMessage,
      ),
    );
  }

  PlatformException _sendError(int code, String message, {bool toIdle = true}) {
    _errorCode = code;
    _errorMessage = message;
    if (toIdle) _state = ProcessingStateMessage.idle;
    _emit();
    return PlatformException(code: '$code', message: message);
  }

  PlatformException? _open(int index) {
    _index = index;
    _errorCode = null;
    _errorMessage = null;
    if (_platform.failing.contains(_urls[index])) {
      return _sendError(500, 'Source error');
    }
    _state = ProcessingStateMessage.ready;
    _emit();
    return null;
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    if (_loading) {
      _sendError(abortErrorCode, 'Connection aborted', toIdle: false);
    }
    final load = ++_loads;
    _loading = true;
    final playlist =
        request.audioSourceMessage as ConcatenatingAudioSourceMessage;
    _urls = [
      for (final child in playlist.children)
        (child as UriAudioSourceMessage).uri,
    ];
    _platform.loadedUrls.add(List.of(_urls));
    _platform.sourceHeaders.addAll([
      for (final child in playlist.children)
        (child as UriAudioSourceMessage).headers,
    ]);
    _platform.initialPositions.add(request.initialPosition);
    _index = request.initialIndex ?? 0;
    _state = ProcessingStateMessage.loading;
    _errorCode = null;
    _errorMessage = null;
    _emit();
    final gate = _platform.loadGate;
    if (gate != null) await gate.future;
    if (load != _loads) {
      throw PlatformException(
        code: '$abortErrorCode',
        message: 'Connection aborted',
      );
    }
    _loading = false;
    final error = _open(_index!);
    if (error != null) throw error;
    return LoadResponse(duration: const Duration(minutes: 3));
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest request,
  ) async {
    _urls.insertAll(request.index, [
      for (final child in request.children)
        (child as UriAudioSourceMessage).uri,
    ]);
    _platform.sourceHeaders.addAll([
      for (final child in request.children)
        (child as UriAudioSourceMessage).headers,
    ]);
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async {
    _urls.removeRange(request.startIndex, request.endIndex);
    final current = _index;
    if (current != null && current >= request.endIndex) {
      _index = current - (request.endIndex - request.startIndex);
    } else if (current != null && current >= request.startIndex) {
      _index = request.startIndex.clamp(0, _urls.length - 1);
    }
    _emit();
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _index = request.index ?? _index ?? 0;
    // The new track is not ready until it has been opened.
    _state = ProcessingStateMessage.loading;
    _emit();
    _open(_index!);
    return SeekResponse();
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async {
    _platform.audioAttributes.add(request);
    return SetAndroidAudioAttributesResponse();
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();

  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(
    AudioEffectSetEnabledRequest request,
  ) async => AudioEffectSetEnabledResponse();

  @override
  Future<AndroidEqualizerGetParametersResponse> androidEqualizerGetParameters(
    AndroidEqualizerGetParametersRequest request,
  ) async => AndroidEqualizerGetParametersResponse(
    parameters: AndroidEqualizerParametersMessage(
      minDecibels: -15,
      maxDecibels: 15,
      bands: [
        for (var i = 0; i < 5; i++)
          AndroidEqualizerBandMessage(
            index: i,
            lowerFrequency: 0,
            upperFrequency: 0,
            centerFrequency: 0,
            gain: 0,
          ),
      ],
    ),
  );

  @override
  Future<AndroidEqualizerBandSetGainResponse> androidEqualizerBandSetGain(
    AndroidEqualizerBandSetGainRequest request,
  ) async => AndroidEqualizerBandSetGainResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    unawaited(_events.close());
    return DisposeResponse();
  }
}
