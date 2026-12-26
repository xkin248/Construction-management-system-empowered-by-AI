import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/device_permission_service.dart';

/// Ask before opening system location settings, then let the user retry.
Future<DevicePermissionState> requestLocationWithPrompt(
  BuildContext context, {
  Future<DevicePermissionState> Function()? requestLocation,
  Future<bool> Function()? openSettings,
}) async {
  final request = requestLocation ?? DevicePermissionService.requestLocation;
  final open = openSettings ?? DevicePermissionService.openLocationSettings;
  var result = await request();
  while (result == DevicePermissionState.serviceDisabled && context.mounted) {
    final retry = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.t('gps.enableTitle')),
        content: Text(AppStrings.t('gps.enableBody')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.t('gps.later')),
          ),
          TextButton(
            onPressed: () async {
              try {
                await open();
              } catch (_) {
                // The user can still enable location manually and tap Retry.
              }
            },
            child: Text(AppStrings.t('gps.openSettings')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppStrings.t('common.retry')),
          ),
        ],
      ),
    );
    if (retry != true || !context.mounted) return result;
    result = await request();
  }
  return result;
}
