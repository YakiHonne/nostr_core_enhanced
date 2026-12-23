import 'dart:convert';

import 'package:http/http.dart' as http;

import 'nip29_models.dart';

class GroupRelayDocument {
  const GroupRelayDocument({
    required this.relay,
    this.name = '',
    this.icon = '',
    this.self,
    this.nips = const [],
    this.loadedAt = 0,
  });

  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  final String relay;
  final String name;
  final String icon;
  final String? self;
  final List<int> nips;
  final int loadedAt;

  bool supportsNip(int nip) => nips.contains(nip);

  bool get supportsGroups => supportsNip(29);

  bool get supportsAuth => supportsNip(42);

  bool get supportsCount => supportsNip(45);

  factory GroupRelayDocument.fromJson(
    String relay,
    Map<dynamic, dynamic> json, {
    int? loadedAt,
  }) {
    final self = json['self'];
    final name = json['name'];
    final icon = json['icon'];
    final nips = json['supported_nips'];
    final saved = json['loaded_at'];
    return GroupRelayDocument(
      relay: GroupId.normalizeRelay(relay),
      name: name is String ? name : '',
      icon: icon is String ? icon : '',
      self: self is String && _hex64.hasMatch(self.toLowerCase())
          ? self.toLowerCase()
          : null,
      nips: nips is List
          ? nips.map((n) => int.tryParse('$n')).whereType<int>().toList()
          : const [],
      loadedAt: loadedAt ?? (saved is int ? saved : 0),
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'icon': icon,
    if (self != null) 'self': self,
    'supported_nips': nips,
    'loaded_at': loadedAt,
  };

  static Future<GroupRelayDocument?> fetch(
    String relay, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final url = GroupId.normalizeRelay(relay);
    try {
      final uri = Uri.parse(url);
      final response = await http
          .get(
            uri.replace(scheme: uri.scheme == 'ws' ? 'http' : 'https'),
            headers: {'Accept': 'application/nostr+json'},
          )
          .timeout(timeout);
      if (response.statusCode != 200) {
        return null;
      }
      final json = jsonDecode(utf8.decode(response.bodyBytes));
      return json is Map
          ? GroupRelayDocument.fromJson(
              url,
              json,
              loadedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            )
          : null;
    } catch (_) {
      return null;
    }
  }
}
