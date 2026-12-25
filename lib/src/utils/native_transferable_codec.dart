import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:isolate_manager/src/utils/print.dart';

/// Wire envelope returned by [encodeNativeTransferPayload] when the payload
/// references at least one transfer packet.
class NativeTransferEnvelope {
  /// Creates an envelope around [payload] and the transferred [packets].
  const NativeTransferEnvelope(this.payload, this.packets);

  /// Encoded payload tree.
  final Object? payload;

  /// Packets referenced by nodes inside [payload].
  final List<TransferableTypedData> packets;
}

/// Reference to a transferable value stored in a packet.
///
/// [kind] is `'ttd'` (materialized [TransferableTypedData] itself), `'bb'`
/// ([ByteBuffer]), or a typed-data view tag such as `'u8'` ([Uint8List]),
/// `'i32'` ([Int32List]) or `'bd'` ([ByteData]).
class NativeTransferRef {
  /// Creates a reference to a transferable value inside a packet.
  const NativeTransferRef(
    this.kind,
    this.packetIndex,
    this.offsetInBytes,
    this.lengthInBytes,
  );

  /// Transferable kind tag.
  final String kind;

  /// Index into [NativeTransferEnvelope.packets].
  final int packetIndex;

  /// Start of the view in the packet buffer, in bytes.
  final int offsetInBytes;

  /// Length of the view in bytes.
  final int lengthInBytes;
}

/// Copy-on-write wire node for a changed [List].
///
/// [template] is an empty list that preserves the original reified element
/// type; [items] holds the encoded elements.
class NativeTransferList {
  /// Creates a list node with an empty typed [template] and encoded [items].
  const NativeTransferList(List<Object?> template, this.items)
    : _template = template;

  final Object? _template;

  /// Empty list preserving the original reified element type.
  Object? get template => _template;

  /// Encoded elements.
  final List<Object?> items;
}

/// Copy-on-write wire node for a changed [Map].
///
/// [template] is an empty map that preserves the original reified key/value
/// types; [entries] is flat `[k0, v0, k1, v1, ...]`.
class NativeTransferMap {
  /// Creates a map node with an empty typed [template] and flat [entries].
  const NativeTransferMap(Map<Object?, Object?> template, this.entries)
    : _template = template;

  final Object? _template;

  /// Empty map preserving the original reified key/value types.
  Object? get template => _template;

  /// Flat encoded entries: `[k0, v0, k1, v1, ...]`.
  final List<Object?> entries;
}

/// Copy-on-write wire node for a changed [Set].
///
/// [template] is an empty set that preserves the original reified element
/// type; [items] holds the encoded elements.
class NativeTransferSet {
  /// Creates a set node with an empty typed [template] and encoded [items].
  const NativeTransferSet(Set<Object?> template, this.items)
    : _template = template;

  final Object? _template;

  /// Empty set preserving the original reified element type.
  Object? get template => _template;

  /// Encoded elements.
  final List<Object?> items;
}

