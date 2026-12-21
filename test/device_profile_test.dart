import 'package:apexduanju/services/device_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('preferredAndroidAbiToken', () {
    test('支持 arm64 时优先 arm64-v8a', () {
      expect(
        preferredAndroidAbiToken(<String>['arm64-v8a', 'armeabi-v7a']),
        'arm64-v8a',
      );
    });

    test('只有 32 位 ABI 时选 armeabi-v7a', () {
      expect(
        preferredAndroidAbiToken(<String>['armeabi-v7a', 'armeabi']),
        'armeabi-v7a',
      );
    });

    test('无受支持 ABI 或为空时返回 null（走旧默认）', () {
      expect(preferredAndroidAbiToken(<String>[]), isNull);
      expect(preferredAndroidAbiToken(<String>['x86_64', 'x86']), isNull);
    });
  });
}
