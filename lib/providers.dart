import 'dart:async';

import 'package:anywherelan/api.dart';
import 'package:anywherelan/entities.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

/// Single shared [http.Client] for the lifetime of the app.
final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// Single [ApiClient] that wraps [httpClientProvider].
final apiProvider = Provider<ApiClient>((ref) {
  return ApiClient(ref.watch(httpClientProvider));
});

/// Global server-availability flag. Rehomed from the deleted
/// `data_service.dart`. Kept as a [ValueNotifier] so the existing
/// `ValueListenableBuilder<bool>` wraps in the `*Page` adapters work
/// unchanged. Polling notifiers update it via [_PollingAsyncNotifier].
final isServerAvailable = ValueNotifier<bool>(true);

/// Lifecycle switch. `active` while the app is in the foreground,
/// `paused` when backgrounded. Written from `didChangeAppLifecycleState`;
/// read by [_PollingAsyncNotifier] via `ref.watch` so flipping the state
/// rebuilds the notifier, which cancels or restarts its timer accordingly.
enum PollingPolicy { active, paused }

class PollingPolicyNotifier extends Notifier<PollingPolicy> {
  @override
  PollingPolicy build() => PollingPolicy.active;

  void setPolicy(PollingPolicy policy) => state = policy;
}

final pollingPolicyProvider = NotifierProvider<PollingPolicyNotifier, PollingPolicy>(
  PollingPolicyNotifier.new,
);

// The timers below handle recovery. The two non-polled lists only reload on
// an explicit refresh or when their screen is opened again.
Duration? _noRetry(int retryCount, Object error) => null;

/// Base class for the backend polling notifiers. Performs an initial fetch on
/// build, then polls at a fixed 3s cadence while [pollingPolicyProvider] is
/// `active`, and at [backgroundInterval] (by default not at all) while it is
/// `paused`. No backoff on failure: the backend is always localhost and fast
/// recovery is the priority.
abstract class _PollingAsyncNotifier<T> extends AsyncNotifier<T> {
  static const _interval = Duration(seconds: 3);
  Ref? _activeRef;

  Future<T> fetch();

  /// How often to poll in the background; null stops polling there.
  Duration? get backgroundInterval => null;

  @override
  Future<T> build() async {
    // On a policy change, Ref.mounted can stay true until the next build.
    // With no active listeners that build may be deferred indefinitely.
    final current = ref;
    _activeRef = current;
    Timer? timer;
    current.onDispose(() {
      _activeRef = null;
      timer?.cancel();
    });

    final policy = current.watch(pollingPolicyProvider);
    try {
      return await _guardedFetch(current);
    } finally {
      final interval = policy == PollingPolicy.active ? _interval : backgroundInterval;
      if (interval != null && current == _activeRef) {
        timer = Timer.periodic(interval, (_) => refresh());
      }
    }
  }

  Future<T> _guardedFetch(Ref current) async {
    try {
      final value = await fetch();
      if (current == _activeRef) isServerAvailable.value = true;
      return value;
    } catch (_) {
      if (current == _activeRef) isServerAvailable.value = false;
      rethrow;
    }
  }

  /// Force a fresh read after a mutation. Does not reset timer cadence.
  Future<void> refresh() async {
    final current = _activeRef;
    if (current == null) return;
    final result = await AsyncValue.guard(() => _guardedFetch(current));
    if (current == _activeRef) state = result;
  }
}

class MyPeerInfoNotifier extends _PollingAsyncNotifier<MyPeerInfo> {
  @override
  Future<MyPeerInfo> fetch() => ref.read(apiProvider).fetchMyPeerInfo();
}

final myPeerInfoProvider = AsyncNotifierProvider<MyPeerInfoNotifier, MyPeerInfo>(
  MyPeerInfoNotifier.new,
  retry: _noRetry,
);

class KnownPeersNotifier extends _PollingAsyncNotifier<List<KnownPeer>?> {
  @override
  Future<List<KnownPeer>?> fetch() => ref.read(apiProvider).fetchKnownPeers();
}

