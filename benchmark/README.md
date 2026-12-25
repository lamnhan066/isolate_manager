# Benchmarks

Using test so we can run the benchmarks on both `vm` and `chrome`:

```shell
dart test --platform vm benchmark
dart test --platform chrome --compiler dart2js benchmark
dart test --platform chrome --compiler dart2wasm benchmark
```

## Transfer transport benchmarks

`benchmark/transfer_vm_test.dart` and `benchmark/transfer_web_test.dart` are included in the commands above and can be run directly:

```shell
dart test --platform vm benchmark/transfer_vm_test.dart -r expanded
dart test -p chrome --compiler dart2js benchmark/transfer_web_test.dart -r expanded
```

Methodology and notes:

* Each size reports the median plus min/max and sample count (`n`) over 5 measured runs after warmup. Inputs are pre-allocated outside timing and each run uses a fresh buffer (web dart2js detaches buffers on transfer). Verification runs after the stopwatch stops.
* VM `transport_with_ByteBuffer` includes the codec copy into `TransferableTypedData` inside the timed `compute`; `transport_with_prebuilt_TTD` builds the packets outside timing and measures only the O(1) send. Columns are not apples-to-apples.
* Web `transport_with_transferables` and `transport_without_transferables` correspond to passing and omitting `transferables`.
* On dart2wasm, transferables provide no benefit and the 10MB case is skipped (pre-allocation cost); smaller sizes are still measured. The benchmark forces `enableWasmTransferables: true` so `transport_with_transferables` really sends a transfer list for measurement; production default omits transferables on WASM.
* Results are finite samples from one machine and run; use them as indicative numbers, not precise rankings.
