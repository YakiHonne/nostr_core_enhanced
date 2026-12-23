import 'dart:async';
import 'dart:convert';

import 'package:convert/convert.dart';
import 'package:nostr_core_enhanced/core/nostr_core_repository.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/models/relay_info.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/event_signer.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_019.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_020.dart';
import 'package:nostr_core_enhanced/nostr/utils.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

class Nip29 {
  static const List<int> moderationKinds = [
    EventKind.GROUP_PUT_USER,
    EventKind.GROUP_REMOVE_USER,
    EventKind.GROUP_EDIT_METADATA,
    EventKind.GROUP_DELETE_EVENT,
    EventKind.GROUP_CREATE,
    EventKind.GROUP_DELETE,
    EventKind.GROUP_CREATE_INVITE,
    EventKind.GROUP_UPDATE_PINS,
  ];

  static const List<int> metadataKinds = [
    EventKind.GROUP_METADATA,
    EventKind.GROUP_ADMINS,
    EventKind.GROUP_MEMBERS,
    EventKind.GROUP_ROLES,
    EventKind.GROUP_LIVE_PARTICIPANTS,
    EventKind.GROUP_PINS,
  ];

  static const List<int> requiredSupportedKinds = [
    EventKind.GROUP_PUT_USER,
    EventKind.GROUP_REMOVE_USER,
    EventKind.GROUP_EDIT_METADATA,
    EventKind.GROUP_DELETE_EVENT,
    EventKind.GROUP_DELETE,
    EventKind.GROUP_CREATE_INVITE,
    EventKind.GROUP_UPDATE_PINS,
    EventKind.GROUP_LEAVE_REQUEST,
  ];

  static const List<int> defaultContentKinds = [
    EventKind.CHAT_MESSAGE,
    EventKind.THREAD,
    EventKind.COMMENT,
    EventKind.NIP88_POLL,
    EventKind.NIP88_POLL_RESPONSE,
    EventKind.CALENDAR_DATE_EVENT,
    EventKind.CALENDAR_TIME_EVENT,
    EventKind.CALENDAR_RSVP,
    EventKind.ZAP_GOAL,
    EventKind.REACTION,
  ];

  static const Set<int> spacedKinds = {
    EventKind.GROUP_PUT_USER,
    EventKind.GROUP_REMOVE_USER,
    EventKind.GROUP_EDIT_METADATA,
    EventKind.GROUP_CREATE,
    EventKind.GROUP_UPDATE_PINS,
  };

  static List<int> withRequiredKinds(Iterable<int> kinds) =>
      {...kinds, ...requiredSupportedKinds}.toList();

  static bool isSignedByRelay(Event event, String? relayPubkey) =>
      !metadataKinds.contains(event.kind) ||
      (relayPubkey != null &&
          event.pubkey.toLowerCase() == relayPubkey.toLowerCase());

  static bool isModerationKind(int kind) =>
      kind >= 9000 && kind <= 9020;

  static bool isImmediateKind(int kind) =>
      isModerationKind(kind) ||
      kind == EventKind.GROUP_JOIN_REQUEST ||
      kind == EventKind.GROUP_LEAVE_REQUEST;

  static Set<String> communityRelaysAddedTo({
    required Iterable<String> current,
    required Iterable<String> updated,
    required Iterable<String> communityRelays,
    Iterable<String> addedByUser = const [],
  }) {
    final community = communityRelays.map(GroupId.normalizeRelay).toSet();
    final allowed = {
      ...current.map(GroupId.normalizeRelay),
      ...addedByUser.map(GroupId.normalizeRelay),
    };
    return updated
        .map(GroupId.normalizeRelay)
        .where((r) => community.contains(r) && !allowed.contains(r))
        .toSet();
  }

  static String? groupIdOf(Event event) {
    final name = metadataKinds.contains(event.kind) ? 'd' : 'h';
    for (final tag in event.tags) {
      if (tag.length > 1 && tag[0] == name && tag[1].isNotEmpty) {
        return tag[1];
      }
    }
    return null;
  }

