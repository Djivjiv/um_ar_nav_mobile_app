import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/data/models/user_profile_model.dart';
import 'package:um_ar_mobile_app/data/models/visitor_session_model.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/visitor_session_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/navigation_session_logger.dart';

import 'support/feedback_fakes.dart';
import 'support/visitor_fakes.dart';

class NoRows implements OutdoorNavigationRepository {
  @override
  Future<void> logNavigationRow(Map<String, dynamic> row) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Code lines of [path], without comment lines.
List<String> codeLines(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .toList();

void main() {
  group('the local visitor session prefix', () {
    test("'local-' is written out only where it is defined", () {
      final uses = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final lines = codeLines(f.path);
        for (var i = 0; i < lines.length; i++) {
          if (lines[i].contains("'local-'")) uses.add(f.path);
        }
      }
      expect(uses, hasLength(1));
      expect(uses.single, endsWith('visitor_session_repository.dart'));
    });

    Future<String?> loggedVisitorId(WidgetTester tester, String id) async {
      final base = visitorState().session;
      final session = VisitorSessionModel(
        id: id,
        deviceCode: base.deviceCode,
        startedAt: base.startedAt,
        expiresAt: base.expiresAt,
        clock: base.clock,
      );
      late NavigationSessionLogger logger;
      await tester.pumpWidget(RepositoryProvider<OutdoorNavigationRepository>(
        create: (_) => NoRows(),
        child: BlocProvider<AuthCubit>.value(
          value: SeededAuthCubit(state: AuthVisitor(session)),
          child: Builder(builder: (context) {
            logger = NavigationSessionLogger.of(context,
                mode: TripMode.twoD,
                fromNode: 'a',
                toNode: 'b',
                fromName: 'A',
                toName: 'B');
            return const SizedBox();
          }),
        ),
      ));
      return logger.visitorSessionId;
    }

    testWidgets('a session started offline is not sent as a visitor id',
        (tester) async {
      expect(
          await loggedVisitorId(
              tester, '${VisitorSessionRepository.localPrefix}abc'),
          isNull);
    });

    testWidgets('a server session is', (tester) async {
      expect(await loggedVisitorId(tester, 'srv-123'), 'srv-123');
    });
  });

  group('survey user_type', () {
    test('an account without a role is never let in (so never surveyed '
        'as signed in)', () {
      for (final role in [null, '', '  ']) {
        final u = UserProfileModel(
            id: 'u', email: 'a@b.c', role: role, isVerified: true);
        expect(u.access, isNot(AccountAccess.allowed), reason: '$role');
      }
    });

    test('the survey sends the role as it is, with no made-up fallback', () {
      final code = codeLines('lib/presentation/screens/survey/survey_screen.dart')
          .join('\n');
      expect(code, contains('userType = auth.user.roleLabel;'));
      expect(code, isNot(contains("'student'")));
    });
  });

  test('the sign-in comment does not claim a server timestamp', () {
    // SessionService writes session_start from the phone's clock.
    final service = File('lib/core/utils/session_service.dart').readAsStringSync();
    expect(service, contains('DateTime.now()'));
    final auth = File('lib/data/repositories/auth_repository.dart')
        .readAsStringSync()
        .toLowerCase();
    expect(auth, isNot(contains('server-timestamped')));
  });
}
