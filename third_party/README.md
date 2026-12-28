# secp256k1

- Source: https://github.com/bitcoin-core/secp256k1
- Release: v0.8.0, commit `6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d`
- Licence: MIT, see `secp256k1/COPYING`

The files are unmodified. Only those needed to verify Schnorr signatures are included.
`hook/build.dart` compiles them with `native/schnorr_verifier.c`.
