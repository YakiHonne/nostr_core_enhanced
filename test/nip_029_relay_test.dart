import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/relay_info.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_020.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';

RelayInfo info(List<dynamic> nips) => RelayInfo.fromJson(
      {'supported_nips': nips},
      'https://relay.example.com',
      'wss://relay.example.com',
    );

void main() {
  group('relay checks', () {
    test('pyramid-like relay', () {
      final r = info([1, 11, 29, 42, 45, 63]);
      expect(r.supportsGroups, isTrue);
      expect(r.supportsAuth, isTrue);
      expect(r.supportsCount, isTrue);
      expect(r.supportsPremium, isTrue);
      expect(r.supportsPrivateGroups, isTrue);
    });

    test('plain relay', () {
      final r = info([1, 11, 42]);
      expect(r.supportsGroups, isFalse);
      expect(r.supportsAuth, isTrue);
      expect(r.supportsCount, isFalse);
      expect(r.supportsPremium, isFalse);
      expect(r.supportsPrivateGroups, isFalse);
    });

    test('groups without AUTH cannot host private groups', () {
      expect(info([29]).supportsPrivateGroups, isFalse);
    });

    test('string nips and no list', () {
      expect(info(['29', ' 45 ']).supportsCount, isTrue);
      expect(info(['290']).supportsGroups, isFalse);
      final none = RelayInfo.fromJson({}, 'https://r', 'wss://r');
      expect(none.supportsGroups, isFalse);
    });
  });

  group('refusal codes', () {
    GroupRefusalCode code(String m) => GroupRefusal.fromMessage(m).code;

    test('maps pyramid messages', () {
      expect(code('duplicate: already a member'), GroupRefusalCode.duplicate);
      expect(code('restricted: group is closed, you need an invite code'),
          GroupRefusalCode.closed);
      expect(code('blocked: you were removed'), GroupRefusalCode.removed);
    });

    test('anything else is other and keeps the raw message', () {
      final r = GroupRefusal.fromMessage('blocked: spam');
      expect(r.code, GroupRefusalCode.other);
      expect(r.message, 'blocked: spam');
      expect(code('auth-required: hi'), GroupRefusalCode.authRequired);
      expect(code('restricted: group is closed'), GroupRefusalCode.closed);
      expect(code(''), GroupRefusalCode.other);
      expect(code('restricted: not a member'), GroupRefusalCode.other);
      expect(code('blocked: banned word'), GroupRefusalCode.other);
      expect(code('error: duplicate: no'), GroupRefusalCode.other);
    });

    test('case and spaces are tolerated', () {
      expect(code('  Duplicate: x'), GroupRefusalCode.duplicate);
      expect(code('BLOCKED: You were removed'), GroupRefusalCode.removed);
    });

    test('from OK', () {
      expect(GroupRefusal.fromOk(OKEvent('id', true, '')), isNull);
      final r = GroupRefusal.fromOk(OKEvent('id', false, 'duplicate: yes'))!;
      expect(r.code, GroupRefusalCode.duplicate);
      expect(r.message, 'duplicate: yes');
    });
  });
}
