import 'dart:async';

import 'package:anywherelan/add_peer.dart';
import 'package:anywherelan/app_shell.dart';
import 'package:anywherelan/blocked_peers_screen.dart';
import 'package:anywherelan/connection_error.dart';
import 'package:anywherelan/deep_links.dart';
import 'package:anywherelan/diagnostics_screen.dart';
import 'package:anywherelan/drawer.dart';
import 'package:anywherelan/invites_screen.dart';
import 'package:anywherelan/notifications.dart' as notif;
import 'package:anywherelan/peer_settings_screen.dart';
import 'package:anywherelan/peers_list_tab.dart';
import 'package:anywherelan/providers.dart';
import 'package:anywherelan/qr_dialog.dart';
import 'package:anywherelan/server_interop/android.dart';
import 'package:anywherelan/server_interop/server_interop.dart';
import 'package:anywherelan/settings_screen.dart';
import 'package:anywherelan/split_tunneling_screen.dart';
import 'package:anywherelan/status_tab.dart';
import 'package:anywherelan/theme.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:overlay_support/overlay_support.dart';

final _container = ProviderContainer();

void main() async {
  if (kIsWeb) {
    await initApp();
    await refreshProviders(_container).catchError((_) {});
  } else {
    initAndroid();
  }

  runApp(UncontrolledProviderScope(container: _container, child: MyApp()));
}

/// Starts the server once at launch. On the first launch Android asks for the
/// VPN permission, and the start waits for the answer. When the user declines,
/// the home screen offers Start, which asks again; any other failure is shown
/// once.
Future<void> initAndroid() async {
  try {
    final startError = await initApp();
    if (isServerRunning()) {
      await refreshProviders(_container);
      unawaited(refreshProvidersRepeated(_container));
      return;
    }
    if (startError.contains("vpn not authorized")) return;

    await showDialog(
      context: notif.navigatorKey.currentContext!,
      builder: (context) {
        return AlertDialog(
          title: const Text("Failed to start server"),
          content: SelectableText(startError),
          actions: [TextButton(child: Text('OK'), onPressed: () => Navigator.pop(context))],
        );
      },
    );
  } finally {
    if (!notif.firstServerStartDone.isCompleted) notif.firstServerStartDone.complete();
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = MaterialApp(
      title: 'Anywherelan',
      navigatorKey: notif.navigatorKey,
      theme: buildAppTheme(),
      initialRoute: HomeScreen.routeName,
      routes: {
        HomeScreen.routeName: (context) => HomeScreen(title: 'Anywherelan'),
        DiagnosticsScreen.routeName: (context) => DiagnosticsScreen(),
        DebugScreen.routeName: (context) => DebugScreen(),
        LogsScreen.routeName: (context) => LogsScreen(),
        AppSettingsScreen.routeName: (context) => AppSettingsScreen(),
        if (supportsSplitTunneling) SplitTunnelingScreen.routeName: (context) => const SplitTunnelingScreen(),
        BlockedPeersScreen.routeName: (context) => BlockedPeersScreen(),
        InvitesScreen.routeName: (context) => InvitesScreen(),
      },
      onGenerateRoute: (settings) {
        final uri = Uri.parse(settings.name ?? '');
        final segments = uri.pathSegments;
        if (segments.length == 3 && segments[0] == 'peers' && segments[2] == 'settings') {
          return MaterialPageRoute(settings: settings, builder: (context) => KnownPeerSettingsScreen());
        }
        return null;
      },
    );

    if (kIsWeb) {
      return OverlaySupport(child: app);
    }
    return app;
  }
}

/// Max width for the Status content (device header + Network/Gateway/Proxy
/// cards). Capping the whole column — rather than the individual Address /
/// Exit-peer fields — lets those fields stretch to the card width while the
/// column stays a readable form width instead of sprawling across a wide
/// screen. Applied at both layout call sites below.
const double _kStatusContentMaxWidth = 480;

/// Max width for the Peers content (header + list). Like the Status cap, it
/// keeps the list from sprawling on wide screens. Kept wider than
/// [_kStatusContentMaxWidth] because the expanded peer-details panel needs
/// room for its 2-column grid: its column width minus the card chrome (~36px:
/// 4px left border + 16+16 body padding) must stay ≥
/// `_kPeerDetailsTwoColumnMinWidth` (430) or the details collapse to a single
/// column even on large monitors.
const double _kPeersContentMaxWidth = 600;

class HomeScreen extends ConsumerStatefulWidget {
  static String routeName = "/";

  const HomeScreen({super.key, required this.title});

