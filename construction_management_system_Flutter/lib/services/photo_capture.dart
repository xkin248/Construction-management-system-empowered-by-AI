import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../l10n/app_strings.dart';
import 'device_permission_service.dart';
import 'browser_selfie_stub.dart'
    if (dart.library.html) 'browser_selfie_web.dart' as browser_selfie;

/// A captured photo ready to be posted as base64 to the backend.
class CapturedPhoto {
  /// Base64 payload without the `data:` prefix.
  final String base64;

  /// MIME type, e.g. `image/jpeg`.
  final String mimeType;

  const CapturedPhoto({required this.base64, required this.mimeType});

  int get byteLength => (base64.length * 3) ~/ 4;

  Map<String, dynamic> toJson({
    String base64Key = 'photo_base64',
    String mimeKey = 'photo_mime_type',
  }) =>
      {base64Key: base64, mimeKey: mimeType};
}

/// Thrown when the camera cannot be used or the user cancels.
class PhotoCaptureException implements Exception {
  final String message;
  final bool cancelled;
  final bool permissionDenied;
  final bool settingsRequired;

  PhotoCaptureException(
    this.message, {
    this.cancelled = false,
    this.permissionDenied = false,
    this.settingsRequired = false,
  });
  @override
  String toString() => message;
}

/// Thin wrapper around `image_picker` used by attendance check-in and task
/// completion. Only the OS camera is offered — never the gallery — because the
/// photo is proof that the worker is physically on site. The image is downscaled
/// before encoding so a 4G upload stays well under the server's 6 MB cap.
class PhotoCapture {
  PhotoCapture._();

  /// Longest edge in pixels after downscaling.
  static const int maxEdge = 1024;

  /// JPEG quality after downscaling (0-100).
  static const int quality = 70;

  /// Server-side hard limit (see app/attendance_photo.py).
  static const int maxBytes = 6 * 1024 * 1024;

  static final ImagePicker _picker = ImagePicker();

  /// Opens the camera and returns the encoded photo.
  ///
  /// Throws [PhotoCaptureException] with `cancelled = true` when the user backs
  /// out, and with a readable message when the camera is unavailable, so callers
  /// can show a localised hint instead of a raw platform error.
  static Future<CapturedPhoto> takeSelfie(BuildContext context) =>
      _take(context, preferFrontCamera: true);

  /// Opens the camera for task-completion evidence (rear camera by default).
  static Future<CapturedPhoto> takeEvidencePhoto(BuildContext context) =>
      _take(context, preferFrontCamera: false);

  static Future<CapturedPhoto> _take(BuildContext context,
      {required bool preferFrontCamera}) async {
    final agreed =
        await confirmCameraCapture(context, selfie: preferFrontCamera);
    if (!agreed || !context.mounted) {
      throw PhotoCaptureException('Photo was cancelled', cancelled: true);
    }
    final cameraPermission = await DevicePermissionService.requestCamera();
    if (!context.mounted) {
      throw PhotoCaptureException('Photo was cancelled', cancelled: true);
    }
    if (cameraPermission != DevicePermissionState.granted) {
      final settingsRequired =
          cameraPermission == DevicePermissionState.permanentlyDenied;
      if (settingsRequired) await _showCameraSettings(context);
      throw PhotoCaptureException(
        settingsRequired
            ? 'Camera permission is blocked. Open system settings to allow camera access.'
            : 'Camera permission is required to take a live photo.',
        permissionDenied: true,
        settingsRequired: settingsRequired,
      );
    }

    if (kIsWeb && preferFrontCamera) {
      final encoded = await browser_selfie.captureBrowserSelfie(context);
      if (encoded == null) {
        throw PhotoCaptureException('Photo was cancelled', cancelled: true);
      }
      final photo = CapturedPhoto(base64: encoded, mimeType: 'image/jpeg');
      if (photo.byteLength > maxBytes) {
        throw PhotoCaptureException('The photo is too large, please retake.');
      }
      return photo;
    }

    XFile? file;
    try {
      file = await _picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice:
            preferFrontCamera ? CameraDevice.front : CameraDevice.rear,
        maxWidth: maxEdge.toDouble(),
        maxHeight: maxEdge.toDouble(),
        imageQuality: quality,
        requestFullMetadata: false,
      );
    } catch (e) {
      throw PhotoCaptureException(
        kIsWeb
            ? 'Camera is not available in this browser. Open BuildSmart on a phone to take the photo.'
            : 'Camera could not be opened: $e',
      );
    }
    if (file == null) {
      throw PhotoCaptureException('Photo was cancelled', cancelled: true);
    }

    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (e) {
      throw PhotoCaptureException('Could not read the captured photo: $e');
    }
    if (bytes.isEmpty) {
      throw PhotoCaptureException('The captured photo is empty, please retake');
    }
    if (bytes.length > maxBytes) {
      throw PhotoCaptureException(
          'The photo is too large (${(bytes.length / 1048576).toStringAsFixed(1)} MB). Please retake.');
    }

    return CapturedPhoto(
      base64: base64Encode(bytes),
      mimeType: _mimeOf(file),
    );
  }

  static String _mimeOf(XFile file) {
    final name = file.name.toLowerCase();
    if (name.endsWith('.png')) return 'image/png';
    if (name.endsWith('.webp')) return 'image/webp';
    if (name.endsWith('.heic')) return 'image/heic';
    // image_picker re-encodes to JPEG when imageQuality / maxWidth is set.
    return 'image/jpeg';
  }
}

/// Consent is requested for each capture, even if OS permission was granted.
Future<bool> confirmCameraCapture(BuildContext context,
    {required bool selfie}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(AppStrings.t('camera.confirmTitle')),
      content: Text(
          AppStrings.t(selfie ? 'camera.selfieBody' : 'camera.evidenceBody')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(AppStrings.t('common.cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(AppStrings.t('camera.confirm')),
        ),
      ],
    ),
  );
  return result == true;
}

Future<void> _showCameraSettings(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(AppStrings.t('camera.blockedTitle')),
      content: Text(AppStrings.t('camera.blockedBody')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(AppStrings.t('common.cancel')),
        ),
        TextButton(
          onPressed: () async {
            try {
              await DevicePermissionService.openAppSettings();
            } catch (_) {
              // The user can still open the app's settings manually.
            }
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          },
          child: Text(AppStrings.t('camera.openSettings')),
        ),
      ],
    ),
  );
}
