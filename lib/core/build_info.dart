/// Build identity of the app, shown in Settings → About.
///
/// The version is injected by `scripts/build_apps.sh` from `pubspec.yaml`
/// (`--dart-define=SOTY_APP_VERSION=...`) so the screen can never drift from
/// what was actually built; the literal below is the fallback for plain
/// `flutter run` builds.
library;

/// `major.minor.patch+build`, e.g. `1.1.0+2`.
const String kSotyVersion = String.fromEnvironment(
  'SOTY_APP_VERSION',
  defaultValue: '1.7.25+43',
);

/// Public client source repository.
const String kSotyGitUrl = 'https://github.com/slavabars/soty-app';

/// Public relay source repository.
const String kSotyRelayGitUrl = 'https://github.com/slavabars/soty-relay';

/// Release page of the installer mirror: APK, bundle, Linux build, relay host
/// and router packages.
const String kSotyReleasesUrl = 'https://github.com/slavabars/soty/releases';

/// Direct page of the running release, e.g.
/// `.../releases/tag/v1.7.22+40`.
String get kSotyReleaseUrl => '$kSotyReleasesUrl/tag/v$kSotyVersion';

/// Version without the build number, for one-line footers.
String get kSotyVersionName => kSotyVersion.split('+').first;
