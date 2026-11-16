import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The SQL file is pasted into Supabase by hand, so it must be safe to run
/// again and must define every user_profiles column the app writes.
void main() {
  final file = File('supabase/user_profiles_session_start.sql');

  /// Statements only: comment lines removed, lower case, spaces collapsed.
  String statements() => file
      .readAsLinesSync()
      .where((l) => !l.trimLeft().startsWith('--'))
      .join(' ')
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ');

  test('the file exists', () => expect(file.existsSync(), isTrue));

  for (final column in ['session_start', 'last_seen']) {
    test('adds $column as timestamptz, only if missing', () {
      expect(
          statements(),
          contains('alter table public.user_profiles '
              'add column if not exists $column timestamptz;'));
    });
  }

  test('changes nothing that already exists', () {
    final sql = statements();
    for (final risky in [
      'drop ',
      'update ',
      'delete ',
      'truncate ',
      'alter column',
      'rename ',
      'insert ',
    ]) {
      expect(sql, isNot(contains(risky)), reason: risky);
    }
    // Every ADD COLUMN guards itself.
    expect(RegExp(r'add column (?!if not exists)').hasMatch(sql), isFalse);
  });

  test('covers every user_profiles column the session code writes', () {
    final code = File('lib/core/utils/session_service.dart').readAsStringSync();
    final written = RegExp(r"from\('user_profiles'\)\.update\(\{([^}]*)\}")
        .allMatches(code.replaceAll(RegExp(r'\s+'), ''))
        .expand((m) => RegExp(r"'(\w+)':").allMatches(m.group(1)!))
        .map((m) => m.group(1)!)
        .toSet();
    expect(written, containsAll(['session_start', 'last_seen']));
    for (final column in written) {
      expect(statements(), contains('add column if not exists $column '),
          reason: column);
    }
  });
}
