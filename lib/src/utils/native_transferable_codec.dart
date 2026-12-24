import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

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
/// [kind] is one of `'ttd'` (materialized [TransferableTypedData] itself),
/// `'bb'` ([ByteBuffer]) or `'u8'` ([Uint8List] view).
class NativeTransferRef {
  /// Creates a reference to a transferable value inside a packet.
  const NativeTransferRef(
    this.kind,
    this.packetIndex,
    this.offsetInBytes,
    this.lengthInBytes,
  );

  /// One of `'ttd'`, `'bb'` or `'u8'`.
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

/// Encodes selected [Uint8List]/[ByteBuffer]/[TransferableTypedData] values
/// into [TransferableTypedData] references for native isolate transport.
///
/// Containers are copied only when a descendant changes, so untouched
/// subtrees keep their identity and runtime type.
dynamic encodeNativeTransferPayload(
  dynamic payload, {
  List<Object>? transferables,
}) {
  if (transferables == null || transferables.isEmpty) return payload;

  final targetBuffers = HashSet<ByteBuffer>();
  final targetTransferables = HashSet<TransferableTypedData>.identity();
  for (final transferable in transferables) {
    if (transferable is ByteBuffer) {
      targetBuffers.add(transferable);
    } else if (transferable is Uint8List) {
      targetBuffers.add(transferable.buffer);
    } else if (transferable is TransferableTypedData) {
      targetTransferables.add(transferable);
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

    if (value is Uint8List) {
      if (!targetBuffers.contains(value.buffer)) return value;
      return memo.putIfAbsent(
        value,
        () => NativeTransferRef(
          'u8',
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

    // TypedData (Uint8List, Int32List, etc.) implements List<int> — must be
    // checked before List so untouched views are returned as-is.
    if (value is TypedData) return value;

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

    return value;
  }

  final encodedPayload = encodeValue(payload);
  if (packets.isEmpty) return payload;

  return NativeTransferEnvelope(encodedPayload, packets);
}

/// Decodes payload encoded by [encodeNativeTransferPayload].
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
    final index = ref.packetIndex;
    if (index < 0 || index >= packets.length) {
      throw StateError('Unknown transfer packet index: $index');
    }

    final kind = ref.kind;
    if (kind == 'ttd') return packets[index];

    if (kind != 'u8' && kind != 'bb') {
      throw StateError('Unknown transfer ref kind: $kind');
    }

    final offset = ref.offsetInBytes;
    final length = ref.lengthInBytes;
    if (offset < 0 || length < 0) {
      throw StateError(
        'Invalid transfer range: offset=$offset, length=$length',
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
    return Uint8List.view(buffer, offset, length);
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
  if (source is Map<ByteBuffer, int>) return <ByteBuffer, int>{};
  if (source is Map<String, Object?>) return <String, Object?>{};
  return <Object?, Object?>{};
}
