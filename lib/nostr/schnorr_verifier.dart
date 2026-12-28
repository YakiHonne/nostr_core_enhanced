import 'dart:ffi';
import 'dart:typed_data';

import 'package:bip340/bip340.dart' as bip340;

@Native<Int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: 'nostr_core_schnorr_verify',
  isLeaf: true,
)
external int _nativeVerify(
  Pointer<Uint8> pubkey,
  Pointer<Uint8> message,
  Pointer<Uint8> signature,
);

abstract final class SchnorrVerifier {
  static final bool isNative = _selfTest();

  static bool verify({
    required String pubkey,
    required String id,
    required String sig,
  }) {
    if (pubkey.length != 64 || id.length != 64 || sig.length != 128) {
      return false;
    }
    try {
      return isNative
          ? _verifyNative(pubkey, id, sig)
          : bip340.verify(pubkey, id, sig);
    } catch (_) {
      return false;
    }
  }

  static bool _verifyNative(String pubkey, String id, String sig) {
    final pubkeyBytes = _decodeLowerHex(pubkey);
    final idBytes = _decodeLowerHex(id);
    final sigBytes = _decodeLowerHex(sig);
    return _nativeVerify(
          pubkeyBytes.address,
          idBytes.address,
          sigBytes.address,
        ) ==
        1;
  }

  static Uint8List _decodeLowerHex(String value) {
    final bytes = Uint8List(value.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = _lowerHexDigit(value.codeUnitAt(i * 2)) << 4 |
          _lowerHexDigit(value.codeUnitAt(i * 2 + 1));
    }
    return bytes;
  }

  static int _lowerHexDigit(int unit) {
    if (unit >= 0x30 && unit <= 0x39) return unit - 0x30;
    if (unit >= 0x61 && unit <= 0x66) return unit - 0x57;
    throw const FormatException('Not lowercase hex');
  }

  static bool _selfTest() {
    const pubkey =
        'dff1d77f2a671c5f36183726db2341be58feae1da2deced843240f7b502ba659';
    const id =
        '243f6a8885a308d313198a2e03707344a4093822299f31d0082efa98ec4e6c89';
    const sig =
        '6896bd60eeae296db48a229ff71dfe071bde413e6d43f917dc8dcf8c78de3341'
        '8906d11ac976abccb20b091292bff4ea897efcb639ea871cfa95f6de339e4b0a';
    try {
      return _verifyNative(pubkey, id, sig) &&
          !_verifyNative(pubkey, pubkey, sig);
    } catch (_) {
      return false;
    }
  }
}
