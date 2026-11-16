import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException, SupabaseClient;
import 'package:um_ar_mobile_app/core/network/connectivity_service.dart';
import 'package:um_ar_mobile_app/data/local/offline_cache.dart';
import 'package:um_ar_mobile_app/data/models/user_profile_model.dart';
import 'package:um_ar_mobile_app/data/repositories/auth_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/building_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/facility_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/floor_plan_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_ar_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/repository_exception.dart';
import 'package:um_ar_mobile_app/data/repositories/room_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/auth/account_status_screen.dart';
import 'package:um_ar_mobile_app/presentation/screens/auth/login_screen.dart';

/// What PostgREST answers for a missing table: the raw text that must never
/// reach the screen.
const rawCode = '42P01';
const rawText = 'relation "public.secret_table" does not exist';

/// A Supabase server that answers every request with [rawText].
class BrokenServer {
  late HttpServer _server;

  Future<SupabaseClient> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      await utf8.decoder.bind(request).join();
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'code': rawCode,
          'message': rawText,
          'details': null,
          'hint': null,
        }));
      await request.response.close();
    });
    return SupabaseClient('http://127.0.0.1:${_server.port}', 'test-key');
  }

  Future<void> stop() => _server.close(force: true);
}

/// The message [call] fails with; the test fails if it doesn't throw a
/// [RepositoryException].
Future<String> failure(Future<Object?> Function() call) async {
  try {
    await call();
  } on RepositoryException catch (e) {
    return e.message;
  }
  fail('expected a RepositoryException');
}

const pendingUser = UserProfileModel(
    id: 'u1', email: 'a@umindanao.edu.ph', role: 'staff', isActive: true);

