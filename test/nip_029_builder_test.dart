import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

const me = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const alice =
    'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1';
const bob = 'b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2';

String hexId(int n) => n.toRadixString(16).padLeft(64, '0');

Event chat(int n, {String pubkey = alice, String group = 'g', int? at}) =>
    Event.partial(
      id: hexId(n),
      kind: 9,
      pubkey: pubkey,
      createdAt: at ?? n,
      tags: [
        ['h', group],
      ],
    );

List<String> tagNames(GroupEventTemplate t) => t.tags.map((e) => e[0]).toList();

void main() {
  final g = GroupId('g', 'wss://relay.one');
  final other = GroupId('g', 'wss://relay.two');

  group('GroupPreviousTracker', () {
    test('a new group has no previous tag', () {
      final tracker = GroupPreviousTracker();
      expect(tracker.previousTag(g), isNull);
      final t = Nip29Builder.groupEvent(g, kind: 9, tracker: tracker);
      expect(t.tags, [
        ['h', 'g'],
      ]);
    });

    test('uses first 8 hex of the newest events, not the user\'s own', () {
      final tracker = GroupPreviousTracker();
      for (var i = 1; i <= 5; i++) {
        tracker.seen(g, chat(i), userPubkey: me);
      }
      tracker.seen(g, chat(100, pubkey: me), userPubkey: me);
      expect(tracker.count(g), 5);
      expect(tracker.previous(g), [
        hexId(5).substring(0, 8),
        hexId(4).substring(0, 8),
        hexId(3).substring(0, 8),
      ]);
      expect(tracker.previous(g, count: 10).length, 5);
    });

    test('keeps the last 50 and ignores duplicates', () {
      final tracker = GroupPreviousTracker();
      for (var i = 1; i <= 60; i++) {
        tracker.seen(g, chat(i), userPubkey: me);
      }
      tracker.seen(g, chat(60), userPubkey: me);
      expect(tracker.count(g), 50);
      tracker.seen(g, chat(5), userPubkey: me);
      expect(tracker.count(g), 50);
      expect(tracker.previous(g, count: 50).last, hexId(11).substring(0, 8));
    });

    test('never mixes relays or groups', () {
      final tracker = GroupPreviousTracker();
      tracker.seen(g, chat(1), userPubkey: me);
      tracker.seen(other, chat(2), userPubkey: me);
      tracker.seen(g, chat(3, group: 'x'), userPubkey: me);
      expect(tracker.previous(g), [hexId(1).substring(0, 8)]);
      expect(tracker.previous(other), [hexId(2).substring(0, 8)]);
    });

    test('ignores relay metadata and forgets deleted events', () {
      final tracker = GroupPreviousTracker();
      tracker.seen(
        g,
        Event.partial(id: hexId(9), kind: 39000, tags: [
          ['d', 'g'],
        ]),
        userPubkey: me,
      );
      expect(tracker.count(g), 0);
      tracker.seen(g, chat(1), userPubkey: me);
      tracker.seen(g, chat(2), userPubkey: me);
      tracker.seen(
        g,
        Event.partial(id: hexId(3), kind: 9005, pubkey: bob, createdAt: 3, tags: [
          ['h', 'g'],
          ['e', hexId(2)],
        ]),
        userPubkey: me,
      );
      expect(tracker.previous(g), [
        hexId(3).substring(0, 8),
        hexId(1).substring(0, 8),
      ]);
      tracker.clear(g);
      expect(tracker.count(g), 0);
    });
  });

  group('Nip29Builder', () {
    late GroupPreviousTracker tracker;

    setUp(() {
      tracker = GroupPreviousTracker();
      for (var i = 1; i <= 4; i++) {
        tracker.seen(g, chat(i), userPubkey: me);
      }
    });

    test('every builder adds h and previous first', () {
      final templates = [
        Nip29Builder.joinRequest(g, tracker: tracker),
        Nip29Builder.leaveRequest(g, tracker: tracker),
        Nip29Builder.putUsers(g, {alice: []}, tracker: tracker),
        Nip29Builder.removeUsers(g, [alice], tracker: tracker),
        Nip29Builder.editMetadata(g, name: 'n', tracker: tracker),
        Nip29Builder.deleteEvents(g, ['x'], tracker: tracker),
        Nip29Builder.deleteGroup(g, tracker: tracker),
        Nip29Builder.createInvites(g, ['c'], tracker: tracker),
        Nip29Builder.updatePins(g, const [], tracker: tracker),
      ];
      for (final t in templates) {
        expect(t.tags[0], ['h', 'g']);
        expect(t.tags[1][0], 'previous');
        expect(t.tags[1].length, 4);
        expect(t.groupId, g);
      }
      expect(templates.map((e) => e.kind).toList(),
          [9021, 9022, 9000, 9001, 9002, 9005, 9008, 9009, 9010]);
    });

    test('groupEvent drops caller h and previous tags', () {
      final t = Nip29Builder.groupEvent(g, kind: 9, content: 'hi', tags: [
        ['h', 'other'],
        ['previous', 'zzzzzzzz'],
        ['q', 'id', 'wss://relay.one', alice],
      ]);
      expect(t.tags, [
        ['h', 'g'],
        ['q', 'id', 'wss://relay.one', alice],
      ]);
      expect(t.content, 'hi');
    });

    test('create group has only h', () {
      final t = Nip29Builder.createGroup(g);
      expect(t.kind, EventKind.GROUP_CREATE);
      expect(t.tags, [
        ['h', 'g'],
      ]);
    });

    test('join with and without code', () {
      expect(tagNames(Nip29Builder.joinRequest(g)), ['h']);
      final t = Nip29Builder.joinRequest(g, code: 'abc', reason: 'hi');
      expect(t.tags.last, ['code', 'abc']);
      expect(t.content, 'hi');
    });

    test('put users with several p and roles', () {
      final t = Nip29Builder.putUsers(g, {
        alice: ['admin'],
        bob.toUpperCase(): [],
      });
      expect(t.tags.sublist(1), [
        ['p', alice, 'admin'],
        ['p', bob],
      ]);
      expect(() => Nip29Builder.putUsers(g, {}), throwsArgumentError);
    });

    test('remove users with several p', () {
      final t = Nip29Builder.removeUsers(g, [alice, bob, alice]);
      expect(t.tags.sublist(1), [
        ['p', alice],
        ['p', bob],
      ]);
      expect(() => Nip29Builder.removeUsers(g, []), throwsArgumentError);
    });

    test('edit metadata writes info and flags', () {
      final t = Nip29Builder.editMetadata(
        g,
        name: 'Club',
        about: 'a',
        picture: 'p',
        isPrivate: true,
        isRestricted: true,
        supportedKinds: [9, 11, 9000],
      );
      expect(t.tags.sublist(1), [
        ['name', 'Club'],
        ['picture', 'p'],
        ['about', 'a'],
        ['private'],
        ['restricted'],
        ['closed'],
        [
          'supported_kinds',
          ...['9', '11', '9000', '9001', '9002', '9005', '9008', '9009'],
          ...['9010', '9022'],
        ],
      ]);
    });

    test('no supported kinds stays open to every kind', () {
      final t = Nip29Builder.editMetadata(g, name: 'Club');
      expect(tagNames(t), ['h', 'name']);
    });

    test('adding a member keeps the roles people already have', () {
      final admins = GroupAdmins(
        groupId: g,
        admins: [
          GroupAdmin(alice, const ['moderator']),
        ],
      );
      expect(
        Nip29Builder.addMembers(g, [alice, bob], admins: admins).tags.sublist(1),
        [
          ['p', alice, 'moderator'],
          ['p', bob],
        ],
      );
      expect(Nip29Builder.setRoles(g, alice, const []).tags.last, ['p', alice]);
    });

    test('edit from info keeps unmanaged tags like child', () {
      final info = GroupInfo.fromEvent(
        Event.partial(kind: 39000, tags: [
          ['d', 'g'],
          ['name', 'Old'],
          ['closed'],
          ['child', 'sub1'],
          ['livekit'],
        ]),
        'wss://relay.one',
      )!;
      final t = Nip29Builder.editMetadataFromInfo(info);
      expect(t.tags, [
        ['h', 'g'],
        ['name', 'Old'],
        ['closed'],
        ['child', 'sub1'],
        ['livekit'],
      ]);
    });

    test('delete events', () {
      final t = Nip29Builder.deleteEvents(g, ['e1', 'e2']);
      expect(t.tags.sublist(1), [
        ['e', 'e1'],
        ['e', 'e2'],
      ]);
      expect(() => Nip29Builder.deleteEvents(g, []), throwsArgumentError);
    });

    test('invites: at most 10 codes', () {
      final ten = List.generate(10, (i) => 'code$i');
      final t = Nip29Builder.createInvites(g, ten);
      expect(t.tags.where((e) => e[0] == 'code').length, 10);
      expect(
        () => Nip29Builder.createInvites(g, [...ten, 'eleven']),
        throwsArgumentError,
      );
      expect(() => Nip29Builder.createInvites(g, []), throwsArgumentError);
      expect(
        Nip29Builder.createInvites(g, ['a', 'a', 'b'])
            .tags
            .where((e) => e[0] == 'code')
            .length,
        2,
      );
    });

    test('pins replace the list in order', () {
      final t = Nip29Builder.updatePins(g, const [
        GroupPin('a', '31923:x:y'),
        GroupPin('e', 'e1'),
      ]);
      expect(t.tags.sublist(1), [
        ['a', '31923:x:y'],
        ['e', 'e1'],
      ]);
    });

    test('toEvent gives an unsigned event', () {
      final e = Nip29Builder.joinRequest(g, code: 'c').toEvent(me);
      expect(e.kind, 9021);
      expect(e.pubkey, me);
      expect(e.sig, isEmpty);
      expect(e.id.length, 64);
      expect(e.tags.first, ['h', 'g']);
    });
  });
}
