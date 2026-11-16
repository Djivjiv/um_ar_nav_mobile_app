import 'package:flutter/foundation.dart' show debugPrint;

/// Thrown by repositories when a Supabase call fails or returns bad data.
/// [message] is shown to the user, so it is always short and friendly.
class RepositoryException implements Exception {
  final String message;
  RepositoryException(this.message);

  /// [message] for the user; the technical [error] (database text, a socket
  /// error) goes to the debug log only, never to the screen.
  factory RepositoryException.logged(String message, Object error) {
    debugPrint('❌ $message ($error)');
    return RepositoryException(message);
  }

  @override
  String toString() => message;
}
