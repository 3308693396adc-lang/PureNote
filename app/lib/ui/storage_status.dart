import '../settings/app_settings.dart';

bool storageSelectionChanged(
  String previous,
  String next, {
  bool hadAccessError = false,
}) => next.isNotEmpty && (previous != next || hadAccessError);

/// Healthy storage is silent on Home. Paths and status belong to Settings.
String? storageWarning(AppSettings settings, String? libraryError) =>
    settings.vaultAccessError ?? libraryError;