/// Encodes selected [TypedData] views/[ByteBuffer]/[TransferableTypedData]
/// values into [TransferableTypedData] references for native isolate
/// transport.
///
/// Containers are copied only when a descendant changes, so untouched
/// subtrees keep their identity and runtime type.
///
/// Each targeted [TransferableTypedData] is referenced once, so duplicate
/// occurrences decode to the same instance. Materializing a
/// [TransferableTypedData] is one-shot: the first `materialize()` succeeds
/// and later calls throw [ArgumentError].
dynamic encodeNativeTransferPayload(
  dynamic payload, {
  List<Object>? transferables,
}) {
  if (transferables == null || transferables.isEmpty) return payload;

  final targetBuffers = HashSet<ByteBuffer>();
  final targetTransferables = HashSet<TransferableTypedData>.identity();
  for (final transferable in transferables) {
    if (transferable is TransferableTypedData) {
      targetTransferables.add(transferable);
    } else if (transferable is TypedData) {
      targetBuffers.add(transferable.buffer);
    } else if (transferable is ByteBuffer) {
      targetBuffers.add(transferable);
    } else {
      assert(() {
        debugPrinter(
          () =>
              'Ignoring unsupported transferable type: '
              '${transferable.runtimeType}',
          debug: true,
        );
        return true;
      }(), 'Warn about unsupported transferables in debug mode.');
    }
  }

  if (targetBuffers.isEmpty && targetTransferables.isEmpty) return payload;

  final packetIndexes = HashMap<ByteBuffer, int>();
  final transferablePacketIndexes =
      HashMap<TransferableTypedData, int>.identity();
  final packets = <TransferableTypedData>[];
  final memo = HashMap<Object?, Object?>.identity();

  int ensurePacket(ByteBuffer buffer) {
    final existingIndex = packetIndexes[buffer];
    if (existingIndex != null) return existingIndex;

    final packet = TransferableTypedData.fromList([Uint8List.view(buffer)]);
    packets.add(packet);
    final index = packets.length - 1;
    packetIndexes[buffer] = index;
    return index;
  }

  int ensureTransferablePacket(TransferableTypedData packet) {
    final existingIndex = transferablePacketIndexes[packet];
    if (existingIndex != null) return existingIndex;

    packets.add(packet);
    final index = packets.length - 1;
    transferablePacketIndexes[packet] = index;
    return index;
  }

  dynamic encodeValue(dynamic value) {
    if (value is TransferableTypedData) {
      if (!targetTransferables.contains(value)) return value;
      return memo.putIfAbsent(
        value,
        () => NativeTransferRef(
          'ttd',
          ensureTransferablePacket(value),
          0,
          0,
        ),
      );
    }

    if (value is TypedData) {
      if (!targetBuffers.contains(value.buffer)) return value;
      final kind = _typedDataKind(value);
      if (kind == null) return value;
      return memo.putIfAbsent(
        value,
        () => NativeTransferRef(
          kind,
          ensurePacket(value.buffer),
          value.offsetInBytes,
          value.lengthInBytes,
        ),
      );
    }

    if (value is ByteBuffer) {
      if (!targetBuffers.contains(value)) return value;
      return memo.putIfAbsent(
        value,
        () => NativeTransferRef(
          'bb',
          ensurePacket(value),
          0,
          value.lengthInBytes,
        ),
      );
    }

    // TypedData views (Uint8List, Int32List, etc.) implement List<int>; the
    // guard above ensures untouched views are returned as-is.

    if (value is List) {
      final cached = memo[value];
      if (cached != null) return cached;

      final shell = NativeTransferList(value.sublist(0, 0), <Object?>[]);
      memo[value] = shell;
      final items = shell.items;
      var changed = false;
      for (final item in value) {
        final encoded = encodeValue(item);
        items.add(encoded);
        if (!identical(encoded, item)) changed = true;
      }
      if (!changed) {
        memo[value] = value;
        return value;
      }
      return shell;
    }

    if (value is Map) {
      final cached = memo[value];
      if (cached != null) return cached;

      final shell = NativeTransferMap(emptyMapTemplate(value), <Object?>[]);
      memo[value] = shell;
      final entries = shell.entries;
      var changed = false;
      value.forEach((key, mapValue) {
        final encodedKey = encodeValue(key);
        final encodedValue = encodeValue(mapValue);
        entries
          ..add(encodedKey)
          ..add(encodedValue);
        if (!identical(encodedKey, key) || !identical(encodedValue, mapValue)) {
          changed = true;
        }
      });
      if (!changed) {
        memo[value] = value;
        return value;
      }
      return shell;
    }

    if (value is Set) {
      final cached = memo[value];
      if (cached != null) return cached;

      // Taking zero elements preserves the reified element type `E` and
      // returns a fresh mutable `Set<E>`.
      final shell = NativeTransferSet(value.take(0).toSet(), <Object?>[]);
      memo[value] = shell;
      final items = shell.items;
      var changed = false;
      for (final item in value) {
        final encoded = encodeValue(item);
        items.add(encoded);
        if (!identical(encoded, item)) changed = true;
      }
      if (!changed) {
        memo[value] = value;
        return value;
      }
      return shell;
    }

    return value;
  }

  final encodedPayload = encodeValue(payload);
  if (packets.isEmpty) return payload;

  return NativeTransferEnvelope(encodedPayload, packets);
}

