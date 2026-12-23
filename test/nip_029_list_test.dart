import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';

const me = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const someoneElse =
    'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1';

Event list(int at, List<List<String>> tags,
        {String pubkey = me, String content = ''}) =>
    Event.partial(
      kind: 10009,
      pubkey: pubkey,
      createdAt: at,
      content: content,
      tags: tags,
    );

void main() {
  test('one broken relay address does not hide the other communities', () {
    const list = GroupsList(
      tags: [
        ['group', 'a', 'wss://%zz'],
        ['group', 'b', 'WSS://Relay.One/'],
      ],
    );
    expect(
      list.groups.map((g) => g.groupId),
      contains(GroupId('b', 'wss://relay.one')),
    );
    expect(list.groupRelays, contains('wss://relay.one'));
  });

  final builders = GroupId('builders', 'wss://premium.yakihonne.com');
  final other = GroupId('other', 'wss://groups.example.com');

  final current = list(20, [
    ['group', 'builders', 'wss://premium.yakihonne.com', 'Nostr Builders'],
    ['r', 'wss://premium.yakihonne.com'],
    ['r', 'wss://browse.example.com'],
    ['t', 'unknown-tag-kept'],
  ], content: 'encrypted-private-items');

  group('reading', () {
    test('picks the newest list of the user', () {
      final l = GroupsList.newest([
        list(10, [
          ['group', 'old', 'wss://x'],
        ]),
        current,
        list(99, [
          ['group', 'theirs', 'wss://x'],
        ], pubkey: someoneElse),
      ], me)!;
      expect(l.groups.map((e) => e.groupId), [builders]);
      expect(l.groups.first.name, 'Nostr Builders');
      expect(l.relays,
          ['wss://premium.yakihonne.com', 'wss://browse.example.com']);
      expect(l.groupRelays, ['wss://premium.yakihonne.com']);
      expect(l.contains(builders), isTrue);
      expect(l.contains(GroupId('builders', 'wss://groups.example.com')),
          isFalse);
    });

    test('failed load gives null, empty load gives an empty list', () {
      expect(GroupsList.newest(null, me), isNull);
      expect(GroupsList.newest([], me)!.tags, isEmpty);
    });

    test('malformed group tags are skipped', () {
      final l = GroupsList.fromEvent(list(1, [
        ['group', 'x'],
        ['group', '', 'wss://r'],
        ['group', 'ok', 'wss://r'],
      ]))!;
      expect(l.groups.map((e) => e.groupId.id), ['ok']);
    });
  });

  group('editing', () {
    test('edit returns null when the list could not be loaded', () {
      expect(GroupsList.edit(null, me, (l) => l.addGroup(other)), isNull);
    });

    test('adding keeps every other tag and the content', () {
      final event = GroupsList.edit(
        [current],
        me,
        (l) => l.addGroup(other, name: 'Other'),
      )!;
      expect(event.kind, 10009);
      expect(event.pubkey, me);
      expect(event.sig, isEmpty);
      expect(event.content, 'encrypted-private-items');
      expect(event.tags, [
        ['group', 'builders', 'wss://premium.yakihonne.com', 'Nostr Builders'],
        ['r', 'wss://premium.yakihonne.com'],
        ['r', 'wss://browse.example.com'],
        ['t', 'unknown-tag-kept'],
        ['group', 'other', 'wss://groups.example.com', 'Other'],
        ['r', 'wss://groups.example.com'],
      ]);
    });

    test('adding a group that is there updates it in place', () {
      final l = GroupsList.fromEvent(current)!;
      final same = l.addGroup(GroupId('builders', 'premium.yakihonne.com/'));
      expect(same.tags, l.tags);
      final renamed = l.addGroup(builders, name: 'Renamed');
      expect(renamed.tags.first,
          ['group', 'builders', 'wss://premium.yakihonne.com', 'Renamed']);
      expect(renamed.tags.length, l.tags.length);
    });

    test('same id on another relay is a separate entry', () {
      final l = GroupsList.fromEvent(current)!
          .addGroup(GroupId('builders', 'wss://groups.example.com'));
      expect(l.groups.length, 2);
    });

    test('removing touches only that group', () {
      final l = GroupsList.fromEvent(current)!.removeGroup(builders);
      expect(l.tags, [
        ['r', 'wss://premium.yakihonne.com'],
        ['r', 'wss://browse.example.com'],
        ['t', 'unknown-tag-kept'],
      ]);
      expect(l.content, 'encrypted-private-items');
    });

    test('removing can drop the relay when no group uses it', () {
      final l = GroupsList.fromEvent(current)!
          .removeGroup(builders, removeUnusedRelay: true);
      expect(l.relays, ['wss://browse.example.com']);

      final kept = GroupsList.fromEvent(current)!
          .addGroup(GroupId('second', 'wss://premium.yakihonne.com'))
          .removeGroup(builders, removeUnusedRelay: true);
      expect(kept.hasRelay('wss://premium.yakihonne.com'), isTrue);
    });

    test('relay add and remove', () {
      final l = GroupsList.fromEvent(current)!;
      expect(l.addRelay('wss://browse.example.com/').tags.length,
          l.tags.length);
      final added = l.addRelay('new.example.com');
      expect(added.tags.last, ['r', 'wss://new.example.com']);
      final removed = added.removeRelay('wss://browse.example.com');
      expect(removed.hasRelay('wss://browse.example.com'), isFalse);
      expect(removed.groups.length, 1);
    });

    test('editing does not mutate the original', () {
      final l = GroupsList.fromEvent(current)!;
      final before = l.tags.map((e) => [...e]).toList();
      l.addGroup(other).removeGroup(builders).addRelay('wss://z');
      expect(l.tags, before);
    });
  });
}
