#include "../third_party/secp256k1/include/secp256k1.h"
#include "../third_party/secp256k1/include/secp256k1_extrakeys.h"
#include "../third_party/secp256k1/include/secp256k1_schnorrsig.h"

#if defined(_WIN32)
#define NOSTR_CORE_EXPORT __declspec(dllexport)
#else
#define NOSTR_CORE_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

NOSTR_CORE_EXPORT int nostr_core_schnorr_verify(
    const unsigned char *pubkey32,
    const unsigned char *message32,
    const unsigned char *signature64) {
  secp256k1_xonly_pubkey pubkey;
  if (!secp256k1_xonly_pubkey_parse(secp256k1_context_static, &pubkey, pubkey32)) {
    return 0;
  }
  return secp256k1_schnorrsig_verify(
      secp256k1_context_static, signature64, message32, 32, &pubkey);
}
