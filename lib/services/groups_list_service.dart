import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../core/nostr_core_repository.dart';
import '../nostr/event.dart';
import '../nostr/event_signer/event_signer.dart';
import '../nostr/filter.dart';
import '../nostr/nips/nip_029.dart';
import '../nostr/utils.dart';
import '../utils/enums.dart';
import '../utils/static_properties.dart';

class GroupsListFetchResult {
  const GroupsListFetchResult({
    required this.events,
    required this.asked,
    required this.answered,
  });

  final List<Event> events;
  final int asked;
  final int answered;
}

typedef GroupsListFetch = Future<GroupsListFetchResult> Function(String pubkey);

typedef GroupsListCached = Future<Event?> Function(String pubkey);

typedef GroupsListPublish = Future<bool> Function(Event event);

enum GroupsListEditStatus {
  success,
  unchanged,
  notLoaded,
  signFailed,
  publishFailed,
}

class GroupsListEditResult {
  const GroupsListEditResult(this.status, {this.list});

  final GroupsListEditStatus status;
  final GroupsList? list;

  bool get isSuccess =>
      status == GroupsListEditStatus.success ||
      status == GroupsListEditStatus.unchanged;
}

class GroupsListService {
  GroupsListService({
    required this.fetch,
    required this.cached,
    required this.publish,
    required this.save,
    int Function()? nowSeconds,
  }) : nowSeconds = nowSeconds ?? currentUnixTimestampSeconds;

  final GroupsListFetch fetch;
  final GroupsListCached cached;
  final GroupsListPublish publish;
  final Future<void> Function(Event event) save;
  final int Function() nowSeconds;

  Future<void> _queue = Future.value();

  static GroupsListFetch coreFetch(
    NostrCore core,
    List<String> Function() relays, {
    int timeOut = 5,
  }) => (pubkey) async {
    final asked = relays().toSet();
    final answered = <String>{};
    final events = <String, Event>{};
    if (asked.isNotEmpty) {
      await core.doQuery(
        [
          Filter(kinds: [EventKind.GROUPS_LIST], authors: [pubkey], limit: 1),
        ],
        asked.toList(),
        timeOut: timeOut,
        source: EventsSource.relays,
        eventCallBack: (event, _) => events[event.id] = event,
        eoseCallBack: (_, _, relay, _) => answered.add(relay),
      );
    }
    return GroupsListFetchResult(
      events: events.values.toList(),
      asked: asked.length,
      answered: answered.length,
    );
  };

  Future<GroupsList?> loadCached(String pubkey) async {
    final event = await cached(pubkey);
    return event == null || event.pubkey != pubkey
        ? null
        : GroupsList.fromEvent(event);
  }

  Future<GroupsList?> load(String pubkey) async {
    final GroupsListFetchResult result;
    try {
      result = await fetch(pubkey);
    } catch (_) {
      return null;
    }
    if (result.answered == 0) {
      return null;
    }
    final saved = await cached(pubkey);
    final newest = _newest([...result.events, ?saved], pubkey);
    if (newest == null) {
      return result.answered * 2 > result.asked ? const GroupsList() : null;
    }
    if (newest.id != saved?.id) {
      await save(newest);
    }
    return GroupsList.fromEvent(newest);
  }

  Future<GroupsListEditResult> edit(
    EventSigner signer,
    GroupsList Function(GroupsList list) change,
  ) {
    final result = _queue.then((_) => _edit(signer, change));
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<GroupsListEditResult> _edit(
    EventSigner signer,
    GroupsList Function(GroupsList list) change,
  ) async {
    final pubkey = signer.getPublicKey();
    final list = await load(pubkey);
    if (list == null) {
      return const GroupsListEditResult(GroupsListEditStatus.notLoaded);
    }
    final updated = change(list);
    if (jsonEncode(updated.tags) == jsonEncode(list.tags) &&
        updated.content == list.content) {
      return GroupsListEditResult(GroupsListEditStatus.unchanged, list: list);
    }
    final event = updated.toEvent(
      pubkey,
      createdAt: math.max(nowSeconds(), list.createdAt + 1),
    );
    try {
      await signer.sign(event);
    } catch (_) {
      return GroupsListEditResult(GroupsListEditStatus.signFailed, list: list);
    }
    if (event.sig.isEmpty) {
      return GroupsListEditResult(GroupsListEditStatus.signFailed, list: list);
    }
    if (!await publish(event)) {
      return GroupsListEditResult(
        GroupsListEditStatus.publishFailed,
        list: list,
      );
    }
    await save(event);
    return GroupsListEditResult(
      GroupsListEditStatus.success,
      list: GroupsList.fromEvent(event),
    );
  }

  static Event? _newest(Iterable<Event> events, String pubkey) {
    Event? newest;
    for (final event in events) {
      if (event.kind != EventKind.GROUPS_LIST || event.pubkey != pubkey) {
        continue;
      }
      if (newest == null ||
          event.createdAt > newest.createdAt ||
          (event.createdAt == newest.createdAt &&
              event.id.compareTo(newest.id) < 0)) {
        newest = event;
      }
    }
    return newest;
  }
}
