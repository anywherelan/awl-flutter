import 'package:anywherelan/common.dart';
import 'package:anywherelan/server_interop/android.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class SplitTunnelingScreen extends StatefulWidget {
  static const routeName = '/settings/split-tunneling';

  const SplitTunnelingScreen({
    super.key,
    this.loadSettings = getSplitTunneling,
    this.loadApps = listInstalledApps,
    this.loadIcon = getAppIcon,
    this.save = setSplitTunneling,
  });

  final Future<SplitTunnelingSettings> Function() loadSettings;
  final Future<List<InstalledApp>> Function(Set<String> visiblePackages, {required bool otherSystemApps})
  loadApps;
  final Future<Uint8List?> Function(String) loadIcon;
  final Future<String?> Function(SplitMode, Set<String>) save;

  @override
  State<SplitTunnelingScreen> createState() => _SplitTunnelingScreenState();
}

class _SplitTunnelingScreenState extends State<SplitTunnelingScreen> {
  SplitTunnelingSettings? _saved;
  SplitMode _mode = SplitMode.off;
  Set<String> _selected = {};
  List<InstalledApp>? _apps;
  final _icons = <String, Future<Uint8List?>>{};
  String? _settingsError;
  String? _appsError;
  String? _applyError;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  bool _showSystem = false;
  bool _loadedSystemApps = false;
  bool _loadingApps = false;
  bool _saving = false;

