import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const androidChannel = MethodChannel('anywherelan');

bool get supportsSplitTunneling => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

enum SplitMode { off, exclude, include }

typedef InstalledApp = ({String packageName, String label, bool isSystem});

class SplitTunnelingSettings {
  final SplitMode mode;
  final Set<String> apps;
  final bool vpnEnabled;
  final bool lockdown;
  final String? applyError;

  const SplitTunnelingSettings({
    required this.mode,
    required this.apps,
    required this.vpnEnabled,
    required this.lockdown,
    this.applyError,
  });
}

Future<SplitTunnelingSettings> getSplitTunneling() async {
  final settings = (await androidChannel.invokeMapMethod<String, Object?>('get_split_tunneling'))!;
  return SplitTunnelingSettings(
    mode: SplitMode.values.byName(settings['mode'] as String),
    apps: (settings['apps'] as List).cast<String>().toSet(),
    vpnEnabled: settings['vpnEnabled'] as bool,
    lockdown: settings['lockdown'] as bool,
    applyError: settings['applyError'] as String?,
  );
}

Future<List<InstalledApp>> listInstalledApps(
  Set<String> visiblePackages, {
  required bool otherSystemApps,
}) async {
  final apps = (await androidChannel.invokeListMethod<Map>('list_installed_apps', {
    'visiblePackages': visiblePackages.toList(),
    'otherSystemApps': otherSystemApps,
  }))!;
  return [
    for (final app in apps)
      (
        packageName: app['packageName'] as String,
        label: app['label'] as String,
        isSystem: app['isSystem'] as bool,
      ),
  ];
}

Future<Uint8List?> getAppIcon(String packageName) =>
    androidChannel.invokeMethod<Uint8List>('get_app_icon', packageName);

/// Returns an application error if the rules were saved but could not be applied.
/// A channel exception means the save itself failed.
Future<String?> setSplitTunneling(SplitMode mode, Set<String> apps) {
  return androidChannel.invokeMethod<String>('set_split_tunneling', {
    'mode': mode.name,
    'apps': apps.toList(),
  });
}
