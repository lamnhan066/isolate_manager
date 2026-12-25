import 'package:isolate_manager/isolate_manager.dart';
import 'package:isolate_manager/src/base/shared/function.dart';
import 'package:isolate_manager/src/utils/check_subtype.dart';
import 'package:test/test.dart';

num _unwrapImNum(dynamic value) => (value as ImNum).unwrap;

void main() {
  group('Internal helpers', () {
    test('isSubtype and isImTypeSubtype', () {
      expect(isSubtype<int, num>(), isTrue);
      expect(isSubtype<String, int>(), isFalse);
      expect(isImTypeSubtype<ImNum>(), isTrue);
      expect(isImTypeSubtype<String>(), isFalse);
    });

    test(
      'internalFunction wraps an isolate-type parameter when flagged',
      () async {
        final result = await internalFunction(<dynamic>[
          _unwrapImNum,
          const ImNum(42),
          true,
        ]);
        expect(result, 42);
      },
    );

    test('ImBool toString', () {
      expect(const ImBool(true).toString(), 'ImBool(true)');
    });

    test('ImList.wrap wraps elements', () {
      final wrapped = ImList.wrap(<Object?>[1, 'a', true]);
      expect(wrapped, isA<ImList>());
      expect(wrapped.unwrap, equals(<Object?>[1, 'a', true]));
    });

    test('ImMap wrap, toDecodedMap, toString and hashCode', () {
      final map = ImMap.wrap(<String, Object>{'a': 1, 'b': false});
      expect(map, isA<ImMap>());
      expect(
        map.toDecodedMap<String, Object>(),
        equals(<String, Object>{'a': 1, 'b': false}),
      );
      expect(map.toString(), startsWith('ImMap('));
      expect(map.hashCode, isA<int>());
    });

    test('IsolateException.fromMap falls back for unknown names', () {
      final map = <String, dynamic>{
        'type': r'$IsolateException',
        'name': 'UnknownException',
        'value': <String, String>{'e': 'boom', 's': 'trace'},
      };
      expect(IsolateException.isValidMap(map), isTrue);
      final exception = IsolateException.fromMap(map);
      expect(exception, isA<IsolateException>());
      expect(exception.name, isEmpty);
      expect(exception.error, 'boom');
    });

    test('stop twice with debug logs skip message', () async {
      final manager = IsolateManager<int, int>.create(
        (value) => value,
        isDebug: true,
      );
      await manager.stop();
      await manager.stop();
      expect(manager.isStarted, isFalse);
    });
  });
}
