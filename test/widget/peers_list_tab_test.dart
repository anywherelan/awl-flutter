import 'package:anywherelan/entities.dart';
import 'package:anywherelan/peers_list_tab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../fixtures/fixture_reader.dart';
import '../helpers/pump_app.dart';
import '../helpers/samples.dart';

List<KnownPeer> _loadPeers() {
  final list = loadFixtureJson('known_peers.json') as List<dynamic>;
  return list.cast<Map<String, dynamic>>().map(KnownPeer.fromJson).toList();
}

void main() {
  const desktopSize = wideSize;

  group('PeersListView', () {
    testWidgets('shows empty state when peers is null', (tester) async {
      await pumpAppWidget(tester, const PeersListView(peers: null), size: desktopSize);

      expect(find.text('No known peers'), findsOneWidget);
      expect(find.text('Use Add peer to connect to someone'), findsOneWidget);
    });

    testWidgets('shows empty state when peers is empty', (tester) async {
      await pumpAppWidget(tester, const PeersListView(peers: <KnownPeer>[]), size: desktopSize);

      expect(find.text('No known peers'), findsOneWidget);
    });

    testWidgets('renders fixture peers with display name and status summary', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(tester, PeersListView(peers: peers), size: desktopSize);

      // Each fixture peer's display name should appear in the list.
      for (final p in peers) {
        expect(find.text(p.displayName), findsOneWidget);
      }

      // Online indicator "<k>/<n> online" — fixture peer is connected+confirmed.
      final onlineCount = peers.where((p) => p.connected && p.confirmed).length;
      expect(find.text('$onlineCount/${peers.length} online'), findsOneWidget);
    });

    testWidgets('an incoming request is listed above the peers and not counted as one', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(
        tester,
        PeersListView(peers: peers, requests: [AuthRequest(otherPeerID, 'pixel-7', '')]),
        size: desktopSize,
      );

      expect(find.text('pixel-7'), findsOneWidget);
      expect(find.text('Incoming friend request'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('pixel-7')).dy,
        lessThan(tester.getTopLeft(find.text(peers.first.displayName)).dy),
      );
      final onlineCount = peers.where((p) => p.connected && p.confirmed).length;
      expect(find.text('$onlineCount/${peers.length} online'), findsOneWidget);
    });

    testWidgets('a request without a name comes from an unnamed peer', (tester) async {
      await pumpAppWidget(
        tester,
        PeersListView(peers: _loadPeers(), requests: [AuthRequest(otherPeerID, '  ', '')]),
        size: desktopSize,
      );

      expect(find.text('Unnamed peer'), findsOneWidget);
    });

    testWidgets('Respond and a tap on the card both open the request', (tester) async {
      final request = AuthRequest(otherPeerID, 'pixel-7', '');
      final opened = <AuthRequest>[];
      await pumpAppWidget(
        tester,
        PeersListView(peers: _loadPeers(), requests: [request], onRespond: (req) async => opened.add(req)),
        size: desktopSize,
      );

      await tester.tap(find.text('Respond'));
      await tester.tap(find.text('pixel-7'));
      await tester.pump();

      expect(opened, [request, request]);
    });

    testWidgets('requests are listed before there is any peer, with no empty state', (tester) async {
      await pumpAppWidget(
        tester,
        PeersListView(peers: const [], requests: [AuthRequest(otherPeerID, 'pixel-7', '')]),
        size: desktopSize,
      );

      expect(find.text('pixel-7'), findsOneWidget);
      expect(find.text('No known peers'), findsNothing);
      expect(find.textContaining('online'), findsNothing);
    });

    testWidgets('expanding a peer reveals action buttons that fire callbacks', (tester) async {
      final peers = _loadPeers();
      KnownPeer? settingsPeer;
      KnownPeer? qrPeer;

      await pumpAppWidget(
        tester,
        PeersListView(
          peers: peers,
          onPeerSettings: (p) async => settingsPeer = p,
          onShowQR: (p) async => qrPeer = p,
        ),
        size: desktopSize,
      );

      // Tap the peer card header to expand it.
      await tester.tap(find.text(peers.first.displayName));
      await tester.pumpAndSettle();

      // The expansion panel reveals Settings + Show ID buttons.
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Show ID'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pump();
      expect(settingsPeer, isNotNull);
      expect(settingsPeer!.peerID, peers.first.peerID);

      await tester.tap(find.text('Show ID'));
      await tester.pump();
      expect(qrPeer, isNotNull);
      expect(qrPeer!.peerID, peers.first.peerID);
    });

    testWidgets('VPN address of an expanded peer is its name and IP address', (tester) async {
      final peer = _loadPeers().first;
      await pumpAppWidget(tester, PeersListView(peers: [peer]), size: desktopSize);

      await tester.tap(find.text(peer.displayName));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(SelectableText, '${peer.domainName}.awl · ${peer.ipAddr}'), findsOneWidget);
    });

    testWidgets('VPN address of a peer without an IP address yet is its name alone', (tester) async {
      final json = (loadFixtureJson('known_peers.json') as List<dynamic>).first as Map<String, dynamic>;
      final peer = KnownPeer.fromJson({...json, 'IpAddr': ''});
      await pumpAppWidget(tester, PeersListView(peers: [peer]), size: desktopSize);

      await tester.tap(find.text(peer.displayName));
      await tester.pumpAndSettle();

      // The card's subtitle is the same name, so look in the details only.
      expect(find.widgetWithText(SelectableText, '${peer.domainName}.awl'), findsOneWidget);
    });

    // Exit/gateway badges pick their layout from the header's actual width:
    // full labels inline with the name, short labels inline, or full labels
    // on their own row below the subtitle when even short ones don't fit.

    testWidgets('badges show full labels next to the name on a wide panel', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(
        tester,
        PeersListView(
          peers: peers,
          proxyExitPeerID: peers.first.peerID,
          gatewayExitPeerID: peers.first.peerID,
        ),
        size: desktopSize,
      );

      expect(find.text('SOCKS5 exit'), findsOneWidget);
      expect(find.text('VPN gateway'), findsOneWidget);
      // Inline: badges sit on the same row as the peer name.
      final nameCenter = tester.getCenter(find.text(peers.first.displayName));
      final badgeCenter = tester.getCenter(find.text('SOCKS5 exit'));
      expect((badgeCenter.dy - nameCenter.dy).abs(), lessThan(2));
    });

    testWidgets('badges shorten to SOCKS5/VPN when full labels do not fit', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(
        tester,
        PeersListView(
          peers: peers,
          proxyExitPeerID: peers.first.peerID,
          gatewayExitPeerID: peers.first.peerID,
        ),
        size: const Size(650, 900),
      );

      expect(find.text('SOCKS5'), findsOneWidget);
      expect(find.text('VPN'), findsOneWidget);
      expect(find.text('SOCKS5 exit'), findsNothing);
      expect(find.text('VPN gateway'), findsNothing);
      // Name is not squeezed out.
      expect(find.text(peers.first.displayName), findsOneWidget);
    });

    testWidgets('badges move to their own row when even short labels do not fit', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(
        tester,
        PeersListView(
          peers: peers,
          proxyExitPeerID: peers.first.peerID,
          gatewayExitPeerID: peers.first.peerID,
        ),
        size: phoneSize,
      );

      // Own row uses full labels again, rendered below the name.
      expect(find.text('SOCKS5 exit'), findsOneWidget);
      expect(find.text('VPN gateway'), findsOneWidget);
      final nameCenter = tester.getCenter(find.text(peers.first.displayName));
      final badgeCenter = tester.getCenter(find.text('SOCKS5 exit'));
      expect(badgeCenter.dy, greaterThan(nameCenter.dy + 10));
    });

    // The expanded details switch between a 2-column grid and single-column
    // rows based on the panel's actual width (LayoutBuilder), not the screen.
    // Among these tests the grid is the only place that uses a [Wrap] (the
    // badges' own-row layout also uses one, but no badges are passed here),
    // so its presence/absence distinguishes the two layouts.

    testWidgets('expanded peer details use a 2-column grid on a wide panel', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(tester, PeersListView(peers: peers), size: const Size(1200, 900));

      await tester.tap(find.text(peers.first.displayName));
      await tester.pumpAndSettle();

      expect(find.text('Use as exit'), findsOneWidget); // details rendered
      expect(find.byType(Wrap), findsWidgets); // grid layout
    });

    testWidgets('expanded peer details fall back to single-column rows on a narrow panel', (tester) async {
      final peers = _loadPeers();
      await pumpAppWidget(tester, PeersListView(peers: peers), size: phoneSize);

      await tester.tap(find.text(peers.first.displayName));
      await tester.pumpAndSettle();

      expect(find.text('Use as exit'), findsOneWidget); // details rendered
      expect(find.byType(Wrap), findsNothing); // single-column rows, no grid
    });
  });
}
