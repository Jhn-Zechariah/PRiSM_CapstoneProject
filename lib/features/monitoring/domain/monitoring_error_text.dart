import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Turns a data-loading failure into a specific, actionable message instead of
/// blaming the network for every error. Shared by Analytics and Reports.
String describeMonitoringLoadError(
  Object error, {
  String fallback =
      'The data could not be read from the farm database. Try again.',
}) {
  if (error is StateError) return error.message;
  if (error is TimeoutException) {
    return 'The data took too long to load. Check your connection and try '
        'again.';
  }
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return 'This account does not have permission to read one of the '
            'monitoring data sources. Ask the farm owner to check access.';
      case 'unavailable':
      case 'network-request-failed':
        return 'Could not reach the farm database. Check your connection and '
            'try again.';
      case 'failed-precondition':
        return 'The monitoring data sources are not ready. Check that the '
            'farm is set up, then retry.';
      default:
        return 'Could not read farm data (${error.code}). Try again.';
    }
  }
  if (error is FormatException) {
    return 'Some stored readings could not be read. Try refreshing; if this '
        'keeps happening, check the sensor data.';
  }
  return fallback;
}

/// Failure text for sprinkler history, used by Analytics and Reports so a
/// failed or unavailable log is never shown as "the sprinkler did not run".
String describeSprinklerLoadError(Object error) {
  if (error is TimeoutException) {
    return 'The sprinkler history service did not respond in time.';
  }
  if (error is StateError) return error.message;
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return 'This account does not have permission to read sprinkler history.';
      case 'unavailable':
      case 'network-request-failed':
        return 'Could not reach the sprinkler history service. Check your '
            'connection and try again.';
      default:
        return 'Could not read sprinkler history (${error.code}). Try again.';
    }
  }
  return 'Could not read sprinkler history. Check your connection and try again.';
}
