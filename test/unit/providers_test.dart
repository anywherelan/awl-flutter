import 'dart:async';

import 'package:anywherelan/api.dart';
import 'package:anywherelan/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';

import '../helpers/mock_http_client.dart';

void main() {
  setUpAll(registerHttpFallbacks);

  // Use the widget test clock to advance the real polling timers.
  final paths = <String>[];
  late Future<http.Response> Function() reply;

  ProviderContainer start() {
    final oldAddress = serverAddress;
    final oldAvailability = isServerAvailable.value;
    serverAddress = 'http://test.local';
    paths.clear();
    reply = () async => http.Response('[]', 200);
    final client = MockHttpClient();
    when(() => client.get(any())).thenAnswer((call) {
      paths.add((call.positionalArguments.single as Uri).path);
      return reply();
    });
    addTearDown(() {
      isServerAvailable.value = oldAvailability;
      serverAddress = oldAddress;
    });
    return ProviderContainer(overrides: [httpClientProvider.overrideWithValue(client)]);
  }

  testWidgets('failed requests wait for polling or explicit invalidation', (tester) async {
    final container = start();
    reply = () async => throw http.ClientException('offline');
    container.listen(knownPeersProvider, (_, _) {});
    container.listen(invitesProvider, (_, _) {});
    container.listen(blockedPeersProvider, (_, _) {});
    await tester.pump(Duration.zero);
    expect(container.read(knownPeersProvider).hasError, isTrue);
    expect(container.read(invitesProvider).hasError, isTrue);
    expect(container.read(blockedPeersProvider).hasError, isTrue);
    expect(isServerAvailable.value, isFalse);
    expect(paths, unorderedEquals([getKnownPeersPath, getInvitesPath, getBlockedPeersPath]));
    paths.clear();

    reply = () async => http.Response('[]', 200);
    await tester.pump(const Duration(milliseconds: 2999));
    expect(paths, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(paths, [getKnownPeersPath]);
    expect(isServerAvailable.value, isTrue);
    expect(container.read(knownPeersProvider).requireValue, isEmpty);

    container.invalidate(invitesProvider);
    await tester.pump(Duration.zero);
    expect(paths, [getKnownPeersPath, getInvitesPath]);
    container.dispose();
  });

  testWidgets('only friend requests keep polling in the background, then both timers resume', (tester) async {
    final container = start();
    final policy = container.read(pollingPolicyProvider.notifier);
    container.listen(knownPeersProvider, (_, _) {});
    container.listen(authRequestsProvider, (_, _) {});
    await tester.pump(Duration.zero);
    policy.setPolicy(PollingPolicy.paused);
    await tester.pump(Duration.zero);
    paths.clear();

    await tester.pump(const Duration(seconds: 7));
    expect(paths, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(paths, [getAuthRequestsPath]);

    policy.setPolicy(PollingPolicy.active);
    await tester.pump(Duration.zero);
    paths.clear();
    await tester.pump(const Duration(seconds: 3));
    expect(paths, unorderedEquals([getKnownPeersPath, getAuthRequestsPath]));
    container.dispose();
    paths.clear();
    await tester.pump(const Duration(seconds: 9));
    expect(paths, isEmpty);
  });

  testWidgets('refresh preserves the cadence and ignores a result from before pause', (tester) async {
    final container = start();
    container.listen(knownPeersProvider, (_, _) {});
    await tester.pump(Duration.zero);
    paths.clear();
    await tester.pump(const Duration(seconds: 2));
    await container.read(knownPeersProvider.notifier).refresh();
    expect(paths, [getKnownPeersPath]);

    final pending = Completer<http.Response>();
    reply = () => pending.future;
    await tester.pump(const Duration(seconds: 1));
    expect(paths, [getKnownPeersPath, getKnownPeersPath]);
    reply = () async => http.Response('[]', 200);
    container.read(pollingPolicyProvider.notifier).setPolicy(PollingPolicy.paused);
    await tester.pump(Duration.zero);
    pending.completeError(http.ClientException('stale'));
    await tester.pump(Duration.zero);

    expect(container.read(knownPeersProvider).hasError, isFalse);
    expect(container.read(knownPeersProvider).requireValue, isEmpty);
    expect(isServerAvailable.value, isTrue);
    container.dispose();
  });

  testWidgets('a late response cannot restart foreground polling', (tester) async {
    final container = start();
    final pending = Completer<http.Response>();
    reply = () => pending.future;
    container.listen(authRequestsProvider, (_, _) {});
    await tester.pump(Duration.zero);
    reply = () async => http.Response('[]', 200);
    container.read(pollingPolicyProvider.notifier).setPolicy(PollingPolicy.paused);
    await tester.pump(Duration.zero);
    expect(container.read(authRequestsProvider).requireValue, isEmpty);
    paths.clear();

    pending.completeError(http.ClientException('stale'));
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(seconds: 7));
    expect(paths, isEmpty);
    expect(isServerAvailable.value, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(paths, [getAuthRequestsPath]);
    container.dispose();
  });

  for (final pausedListener in [false, true]) {
    final scenario = pausedListener ? 'a paused listener' : 'no listener';
    testWidgets('a late initial response cannot restart polling with $scenario', (tester) async {
      final container = start();
      final policy = container.read(pollingPolicyProvider.notifier);
      final pending = Completer<http.Response>();
      reply = () => pending.future;
      if (pausedListener) {
        container.listen(knownPeersProvider, (_, _) {}).pause();
      } else {
        container.read(knownPeersProvider.notifier);
      }
      expect(paths, [getKnownPeersPath]);
      policy.setPolicy(PollingPolicy.paused);
      await tester.pump(Duration.zero);

      // Reading the provider here would force the deferred rebuild.
      isServerAvailable.value = false;
      pending.complete(http.Response('[]', 200));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 10));
      container.dispose();
      expect(paths, [getKnownPeersPath]);
      expect(isServerAvailable.value, isFalse);
    });
  }

  testWidgets('a refresh that fails between invalidation and rebuild cannot publish an error', (
    tester,
  ) async {
    final container = start();
    final errors = <Object>[];
    container.listen(knownPeersProvider, (_, next) {
      if (next.hasError) errors.add(next.error!);
    });
    await tester.pump(Duration.zero);
    final pending = Completer<http.Response>();
    reply = () => pending.future;
    final refresh = container.read(knownPeersProvider.notifier).refresh();
    container.read(pollingPolicyProvider.notifier).setPolicy(PollingPolicy.paused);
    pending.completeError(http.ClientException('stale'));
    await refresh;

    // Check before the next pump can mask the error with a successful load.
    expect(paths, [getKnownPeersPath, getKnownPeersPath]);
    expect(errors, isEmpty);
    expect(isServerAvailable.value, isTrue);
    container.dispose();
  });
}
