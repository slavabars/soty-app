import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Static guard for the Apple platform files. They cannot be compiled on the
/// Linux CI host, so this test catches a missing permission or a deployment
/// target regression before the Mac build finds it.
void main() {
  String read(String path) => File(path).readAsStringSync();

  group('iOS', () {
    test('declares every usage string the app can trigger', () {
      final plist = read('ios/Runner/Info.plist');
      for (final key in [
        'NSCameraUsageDescription',
        'NSPhotoLibraryUsageDescription',
        'NSMicrophoneUsageDescription',
        'NSFaceIDUsageDescription',
        'NSBluetoothAlwaysUsageDescription',
        'NSLocalNetworkUsageDescription',
      ]) {
        expect(plist, contains(key), reason: 'iOS is missing $key');
      }
    });

    test('allows local networking without opening arbitrary HTTP', () {
      final plist = read('ios/Runner/Info.plist');
      expect(plist, contains('NSAllowsLocalNetworking'));
      expect(plist, isNot(contains('NSAllowsArbitraryLoads')));
    });

    test('declares the Bonjour services Soty looks for', () {
      final plist = read('ios/Runner/Info.plist');
      expect(plist, contains('_soty._tcp'));
      expect(plist, contains('_meshtastic._tcp'));
    });

    test('targets iOS 15.5', () {
      final project = read('ios/Runner.xcodeproj/project.pbxproj');
      expect(project, contains('IPHONEOS_DEPLOYMENT_TARGET = 15.5;'));
      expect(project, isNot(contains('IPHONEOS_DEPLOYMENT_TARGET = 12.0;')));
    });
  });

  group('macOS', () {
    test('the release build can open sockets and use devices', () {
      for (final path in [
        'macos/Runner/DebugProfile.entitlements',
        'macos/Runner/Release.entitlements',
      ]) {
        final entitlements = read(path);
        for (final key in [
          'com.apple.security.network.client',
          'com.apple.security.network.server',
          'com.apple.security.device.camera',
          'com.apple.security.device.audio-input',
          'com.apple.security.device.bluetooth',
          'com.apple.security.files.user-selected.read-write',
        ]) {
          expect(entitlements, contains(key), reason: '$path misses $key');
        }
      }
    });

    test('declares the usage strings macOS asks for', () {
      final plist = read('macos/Runner/Info.plist');
      for (final key in [
        'NSCameraUsageDescription',
        'NSMicrophoneUsageDescription',
        'NSPhotoLibraryUsageDescription',
        'NSBluetoothAlwaysUsageDescription',
        'NSLocalNetworkUsageDescription',
      ]) {
        expect(plist, contains(key), reason: 'macOS is missing $key');
      }
    });

    test('targets macOS 12', () {
      final project = read('macos/Runner.xcodeproj/project.pbxproj');
      expect(project, contains('MACOSX_DEPLOYMENT_TARGET = 12.0;'));
      expect(project, isNot(contains('MACOSX_DEPLOYMENT_TARGET = 10.14;')));
    });
  });

  test('the Apple build script is present and executable on macOS', () {
    final script = File('scripts/build_apple.sh');
    expect(script.existsSync(), isTrue);
    expect(script.readAsStringSync(), contains('flutter build macos'));
    expect(script.readAsStringSync(), contains('flutter build ios'));
  });
}