/// Decodes payload encoded by [encodeNativeTransferPayload].
///
/// Repeated references to a packet decode to the same instance, matching
/// `SendPort` sharing semantics. `TransferableTypedData` values are returned
/// without materializing them.
dynamic decodeNativeTransferPayload(dynamic payload) {
  if (payload is! NativeTransferEnvelope) return payload;

  final packets = payload.packets;
  final buffers = List<ByteBuffer?>.filled(packets.length, null);
  final memo = HashMap<Object?, Object?>.identity();

  ByteBuffer materializeBuffer(int index) {
    final cached = buffers[index];
    if (cached != null) return cached;
    final buffer = packets[index].materialize();
    buffers[index] = buffer;
    return buffer;
  }

  dynamic decodeRef(NativeTransferRef ref) {
    final kind = ref.kind;
    final index = ref.packetIndex;
    if (kind == 'ttd') {
      if (index < 0 || index >= packets.length) {
        throw StateError('Unknown transfer packet index: $index');
      }
      return packets[index];
    }

    final elementSize = _elementSizeOf(kind);
    if (elementSize == null) {
      throw StateError('Unknown transfer ref kind: $kind');
    }

    if (index < 0 || index >= packets.length) {
      throw StateError('Unknown transfer packet index: $index');
    }

    final offset = ref.offsetInBytes;
    final length = ref.lengthInBytes;
    if (offset < 0 || length < 0) {
      throw StateError(
        'Invalid transfer range: offset=$offset, length=$length',
      );
    }

    if (offset % elementSize != 0 || length % elementSize != 0) {
      throw StateError(
        'Invalid transfer range for $kind: offset=$offset, length=$length, '
        'elementSize=$elementSize',
      );
    }

    final buffer = materializeBuffer(index);
    if (offset + length > buffer.lengthInBytes) {
      throw StateError(
        'Transfer range out of bounds: offset=$offset, length=$length, '
        'bufferLength=${buffer.lengthInBytes}',
      );
    }

    if (kind == 'bb') return buffer;
    return _typedDataView(kind, buffer, offset, length);
  }

  dynamic decodeValue(dynamic value) {
    if (value is NativeTransferRef) {
      final cached = memo[value];
      if (cached != null) return cached;
      final decoded = decodeRef(value);
      memo[value] = decoded;
      return decoded;
    }

    if (value is NativeTransferList) {
      final cached = memo[value];
      if (cached != null) return cached;
      final template = value.template;
      if (template is! List) {
        throw StateError('Invalid list template: ${template.runtimeType}');
      }
      final out = template.toList();
      memo[value] = out;
      for (final item in value.items) {
        (out as List<Object?>).add(decodeValue(item));
      }
      return out;
    }

    if (value is NativeTransferMap) {
      final cached = memo[value];
      if (cached != null) return cached;
      final template = value.template;
      if (template is! Map) {
        throw StateError('Invalid map template: ${template.runtimeType}');
      }
      final entries = value.entries;
      if (entries.length.isOdd) {
        throw StateError(
          'Invalid map entries: expected even length, got ${entries.length}',
        );
      }
      memo[value] = template;
      for (var index = 0; index < entries.length; index += 2) {
        final key = decodeValue(entries[index]);
        final mapValue = decodeValue(entries[index + 1]);
        (template as Map<Object?, Object?>)[key] = mapValue;
      }
      return template;
    }

    if (value is NativeTransferSet) {
      final cached = memo[value];
      if (cached != null) return cached;
      final template = value.template;
      if (template is! Set) {
        throw StateError('Invalid set template: ${template.runtimeType}');
      }
      // `toSet()` on the reified `Set<E>` template returns a fresh mutable
      // `Set<E>`.
      final out = template.toSet();
      memo[value] = out;
      for (final item in value.items) {
        (out as Set<Object?>).add(decodeValue(item));
      }
      return out;
    }

    // TypedData (Uint8List, etc.) implements List<int> — never a container
    // node.
    if (value is TypedData) return value;
    return value;
  }

  return decodeValue(payload.payload);
}

