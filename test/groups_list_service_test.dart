import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/services/groups_list_service.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

void main() {
  final keys = Keychain.generate();
  final signer = Bip340EventSigner(keys.private, keys.public);
  final group = GroupId('g', 'wss://groups.example');

  late List<Event> remote;
  late List<Event> published;
  late Event? cached;
  late int asked;
  late int answered;
  late bool accepts;

  Event list(int createdAt, List<List<String>> tags, {String content = ''}) =>
      Event.withoutSignature(
        kind: EventKind.GROUPS_LIST,
        tags: tags,
        content: content,
        pubkey: keys.public,
        createdAt: createdAt,
      );

  setUp(() {
    remote = [];
    published = [];
    cached = null;
    asked = 3;
    answered = 3;
    accepts = true;
  });

  GroupsListService build({int now = 1000}) => GroupsListService(
    nowSeconds: () => now,
    fetch: (_) async => GroupsListFetchResult(
      events: List.of(remote),
      asked: asked,
      answered: answered,
    ),
    cached: (_) async => cached,
    save: (event) async => cached = event,
    publish: (event) async {
      if (accepts) {
        published.add(event);
        remote = [event];
      }
      return accepts;
    },
  );

  test('keeps every other tag and the content', () async {
    remote = [
      list(10, [
        ['x', 'keep', 'me'],
        ['group', 'old', 'wss://old.example', 'Old', 'extra'],
      ], content: 'secret'),
      list(5, []),
    ];
    final result = await build().edit(signer, (l) => l.addGroup(group));

    expect(result.status, GroupsListEditStatus.success);
    final event = published.single;
    expect(event.content, 'secret');
    expect(event.tags.take(2), [
      ['x', 'keep', 'me'],
      ['group', 'old', 'wss://old.example', 'Old', 'extra'],
    ]);
    expect(event.sig, isNotEmpty);
  });

  test('does not publish when no relay answered', () async {
    answered = 0;
    cached = list(10, []);
    final result = await build().edit(signer, (l) => l.addGroup(group));
    expect(result.status, GroupsListEditStatus.notLoaded);
    expect(published, isEmpty);
  });

  test('an empty answer from a minority is not trusted', () async {
    answered = 1;
    final result = await build().edit(signer, (l) => l.addGroup(group));
    expect(result.status, GroupsListEditStatus.notLoaded);

    answered = 2;
    expect((await build().edit(signer, (l) => l.addGroup(group))).isSuccess,
        isTrue);
  });

  test('a newer saved list wins over an older one from relays', () async {
    remote = [list(10, [])];
    cached = list(20, [
      ['x', 'newer'],
    ]);
    await build().edit(signer, (l) => l.addGroup(group));
    expect(published.single.tags.first, ['x', 'newer']);
  });

  test('the new list is always newer than the one it replaces', () async {
    remote = [list(5000, [])];
    await build(now: 1000).edit(signer, (l) => l.addGroup(group));
    expect(published.single.createdAt, 5001);
  });

  test('no change publishes nothing', () async {
    remote = [
      list(10, [
        ['x', 'y'],
      ]),
    ];
    final result = await build().edit(signer, (l) => l.removeGroup(group));
    expect(result.status, GroupsListEditStatus.unchanged);
    expect(published, isEmpty);
  });

  test('edits made together do not lose each other', () async {
    final second = GroupId('h', 'wss://groups.example');
    final service = build();
    await Future.wait([
      service.edit(signer, (l) => l.addGroup(group)),
      service.edit(signer, (l) => l.addGroup(second)),
    ]);
    final result = await service.load(keys.public);
    expect(result!.groups.map((e) => e.groupId), [group, second]);
  });

  test('a failed publish keeps the saved list', () async {
    remote = [list(10, [])];
    accepts = false;
    final result = await build().edit(signer, (l) => l.addGroup(group));
    expect(result.status, GroupsListEditStatus.publishFailed);
    expect(cached!.createdAt, 10);
  });

  group_(group);
}

void group_(GroupId groupId) {
  test('only community relays the user did not add are flagged', () {
    Set<String> check({
      List<String> current = const [],
      List<String> addedByUser = const [],
    }) => Nip29.communityRelaysAddedTo(
      current: current,
      updated: ['wss://groups.example/', 'wss://nos.lol'],
      communityRelays: [groupId.relay],
      addedByUser: addedByUser,
    );

    expect(check(), {'wss://groups.example'});
    expect(check(current: ['wss://groups.example']), isEmpty);
    expect(check(addedByUser: ['wss://groups.example/']), isEmpty);
  });
}