/// getProfile fails as when the server can't be reached and nothing is saved.
class UnreachableProfile implements AuthRepository {
  bool signedOut = false;
  @override
  Future<bool> hasValidTimedSession() async => true;
  @override
  Future<UserProfileModel?> getProfile() async =>
      throw RepositoryException(AuthRepository.profileLoadFailedMessage);
  @override
  Future<void> signOut() async => signedOut = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// [AuthCubit] put straight into [state].
class SeededCubit extends AuthCubit {
  SeededCubit(super.repo, AuthState state) {
    emit(state);
  }
}

String source(String path) => File(path).readAsStringSync();

void main() {
  group('repositories never show raw database text', () {
    late BrokenServer server;
    late SupabaseClient client;
    late OfflineCache cache;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      server = BrokenServer();
      client = await server.start();
      // Online, with nothing saved: the server's error is all there is.
      cache = OfflineCache(connectivity: ConnectivityService(probe: () async => true));
    });
    tearDown(() => server.stop());

    void expectFriendly(
        String name, String message, Future<Object?> Function() call) {
      test(name, () async {
        final got = await failure(call);
        expect(got, message);
        expect(got, isNot(contains(rawText)));
        expect(got, isNot(contains(rawCode)));
      });
    }

    expectFriendly('buildings', 'Could not load buildings.',
        () => BuildingRepository(client, cache).getBuildings());
    expectFriendly('one building', 'Could not load that building.',
        () => BuildingRepository(client, cache).getBuildingById(1));
    expectFriendly('floor plans', 'Could not load floor plans.',
        () => FloorPlanRepository(client, cache).getFloorsForBuilding(1));
    expectFriendly(
        'indoor nodes',
        IndoorNavigationRepository.connectionErrorMessage,
        () => IndoorNavigationRepository(client, cache).getNodesForFloor('1'));
    expectFriendly(
        'indoor edges',
        IndoorNavigationRepository.connectionErrorMessage,
        () => IndoorNavigationRepository(client, cache).getEdgesForFloor('1'));
    expectFriendly('campus map', 'Could not load the campus map.',
        () => OutdoorNavigationRepository(client, cache).loadGraph());
    expectFriendly('AR path network', 'Could not load the AR path network.',
        () => OutdoorArRepository(client, cache).getNetwork());

    // Rooms and facilities first check which are closed; either friendly
    // message is fine, raw text is not.
    for (final (name, call) in [
      ('rooms', () => RoomRepository(client, cache).getRoomsForBuilding(1)),
      (
        'facilities',
        () => FacilityRepository(client, cache).getFacilitiesForBuilding(1)
      ),
    ]) {
      test(name, () async {
        final got = await failure(call);
        expect(got, startsWith('Could not'));
        expect(got, isNot(contains(rawText)));
        expect(got, isNot(contains(rawCode)));
      });
    }

    test('the logged form keeps only the friendly message', () {
      final e = RepositoryException.logged('Could not load rooms.',
          const PostgrestException(message: rawText, code: rawCode));
      expect(e.message, 'Could not load rooms.');
      expect(e.toString(), 'Could not load rooms.');
    });

    test('no repository builds a user message from an error', () {
      final interpolated = RegExp(
          r"RepositoryException\(\s*'[^']*\$\{?e\b", multiLine: true);
      for (final f in Directory('lib/data/repositories')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        expect(interpolated.hasMatch(f.readAsStringSync()), isFalse,
            reason: f.path);
      }
    });
  });

  group('a profile that cannot be read is reported, not hidden', () {
    test('launch: the login screen is told why, and the session is kept',
        () async {
      final repo = UnreachableProfile();
      final cubit = AuthCubit(repo);
      expect(await cubit.tryRestoreTimedSession(), isFalse);
      expect(cubit.state, isA<AuthError>());
      expect((cubit.state as AuthError).message,
          AuthRepository.profileLoadFailedMessage);
      expect(repo.signedOut, isFalse);
    });

    test('"Check again" reports the failure and changes nothing', () async {
      final cubit = SeededCubit(UnreachableProfile(),
          const AuthAccountBlocked(AccountAccess.pending, pendingUser));
      expect(await cubit.recheckAccess(), isFalse);
      expect(cubit.state, isA<AuthAccountBlocked>());
    });

    testWidgets('the pending screen says the check failed, not "Not approved"',
        (tester) async {
      final cubit = SeededCubit(UnreachableProfile(),
          const AuthAccountBlocked(AccountAccess.pending, pendingUser));
      await tester.pumpWidget(BlocProvider<AuthCubit>.value(
        value: cubit,
        child: const MaterialApp(home: AccountStatusScreen()),
      ));
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();

      expect(find.text(AuthRepository.profileLoadFailedMessage), findsOneWidget);
      expect(find.text('Not approved yet.'), findsNothing);
    });

    testWidgets('the login screen shows the message it was sent with',
        (tester) async {
      final cubit = SeededCubit(UnreachableProfile(),
          const AuthError(AuthRepository.profileLoadFailedMessage));
      await tester.pumpWidget(BlocProvider<AuthCubit>.value(
        value: cubit,
        child: const MaterialApp(home: LoginScreen()),
      ));
      await tester.pump();

      expect(find.text(AuthRepository.profileLoadFailedMessage), findsOneWidget);
    });
  });

  group('errors ignored on purpose say why', () {
    test('no empty catch blocks in the auth repository or offline cache', () {
      final empty = RegExp(r'catch\s*\([^)]*\)\s*\{\s*\}');
      for (final path in [
        'lib/data/repositories/auth_repository.dart',
        'lib/data/local/offline_cache.dart',
      ]) {
        expect(empty.hasMatch(source(path)), isFalse, reason: path);
      }
    });

    test('getProfile reports a failed read instead of returning null', () {
      final body = source('lib/data/repositories/auth_repository.dart')
          .split('Future<UserProfileModel?> getProfile()')[1]
          .split('Future<void> _touchLastSeen')[0];
      expect(body, contains('RepositoryException.logged('));
      expect(body, isNot(contains('return null;\n    }\n  }')));
    });
  });
}
