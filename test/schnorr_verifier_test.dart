import 'dart:io';
import 'dart:isolate';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/nostr/schnorr_verifier.dart';
import 'package:nostr_core_enhanced/services/group_move_service.dart';

const _private =
    'b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef';

Event _signed({
  String content = 'hello',
  List<List<String>> tags = const [],
  int kind = 1,
}) {
  final event = Event.partial(
    pubkey: Keychain.getPublicKey(_private),
    createdAt: 1700000000,
    kind: kind,
    tags: tags,
    content: content,
  );
  event.sig = Keychain(_private).sign(event.id);
  return event;
}

String _flipFirst(String hex) => '${hex[0] == '0' ? '1' : '0'}${hex.substring(1)}';

void main() {
  test('the native library is loaded', () {
    expect(SchnorrVerifier.isNative, isTrue);
  });

  test('the native library works in a background isolate', () async {
    final event = _signed();
    final (pubkey, id, sig) = (event.pubkey, event.id, event.sig);
    final result = await Isolate.run(
      () => (
        SchnorrVerifier.isNative,
        SchnorrVerifier.verify(pubkey: pubkey, id: id, sig: sig),
      ),
    );
    expect(result, (true, true));
  });

  group('official BIP-340 vectors with a 32-byte message', () {
    final rows = File('test/fixtures/bip340_test_vectors.csv')
        .readAsLinesSync()
        .skip(1)
        .map((line) => line.split(','))
        .map((row) => [
              for (final (i, cell) in row.indexed)
                i < 6 ? cell.toLowerCase() : cell,
            ])
        .where((row) => row[4].length == 64)
        .toList();

    test('are all present', () => expect(rows, hasLength(15)));

    for (final row in rows) {
      test('vector ${row[0]} is ${row[6]}', () {
        expect(
          SchnorrVerifier.verify(pubkey: row[2], id: row[4], sig: row[5]),
          row[6] == 'TRUE',
        );
      });
    }
  });

  test('native and Dart agree on valid and changed signatures', () {
    for (var i = 0; i < 60; i++) {
      final event = _signed(content: 'note $i');
      final sig = i.isEven ? event.sig : _flipFirst(event.sig);
      expect(
        SchnorrVerifier.verify(pubkey: event.pubkey, id: event.id, sig: sig),
        bip340.verify(event.pubkey, event.id, sig),
      );
    }
  });

  test('uppercase hex is rejected, as in Dart', () {
    final event = _signed();
    for (final (id, sig) in [
      (event.id.toUpperCase(), event.sig),
      (event.id, event.sig.toUpperCase()),
    ]) {
      expect(
        SchnorrVerifier.verify(pubkey: event.pubkey, id: id, sig: sig),
        isFalse,
      );
      expect(() => bip340.verify(event.pubkey, id, sig), throwsFormatException);
    }
  });

  test('malformed input returns false', () {
    final event = _signed();
    for (final (pubkey, id, sig) in [
      ('', event.id, event.sig),
      (event.pubkey, '', event.sig),
      (event.pubkey, event.id, ''),
      (event.pubkey, event.id, event.sig.substring(2)),
      ('z' * 64, event.id, event.sig),
      (event.pubkey, 'z' * 64, event.sig),
      (event.pubkey, event.id, 'z' * 128),
      ('é' * 64, event.id, event.sig),
    ]) {
      expect(SchnorrVerifier.verify(pubkey: pubkey, id: id, sig: sig), isFalse);
    }
  });

  group('Event.hasValidSignature', () {
    test('accepts special characters', () {
      for (final content in [
        '',
        'emoji 👩‍👩‍👧 🇩🇿',
        'quotes " and \\ and /',
        'lines\n\r\ttabs',
        'controls \b\f\u0001\u001f\u007f',
        'separators \u2028\u2029',
        'مرحبا 日本語',
      ]) {
        expect(
          _signed(content: content, tags: [['t', content]]).hasValidSignature(),
          isTrue,
        );
      }
    });

    test('rejects a change to any field', () {
      final event = _signed(tags: [['t', 'a']]);
      expect(event.hasValidSignature(), isTrue);
      for (final changed in [
        event.copyWith(id: _flipFirst(event.id)),
        event.copyWith(pubkey: Keychain.generate().public),
        event.copyWith(createdAt: event.createdAt + 1),
        event.copyWith(kind: 0),
        event.copyWith(tags: [['t', 'b']]),
        event.copyWith(content: 'changed'),
        event.copyWith(sig: _flipFirst(event.sig)),
        event.copyWith(sig: ''),
      ]) {
        expect(changed.hasValidSignature(), isFalse);
      }
    });

    test('rejects a changed event signed under its old ID', () {
      final event = _signed();
      final forged = event.copyWith(content: 'forged');
      expect(
        SchnorrVerifier.verify(
          pubkey: forged.pubkey,
          id: forged.id,
          sig: forged.sig,
        ),
        isTrue,
      );
      expect(forged.hasValidSignature(), isFalse);
    });

    test('is what the existing helpers use', () {
      final event = _signed();
      expect(GroupMoveService.hasValidSignature(event), isTrue);
      expect(Keychain.verify(event.pubkey, event.id, event.sig), isTrue);
      expect(Bip340.verify(event.id, event.sig, event.pubkey), isTrue);
    });
  });
}