  static bool isMember(
    GroupId groupId,
    String pubkey,
    Iterable<Event> events,
  ) {
    final p = pubkey.toLowerCase();
    Event? latest;
    for (final event in events) {
      if (event.kind != EventKind.GROUP_PUT_USER &&
          event.kind != EventKind.GROUP_REMOVE_USER) {
        continue;
      }
      if (groupIdOf(event) != groupId.id) {
        continue;
      }
      final names = event.tags.any(
        (t) => t.length > 1 && t[0] == 'p' && t[1].toLowerCase() == p,
      );
      if (!names) {
        continue;
      }
      if (latest == null ||
          event.createdAt > latest.createdAt ||
          (event.createdAt == latest.createdAt &&
              event.id.compareTo(latest.id) < 0)) {
        latest = event;
      }
    }
    return latest?.kind == EventKind.GROUP_PUT_USER;
  }
}

class GroupEventTemplate {
  final GroupId groupId;
  final int kind;
  final List<List<String>> tags;
  final String content;

  const GroupEventTemplate({
    required this.groupId,
    required this.kind,
    required this.tags,
    this.content = '',
  });

  Event toEvent(String pubkey, {int createdAt = 0}) => Event.withoutSignature(
        kind: kind,
        tags: tags,
        content: content,
        pubkey: pubkey,
        createdAt: createdAt,
      );
}

class GroupPreviousTracker {
  static const int capacity = 50;
  static const int defaultCount = 3;

  final Map<GroupId, List<Event>> _seen = {};

  void seen(
    GroupId groupId,
    Event event, {
    required String userPubkey,
  }) {
    if (Nip29.metadataKinds.contains(event.kind)) {
      return;
    }
    if (Nip29.groupIdOf(event) != groupId.id) {
      return;
    }
    if (event.kind == EventKind.GROUP_DELETE_EVENT) {
      for (final tag in event.tags) {
        if (tag.length > 1 && tag[0] == 'e') {
          remove(groupId, tag[1]);
        }
      }
    }
    if (event.pubkey == userPubkey.toLowerCase() || event.id.length < 8) {
      return;
    }
    final list = _seen.putIfAbsent(groupId, () => []);
    if (list.any((e) => e.id == event.id)) {
      return;
    }
    var index = list.indexWhere((e) => e.createdAt < event.createdAt);
    if (index == -1) {
      index = list.length;
    }
    list.insert(index, event);
    if (list.length > capacity) {
      list.removeRange(capacity, list.length);
    }
  }

  void remove(GroupId groupId, String eventId) {
    _seen[groupId]?.removeWhere((e) => e.id == eventId);
  }

  void clear(GroupId groupId) => _seen.remove(groupId);

  void clearAll() => _seen.clear();

  int count(GroupId groupId) => _seen[groupId]?.length ?? 0;

  List<String> previous(GroupId groupId, {int count = defaultCount}) =>
      (_seen[groupId] ?? const <Event>[])
          .take(count)
          .map((e) => e.id.substring(0, 8))
          .toList();

  List<String>? previousTag(GroupId groupId, {int count = defaultCount}) {
    final refs = previous(groupId, count: count);
    return refs.isEmpty ? null : ['previous', ...refs];
  }
}

class Nip29Builder {
  static const int maxInviteCodes = 10;

  static GroupEventTemplate groupEvent(
    GroupId groupId, {
    required int kind,
    String content = '',
    List<List<String>> tags = const [],
    GroupPreviousTracker? tracker,
  }) {
    final previous = tracker?.previousTag(groupId);
    return GroupEventTemplate(
      groupId: groupId,
      kind: kind,
      content: content,
      tags: [
        ['h', groupId.id],
        if (previous != null) previous,
        ...tags.where(
          (t) => t.isNotEmpty && t[0] != 'h' && t[0] != 'previous',
        ),
      ],
    );
  }

  static GroupEventTemplate joinRequest(
    GroupId groupId, {
    String? code,
    String reason = '',
    GroupPreviousTracker? tracker,
  }) =>
      groupEvent(
        groupId,
        kind: EventKind.GROUP_JOIN_REQUEST,
        content: reason,
        tracker: tracker,
        tags: [
          if (code != null && code.isNotEmpty) ['code', code],
        ],
      );

  static GroupEventTemplate leaveRequest(
    GroupId groupId, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) =>
      groupEvent(
        groupId,
        kind: EventKind.GROUP_LEAVE_REQUEST,
        content: reason,
        tracker: tracker,
      );