  final String title;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> with WidgetsBindingObserver {
  late final notif.NotificationsService _notificationsService;
  late final DeepLinkService _deepLinkService;

  @override
  void initState() {
    super.initState();

    _notificationsService = notif.NotificationsService();
    unawaited(_notificationsService.init());
    // Loading and errors are skipped: a failed poll is not an empty list.
    ref.listenManual(authRequestsProvider, (_, next) {
      if (next.isLoading || next.hasError || !next.hasValue) return;
      unawaited(_notificationsService.update(next.requireValue));
    }, fireImmediately: true);
    _deepLinkService = DeepLinkService(_onDeepLink);
    _deepLinkService.init();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notificationsService.close();
    _deepLinkService.close();
    super.dispose();
  }

  /// An `awl://` link was opened elsewhere (a messenger, a QR scanner). It
  /// lands in the add-peer form, which parses it and shows what is wrong if it
  /// cannot be used — the link is untrusted input like any pasted text.
  ///
  /// The form opens on top of whatever is already there and closes nothing: a
  /// form being filled in is the user's work, and a link tapped in another app
  /// is no reason to throw it away. That holds for a form opened by an earlier
  /// link too — two of them at once is a scenario nobody actually reaches, and
  /// the second Cancel is a cheaper price than a lost input.
  Future<void> _onDeepLink(Uri uri) async {
    if (!mounted) return;

    await showAddPeerDialog(context, initialInput: uri.toString());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
      case AppLifecycleState.paused:
        ref.read(pollingPolicyProvider.notifier).state = PollingPolicy.paused;
        break;
      case AppLifecycleState.resumed:
        ref.read(pollingPolicyProvider.notifier).state = PollingPolicy.active;
        if (!kIsWeb) unawaited(_syncServerState());
        break;
    }
  }

  /// While the app was away awl may have been started (Always-on VPN at boot)
  /// or stopped (another VPN app took over) without it.
  Future<void> _syncServerState() async {
    final container = ProviderScope.containerOf(context);
    final changed = await syncServerState();
    if (!changed || !mounted) return;
    setState(() {});
    if (isServerRunning()) {
      unawaited(refreshProvidersRepeated(container));
    } else {
      unawaited(refreshProviders(container).catchError((_) {}));
    }
  }

  @override
  Widget build(BuildContext context) => HomeLayout(title: widget.title);
}

/// What the home screen looks like, apart from the services [HomeScreen] runs
/// behind it. Reads providers only, so a test can pump it over a mocked http
/// client; the notifications plugin [HomeScreen] starts has no test double.
class HomeLayout extends ConsumerStatefulWidget {
  const HomeLayout({super.key, required this.title});

  final String title;

  @override
  ConsumerState<HomeLayout> createState() => _HomeLayoutState();
}

