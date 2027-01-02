@Tags(['golden'])
library;

import 'dart:io';

import 'package:anywherelan/providers.dart';
import 'package:anywherelan/server_interop/android.dart';
import 'package:anywherelan/settings_screen.dart';
import 'package:anywherelan/split_tunneling_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/golden.dart';
import '../helpers/load_fonts.dart';
import '../helpers/pump_app.dart';

void main() {
  setUpAll(loadTestFonts);
  testWidgets('Split tunneling from Settings on a narrow phone', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(androidChannel, (call) async {
      switch (call.method) {
        case 'get_split_tunneling':
          return {
            'mode': 'exclude',
            'apps': ['org.example.browser', 'org.example.removed'],
            'vpnEnabled': true,
            'lockdown': false,
          };
        case 'list_installed_apps':
          expect(call.arguments['otherSystemApps'], false);
          expect(
            call.arguments['visiblePackages'],
            unorderedEquals(['org.example.browser', 'org.example.removed']),
          );
          return [
            {'packageName': 'org.example.browser', 'label': 'Browser', 'isSystem': false},
            {'packageName': 'org.example.mail', 'label': 'Mail', 'isSystem': false},
          ];
        case 'get_app_icon':
          final name = switch (call.arguments) {
            'org.example.browser' => 'browser',
            'org.example.mail' => 'mail',
            _ => throw StateError('Unexpected icon request: ${call.arguments}'),
          };
          return File('test/fixtures/app_icons/$name.png').readAsBytesSync();
        case 'always_on_status':
          return {'known': true, 'alwaysOn': false, 'lockdown': false};
        default:
          throw UnsupportedError(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(androidChannel, null));
    final previous = isServerAvailable.value;
    isServerAvailable.value = true;
    addTearDown(() => isServerAvailable.value = previous);
    await pumpAppWidget(
      tester,
      const ProviderScope(child: AppSettingsScreen()),
      size: const Size(360, 800),
      routes: {SplitTunnelingScreen.routeName: (_) => const SplitTunnelingScreen()},
    );
    await tester.tap(find.text('Split tunneling'));
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text('Not installed'), findsOneWidget);
    final icons = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(icons, hasLength(2));
    final context = tester.element(find.byType(SplitTunnelingScreen));
    await tester.runAsync(() => Future.wait([for (final icon in icons) precacheImage(icon.image, context)]));
    await expectGolden(tester, 'split_tunneling_phone');
  });
}