  static GroupEventTemplate createGroup(GroupId groupId) => groupEvent(
        groupId,
        kind: EventKind.GROUP_CREATE,
      );

  static GroupEventTemplate putUsers(
    GroupId groupId,
    Map<String, List<String>> usersWithRoles, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) {
    if (usersWithRoles.isEmpty) {
      throw ArgumentError('putUsers needs at least one pubkey');
    }
    return groupEvent(
      groupId,
      kind: EventKind.GROUP_PUT_USER,
      content: reason,
      tracker: tracker,
      tags: [
        for (final entry in usersWithRoles.entries)
          ['p', entry.key.toLowerCase(), ...entry.value],
      ],
    );
  }

  static GroupEventTemplate addMembers(
    GroupId groupId,
    Iterable<String> pubkeys, {
    required GroupAdmins admins,
    String reason = '',
    GroupPreviousTracker? tracker,
  }) => putUsers(
    groupId,
    {for (final p in pubkeys) p.toLowerCase(): admins.rolesOf(p)},
    reason: reason,
    tracker: tracker,
  );

  static GroupEventTemplate setRoles(
    GroupId groupId,
    String pubkey,
    List<String> roles, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) => putUsers(
    groupId,
    {pubkey: roles},
    reason: reason,
    tracker: tracker,
  );

  static GroupEventTemplate removeUsers(
    GroupId groupId,
    List<String> pubkeys, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) {
    if (pubkeys.isEmpty) {
      throw ArgumentError('removeUsers needs at least one pubkey');
    }
    return groupEvent(
      groupId,
      kind: EventKind.GROUP_REMOVE_USER,
      content: reason,
      tracker: tracker,
      tags: [
        for (final p in pubkeys.map((e) => e.toLowerCase()).toSet()) ['p', p],
      ],
    );
  }

  static const _managedMetadataTags = {
    'd',
    'h',
    'previous',
    'name',
    'picture',
    'banner',
    'about',
    'private',
    'restricted',
    'closed',
    'hidden',
    'supported_kinds',
  };

  static GroupEventTemplate editMetadata(
    GroupId groupId, {
    required String name,
    String picture = '',
    String banner = '',
    String about = '',
    bool isPrivate = false,
    bool isRestricted = false,
    bool isClosed = false,
    bool isHidden = false,
    List<int>? supportedKinds,
    List<List<String>> keepTags = const [],
    String reason = '',
    GroupPreviousTracker? tracker,
  }) =>
      groupEvent(
        groupId,
        kind: EventKind.GROUP_EDIT_METADATA,
        content: reason,
        tracker: tracker,
        tags: [
          ['name', name],
          if (picture.isNotEmpty) ['picture', picture],
          if (banner.isNotEmpty) ['banner', banner],
          if (about.isNotEmpty) ['about', about],
          if (isPrivate) ['private'],
          if (isRestricted) ['restricted'],
          if (isClosed || isPrivate) ['closed'],
          if (isHidden) ['hidden'],
          if (supportedKinds != null)
            [
              'supported_kinds',
              ...Nip29.withRequiredKinds(supportedKinds).map((e) => '$e'),
            ],
          ...keepTags.where(
            (t) => t.isNotEmpty && !_managedMetadataTags.contains(t[0]),
          ),
        ],
      );

  static GroupEventTemplate editMetadataFromInfo(
    GroupInfo info, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) =>
      editMetadata(
        info.groupId,
        name: info.name,
        picture: info.picture,
        banner: info.banner,
        about: info.about,
        isPrivate: info.isPrivate,
        isRestricted: info.isRestricted,
        isClosed: info.isClosed,
        isHidden: info.isHidden,
        supportedKinds: info.supportedKinds,
        keepTags: info.event?.tags ?? const [],
        reason: reason,
        tracker: tracker,
      );

  static GroupEventTemplate deleteEvents(
    GroupId groupId,
    List<String> eventIds, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) {
    if (eventIds.isEmpty) {
      throw ArgumentError('deleteEvents needs at least one event id');
    }
    return groupEvent(
      groupId,
      kind: EventKind.GROUP_DELETE_EVENT,
      content: reason,
      tracker: tracker,
      tags: [
        for (final id in eventIds.toSet()) ['e', id],
      ],
    );
  }

