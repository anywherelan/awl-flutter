import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anywherelan/server_interop/android.dart';
import 'package:anywherelan/split_tunneling_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/load_fonts.dart';
import '../helpers/pump_app.dart';

const apps = [
  (packageName: 'org.browser', label: 'Browser', isSystem: false),
  (packageName: 'org.mail', label: 'Mail', isSystem: false),
  (packageName: 'sys.visible', label: 'Selected system app', isSystem: true),
  (packageName: 'sys.hidden', label: 'System service', isSystem: true),
];

Future<List<InstalledApp>> loadTestApps(Set<String> visiblePackages, {required bool otherSystemApps}) async =>
    [
      for (final app in apps)
        if ((app.isSystem && !visiblePackages.contains(app.packageName)) == otherSystemApps) app,
    ];

SplitTunnelingSettings settings({Set<String> selected = const {}, SplitMode mode = SplitMode.exclude}) =>
    SplitTunnelingSettings(mode: mode, apps: selected, vpnEnabled: true, lockdown: false);

Future<void> openScreen(
  WidgetTester tester,
  SplitTunnelingScreen screen, {
  Size size = const Size(440, 1000),
}) async {
  await pumpAppWidget(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.pushNamed(context, SplitTunnelingScreen.routeName),
        child: const Text('Open'),
      ),
    ),
    size: size,
    routes: {SplitTunnelingScreen.routeName: (_) => screen},
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('shows modes during inventory and loads the remaining system apps only on demand', (
    tester,
  ) async {
    final visible = Completer<List<InstalledApp>>();
    final system = Completer<List<InstalledApp>>();
    var systemReads = 0;
    await pumpAppWidget(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(selected: {'sys.visible', 'old.app'}),
        loadApps: (visiblePackages, {required otherSystemApps}) {
          if (otherSystemApps) {
            systemReads++;
            expect(visiblePackages, {'sys.visible'});
            return system.future;
          }
          expect(visiblePackages, {'sys.visible', 'old.app'});
          return visible.future;
        },
        loadIcon: (_) async => null,
      ),
      size: const Size(440, 1000),
    );
    await tester.pump();
    expect(find.text('Mode'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Not installed'), findsNothing);
    await tester.tap(find.text('Include'));
    await tester.pump();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNotNull);
    visible.complete(apps.take(3).toList());
    await tester.pumpAndSettle();
    expect(find.text('Selected system app'), findsOneWidget);
    expect(find.text('Not installed'), findsOneWidget);
    expect(systemReads, 0);

    final toggle = find.text('Show system apps');
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('Browser'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    expect(systemReads, 1);
    system.complete([apps.last]);
    await tester.pumpAndSettle();
    expect(find.text('System service'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('System service'), findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('System service'), findsOneWidget);
    expect(systemReads, 1);
  });

  testWidgets('can retry loading system apps without losing the visible list or the selection', (
    tester,
  ) async {
    var systemReads = 0;
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: (visiblePackages, {required otherSystemApps}) async {
          if (otherSystemApps && ++systemReads == 1) throw StateError('Package manager unavailable');
          return loadTestApps(visiblePackages, otherSystemApps: otherSystemApps);
        },
        loadIcon: (_) async => null,
      ),
    );
    await tester.tap(find.text('Mail'));
    await tester.tap(find.text('Show system apps'));
    await tester.pumpAndSettle();
    expect(find.text('Mail'), findsOneWidget);
    expect(find.text('Apps · 1 selected'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('System service'), findsOneWidget);
    expect(find.text('Apps · 1 selected'), findsOneWidget);
    expect(systemReads, 2);
  });

  testWidgets('keeps the selection across modes, filters system apps and searches by package', (
    tester,
  ) async {
    final saves = <(SplitMode, Set<String>)>[];
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(selected: {'sys.visible', 'old.app'}),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (mode, selected) async {
          saves.add((mode, selected));
          return null;
        },
      ),
    );
    final save = find.widgetWithText(TextButton, 'Save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    expect(find.textContaining('reach your Anywherelan devices'), findsOneWidget);
    expect(find.text('Selected system app'), findsOneWidget);
    expect(find.text('System service'), findsNothing);
    expect(find.text('Not installed'), findsOneWidget);

    final systemFilter = find.widgetWithText(CheckboxListTile, 'Show system apps');
    expect(tester.widget<CheckboxListTile>(systemFilter).value, isFalse);
    await tester.tap(find.text('Show system apps'));
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(systemFilter).value, isTrue);
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'sys.hidden');
    await tester.pump();
    expect(find.text('System service'), findsOneWidget);
    expect(find.text('Browser'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.descendant(of: systemFilter, matching: find.byType(Checkbox)));
    await tester.pump();
    expect(find.text('System service'), findsNothing);
    expect(find.text('Selected system app'), findsOneWidget);
    await tester.tap(find.text('Include'));
    await tester.pump();
    await tester.tap(find.text('Exclude'));
    await tester.pump();
    expect(tester.widget<TextButton>(save).onPressed, isNull);

    await tester.tap(find.byTooltip('Remove'));
    await tester.tap(find.text('Off'));
    await tester.pump();
    expect(find.textContaining('reach your Anywherelan devices'), findsNothing);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mail')).onChanged, isNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saves.single.$1, SplitMode.off);
    expect(saves.single.$2, {'sys.visible'});
  });

  testWidgets('loads icons for rows on demand and reuses them after scrolling and searching', (tester) async {
    final packages = List.generate(80, (index) {
      final number = index.toString().padLeft(2, '0');
      return (packageName: 'org.app$number', label: 'App $number', isSystem: false);
    });
    final requests = <String, int>{};
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(selected: {'org.removed'}),
        loadApps: (_, {required otherSystemApps}) async => [
          ...packages,
          (packageName: 'sys.hidden', label: 'Hidden', isSystem: true),
        ],
        loadIcon: (pkg) async {
          requests.update(pkg, (n) => n + 1, ifAbsent: () => 1);
          if (pkg == 'org.app00') throw StateError('Icon unavailable');
          return null;
        },
        save: (_, _) async => null,
      ),
      size: const Size(360, 800),
    );
    expect(requests, contains('org.app00'));
    expect(requests, isNot(contains('org.app79')));
    expect(find.text('App 00'), findsOneWidget);

    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('App 79').hitTestable(), 450, scrollable: list);
    await tester.pumpAndSettle();
    expect(requests, contains('org.app79'));
    await tester.scrollUntilVisible(find.byType(TextField).hitTestable(), -450, scrollable: list);
    await tester.enterText(find.byType(TextField), 'org.app79');
    await tester.pumpAndSettle();
    expect(find.text('App 79'), findsOneWidget);
    expect(requests, isNot(contains('org.removed')));
    expect(requests, isNot(contains('sys.hidden')));
    expect(requests.values, everyElement(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a filtered row never shows another package’s icon while its own is loading', (tester) async {
    final browser = File('test/fixtures/app_icons/browser.png').readAsBytesSync();
    final mail = File('test/fixtures/app_icons/mail.png').readAsBytesSync();
    final mailLoad = Completer<Uint8List?>();
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: (_, {required otherSystemApps}) async => [apps[0], apps[1]],
        loadIcon: (pkg) => pkg == 'org.browser' ? Future.value(browser) : mailLoad.future,
        save: (_, _) async => null,
      ),
    );
    final image = find.byType(Image);
    expect((tester.widget<Image>(image).image as MemoryImage).bytes, same(browser));
    await tester.enterText(find.byType(TextField), 'Mail');
    await tester.pumpAndSettle();
    expect(image, findsNothing);
    mailLoad.complete(mail);
    await tester.pumpAndSettle();
    expect((tester.widget<Image>(image).image as MemoryImage).bytes, same(mail));
  });

  testWidgets('only saves a nonempty Include and asks before discarding it', (tester) async {
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, _) async => null,
      ),
    );
    await tester.tap(find.text('Include'));
    await tester.pump();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNull);
    await tester.tap(find.text('Browser'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Apps · 1 selected'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('one pending save continues after leaving the screen', (tester) async {
    final applied = Completer<String?>();
    var calls = 0;
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, _) {
          calls++;
          return applied.future;
        },
      ),
    );
    await tester.tap(find.text('Mail'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
    applied.complete(null);
    await tester.pump();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an apply error preserves the saved selection and can be retried', (tester) async {
    var calls = 0;
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, selected) async {
          expect(selected, {'org.mail'});
          return ++calls == 1 ? 'VPN permission revoked' : null;
        },
      ),
    );
    await tester.tap(find.text('Mail'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Settings saved. Could not apply'), findsOneWidget);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNull);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.textContaining('Could not apply'), findsNothing);
  });

  testWidgets('retries the inventory independently and keeps the selected package names', (tester) async {
    var reads = 0;
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(selected: {'org.mail'}),
        loadApps: (_, {required otherSystemApps}) async {
          if (++reads == 1) throw StateError('Package manager unavailable');
          return apps;
        },
        loadIcon: (_) async => null,
        save: (_, _) async => null,
      ),
    );
    expect(find.text('org.mail'), findsOneWidget);
    expect(find.text('Not installed'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Mail'), findsOneWidget);
  });

  testWidgets('settings read failure disables Save until Retry succeeds', (tester) async {
    var reads = 0;
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async {
          if (++reads == 1) throw StateError('AWL stopped');
          return settings(selected: {'org.mail'});
        },
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, _) async => null,
      ),
    );
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNull);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Apps · 1 selected'), findsOneWidget);
  });

  testWidgets('keeps search and its filter above the count and wraps them at large text sizes', (
    tester,
  ) async {
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => const SplitTunnelingSettings(
          mode: SplitMode.include,
          apps: {'org.mail'},
          vpnEnabled: true,
          lockdown: true,
        ),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, _) async => null,
      ),
      size: const Size(360, 800),
    );
    final search = find.byType(TextField);
    final filter = find.widgetWithText(CheckboxListTile, 'Show system apps');
    final count = find.text('Apps · 1 selected');
    expect(tester.getRect(search).right, lessThanOrEqualTo(tester.getRect(filter).left));
    expect(tester.getRect(search).center.dy, closeTo(tester.getRect(filter).center.dy, 1));
    expect(tester.getRect(count).top, greaterThan(tester.getRect(filter).bottom));
    expect(find.textContaining('Android blocks connections without VPN'), findsOneWidget);

    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.getRect(filter).top, greaterThan(tester.getRect(search).bottom));
    expect(tester.getRect(count).top, greaterThan(tester.getRect(filter).bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the app list stays usable with the landscape keyboard open', (tester) async {
    await openScreen(
      tester,
      SplitTunnelingScreen(
        loadSettings: () async => settings(),
        loadApps: loadTestApps,
        loadIcon: (_) async => null,
        save: (_, _) async => null,
      ),
      size: const Size(640, 360),
    );
    final search = find.byType(TextField);
    await tester.ensureVisible(search);
    await tester.enterText(search, 'org.mail');
    tester.view.viewInsets = const FakeViewPadding(bottom: 168);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Mail').hitTestable(),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mail'));
    await tester.pump();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
