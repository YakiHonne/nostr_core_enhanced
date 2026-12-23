import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

const relayKey =
    'aa00000000000000000000000000000000000000000000000000000000000000';
const alice =
    'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1';
const bob = 'b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2';

Event ev(
  int kind,
  List<List<String>> tags, {
  int createdAt = 1000,
  String pubkey = relayKey,
  String id = '',
}) =>
    Event.partial(
      id: id,
      kind: kind,
      tags: tags,
      createdAt: createdAt,
      pubkey: pubkey,
    );

void main() {
  group('EventKind', () {
    test('NIP-29 kinds have the spec values', () {
      expect(EventKind.CHAT_MESSAGE, 9);
      expect(EventKind.THREAD, 11);
      expect(EventKind.COMMENT, 1111);
      expect(EventKind.NIP88_POLL, 1068);
      expect(EventKind.NIP88_POLL_RESPONSE, 1018);
      expect(EventKind.CALENDAR_DATE_EVENT, 31922);
      expect(EventKind.CALENDAR_TIME_EVENT, 31923);
      expect(EventKind.CALENDAR_RSVP, 31925);
      expect(EventKind.ZAP_GOAL, 9041);
      expect(EventKind.GROUP_PUT_USER, 9000);
      expect(EventKind.GROUP_REMOVE_USER, 9001);
      expect(EventKind.GROUP_EDIT_METADATA, 9002);
      expect(EventKind.GROUP_DELETE_EVENT, 9005);
      expect(EventKind.GROUP_CREATE, 9007);
      expect(EventKind.GROUP_DELETE, 9008);
      expect(EventKind.GROUP_CREATE_INVITE, 9009);
      expect(EventKind.GROUP_UPDATE_PINS, 9010);
      expect(EventKind.GROUP_JOIN_REQUEST, 9021);
      expect(EventKind.GROUP_LEAVE_REQUEST, 9022);
      expect(EventKind.GROUP_METADATA, 39000);
      expect(EventKind.GROUP_ADMINS, 39001);
      expect(EventKind.GROUP_MEMBERS, 39002);
      expect(EventKind.GROUP_ROLES, 39003);
      expect(EventKind.GROUP_LIVE_PARTICIPANTS, 39004);
      expect(EventKind.GROUP_PINS, 39005);
      expect(EventKind.GROUPS_LIST, 10009);
    });

    test('moderation kinds', () {
      expect(Nip29.moderationKinds.length, 8);
      expect(Nip29.isModerationKind(9009), isTrue);
      expect(Nip29.isModerationKind(9021), isFalse);
    });
  });

  group('GroupId', () {
    test('same id on two relays is two groups', () {
      final a = GroupId('abc', 'wss://relay.one');
      final b = GroupId('abc', 'wss://relay.two');
      expect(a == b, isFalse);
      expect({a, b}.length, 2);
    });

    test('relay url is normalised for equality', () {
      final a = GroupId('abc', 'wss://relay.one/');
      final b = GroupId('abc', ' wss://relay.one ');
      final c = GroupId('abc', 'relay.one');
      expect(a, b);
      expect(a, c);
      expect(a.hashCode, c.hashCode);
      expect(a.relay, 'wss://relay.one');
    });

    test('toString and tryParse round trip', () {
      final g = GroupId('Tnq7x2ZTgrPZWFrC', 'wss://pyramid.fiatjaf.com');
      expect(g.toString(), "pyramid.fiatjaf.com'Tnq7x2ZTgrPZWFrC");
      expect(GroupId.tryParse(g.toString()), g);
      expect(
        GroupId.tryParse("wss://pyramid.fiatjaf.com'Tnq7x2ZTgrPZWFrC"),
        g,
      );
    });

    test('tryParse rejects bad input', () {
      expect(GroupId.tryParse('no-separator'), isNull);
      expect(GroupId.tryParse("relay.one'"), isNull);
      expect(GroupId.tryParse("'abc"), isNull);
      expect(GroupId.tryParse("relay one'abc"), isNull);
    });
  });

  group('GroupInfo', () {
    test('parses fields and flags', () {
      final info = GroupInfo.fromEvent(
        ev(39000, [
          ['d', 'pizza'],
          ['name', 'Pizza Lovers'],
          ['picture', 'https://p'],
          ['banner', 'https://b'],
          ['about', 'about text'],
          ['private'],
          ['closed'],
          ['supported_kinds', '9', '11'],
        ]),
        'wss://relay.one',
      )!;
      expect(info.groupId, GroupId('pizza', 'wss://relay.one'));
      expect(info.name, 'Pizza Lovers');
      expect(info.picture, 'https://p');
      expect(info.banner, 'https://b');
      expect(info.about, 'about text');
      expect(info.isPrivate, isTrue);
      expect(info.isClosed, isTrue);
      expect(info.isRestricted, isFalse);
      expect(info.isHidden, isFalse);
      expect(info.supportedKinds, [9, 11]);
      expect(info.allowsKind(9), isTrue);
      expect(info.allowsKind(1068), isFalse);
    });

    test('missing supported_kinds allows all, empty allows none', () {
      final all = GroupInfo.fromEvent(
        ev(39000, [
          ['d', 'g'],
        ]),
        'wss://r',
      )!;
      expect(all.supportedKinds, isNull);
      expect(all.allowsKind(31923), isTrue);

      final none = GroupInfo.fromEvent(
        ev(39000, [
          ['d', 'g'],
          ['supported_kinds'],
        ]),
        'wss://r',
      )!;
      expect(none.supportedKinds, isEmpty);
      expect(none.allowsKind(9), isFalse);
    });

    test('wrong kind or no d returns null', () {
      expect(GroupInfo.fromEvent(ev(39001, [['d', 'g']]), 'wss://r'), isNull);
      expect(GroupInfo.fromEvent(ev(39000, [['name', 'x']]), 'wss://r'),
          isNull);
    });

    test('community type from flags', () {
      CommunityType typeOf(List<List<String>> flags) => GroupInfo.fromEvent(
            ev(39000, [
              ['d', 'g'],
              ...flags,
            ]),
            'wss://r',
          )!
              .type;

      expect(typeOf([]), CommunityType.public);
      expect(typeOf([['hidden']]), CommunityType.public);
      expect(typeOf([['private']]), CommunityType.inviteOnly);
      expect(typeOf([['closed']]), CommunityType.inviteOnly);
      expect(typeOf([['closed'], ['restricted']]), CommunityType.inviteOnly);
      expect(typeOf([['closed'], ['private']]), CommunityType.inviteOnly);
      expect(
        typeOf([['private'], ['restricted'], ['closed']]),
        CommunityType.subscribers,
      );
    });
  });

  group('GroupAdmins, members, roles, pins', () {
    test('admins with roles', () {
      final admins = GroupAdmins.fromEvent(
        ev(39001, [
          ['d', 'g'],
          ['p', alice, 'admin'],
          ['p', bob.toUpperCase(), 'moderator', 'gardener'],
        ]),
        'wss://r',
      )!;
      expect(admins.pubkeys, [alice, bob]);
      expect(admins.isAdmin(bob), isTrue);
      expect(admins.rolesOf(alice), ['admin']);
      expect(admins.rolesOf(bob), ['moderator', 'gardener']);
      expect(admins.hasRole(bob, 'admin'), isFalse);
      expect(admins.rolesOf(relayKey), isEmpty);
    });

    test('members', () {
      final members = GroupMembers.fromEvent(
        ev(39002, [
          ['d', 'g'],
          ['p', alice],
          ['p', bob],
          ['p', alice],
        ]),
        'wss://r',
      )!;
      expect(members.pubkeys, [alice, bob]);
      expect(members.count, 2);
      expect(members.contains(bob), isTrue);
      expect(members.contains(relayKey), isFalse);
    });

    test('roles', () {
      final roles = GroupRoles.fromEvent(
        ev(39003, [
          ['d', 'g'],
          ['role', 'admin', 'does everything'],
          ['role', 'moderator'],
        ]),
        'wss://r',
      )!;
      expect(roles.names, ['admin', 'moderator']);
      expect(roles.roles.first.description, 'does everything');
      expect(roles.roles.last.description, '');
    });

    test('pins keep order across e and a', () {
      final pins = GroupPins.fromEvent(
        ev(39005, [
          ['d', 'g'],
          ['e', 'e1'],
          ['a', '31923:$alice:x'],
          ['e', 'e2'],
        ]),
        'wss://r',
      )!;
      expect(pins.pins, [
        const GroupPin('e', 'e1'),
        GroupPin('a', '31923:$alice:x'),
        const GroupPin('e', 'e2'),
      ]);
      expect(pins.pins[1].isAddress, isTrue);
    });
  });

  group('membership', () {
    final g = GroupId('g', 'wss://r');

    Event put(int at, List<String> ps, {String group = 'g'}) => ev(9000, [
          ['h', group],
          for (final p in ps) ['p', p],
        ], createdAt: at);

    Event remove(int at, String p) => ev(9001, [
          ['h', 'g'],
          ['p', p],
        ], createdAt: at);

    test('no events means not a member', () {
      expect(Nip29.isMember(g, alice, []), isFalse);
    });

    test('newest 9000 or 9001 decides', () {
      expect(Nip29.isMember(g, alice, [put(1, [alice])]), isTrue);
      expect(
        Nip29.isMember(g, alice, [put(1, [alice]), remove(2, alice)]),
        isFalse,
      );
      expect(
        Nip29.isMember(g, alice, [remove(2, alice), put(3, [bob, alice])]),
        isTrue,
      );
    });

    test('events for other pubkeys or groups are ignored', () {
      expect(
        Nip29.isMember(g, alice, [put(1, [alice]), remove(2, bob)]),
        isTrue,
      );
      expect(
        Nip29.isMember(g, alice, [put(1, [alice], group: 'other')]),
        isFalse,
      );
    });

    test('same timestamp: lowest id wins', () {
      final a = ev(9000, [['h', 'g'], ['p', alice]], createdAt: 5, id: '01');
      final b = ev(9001, [['h', 'g'], ['p', alice]], createdAt: 5, id: '02');
      expect(Nip29.isMember(g, alice, [b, a]), isTrue);
    });
  });
}
