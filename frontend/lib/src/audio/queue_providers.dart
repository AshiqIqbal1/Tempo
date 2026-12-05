import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/audio/queue_store.dart';

/// Where the play queue is kept between launches. Null, the default, keeps
/// nothing: `main()` swaps in the preferences-backed store.
final queueStoreProvider = Provider<QueueStore?>((ref) => null);
