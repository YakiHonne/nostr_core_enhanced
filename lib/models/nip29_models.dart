import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/utils/relay.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

enum CommunityType { public, inviteOnly, subscribers }

class GroupId {
  final String id;
  final String relay;

  GroupId._(this.id, this.relay);

  factory GroupId(String id, String relay) =>
      GroupId._(id.trim(), normalizeRelay(relay));

  static String normalizeRelay(String relay) {
    var r = relay.trim();
    final lower = r.toLowerCase();
    if (lower.startsWith('ws://') || lower.startsWith('wss://')) {
      final start = r.indexOf('://');
      r = r.substring(0, start).toLowerCase() + r.substring(start);
    } else {
      r = 'wss://$r';
    }
    return _lowerCaseHost(Relay.clean(r) ?? r);
  }

  static String _lowerCaseHost(String relay) {
    final start = relay.indexOf('://') + 3;
    final slash = relay.indexOf('/', start);
    final end = slash == -1 ? relay.length : slash;
    return relay.substring(0, end).toLowerCase() + relay.substring(end);
  }

  static GroupId? tryParse(String value) {
    final v = value.trim();
    final index = v.lastIndexOf("'");
    if (index <= 0 || index == v.length - 1) {
      return null;
    }
    final relay = v.substring(0, index);
    final id = v.substring(index + 1);
    if (id.contains(RegExp(r'\s')) || relay.contains(RegExp(r'\s'))) {
      return null;
    }
    final normalized = normalizeRelay(relay);
    if (Relay.clean(normalized) == null) {
      return null;
    }
    return GroupId(id, normalized);
  }

  String get host => Relay.removeSocket(relay) ?? relay;

  @override
  String toString() => "$host'$id";

  @override
  bool operator ==(Object other) =>
      other is GroupId && other.id == id && other.relay == relay;

  @override
  int get hashCode => Object.hash(id, relay);
}

class GroupInfo {
  final GroupId groupId;
  final String name;
  final String picture;
  final String banner;
  final String about;
  final bool isPrivate;
  final bool isRestricted;
  final bool isClosed;
  final bool isHidden;
  final List<int>? supportedKinds;
  final int createdAt;
  final Event? event;

  const GroupInfo({
    required this.groupId,
    this.name = '',
    this.picture = '',
    this.banner = '',
    this.about = '',
    this.isPrivate = false,
    this.isRestricted = false,
    this.isClosed = false,
    this.isHidden = false,
    this.supportedKinds,
    this.createdAt = 0,
    this.event,
  });

  static GroupInfo? fromEvent(Event event, String relay) {
    if (event.kind != EventKind.GROUP_METADATA) {
      return null;
    }
    final d = _tagValue(event.tags, 'd');
    if (d == null) {
      return null;
    }

    String name = '';
    String picture = '';
    String banner = '';
    String about = '';
    bool isPrivate = false;
    bool isRestricted = false;
    bool isClosed = false;
    bool isHidden = false;
    List<int>? supportedKinds;

    for (final tag in event.tags) {
      if (tag.isEmpty) {
        continue;
      }
      final value = tag.length > 1 ? tag[1] : '';
      switch (tag[0]) {
        case 'name':
          name = value;
        case 'picture':
          picture = value;
        case 'banner':
          banner = value;
        case 'about':
          about = value;
        case 'private':
          isPrivate = true;
        case 'restricted':
          isRestricted = true;
        case 'closed':
          isClosed = true;
        case 'hidden':
          isHidden = true;
        case 'supported_kinds':
          supportedKinds = [
            ...?supportedKinds,
            ...tag.skip(1).map(int.tryParse).whereType<int>(),
          ];
      }
    }

    return GroupInfo(
      groupId: GroupId(d, relay),
      name: name,
      picture: picture,
      banner: banner,
      about: about,
      isPrivate: isPrivate,
      isRestricted: isRestricted,
      isClosed: isClosed,
      isHidden: isHidden,
      supportedKinds: supportedKinds,
      createdAt: event.createdAt,
      event: event,
    );
  }

  bool allowsKind(int kind) =>
      supportedKinds == null || supportedKinds!.contains(kind);

  CommunityType get type => communityTypeFromFlags(
        isPrivate: isPrivate,
        isRestricted: isRestricted,
        isClosed: isClosed,
      );

  static CommunityType communityTypeFromFlags({
    required bool isPrivate,
    required bool isRestricted,
    required bool isClosed,
  }) {
    if (!isClosed) {
      return isPrivate ? CommunityType.inviteOnly : CommunityType.public;
    }
    if (isPrivate && isRestricted) {
      return CommunityType.subscribers;
    }
    return CommunityType.inviteOnly;
  }
}

class GroupAdmin {
  final String pubkey;
  final List<String> roles;

  const GroupAdmin(this.pubkey, this.roles);
}

class GroupAdmins {
  final GroupId groupId;
  final List<GroupAdmin> admins;
  final int createdAt;