  static GroupEventTemplate deleteGroup(
    GroupId groupId, {
    String reason = '',
    GroupPreviousTracker? tracker,
  }) =>
      groupEvent(
        groupId,
        kind: EventKind.GROUP_DELETE,
        content: reason,
        tracker: tracker,
      );

  static GroupEventTemplate createInvites(
    GroupId groupId,
    List<String> codes, {
    GroupPreviousTracker? tracker,
  }) {
    final unique = codes.where((c) => c.isNotEmpty).toSet().toList();
    if (unique.isEmpty) {
      throw ArgumentError('createInvites needs at least one code');
    }
    if (unique.length > maxInviteCodes) {
      throw ArgumentError(
        'createInvites accepts at most $maxInviteCodes codes, got ${unique.length}',
      );
    }
    return groupEvent(
      groupId,
      kind: EventKind.GROUP_CREATE_INVITE,
      tracker: tracker,
      tags: [
        for (final c in unique) ['code', c],
      ],
    );
  }

  static GroupEventTemplate updatePins(
    GroupId groupId,
    List<GroupPin> pins, {
    GroupPreviousTracker? tracker,
  }) =>
      groupEvent(
        groupId,
        kind: EventKind.GROUP_UPDATE_PINS,
        tracker: tracker,
        tags: [
          for (final pin in pins) pin.toTag(),
        ],
      );
}

class GroupsListEntry {
  final GroupId groupId;
  final String name;

  const GroupsListEntry(this.groupId, [this.name = '']);
}

class GroupsList {
  final List<List<String>> tags;
  final String content;
  final int createdAt;

  const GroupsList({
    this.tags = const [],
    this.content = '',
    this.createdAt = 0,
  });

  static GroupsList? fromEvent(Event event) {
    if (event.kind != EventKind.GROUPS_LIST) {
      return null;
    }
    return GroupsList(
      tags: event.tags.map((t) => List<String>.from(t)).toList(),
      content: event.content,
      createdAt: event.createdAt,
    );
  }

  static GroupsList? newest(Iterable<Event>? fetched, String pubkey) {
    if (fetched == null) {
      return null;
    }
    final p = pubkey.toLowerCase();
    Event? latest;
    for (final event in fetched) {
      if (event.kind != EventKind.GROUPS_LIST || event.pubkey != p) {
        continue;
      }
      if (latest == null ||
          event.createdAt > latest.createdAt ||
          (event.createdAt == latest.createdAt &&
              event.id.compareTo(latest.id) < 0)) {
        latest = event;
      }
    }
    return latest == null ? const GroupsList() : fromEvent(latest);
  }

  static Event? edit(
    Iterable<Event>? fetched,
    String pubkey,
    GroupsList Function(GroupsList list) change,
  ) {
    final list = newest(fetched, pubkey);
    if (list == null) {
      return null;
    }
    return change(list).toEvent(pubkey);
  }

  static GroupId? _groupIdOfTag(List<String> tag) {
    if (tag.length < 3 || tag[0] != 'group' || tag[1].isEmpty) {
      return null;
    }
    if (tag[2].trim().isEmpty) {
      return null;
    }
    return GroupId(tag[1], tag[2]);
  }

  static bool _isRelayTag(List<String> tag, String relay) =>
      tag.length > 1 &&
      tag[0] == 'r' &&
      GroupId.normalizeRelay(tag[1]) == relay;

  List<GroupsListEntry> get groups => [
        for (final tag in tags)
          if (_groupIdOfTag(tag) case final id?)
            GroupsListEntry(id, tag.length > 3 ? tag[3] : ''),
      ];

  List<String> get relays {
    final result = <String>[];
    for (final tag in tags) {
      if (tag.length > 1 && tag[0] == 'r' && tag[1].trim().isNotEmpty) {
        final r = GroupId.normalizeRelay(tag[1]);
        if (!result.contains(r)) {
          result.add(r);
        }
      }
    }
    return result;
  }

  List<String> get groupRelays {
    final result = <String>[];
    for (final entry in groups) {
      if (!result.contains(entry.groupId.relay)) {
        result.add(entry.groupId.relay);
      }
    }
    return result;
  }