/// Returns an empty map that preserves the reified key/value types of
/// [source].
///
/// Known limitation: changed maps with user-defined class values fall through
/// to `Map<String, Object?>` (string keys) or `Map<Object?, Object?>` (other
/// keys), so typed iteration may lose the original value type.
Map<Object?, Object?> emptyMapTemplate(Map<dynamic, dynamic> source) {
  if (source is Map<String, Uint8List>) return <String, Uint8List>{};
  if (source is Map<String, Uint8ClampedList>) {
    return <String, Uint8ClampedList>{};
  }
  if (source is Map<String, Int8List>) return <String, Int8List>{};
  if (source is Map<String, Int16List>) return <String, Int16List>{};
  if (source is Map<String, Uint16List>) return <String, Uint16List>{};
  if (source is Map<String, Int32List>) return <String, Int32List>{};
  if (source is Map<String, Uint32List>) return <String, Uint32List>{};
  if (source is Map<String, Int64List>) return <String, Int64List>{};
  if (source is Map<String, Uint64List>) return <String, Uint64List>{};
  if (source is Map<String, Float32List>) return <String, Float32List>{};
  if (source is Map<String, Float64List>) return <String, Float64List>{};
  if (source is Map<String, ByteData>) return <String, ByteData>{};
  if (source is Map<String, Float32x4List>) {
    return <String, Float32x4List>{};
  }
  if (source is Map<String, Int32x4List>) return <String, Int32x4List>{};
  if (source is Map<String, Float64x2List>) return <String, Float64x2List>{};
  if (source is Map<String, ByteBuffer>) return <String, ByteBuffer>{};
  if (source is Map<String, TransferableTypedData>) {
    return <String, TransferableTypedData>{};
  }
  if (source is Map<String, TypedData>) return <String, TypedData>{};
  if (source is Map<String, List<Uint8List>>) {
    return <String, List<Uint8List>>{};
  }
  if (source is Map<String, List<int>>) return <String, List<int>>{};
  if (source is Map<String, Map<String, Object?>>) {
    return <String, Map<String, Object?>>{};
  }
  if (source is Map<String, List<Object?>>) return <String, List<Object?>>{};
  if (source is Map<int, Uint8List>) return <int, Uint8List>{};
  if (source is Map<int, Object?>) return <int, Object?>{};
  if (source is Map<Uint8List, int>) return <Uint8List, int>{};
  if (source is Map<Int32List, int>) return <Int32List, int>{};
  if (source is Map<ByteData, int>) return <ByteData, int>{};
  if (source is Map<ByteBuffer, int>) return <ByteBuffer, int>{};
  if (source is Map<String, Object?>) return <String, Object?>{};
  return <Object?, Object?>{};
}

String? _typedDataKind(TypedData view) {
  if (view is Uint8List) return 'u8';
  if (view is Uint8ClampedList) return 'u8c';
  if (view is Int8List) return 'i8';
  if (view is Int16List) return 'i16';
  if (view is Uint16List) return 'u16';
  if (view is Int32List) return 'i32';
  if (view is Uint32List) return 'u32';
  if (view is Int64List) return 'i64';
  if (view is Uint64List) return 'u64';
  if (view is Float32List) return 'f32';
  if (view is Float64List) return 'f64';
  if (view is ByteData) return 'bd';
  if (view is Float32x4List) return 'f32x4';
  if (view is Int32x4List) return 'i32x4';
  if (view is Float64x2List) return 'f64x2';
  return null;
}

int? _elementSizeOf(String kind) {
  switch (kind) {
    case 'bb':
    case 'u8':
    case 'u8c':
    case 'i8':
    case 'bd':
      return 1;
    case 'i16':
    case 'u16':
      return 2;
    case 'i32':
    case 'u32':
    case 'f32':
      return 4;
    case 'i64':
    case 'u64':
    case 'f64':
      return 8;
    case 'f32x4':
    case 'i32x4':
    case 'f64x2':
      return 16;
    default:
      return null;
  }
}

TypedData _typedDataView(
  String kind,
  ByteBuffer buffer,
  int offset,
  int length,
) {
  switch (kind) {
    case 'u8':
      return Uint8List.view(buffer, offset, length);
    case 'u8c':
      return Uint8ClampedList.view(buffer, offset, length);
    case 'i8':
      return Int8List.view(buffer, offset, length);
    case 'i16':
      return Int16List.view(buffer, offset, length ~/ 2);
    case 'u16':
      return Uint16List.view(buffer, offset, length ~/ 2);
    case 'i32':
      return Int32List.view(buffer, offset, length ~/ 4);
    case 'u32':
      return Uint32List.view(buffer, offset, length ~/ 4);
    case 'i64':
      return Int64List.view(buffer, offset, length ~/ 8);
    case 'u64':
      return Uint64List.view(buffer, offset, length ~/ 8);
    case 'f32':
      return Float32List.view(buffer, offset, length ~/ 4);
    case 'f64':
      return Float64List.view(buffer, offset, length ~/ 8);
    case 'bd':
      return ByteData.view(buffer, offset, length);
    case 'f32x4':
      return Float32x4List.view(buffer, offset, length ~/ 16);
    case 'i32x4':
      return Int32x4List.view(buffer, offset, length ~/ 16);
    case 'f64x2':
      return Float64x2List.view(buffer, offset, length ~/ 16);
  }
  // Unreachable: decodeRef validates `kind` via `_elementSizeOf` first.
  throw StateError('Unknown transfer ref kind: $kind'); // coverage:ignore-line
}
