import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_019.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';

const relayKey =
    'c0ffeec0ffeec0ffeec0ffeec0ffeec0ffeec0ffeec0ffeec0ffeec0ffeec0ff';

void main() {
  final g = GroupId('Tnq7x2ZTgrPZWFrC', 'wss://pyramid.fiatjaf.com');

  test('relay self pubkey from NIP-11', () {
    expect(GroupLink.relaySelfPubkey({'self': relayKey.toUpperCase()}),
        relayKey);
    expect(GroupLink.relaySelfPubkey({'pubkey': relayKey}), isNull);
    expect(GroupLink.relaySelfPubkey({'self': 'short'}), isNull);
  });

  test('builds the naddr of the 39000', () {
    final link = GroupLink.build(g, relayKey);
    expect(link.startsWith('naddr1'), isTrue);
    final data = Nip19.decodeShareableEntity(link);
    expect(data['kind'], 39000);
    expect(data['author'], relayKey);
    expect(data['relays'], ['wss://pyramid.fiatjaf.com']);
    expect(() => GroupLink.build(g, 'nope'), throwsArgumentError);
  });

  test('round trip with and without invite', () {
    final plain = GroupLink.parse(GroupLink.build(g, relayKey))!;
    expect(plain.groupId, g);
    expect(plain.relayPubkey, relayKey);
    expect(plain.inviteCode, isNull);

    final withCode =
        GroupLink.parse(GroupLink.build(g, relayKey, inviteCode: 'a b&c'))!;
    expect(withCode.groupId, g);
    expect(withCode.inviteCode, 'a b&c');
  });

  test('the part before ? is a valid naddr on its own', () {
    final link = GroupLink.build(g, relayKey, inviteCode: 'xyz');
    final bare = link.split('?').first;
    expect(Nip19.decodeShareableEntity(bare)['kind'], 39000);
    expect(GroupLink.parse(bare)!.groupId, g);
  });

  test('accepts nostr: prefix and surrounding spaces', () {
    final link = GroupLink.build(g, relayKey, inviteCode: 'c1');
    final parsed = GroupLink.parse('  nostr:$link ')!;
    expect(parsed.groupId, g);
    expect(parsed.inviteCode, 'c1');
  });

  test('non-ascii group ids survive', () {
    final u = GroupId('café-☕', 'wss://r.example.com');
    expect(GroupLink.parse(GroupLink.build(u, relayKey))!.groupId, u);
  });

  test('accepts a pasted relay\'groupid', () {
    final parsed = GroupLink.parse("pyramid.fiatjaf.com'Tnq7x2ZTgrPZWFrC")!;
    expect(parsed.groupId, g);
    expect(parsed.relayPubkey, isEmpty);
    expect(
      GroupLink.parse("wss://pyramid.fiatjaf.com'Tnq7x2ZTgrPZWFrC?invite=k")!
          .inviteCode,
      'k',
    );
  });

  test('rejects other naddrs and junk', () {
    final article = Nip19.encodeShareableEntity(
        'naddr', '6162', ['wss://r'], relayKey, 30023);
    expect(GroupLink.parse(article), isNull);
    final noRelay =
        Nip19.encodeShareableEntity('naddr', '6162', [], relayKey, 39000);
    expect(GroupLink.parse(noRelay), isNull);
    expect(GroupLink.parse('naddr1garbage'), isNull);
    expect(GroupLink.parse('hello world'), isNull);
    expect(GroupLink.parse(''), isNull);
  });

  test('toLink', () {
    expect(GroupLink(groupId: g).toLink(), "pyramid.fiatjaf.com'Tnq7x2ZTgrPZWFrC");
    final full = GroupLink(groupId: g, relayPubkey: relayKey, inviteCode: 'z');
    expect(GroupLink.parse(full.toLink())!.inviteCode, 'z');
  });
}