  bool contains(GroupId groupId) => groups.any((e) => e.groupId == groupId);

  bool hasRelay(String relay) =>
      relays.contains(GroupId.normalizeRelay(relay));

  GroupsList _copy(List<List<String>> newTags) =>
      GroupsList(tags: newTags, content: content, createdAt: createdAt);

  GroupsList addGroup(GroupId groupId, {String? name, bool addRelay = true}) {
    final newTags = <List<String>>[];
    var replaced = false;
    for (final tag in tags) {
      if (_groupIdOfTag(tag) == groupId) {
        if (replaced) {
          continue;
        }
        replaced = true;
        final keepName = tag.length > 3 ? tag[3] : '';
        final n = name ?? keepName;
        newTags.add([
          'group',
          tag[1],
          tag[2],
          if (n.isNotEmpty) n,
          if (tag.length > 4) ...tag.sublist(4),
        ]);
      } else {
        newTags.add(List<String>.from(tag));
      }
    }
    if (!replaced) {
      newTags.add([
        'group',
        groupId.id,
        groupId.relay,
        if (name != null && name.isNotEmpty) name,
      ]);
    }
    final list = _copy(newTags);
    return addRelay ? list.addRelay(groupId.relay) : list;
  }

  GroupsList removeGroup(GroupId groupId, {bool removeUnusedRelay = false}) {
    var list = _copy([
      for (final tag in tags)
        if (_groupIdOfTag(tag) != groupId) List<String>.from(tag),
    ]);
    if (removeUnusedRelay && !list.groupRelays.contains(groupId.relay)) {
      list = list.removeRelay(groupId.relay);
    }
    return list;
  }

  GroupsList addRelay(String relay) {
    if (hasRelay(relay)) {
      return this;
    }
    return _copy([
      ...tags.map((t) => List<String>.from(t)),
      ['r', GroupId.normalizeRelay(relay)],
    ]);
  }

  GroupsList removeRelay(String relay) {
    final r = GroupId.normalizeRelay(relay);
    return _copy([
      for (final tag in tags)
        if (!_isRelayTag(tag, r)) List<String>.from(tag),
    ]);
  }

  Event toEvent(String pubkey, {int createdAt = 0}) => Event.withoutSignature(
        kind: EventKind.GROUPS_LIST,
        tags: tags,
        content: content,
        pubkey: pubkey,
        createdAt: createdAt,
      );
}

class GroupLink {
  final GroupId groupId;
  final String relayPubkey;
  final String? inviteCode;

  const GroupLink({
    required this.groupId,
    this.relayPubkey = '',
    this.inviteCode,
  });

  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  static String? relaySelfPubkey(Map<dynamic, dynamic> nip11) {
    final self = nip11['self'];
    if (self is String && _hex64.hasMatch(self.toLowerCase())) {
      return self.toLowerCase();
    }
    return null;
  }

  static String encodeNaddr(GroupId groupId, String relayPubkey) {
    if (!_hex64.hasMatch(relayPubkey.toLowerCase())) {
      throw ArgumentError('relayPubkey must be 64 hex characters');
    }
    return Nip19.encodeShareableEntity(
      'naddr',
      hex.encode(utf8.encode(groupId.id)),
      [groupId.relay],
      relayPubkey.toLowerCase(),
      EventKind.GROUP_METADATA,
    );
  }

  static String build(
    GroupId groupId,
    String relayPubkey, {
    String? inviteCode,
  }) {
    final naddr = encodeNaddr(groupId, relayPubkey);
    if (inviteCode == null || inviteCode.isEmpty) {
      return naddr;
    }
    return '$naddr?invite=${Uri.encodeQueryComponent(inviteCode)}';
  }

  String toLink() => relayPubkey.isEmpty
      ? (inviteCode == null || inviteCode!.isEmpty
          ? groupId.toString()
          : '$groupId?invite=${Uri.encodeQueryComponent(inviteCode!)}')
      : build(groupId, relayPubkey, inviteCode: inviteCode);