  const GroupAdmins({
    required this.groupId,
    required this.admins,
    this.createdAt = 0,
  });

  static GroupAdmins? fromEvent(Event event, String relay) {
    if (event.kind != EventKind.GROUP_ADMINS) {
      return null;
    }
    final d = _tagValue(event.tags, 'd');
    if (d == null) {
      return null;
    }
    final admins = <GroupAdmin>[];
    for (final tag in event.tags) {
      if (tag.length > 1 && tag[0] == 'p' && tag[1].isNotEmpty) {
        admins.add(GroupAdmin(tag[1].toLowerCase(), tag.sublist(2)));
      }
    }
    return GroupAdmins(
      groupId: GroupId(d, relay),
      admins: admins,
      createdAt: event.createdAt,
    );
  }

  List<String> get pubkeys => admins.map((e) => e.pubkey).toList();

  bool isAdmin(String pubkey) =>
      admins.any((e) => e.pubkey == pubkey.toLowerCase());

  List<String> rolesOf(String pubkey) {
    final p = pubkey.toLowerCase();
    for (final admin in admins) {
      if (admin.pubkey == p) {
        return admin.roles;
      }
    }
    return const [];
  }

  bool hasRole(String pubkey, String role) => rolesOf(pubkey).contains(role);
}

class GroupMembers {
  final GroupId groupId;
  final List<String> pubkeys;
  final int createdAt;

  const GroupMembers({
    required this.groupId,
    required this.pubkeys,
    this.createdAt = 0,
  });

  static GroupMembers? fromEvent(Event event, String relay) {
    if (event.kind != EventKind.GROUP_MEMBERS) {
      return null;
    }
    final d = _tagValue(event.tags, 'd');
    if (d == null) {
      return null;
    }
    final pubkeys = <String>[];
    for (final tag in event.tags) {
      if (tag.length > 1 && tag[0] == 'p' && tag[1].isNotEmpty) {
        final p = tag[1].toLowerCase();
        if (!pubkeys.contains(p)) {
          pubkeys.add(p);
        }
      }
    }
    return GroupMembers(
      groupId: GroupId(d, relay),
      pubkeys: pubkeys,
      createdAt: event.createdAt,
    );
  }

  bool contains(String pubkey) => pubkeys.contains(pubkey.toLowerCase());

  int get count => pubkeys.length;
}

class GroupRole {
  final String name;
  final String description;

  const GroupRole(this.name, [this.description = '']);
}

class GroupRoles {
  final GroupId groupId;
  final List<GroupRole> roles;
  final int createdAt;

  const GroupRoles({
    required this.groupId,
    required this.roles,
    this.createdAt = 0,
  });

  static GroupRoles? fromEvent(Event event, String relay) {
    if (event.kind != EventKind.GROUP_ROLES) {
      return null;
    }
    final d = _tagValue(event.tags, 'd');
    if (d == null) {
      return null;
    }
    final roles = <GroupRole>[];
    for (final tag in event.tags) {
      if (tag.length > 1 && tag[0] == 'role' && tag[1].isNotEmpty) {
        roles.add(GroupRole(tag[1], tag.length > 2 ? tag[2] : ''));
      }
    }
    return GroupRoles(
      groupId: GroupId(d, relay),
      roles: roles,
      createdAt: event.createdAt,
    );
  }

  List<String> get names => roles.map((e) => e.name).toList();
}

class GroupPin {
  final String tag;
  final String value;

  const GroupPin(this.tag, this.value);

  bool get isEvent => tag == 'e';

  bool get isAddress => tag == 'a';

  List<String> toTag() => [tag, value];

  @override
  bool operator ==(Object other) =>
      other is GroupPin && other.tag == tag && other.value == value;

  @override
  int get hashCode => Object.hash(tag, value);
}

class GroupPins {
  final GroupId groupId;
  final List<GroupPin> pins;
  final int createdAt;

  const GroupPins({
    required this.groupId,
    required this.pins,
    this.createdAt = 0,
  });

  static GroupPins? fromEvent(Event event, String relay) {
    if (event.kind != EventKind.GROUP_PINS) {
      return null;
    }
    final d = _tagValue(event.tags, 'd');
    if (d == null) {
      return null;
    }
    final pins = <GroupPin>[];
    for (final tag in event.tags) {
      if (tag.length > 1 &&
          (tag[0] == 'e' || tag[0] == 'a') &&
          tag[1].isNotEmpty) {
        pins.add(GroupPin(tag[0], tag[1]));
      }
    }
    return GroupPins(
      groupId: GroupId(d, relay),
      pins: pins,
      createdAt: event.createdAt,
    );
  }
}

String? _tagValue(List<List<String>> tags, String name) {
  for (final tag in tags) {
    if (tag.length > 1 && tag[0] == name && tag[1].isNotEmpty) {
      return tag[1];
    }
  }
  return null;
}
