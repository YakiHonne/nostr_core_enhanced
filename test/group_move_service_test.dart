import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/services/group_move_service.dart';
import 'package:nostr_core_enhanced/services/groups_list_service.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

void main() {
  final admin = Keychain.generate();
  final ann = Keychain.generate();
  final bob = Keychain.generate();
  final from = GroupId('g', 'wss://old.example');
  final to = GroupId('g', 'wss://new.example');

  late List<Event> remote;
  late int answered;
  late List<List<String>> asked;

  Event list(Keychain keys, List<GroupId> groups, {int createdAt = 10}) {
    final event = Event.withoutSignature(
      kind: EventKind.GROUPS_LIST,
      tags: [
        for (final g in groups) ['group', g.id, g.relay, 'Garden'],
      ],
      content: '',
      pubkey: keys.public,
      createdAt: createdAt,
    );
    return event..sig = keys.sign(event.id);
  }

  setUp(() {
    remote = [];
    answered = 2;
    asked = [];
  });

  final service = GroupMoveService(
    fetch: (pubkeys) async {
      asked.add(pubkeys);
      return GroupsListFetchResult(
        events: List.of(remote),
        asked: 2,
        answered: answered,
      );
    },
  );

  Future<List<GroupMove>?> find({
    GroupId? group,
    bool isRelayDown = false,
    List<Keychain> followed = const [],
    Set<GroupId> known = const {},
    String? me,
  }) => service.find(
    groupId: group ?? from,
    admins: [admin.public],
    isRelayDown: isRelayDown,
    followed: followed.map((k) => k.public),
    known: known,
    me: me,
  );

  test('one admin who left for another relay is enough', () async {
    remote = [
      list(admin, [to]),
    ];
    final move = (await find())!.single;
    expect(move.to, to);
    expect(move.name, 'Garden');
    expect(move.admins, [admin.public]);
    expect(move.isByAdmin, isTrue);
  });

  test('an admin listing both relays only counts when it is down', () async {
    remote = [
      list(admin, [from, to]),
    ];
    expect(await find(), isEmpty);
    expect((await find(isRelayDown: true))!.single.to, to);
  });

  test('only the newest list of a person counts', () async {
    remote = [
      list(admin, [to], createdAt: 5),
      list(admin, [from], createdAt: 9),
    ];
    expect(await find(isRelayDown: true), isEmpty);
  });

  test('two followed people are needed, and only when it is down', () async {
    remote = [
      list(ann, [to]),
    ];
    expect(await find(isRelayDown: true, followed: [ann, bob]), isEmpty);

    remote.add(list(bob, [to]));
    final move =
        (await find(isRelayDown: true, followed: [ann, bob]))!.single;
    expect(move.isByAdmin, isFalse);
    expect(move.people, unorderedEquals([ann.public, bob.public]));

    asked.clear();
    expect(await find(followed: [ann, bob]), isEmpty);
    expect(asked, [
      [admin.public],
    ]);
  });

  test('ignores forged lists, other ids and my own list', () async {
    remote = [
      list(admin, [to])..sig = '0' * 128,
    ];
    expect(await find(isRelayDown: true), isEmpty);

    remote = [
      list(admin, [GroupId('other', to.relay)]),
    ];
    expect(await find(isRelayDown: true), isEmpty);

    remote = [
      list(admin, [to]),
    ];
    expect(await find(isRelayDown: true, me: admin.public), isEmpty);
    expect(await find(known: {to}), isEmpty);
  });

  test('ignores the same host, unencrypted relays and relay-wide groups',
      () async {
    remote = [
      list(admin, [
        GroupId('g', 'ws://old.example'),
        GroupId('g', 'ws://new.example'),
      ]),
    ];
    expect(await find(isRelayDown: true), isEmpty);

    remote = [
      list(admin, [GroupId('_', to.relay)]),
    ];
    expect(
      await find(group: GroupId('_', from.relay), isRelayDown: true),
      isEmpty,
    );
  });

  test('says nothing is known when no relay answers', () async {
    answered = 0;
    expect(await find(isRelayDown: true), isNull);
  });

  test('puts the relay most admins list first', () async {
    final third = GroupId('g', 'wss://third.example');
    remote = [
      list(admin, [third], createdAt: 99),
      list(ann, [to]),
      list(bob, [to]),
    ];
    final moves = await service.find(
      groupId: from,
      admins: [admin.public, ann.public, bob.public],
      isRelayDown: false,
    );
    expect(moves!.map((m) => m.to), [to, third]);
  });
}
