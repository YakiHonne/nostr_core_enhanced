import 'dart:math' as math;

import '../core/nostr_core_repository.dart';
import '../models/nip29_models.dart';
import '../nostr/event.dart';
import '../nostr/event_signer/keychain.dart';
import '../nostr/filter.dart';
import '../nostr/nips/nip_029.dart';
import '../utils/enums.dart';
import '../utils/static_properties.dart';
import 'groups_list_service.dart';

class GroupMove {
  const GroupMove({
    required this.from,
    required this.to,
    this.name = '',
    this.admins = const [],
    this.followed = const [],
    this.listedAt = 0,
  });

  final GroupId from;
  final GroupId to;
  final String name;
  final List<String> admins;
  final List<String> followed;
  final int listedAt;

  bool get isByAdmin => admins.isNotEmpty;

  List<String> get people => isByAdmin ? admins : followed;
}

typedef GroupsListsFetch =
    Future<GroupsListFetchResult> Function(List<String> pubkeys);

class GroupMoveService {
  const GroupMoveService({
    required this.fetch,
    this.isAuthentic = hasValidSignature,
    this.minFollowed = 2,
  });

  static const int _authorsPerQuery = 500;
  static const int _outboxAuthors = 20;
  static const int _outboxRelaysPerAuthor = 2;
  static const String _relayWideGroupId = '_';

  final GroupsListsFetch fetch;
  final bool Function(Event event) isAuthentic;
  final int minFollowed;

  static GroupsListsFetch coreFetch(
    NostrCore core,
    List<String> Function() relays, {
    Future<Set<String>> Function()? excludedRelays,
    int timeOut = 5,
  }) => (pubkeys) async {
    final excluded = {
      for (final relay in await excludedRelays?.call() ?? const <String>{})
        GroupId.normalizeRelay(relay),
    };
    final asked = <String>{...relays()};
    if (pubkeys.length <= _outboxAuthors) {
      final lists = await core.db.loadUserRelayListByPubkeys(pubkeys);
      for (final list in lists) {
        asked.addAll(list.writes.take(_outboxRelaysPerAuthor));
      }
    }
    asked.removeWhere((r) => excluded.contains(GroupId.normalizeRelay(r)));

    final answered = <String>{};
    final events = <String, Event>{};
    if (asked.isNotEmpty) {
      for (var i = 0; i < pubkeys.length; i += _authorsPerQuery) {
        await core.doQuery(
          [
            Filter(
              kinds: [EventKind.GROUPS_LIST],
              authors: pubkeys.sublist(
                i,
                math.min(i + _authorsPerQuery, pubkeys.length),
              ),
            ),
          ],
          asked.toList(),
          timeOut: timeOut,
          source: EventsSource.relays,
          eventCallBack: (event, _) => events[event.id] = event,
          eoseCallBack: (_, _, relay, _) => answered.add(relay),
        );
      }
    }
    return GroupsListFetchResult(
      events: events.values.toList(),
      asked: asked.length,
      answered: answered.length,
    );
  };

  static bool hasValidSignature(Event event) {
    try {
      final id = Event.partial(
        pubkey: event.pubkey,
        createdAt: event.createdAt,
        kind: event.kind,
        tags: event.tags,
        content: event.content,
      ).id;
      return id == event.id &&
          Keychain.verify(event.pubkey, event.id, event.sig);
    } catch (_) {
      return false;
    }
  }

  Future<List<GroupMove>?> find({
    required GroupId groupId,
    required Iterable<String> admins,
    required bool isRelayDown,
    Iterable<String> followed = const [],
    Set<GroupId> known = const {},
    String? me,
  }) async {
    if (groupId.id == _relayWideGroupId) {
      return const [];
    }

    final trusted = {for (final a in admins) a.toLowerCase()}..remove(me);
    if (trusted.isNotEmpty) {
      final lists = await _load(trusted);
      if (lists == null) {
        return null;
      }
      final moves = _movesOf(groupId, lists, isRelayDown, known, areAdmins: true);
      if (moves.isNotEmpty) {
        return moves;
      }
    }

    final friends = isRelayDown
        ? ({for (final f in followed) f.toLowerCase()}
          ..remove(me)
          ..removeAll(trusted))
        : <String>{};
    if (friends.length < minFollowed) {
      return const [];
    }
    final lists = await _load(friends);
    return lists == null
        ? null
        : _movesOf(groupId, lists, isRelayDown, known, areAdmins: false)
              .where((move) => move.followed.length >= minFollowed)
              .toList();
  }

  Future<List<Event>?> _load(Set<String> pubkeys) async {
    final GroupsListFetchResult result;
    try {
      result = await fetch(pubkeys.toList());
    } catch (_) {
      return null;
    }
    if (result.answered == 0) {
      return null;
    }
    final newest = <String, Event>{};
    for (final event in result.events) {
      if (event.kind != EventKind.GROUPS_LIST ||
          !pubkeys.contains(event.pubkey)) {
        continue;
      }
      final other = newest[event.pubkey];
      if (other == null ||
          event.createdAt > other.createdAt ||
          (event.createdAt == other.createdAt &&
              event.id.compareTo(other.id) < 0)) {
        newest[event.pubkey] = event;
      }
    }
    return newest.values.toList();
  }

  List<GroupMove> _movesOf(
    GroupId groupId,
    List<Event> lists,
    bool isRelayDown,
    Set<GroupId> known, {
    required bool areAdmins,
  }) {
    final people = <GroupId, List<String>>{};
    final names = <GroupId, String>{};
    final dates = <GroupId, int>{};
    for (final event in lists) {
      final list = GroupsList.fromEvent(event);
      if (list == null || (!isRelayDown && list.contains(groupId))) {
        continue;
      }
      final entries = {
        for (final entry in list.groups)
          if (_isOtherRelay(groupId, entry.groupId) &&
              !known.contains(entry.groupId))
            entry.groupId: entry.name,
      };
      if (entries.isEmpty || !isAuthentic(event)) {
        continue;
      }
      for (final entry in entries.entries) {
        people.putIfAbsent(entry.key, () => []).add(event.pubkey);
        dates[entry.key] = math.max(dates[entry.key] ?? 0, event.createdAt);
        if (entry.value.isNotEmpty) {
          names.putIfAbsent(entry.key, () => entry.value);
        }
      }
    }
    return [
      for (final entry in people.entries)
        GroupMove(
          from: groupId,
          to: entry.key,
          name: names[entry.key] ?? '',
          admins: areAdmins ? entry.value : const [],
          followed: areAdmins ? const [] : entry.value,
          listedAt: dates[entry.key] ?? 0,
        ),
    ]..sort((a, b) {
      final byPeople = b.people.length.compareTo(a.people.length);
      return byPeople != 0 ? byPeople : b.listedAt.compareTo(a.listedAt);
    });
  }

  static bool _isOtherRelay(GroupId from, GroupId to) {
    final uri = Uri.tryParse(to.relay);
    return to.id == from.id &&
        to.host != from.host &&
        uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'wss' || from.relay.startsWith('ws://'));
  }
}
