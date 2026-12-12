import 'package:dtm_app/app/soty_core.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/identity_dao.dart';
import 'package:dtm_app/core/storage/secure_identity_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory keystore stand-in; [failReads] models the AEAD failure a system
/// restore produces when the platform key stayed on the old device.
class _FakeStore implements SecureIdentityStore {
  _FakeStore({this.failReads = false});

  final bool failReads;
  SecureSeeds? _seeds;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SecureSeeds?> read() async {
    if (failReads) throw const IdentityUnavailableException('bad tag');
    return _seeds;
  }

  @override
  Future<void> write(SecureSeeds seeds) async => _seeds = seeds;

  @override
  Future<void> clear() async => _seeds = null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SotyCore boot', () {
    test('an empty database asks for onboarding', () async {
      final db = AppDatabase.inMemory();
      final core = SotyCore(
        database: db,
        secureIdentityStore: _FakeStore(),
      );
      addTearDown(() async {
        await core.firstPrune;
        await core.shutdown();
      });
      await core.boot(startTransports: false);

      expect(core.status, SotyStatus.onboarding);
      expect(core.needsOnboarding, isTrue);
      expect(core.messenger, isNull);
      expect(core.identity?.keyPair, isNull);
    });

    test('a stored identity brings the delivery stack up headless', () async {
      final db = AppDatabase.inMemory();
      await IdentityDao(db).save(
        await DtmKeyPair.generate(),
        displayName: 'Headless',
      );
      final core = SotyCore(
        database: db,
        secureIdentityStore: _FakeStore(),
      );
      addTearDown(() async {
        await core.firstPrune;
        await core.shutdown();
      });
      await core.boot(startTransports: false);

      expect(core.status, SotyStatus.ready);
      expect(core.ready, isTrue);
      expect(core.messenger, isNotNull);
      expect(core.keyPair, isNotNull);
      expect(core.identity?.keyPair, isNotNull);
      expect(core.settingsDao, isNotNull);
      // Registered but not started: headless boot in tests must not bind a
      // socket.
      expect(core.transports, isNotEmpty);
      expect(core.transports.every((t) => !t.isRunning), isTrue);
      // No view was ever attached, so no UI-only feature may have started.
      expect(core.uiAttached, isFalse);
    });

    test(
      'an unreadable keystore record reports recovery, not onboarding',
      () async {
        final db = AppDatabase.inMemory();
        await IdentityDao(db).save(
          await DtmKeyPair.generate(),
          displayName: 'Restored',
        );
        final core = SotyCore(
          database: db,
          secureIdentityStore: _FakeStore(failReads: true),
        );
        addTearDown(() async {
          await core.firstPrune;
          await core.shutdown();
        });
        await core.boot(startTransports: false);

        expect(core.status, SotyStatus.identityUnavailable);
        expect(core.identityUnavailable, isTrue);
        expect(core.messenger, isNull);
      },
    );
  });
}
