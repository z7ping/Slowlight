import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../brand.dart';
import 'app_error_logger.dart';

/// launch_at_startup 0.3.1 writes the Windows Run command verbatim.
@visibleForTesting
String autoStartAppPath(String executable, {required bool windows}) =>
    windows ? '"$executable"' : executable;

/// Desktop login startup. The OS registration is the source of truth.
class AutoStartService {
  static final AutoStartService _instance = AutoStartService._(
    setup: () => LaunchAtStartup.instance.setup(
      appName: kTechnicalAppName,
      appPath: autoStartAppPath(
        Platform.resolvedExecutable,
        windows: Platform.isWindows,
      ),
    ),
    read: LaunchAtStartup.instance.isEnabled,
    enable: LaunchAtStartup.instance.enable,
    disable: LaunchAtStartup.instance.disable,
    reportMigrationFailure: () async {
      await AppErrorLogger.instance.write(
        source: 'AutoStart.migration',
        error: 'Legacy startup registration could not be confirmed.',
      );
    },
  );
  factory AutoStartService() => _instance;

  AutoStartService._({
    required void Function() setup,
    required Future<bool> Function() read,
    required Future<bool> Function() enable,
    required Future<bool> Function() disable,
    required Future<void> Function() reportMigrationFailure,
  })  : _setup = setup,
        _read = read,
        _enable = enable,
        _disable = disable,
        _reportMigrationFailure = reportMigrationFailure;

  @visibleForTesting
  factory AutoStartService.forTesting({
    required void Function() setup,
    required Future<bool> Function() read,
    required Future<bool> Function() enable,
    required Future<bool> Function() disable,
  }) =>
      AutoStartService._(
        setup: setup,
        read: read,
        enable: enable,
        disable: disable,
        reportMigrationFailure: () async {},
      );

  static const _legacyKey = 'auto_start_enabled';
  final void Function() _setup;
  final Future<bool> Function() _read;
  final Future<bool> Function() _enable;
  final Future<bool> Function() _disable;
  final Future<void> Function() _reportMigrationFailure;
  Future<void>? _initialization;

  Future<void> init() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    _setup();
    // Consume the old preference once, only after a successful repair.
    // Subsequent launches must respect changes made in OS startup settings.
    try {
      final prefs = await SharedPreferences.getInstance();
      final legacyEnabled = prefs.getBool(_legacyKey);
      if (legacyEnabled == null) return;
      if (legacyEnabled && !await _read()) {
        if (!await _enable() || !await _read()) {
          await _reportMigrationFailure();
          return;
        }
      }
      if (!await prefs.remove(_legacyKey)) {
        await _reportMigrationFailure();
      }
    } catch (_) {
      await _reportMigrationFailure();
    }
  }

  /// Read the actual registration, including OS-disabled status.
  /// A read error is not equivalent to a disabled registration.
  Future<bool> isEnabled() async {
    await init();
    return _read();
  }

  Future<bool> enable() => _setEnabled(true);

  Future<bool> disable() => _setEnabled(false);

  Future<bool> _setEnabled(bool enabled) async {
    try {
      await init();
      final changed = await (enabled ? _enable() : _disable());
      if (!changed || await _read() != enabled) return false;
      // Explicit, confirmed user changes supersede any failed legacy repair.
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(_legacyKey)) {
        return prefs.remove(_legacyKey);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> toggle() async {
    try {
      return await isEnabled() ? disable() : enable();
    } catch (_) {
      return false;
    }
  }
}
