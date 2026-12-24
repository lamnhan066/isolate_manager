import 'dart:typed_data';

const benchmarkSizesKB = <int>[100, 1024, 10240];

({int warmups, int runs, int totalRuns}) benchmarkConfigForSize(int sizeKB) {
  if (sizeKB >= 1024) return (warmups: 1, runs: 5, totalRuns: 6);
  return (warmups: 2, runs: 5, totalRuns: 7);
}

typedef BenchmarkStats =
    ({
      int samples,
      double medianMs,
      double minMs,
      double maxMs,
    });

Future<BenchmarkStats> runBenchmarkCase<T>({
  required int warmups,
  required int runs,
  required Future<T> Function(int index) body,
  required void Function(int index, T result) verify,
}) async {
  assert(runs >= 3, 'Use at least 3 measured runs for a meaningful median.');
  final total = warmups + runs;

  for (var i = 0; i < warmups; i++) {
    final result = await body(i);
    verify(i, result);
  }

  final samplesMicros = <int>[];
  for (var i = warmups; i < total; i++) {
    final sw = Stopwatch()..start();
    final result = await body(i);
    sw.stop();
    verify(i, result);
    samplesMicros.add(sw.elapsedMicroseconds);
  }

  samplesMicros.sort();
  final middle = samplesMicros.length ~/ 2;
  final medianMicros =
      samplesMicros.length.isOdd
          ? samplesMicros[middle]
          : (samplesMicros[middle - 1] + samplesMicros[middle]) / 2;

  return (
    samples: samplesMicros.length,
    medianMs: medianMicros / 1000.0,
    minMs: samplesMicros.first / 1000.0,
    maxMs: samplesMicros.last / 1000.0,
  );
}

String formatStats(BenchmarkStats stats) =>
    '${stats.medianMs.toStringAsFixed(2)}ms '
    '(min ${stats.minMs.toStringAsFixed(2)}, '
    'max ${stats.maxMs.toStringAsFixed(2)}, n=${stats.samples})';

Uint8List buildBytes(int length) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = i % 256;
  }
  return bytes;
}