  static GroupLink? parse(String input) {
    var value = input.trim();
    if (value.toLowerCase().startsWith('nostr:')) {
      value = value.substring(6);
    }
    String? invite;
    final q = value.indexOf('?');
    if (q != -1) {
      try {
        final params = Uri.splitQueryString(value.substring(q + 1));
        final code = params['invite'];
        if (code != null && code.isNotEmpty) {
          invite = code;
        }
      } catch (_) {}
      value = value.substring(0, q);
    }
    if (value.toLowerCase().startsWith('naddr1')) {
      return _parseNaddr(value.toLowerCase(), invite);
    }
    final groupId = GroupId.tryParse(value);
    if (groupId == null) {
      return null;
    }
    return GroupLink(groupId: groupId, inviteCode: invite);
  }

  static GroupLink? _parseNaddr(String naddr, String? invite) {
    final data = Nip19.decodeShareableEntity(naddr);
    if (data.isEmpty || data['prefix'] != 'naddr') {
      return null;
    }
    if (data['kind'] != EventKind.GROUP_METADATA) {
      return null;
    }
    final relays = (data['relays'] as List?)?.cast<String>() ?? const [];
    if (relays.isEmpty) {
      return null;
    }
    final String id;
    try {
      id = utf8.decode(hex.decode(data['special'] as String));
    } catch (_) {
      return null;
    }
    if (id.isEmpty) {
      return null;
    }
    return GroupLink(
      groupId: GroupId(id, relays.first),
      relayPubkey: (data['author'] as String?) ?? '',
      inviteCode: invite,
    );
  }
}

extension Nip29RelayChecks on RelayInfo {
  bool supportsNip(int nip) =>
      nips.any((n) => int.tryParse(n.trim()) == nip);

  bool get supportsGroups => supportsNip(29);

  bool get supportsAuth => supportsNip(42);

  bool get supportsCount => supportsNip(45);

  bool get supportsPremium => supportsNip(63);

  bool get supportsPrivateGroups => supportsGroups && supportsAuth;
}

enum GroupRefusalCode { duplicate, closed, removed, authRequired, other }

class GroupRefusal {
  final GroupRefusalCode code;
  final String message;

  const GroupRefusal(this.code, this.message);

  static GroupRefusal fromMessage(String message) {
    final m = message.trim().toLowerCase();
    if (m.startsWith('duplicate:')) {
      return GroupRefusal(GroupRefusalCode.duplicate, message);
    }
    if (m.startsWith('auth-required:')) {
      return GroupRefusal(GroupRefusalCode.authRequired, message);
    }
    if (m.startsWith('restricted:') && m.contains('closed')) {
      return GroupRefusal(GroupRefusalCode.closed, message);
    }
    if (m.startsWith('blocked:') && m.contains('removed')) {
      return GroupRefusal(GroupRefusalCode.removed, message);
    }
    return GroupRefusal(GroupRefusalCode.other, message);
  }

  static GroupRefusal? fromOk(OKEvent ok) =>
      ok.status ? null : fromMessage(ok.message);
}

typedef GroupEventSender = Future<OKEvent?> Function(
  Event event,
  String relay,
  Duration timeout,
);

enum GroupSendStatus { accepted, refused, signFailed, expired, timeout }

class GroupSendResult {
  final GroupSendStatus status;
  final GroupEventTemplate template;
  final Event? event;
  final GroupRefusal? refusal;

  const GroupSendResult(
    this.status,
    this.template, {
    this.event,
    this.refusal,
  });

  bool get isAccepted => status == GroupSendStatus.accepted;

  String get message => refusal?.message ?? '';
}

class GroupEventClock {
  GroupEventClock({
    int Function()? nowSeconds,
    Future<void> Function()? waitForNextSecond,
  }) : nowSeconds = nowSeconds ?? currentUnixTimestampSeconds,
       waitForNextSecond = waitForNextSecond ?? _waitForNextSecond;

  static const int _clockMovedBack = 5;

  final int Function() nowSeconds;
  final Future<void> Function() waitForNextSecond;
  final Map<GroupId, int> _last = {};
  final Map<GroupId, Future<void>> _queues = {};

  static Future<void> _waitForNextSecond() => Future<void>.delayed(
    Duration(milliseconds: 1005 - DateTime.now().millisecond),
  );

