import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }

    final os = input.config.code.targetOS;

    await CBuilder.library(
      name: 'nostr_core_schnorr',
      assetName: 'nostr/schnorr_verifier.dart',
      sources: [
        'native/schnorr_verifier.c',
        'third_party/secp256k1/src/secp256k1.c',
        'third_party/secp256k1/src/precomputed_ecmult.c',
        'third_party/secp256k1/src/precomputed_ecmult_gen.c',
      ],
      defines: {
        'ENABLE_MODULE_EXTRAKEYS': '1',
        'ENABLE_MODULE_SCHNORRSIG': '1',
        'SECP256K1_NO_API_VISIBILITY_ATTRIBUTES': '1',
      },
      flags: [
        if (os != OS.windows) '-fvisibility=hidden',
        if (os == OS.iOS || os == OS.macOS) ...[
          '-headerpad_max_install_names',
          '-install_name',
          '@rpath/libnostr_core_schnorr.dylib',
        ],
      ],
    ).run(input: input, output: output);
  });
}