final knownPeersProvider = AsyncNotifierProvider<KnownPeersNotifier, List<KnownPeer>?>(
  KnownPeersNotifier.new,
  retry: _noRetry,
);

class AvailableProxiesNotifier extends _PollingAsyncNotifier<ListAvailableProxiesResponse?> {
  @override
  Future<ListAvailableProxiesResponse?> fetch() => ref.read(apiProvider).fetchAvailableProxies();
}

final availableProxiesProvider =
    AsyncNotifierProvider<AvailableProxiesNotifier, ListAvailableProxiesResponse?>(
      AvailableProxiesNotifier.new,
      retry: _noRetry,
    );

class AvailableVPNGatewaysNotifier extends _PollingAsyncNotifier<ListAvailableVPNGatewaysResponse?> {
  @override
  Future<ListAvailableVPNGatewaysResponse?> fetch() => ref.read(apiProvider).fetchAvailableVPNGateways();
}

final availableVPNGatewaysProvider =
    AsyncNotifierProvider<AvailableVPNGatewaysNotifier, ListAvailableVPNGatewaysResponse?>(
      AvailableVPNGatewaysNotifier.new,
      retry: _noRetry,
    );

/// Incoming friend requests. Shown as cards in the peers list and as
/// notifications by [NotificationsService], which listens to this provider;
/// it keeps polling in the background because a notification is most useful
/// there.
class AuthRequestsNotifier extends _PollingAsyncNotifier<List<AuthRequest>> {
  @override
  Duration? get backgroundInterval => const Duration(seconds: 8);

  @override
  Future<List<AuthRequest>> fetch() => ref.read(apiProvider).fetchAuthRequests();
}

final authRequestsProvider = AsyncNotifierProvider<AuthRequestsNotifier, List<AuthRequest>>(
  AuthRequestsNotifier.new,
  retry: _noRetry,
);

/// Invite links owned by this device. Deliberately *not* polled: invites only
/// change when this app creates or revokes one, which refreshes it explicitly
/// with `ref.invalidate(invitesProvider)`.
///
/// `autoDispose` is what keeps the one thing this app does *not* control —
/// a peer redeeming a link, which moves `usedCount` and can turn a link
/// `used_up` — from going stale: with no listeners left the cache is dropped,
/// so re-opening the screen refetches instead of showing last session's counts.
final invitesProvider = FutureProvider.autoDispose<List<Invite>>(
  (ref) => ref.watch(apiProvider).fetchInvites(),
  retry: _noRetry,
);

/// Peers whose requests are declined without asking. Not polled, for the same
/// reason as [invitesProvider]: the list only changes when this app declines,
/// removes, adds or unblocks a peer. `autoDispose` covers the changes made on
/// other screens, by refetching when this one is opened again.
final blockedPeersProvider = FutureProvider.autoDispose<List<BlockedPeer>>(
  (ref) => ref.watch(apiProvider).fetchBlockedPeers(),
  retry: _noRetry,
);

/// Refresh all polling providers. Each stores its own result or error.
Future<void> refreshProviders(ProviderContainer container) => Future.wait([
  container.read(myPeerInfoProvider.notifier).refresh(),
  container.read(knownPeersProvider.notifier).refresh(),
  container.read(availableProxiesProvider.notifier).refresh(),
  container.read(availableVPNGatewaysProvider.notifier).refresh(),
  container.read(authRequestsProvider.notifier).refresh(),
]);

/// After Android starts or restarts the backend, peers keep connecting
/// even after the API responds. Keep polling every 200ms for about 2s
/// so peers show up as online without waiting for the next 3s poll.
Future<void> refreshProvidersRepeated(ProviderContainer container) async {
  await refreshProviders(container).catchError((_) {});
  for (var i = 0; i < 10; i++) {
    await Future.delayed(const Duration(milliseconds: 200));
    await refreshProviders(container).catchError((_) {});
  }
}