class _HomeLayoutState extends ConsumerState<HomeLayout> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();

    _tabController = TabController(vsync: this, length: 2, initialIndex: 0);
    _tabController.addListener(() {
      // to trigger build and refresh FloatingActionButton
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: isServerAvailable,
      builder: (context, isAvailable, _) => _buildLayout(isAvailable),
    );
  }

  Widget _buildLayout(bool isAvailable) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth > 800) {
          return _buildWideAdaptiveScreen(constraints, context, isAvailable);
        }

        // Without a server both tabs are the connection error, which leaves a
        // button for adding a peer nothing to stand over.
        FloatingActionButton? actionButton;
        if (_tabController.index == 1 && isAvailable) {
          actionButton = FloatingActionButton(
            tooltip: 'Add new peer',
            onPressed: () {
              showAddPeerDialog(context);
            },
            child: Icon(Icons.add),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: _buildAppBarTitle(),
            bottom: TabBar(
              controller: _tabController,
              isScrollable: false,
              tabs: [
                Tab(text: 'Status'),
                Tab(text: 'Peers'),
              ],
            ),
          ),
          drawer: MyDrawer(selected: AppSection.overview),
          body: SafeArea(
            bottom: false,
            child: TabBarView(
              controller: _tabController,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _kStatusContentMaxWidth),
                      child: StatusPage(),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _kPeersContentMaxWidth),
                      child: PeersListPage(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          floatingActionButton: actionButton,
        );
      },
    );
  }

  Widget _buildWideAdaptiveScreen(BoxConstraints constraints, BuildContext context, bool isAvailable) {
    // Watched here, above the connection error's early return, although only
    // the headers below use them: these polls are what lifts the error, and a
    // poll nobody watches does not survive a lifecycle pause.
    ref.watch(knownPeersProvider);
    ref.watch(myPeerInfoProvider);

    var hasScaffoldDrawer = true;
    var spaceBetweenItems = 15.0;

    if (constraints.maxWidth > 1100) {
      hasScaffoldDrawer = false;
    }

    // One error for the screen instead of one per column: each column would
    // draw its own, under a header still showing what the server last said.
    if (!isAvailable) {
      return Scaffold(
        appBar: AppBar(title: _buildAppBarTitle()),
        drawer: hasScaffoldDrawer ? MyDrawer(selected: AppSection.overview) : null,
        body: SafeArea(
          bottom: false,
          child: Row(
            children: [
              if (!hasScaffoldDrawer) MyDrawer(selected: AppSection.overview, isRetractable: false),
              Expanded(child: showDefaultServerConnectionError(context)),
            ],
          ),
        ),
      );
    }

    if (constraints.maxWidth > 2000) {
      spaceBetweenItems = 240.0;
    } else if (constraints.maxWidth > 1900) {
      spaceBetweenItems = 180.0;
    } else if (constraints.maxWidth > 1700) {
      spaceBetweenItems = 140.0;
    } else if (constraints.maxWidth > 1600) {
      spaceBetweenItems = 100.0;
    } else if (constraints.maxWidth > 1500) {
      spaceBetweenItems = 70.0;
    } else if (constraints.maxWidth > 1350) {
      spaceBetweenItems = 45.0;
    } else if (constraints.maxWidth > 1300) {
      spaceBetweenItems = 40.0;
    } else if (constraints.maxWidth > 1200) {
      spaceBetweenItems = 30.0;
    } else if (constraints.maxWidth > 1100) {
      spaceBetweenItems = 30.0;
    } else if (constraints.maxWidth > 850) {
      spaceBetweenItems = 20.0;
    }
    return Scaffold(
      appBar: AppBar(title: _buildAppBarTitle()),
      drawer: hasScaffoldDrawer ? MyDrawer(selected: AppSection.overview) : null,
      body: SafeArea(
        bottom: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!hasScaffoldDrawer) MyDrawer(selected: AppSection.overview, isRetractable: false),
            SizedBox(width: spaceBetweenItems),
            Flexible(
              flex: 4,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _kPeersContentMaxWidth),
                  child: Column(
                    children: [
                      _buildPeersHeader(),
                      Expanded(child: PeersListPage(showCounter: false)),
                      SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(width: spaceBetweenItems),
            Flexible(
              flex: 3,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _kStatusContentMaxWidth),
                  child: Column(
                    children: [
                      _buildDeviceHeaderSection(),
                      Expanded(child: StatusPage(showDeviceHeader: false)),
                      SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(width: spaceBetweenItems),
          ],
        ),
      ),
    );
  }

  Widget _buildPeersHeader() {
    final colorScheme = Theme.of(context).colorScheme;
    final knownPeers = ref.watch(knownPeersProvider).valueOrNull;
    final onlineCount = knownPeers?.where((p) => p.connected && p.confirmed).length ?? 0;
    final totalCount = knownPeers?.length ?? 0;
    return Padding(
      padding: EdgeInsets.only(left: 4, top: 20, bottom: 14, right: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Peers",
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(color: colorScheme.onSurface),
                ),
                SizedBox(height: 2),
                totalCount > 0
                    ? buildPeersOnlineIndicator(context, onlineCount, totalCount)
                    : SizedBox(height: 13),
              ],
            ),
          ),
          FilledButton.tonalIcon(
            icon: Icon(Icons.add_rounded, size: 22),
            label: Text("Add peer"),
            onPressed: () => showAddPeerDialog(context),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceHeaderSection() {
    final peerInfo = ref.watch(myPeerInfoProvider).valueOrNull;
    return Padding(
      padding: EdgeInsets.only(left: 4, top: 20, bottom: 14, right: 4),
      child: peerInfo != null
          ? buildDeviceHeader(
              context,
              peerInfo,
              onShowQR: () => showMyQRDialog(context, peerInfo.peerID, peerInfo.name),
              onShowSettings: () => showSettingsDialog(context, peerInfo, false),
            )
          : SizedBox(height: Theme.of(context).textTheme.titleLarge!.fontSize! + 2 + 13),
    );
  }

  Widget _buildAppBarTitle() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset('assets/icons/awl.png', width: 32, height: 32, filterQuality: FilterQuality.high),
        SizedBox(width: 8),
        Text(widget.title),
      ],
    );
  }
}