  Future<T> run<T>(
    GroupId groupId,
    int kind,
    Future<T> Function(int createdAt) send,
  ) {
    if (!Nip29.spacedKinds.contains(kind)) {
      return send(nowSeconds());
    }
    final result = (_queues[groupId] ?? Future<void>.value()).then(
      (_) async => send(await _nextSecond(groupId)),
    );
    _queues[groupId] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<int> _nextSecond(GroupId groupId) async {
    final last = _last[groupId];
    var now = nowSeconds();
    while (last != null && now <= last && last - now < _clockMovedBack) {
      await waitForNextSecond();
      now = nowSeconds();
    }
    return _last[groupId] = now;
  }
}

class GroupModerationSender {
  static const Duration maxEventAge = Duration(seconds: 60);
  static const Duration defaultSafetyMargin = Duration(seconds: 10);
  static const Duration defaultOkTimeout = Duration(seconds: 10);

  final EventSigner signer;
  final GroupEventSender send;
  final Duration okTimeout;
  final Duration safetyMargin;
  final int Function() nowSeconds;
  final GroupEventClock clock;

  GroupModerationSender({
    required this.signer,
    required this.send,
    this.okTimeout = defaultOkTimeout,
    this.safetyMargin = defaultSafetyMargin,
    int Function()? nowSeconds,
    GroupEventClock? clock,
  }) : nowSeconds = nowSeconds ?? currentUnixTimestampSeconds,
       clock = clock ?? GroupEventClock(nowSeconds: nowSeconds);

  factory GroupModerationSender.withNostrCore(
    NostrCore core, {
    required EventSigner signer,
    Duration okTimeout = defaultOkTimeout,
  }) =>
      GroupModerationSender(
        signer: signer,
        send: nostrCoreSender(core),
        okTimeout: okTimeout,
      );

  static GroupEventSender nostrCoreSender(NostrCore core) =>
      (event, relay, timeout) {
        final completer = Completer<OKEvent?>();
        core.sendEvent(
          event,
          [relay],
          removeRemoteSignerRelay: false,
          sendCallBack: (ok, okRelay, unCompletedRelays) {
            if (!completer.isCompleted) {
              completer.complete(ok);
            }
          },
        );
        return completer.future.timeout(timeout, onTimeout: () => null);
      };

  Future<GroupSendResult> sendOne(GroupEventTemplate template) => clock.run(
    template.groupId,
    template.kind,
    (createdAt) => _sendOne(template, createdAt),
  );

  Future<GroupSendResult> _sendOne(
    GroupEventTemplate template,
    int createdAt,
  ) async {
    final Event event;
    try {
      event = template.toEvent(
        signer.getPublicKey(),
        createdAt: createdAt,
      );
      await signer.sign(event);
    } catch (_) {
      return GroupSendResult(GroupSendStatus.signFailed, template);
    }
    if (event.sig.isEmpty) {
      return GroupSendResult(GroupSendStatus.signFailed, template);
    }
    final age = nowSeconds() - event.createdAt;
    if (Nip29.isModerationKind(event.kind) &&
        age > (maxEventAge - safetyMargin).inSeconds) {
      return GroupSendResult(GroupSendStatus.expired, template, event: event);
    }
    final OKEvent? ok;
    try {
      ok = await send(event, template.groupId.relay, okTimeout);
    } catch (_) {
      return GroupSendResult(GroupSendStatus.timeout, template, event: event);
    }
    if (ok == null) {
      return GroupSendResult(GroupSendStatus.timeout, template, event: event);
    }
    if (ok.status) {
      return GroupSendResult(GroupSendStatus.accepted, template, event: event);
    }
    return GroupSendResult(
      GroupSendStatus.refused,
      template,
      event: event,
      refusal: GroupRefusal.fromMessage(ok.message),
    );
  }

  Future<List<GroupSendResult>> sendAll(
    List<GroupEventTemplate> templates, {
    bool stopOnFailure = true,
    void Function(int index, GroupSendResult result)? onResult,
  }) async {
    final results = <GroupSendResult>[];
    for (var i = 0; i < templates.length; i++) {
      final result = await sendOne(templates[i]);
      results.add(result);
      onResult?.call(i, result);
      if (stopOnFailure && !result.isAccepted) {
        break;
      }
    }
    return results;
  }
}