  bool get _dirty => _saved != null && (_mode != _saved!.mode || !setEquals(_selected, _saved!.apps));
  bool get _canSave => !_saving && _saved != null && (_mode != SplitMode.include || _selected.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await widget.loadSettings();
      if (!mounted) return;
      setState(() {
        _saved = settings;
        _mode = settings.mode;
        _selected = {...settings.apps};
        _applyError = settings.applyError;
        _settingsError = null;
      });
      _loadApps();
    } catch (e) {
      if (mounted) setState(() => _settingsError = e.toString());
    }
  }

  Future<void> _loadApps() async {
    if (_loadingApps) return;
    final otherSystemApps = _apps != null;
    final visiblePackages = otherSystemApps
        ? {
            for (final app in _apps!)
              if (app.isSystem) app.packageName,
          }
        : _selected;
    setState(() {
      _loadingApps = true;
      _appsError = null;
    });
    try {
      final apps = await widget.loadApps(visiblePackages, otherSystemApps: otherSystemApps);
      if (!mounted) return;
      setState(() {
        _apps = otherSystemApps ? [..._apps!, ...apps] : apps;
        _loadedSystemApps = otherSystemApps;
      });
    } catch (e) {
      if (mounted) setState(() => _appsError = e.toString());
    } finally {
      if (mounted) setState(() => _loadingApps = false);
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() => _saving = true);
    final settings = _saved!;
    final selected = {..._selected};
    try {
      final error = await widget.save(_mode, selected);
      if (!mounted) return;
      setState(() {
        _applyError = error;
        _saved = SplitTunnelingSettings(
          mode: _mode,
          apps: selected,
          vpnEnabled: settings.vpnEnabled,
          lockdown: settings.lockdown,
        );
      });
      if (error != null && _scroll.hasClients) {
        _scroll.jumpTo(0);
      }
      if (error == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Split tunneling settings saved.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save settings. $e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty || _saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(kToolbarHeight).clamp(kToolbarHeight, 80),
          title: const Text('Split tunneling', softWrap: true, maxLines: 2),
          titleSpacing: 8,
          actionsPadding: const EdgeInsetsDirectional.only(end: 16),
          actions: [TextButton(onPressed: _canSave && _dirty ? _save : null, child: const Text('Save'))],
        ),
        body: SafeArea(child: _body()),
      ),
    );
  }

  Widget _body() {
    if (_settingsError != null) {
      return SingleChildScrollView(
        child: _error('Could not read settings. $_settingsError', () {
          setState(() => _settingsError = null);
          _loadSettings();
        }),
      );
    }
    if (_saved == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final byName = {for (final app in _apps ?? <InstalledApp>[]) app.packageName: app};
    final query = _search.text.trim().toLowerCase();
    final packages =
        {...byName.keys, if (_apps != null || _appsError != null) ..._selected}.where((pkg) {
          final app = byName[pkg];
          if (!_showSystem && app?.isSystem == true && !_selected.contains(pkg)) return false;
          return pkg.toLowerCase().contains(query) || (app?.label.toLowerCase().contains(query) ?? false);
        }).toList()..sort((a, b) {
          final saved = _saved!.apps;
          if (saved.contains(a) != saved.contains(b)) return saved.contains(a) ? -1 : 1;
          final label = (byName[a]?.label ?? a).toLowerCase().compareTo(
            (byName[b]?.label ?? b).toLowerCase(),
          );
          return label != 0 ? label : a.compareTo(b);
        });

    final theme = Theme.of(context);
    final editingApps = _mode != SplitMode.off && !_saving;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: listColumnMaxWidth),
        child: ListTileTheme.merge(
          contentPadding: const EdgeInsetsDirectional.only(start: 8, end: 16),
          horizontalTitleGap: 12,
          minTileHeight: 64,
          titleTextStyle: theme.textTheme.titleMedium,
          subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            itemCount: 1 + (packages.isEmpty ? 1 : packages.length),
            itemBuilder: (context, index) {
              if (index == 0) return _header(editingApps);
              if (packages.isEmpty) {
                if ((_apps == null || _showSystem) && (_loadingApps || _appsError != null)) {
                  return const SizedBox.shrink();
                }
                return const ListTile(title: Text('No apps found.'));
              }
              final pkg = packages[index - 1];
              final first = index == 1;
              final last = index == packages.length;
              const corner = Radius.circular(16);
              return Material(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.vertical(
                  top: first ? corner : Radius.zero,
                  bottom: last ? corner : Radius.zero,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    _appRow(pkg, byName[pkg], editingApps),
                    if (!last) const Divider(height: 1, indent: 16, endIndent: 16),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _header(bool editingApps) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final heading = theme.textTheme.titleLarge?.copyWith(fontSize: 20, fontWeight: FontWeight.w600);
    final caption = theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_applyError != null)
          _error(
            'Settings saved. Could not apply them to the VPN. $_applyError',
            _canSave && !_dirty ? _save : null,
          ),
        if (!_saved!.vpnEnabled) ...[
          const InfoNote(
            icon: Icons.info_outline,
            text: 'The VPN interface is disabled. Your selection will apply when it is enabled.',
          ),
          const SizedBox(height: 16),
        ],
        Text('Mode', style: heading),
        const SizedBox(height: 8),
        Material(
          type: MaterialType.transparency,
          child: ListTileTheme.merge(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            horizontalTitleGap: 8,
            child: RadioGroup<SplitMode>(
              groupValue: _mode,
              onChanged: (mode) {
                if (mode != null && !_saving) setState(() => _mode = mode);
              },
              child: Column(
                children: [
                  for (final (mode, title, subtitle) in const [
                    (SplitMode.off, 'Off', 'All apps can use the VPN'),
                    (SplitMode.exclude, 'Exclude', 'Selected apps bypass the VPN'),
                    (SplitMode.include, 'Include', 'Only selected apps can use the VPN'),
                  ])
                    RadioListTile<SplitMode>(
                      value: mode,
                      title: Text(title),
                      subtitle: Text(subtitle),
                      enabled: !_saving,
                      controlAffinity: ListTileControlAffinity.leading,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      tileColor: _mode == mode ? colors.primaryContainer.withValues(alpha: 0.65) : null,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_mode != SplitMode.off) ...[
          const SizedBox(height: 8),
          Text(
            _saved!.lockdown
                ? 'Android blocks connections without VPN. Apps that bypass the VPN lose network access.'
                : 'Apps that bypass the VPN can’t reach your Anywherelan devices.',
            style: caption,
          ),
        ],
        const SizedBox(height: 16),
        _appFilters(editingApps),
        const SizedBox(height: 16),
        Text('Apps · ${_selected.length} selected', style: theme.textTheme.titleSmall),
        if (_mode == SplitMode.include && _selected.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Select at least one app.', style: caption),
          ),
        if (_apps == null || _showSystem) ...[
          if (_loadingApps) const LinearProgressIndicator(),
          if (_appsError != null) _error('Could not list installed apps. $_appsError', _loadApps),
        ],
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _appFilters(bool enabled) {
    final theme = Theme.of(context);
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(12));
    final search = TextField(
      controller: _search,
      enabled: enabled,
      onChanged: (_) => setState(() {}),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Search apps',
        prefixIcon: const Icon(Icons.search, size: 20),
        prefixIconConstraints: const BoxConstraints(minWidth: 36),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        isDense: true,
        filled: true,
        fillColor: theme.colorScheme.surfaceContainerLowest,
        border: border,
        enabledBorder: border.copyWith(borderSide: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
    );
    final systemApps = IntrinsicWidth(
      child: ListTileTheme.merge(
        minTileHeight: 48,
        horizontalTitleGap: 0,
        titleTextStyle: theme.textTheme.bodyMedium,
        child: CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Show system apps'),
          value: _showSystem,
          onChanged: enabled && _apps != null
              ? (value) {
                  setState(() => _showSystem = value!);
                  if (_showSystem && !_loadedSystemApps) _loadApps();
                }
              : null,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelSize = theme.textTheme.bodyMedium!.fontSize!;
        final labelScale = MediaQuery.textScalerOf(context).scale(labelSize) / labelSize;
        if (constraints.maxWidth >= 328 * labelScale) {
          return Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 8),
              systemApps,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [search, const SizedBox(height: 4), systemApps],
        );
      },
    );
  }

  Widget _appRow(String pkg, InstalledApp? app, bool editingApps) {
    if (app == null) {
      return ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 8, end: 12),
        enabled: editingApps,
        leading: _appIcon(null, editingApps),
        title: Text(pkg),
        subtitle: _apps == null ? null : const Text('Not installed'),
        trailing: IconButton(
          tooltip: 'Remove',
          icon: const Icon(Icons.remove_circle_outline),
          onPressed: editingApps ? () => setState(() => _selected.remove(pkg)) : null,
        ),
      );
    }
    return CheckboxListTile(
      secondary: _appIcon(pkg, editingApps),
      controlAffinity: ListTileControlAffinity.trailing,
      title: Text(app.label),
      subtitle: Text(pkg),
      value: _selected.contains(pkg),
      onChanged: editingApps
          ? (checked) => setState(() {
              if (checked!) {
                _selected.add(pkg);
              } else {
                _selected.remove(pkg);
              }
            })
          : null,
    );
  }

  Widget _appIcon(String? pkg, bool enabled) {
    final placeholder = Icon(
      Icons.apps_rounded,
      size: 24,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return SizedBox.square(
      dimension: 32,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: pkg == null
            ? placeholder
            : FutureBuilder<Uint8List?>(
                key: ValueKey(pkg),
                future: _icons.putIfAbsent(pkg, () => widget.loadIcon(pkg)),
                builder: (context, snapshot) {
                  final image = snapshot.data;
                  if (image == null) return placeholder;
                  return Image.memory(
                    image,
                    fit: BoxFit.contain,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => placeholder,
                  );
                },
              ),
      ),
    );
  }

  Widget _error(String message, VoidCallback? retry) => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        TextButton(onPressed: retry, child: const Text('Retry')),
      ],
    ),
  );
}
