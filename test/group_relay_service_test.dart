import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/db/drift_database.dart';
import 'package:nostr_core_enhanced/db/nostr_cache_manager.dart';
import 'package:nostr_core_enhanced/models/group_relay_document.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/nostr_core.dart';
import 'package:nostr_core_enhanced/services/group_relay_service.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

class FakeRelay {
  FakeRelay._(this._server);

  static Future<FakeRelay> start() async {
    final relay = FakeRelay._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    relay._listen();
    return relay;
  }

  final HttpServer _server;
  final List<WebSocket> sockets = [];
  final Set<WebSocket> signedIn = {};
  final List<Map<String, dynamic>> stored = [];
  final List<List<dynamic>> received = [];
  final Map<WebSocket, Map<String, List<dynamic>>> subs = {};
  bool challenge = false;
  bool private = false;
  bool silentWhenPrivate = false;
  bool acceptAuth = true;
  bool refuseWritesUntilAuth = false;
  bool challengeOnRefusal = false;
  int count = 0;

  String get url => 'ws://127.0.0.1:${_server.port}';

  List<List<dynamic>> of(String type) =>
      received.where((m) => m[0] == type).toList();

  void _listen() {
    _server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      subs[socket] = {};
      if (challenge) {
        socket.add(jsonEncode(['AUTH', 'challenge-${sockets.length}']));
      }
      socket.listen((data) => _onMessage(socket, jsonDecode(data as String)));
    });
  }

  void _onMessage(WebSocket socket, List<dynamic> message) {
    if (!subs.containsKey(socket)) {
      return;
    }
    received.add(message);
    switch (message[0]) {
      case 'REQ':
        final id = message[1] as String;
        if (private && !signedIn.contains(socket)) {
          socket.add(
            jsonEncode(
              silentWhenPrivate
                  ? ['EOSE', id]
                  : ['CLOSED', id, 'auth-required: sign in first'],
            ),
          );
          if (silentWhenPrivate) {
            subs[socket]![id] = message;
          }
          return;
        }
        subs[socket]![id] = message;
        for (final event in stored) {
          socket.add(jsonEncode(['EVENT', id, event]));
        }
        socket.add(jsonEncode(['EOSE', id]));
      case 'COUNT':
        socket.add(
          jsonEncode([
            'COUNT',
            message[1],
            {'count': count},
          ]),
        );
      case 'CLOSE':
        subs[socket]?.remove(message[1]);
      case 'AUTH':
        final event = message[1] as Map<String, dynamic>;
        if (acceptAuth) {
          signedIn.add(socket);
        }
        socket.add(jsonEncode(['OK', event['id'], acceptAuth, '']));
      case 'EVENT':
        final event = message[1] as Map<String, dynamic>;
        if (refuseWritesUntilAuth && !signedIn.contains(socket)) {
          if (challengeOnRefusal) {
            socket.add(jsonEncode(['AUTH', 'refused']));
          }
          socket.add(
            jsonEncode(['OK', event['id'], false, 'auth-required: members']),
          );
          return;
        }
        socket.add(jsonEncode(['OK', event['id'], true, '']));
    }
  }

  void push(Map<String, dynamic> event) {
    subs.forEach((socket, requests) {
      if (private && !signedIn.contains(socket)) {
        return;
      }
      for (final id in requests.keys) {
        socket.add(jsonEncode(['EVENT', id, event]));
      }
    });
  }

  Future<void> dropAll() async {
    for (final socket in sockets.toList()) {
      subs.remove(socket);
      await socket.close();
    }
  }

  Future<void> stop() async {
    await dropAll();
    await _server.close(force: true);
  }
}

Map<String, dynamic> chat(int i, String group, {int kind = 9}) => {
  'id': i.toRadixString(16).padLeft(64, '0'),
  'pubkey': 'a' * 64,
  'created_at': 1700000000 + i,
  'kind': kind,
  'tags': [
    [kind >= 39000 ? 'd' : 'h', group],
  ],
  'content': 'm$i',
  'sig': 'c' * 128,
};

Future<void> eventually(bool Function() check) async {
  final end = DateTime.now().add(const Duration(seconds: 6));
  while (!check()) {
    if (DateTime.now().isAfter(end)) {
      fail('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late FakeRelay relay;
  late NostrDatabase database;
  late GroupRelayService service;
  late EventSigner? signer;
  late bool auto;
  late bool own;
  late GroupRelayDocument? document;
  late GroupId group;

  Bip340EventSigner newSigner() {
    final keys = Keychain.generate();
    return Bip340EventSigner(keys.private, keys.public);
  }

  setUp(() async {
    relay = await FakeRelay.start();
    database = NostrDatabase.forTesting(NativeDatabase.memory());
    final db = NostrDB()..setDatabaseForTesting(database);
    signer = newSigner();
    auto = false;
    own = false;
    document = GroupRelayDocument(
      relay: relay.url,
      self: 'a' * 64,
      nips: const [29, 42, 45],
    );
    group = GroupId('g', relay.url);
    service = GroupRelayService(
      createCore: () => NostrCore(db: db, loadRemoteCache: false),
      signer: () => signer,
      autoSignIn: (_) => auto,
      isOwnRelay: (_) => own,
      loadDocument: (_) async => document,
      queryTimeout: const Duration(seconds: 2),
      challengeWait: const Duration(milliseconds: 100),
      okTimeout: const Duration(seconds: 2),
      reconnectDelay: const Duration(milliseconds: 200),
      idleTimeout: const Duration(milliseconds: 200),
    );
  });

  tearDown(() async {
    await service.dispose();
    await relay.stop();
    await database.close();
  });

  final content = [
    Filter(kinds: [EventKind.CHAT_MESSAGE], limit: 50),
  ];

  test('queries are limited to the group and drop other groups', () async {
    relay.stored.addAll([
      chat(1, 'g'),
      chat(2, 'other'),
      chat(3, 'g', kind: 39000),
    ]);
    final result = await service.query(group, [
      Filter(kinds: [EventKind.CHAT_MESSAGE, EventKind.GROUP_METADATA]),
    ]);

    expect(result.status, GroupQueryStatus.complete);
    expect(result.events.map((e) => e.content), ['m3', 'm1']);
    final filters = relay.of('REQ').single.sublist(2);
    expect(filters, [
      {
        'kinds': [39000],
        '#d': ['g'],
      },
      {
        'kinds': [9],
        '#h': ['g'],
      },
    ]);
  });

  test('never signs in to a group that is not opened', () async {
    relay
      ..challenge = true
      ..private = true;
    auto = true;
    final result = await service.query(group, content);

    expect(result.isLocked, isTrue);
    expect(relay.of('AUTH'), isEmpty);
    expect(service.stateOf(relay.url).auth, GroupAuthStatus.needed);
  });

  test('stays locked without the switch until the user signs in', () async {
    relay
      ..challenge = true
      ..private = true
      ..stored.add(chat(1, 'g'));
    await service.open(group);
    expect((await service.query(group, content)).isLocked, isTrue);
    expect(relay.of('AUTH'), isEmpty);

    expect(await service.signIn(group), isTrue);
    final result = await service.query(group, content);
    expect(result.isComplete, isTrue);
    expect(result.events, hasLength(1));
    expect(relay.of('AUTH'), hasLength(1));
  });

  test('signs in by itself when the switch is on', () async {
    relay
      ..challenge = true
      ..private = true
      ..stored.add(chat(1, 'g'));
    auto = true;
    final state = await service.open(group);
    expect(state.auth, GroupAuthStatus.signedIn);
    expect((await service.query(group, content)).events, hasLength(1));
  });

  test('a refused sign-in is not repeated by itself', () async {
    relay
      ..challenge = true
      ..private = true
      ..acceptAuth = false;
    auto = true;
    await service.open(group);
    await service.query(group, content);
    await service.query(group, content);
    expect(service.stateOf(relay.url).auth, GroupAuthStatus.failed);
    expect(relay.of('AUTH'), hasLength(1));
  });

  test('live events arrive once and resume after a dropped socket', () async {
    final events = <Event>[];
    await service.open(group);
    service.subscribe(group, content, onEvent: events.add);
    await eventually(() => relay.of('REQ').length == 1);
    relay
      ..push(chat(1, 'g'))
      ..push(chat(1, 'g'))
      ..push(chat(2, 'other'));
    await eventually(() => events.isNotEmpty);

    await relay.dropAll();
    relay.stored.addAll([chat(1, 'g'), chat(3, 'g')]);
    await eventually(() => events.length == 2);
    expect(events.map((e) => e.content), ['m1', 'm3']);
    expect(relay.of('REQ').last[2]['since'], 1700000001);
  });

  for (final silent in [false, true]) {
    test('live feed opens after signing in (silent: $silent)', () async {
      relay
        ..challenge = true
        ..private = true
        ..silentWhenPrivate = silent
        ..stored.add(chat(1, 'g'));
      final events = <Event>[];
      final closed = <GroupQueryStatus>[];
      await service.open(group);
      service.subscribe(
        group,
        content,
        onEvent: events.add,
        onClosed: (status, _) => closed.add(status),
      );
      await eventually(() => relay.of('REQ').isNotEmpty);
      if (!silent) {
        await eventually(() => closed.isNotEmpty);
        expect(closed, [GroupQueryStatus.authRequired]);
      }
      await service.signIn(group);
      await eventually(() => events.length == 1);
    });
  }

  test('writes carry h and previous and go only to the group relay', () async {
    relay.stored.addAll([chat(1, 'g'), chat(2, 'g'), chat(3, 'g')]);
    await service.query(group, content);
    final other = GroupId('g', 'wss://other.example');
    expect(service.tracker.count(other), 0);

    final result = await service.publish(
      group,
      kind: EventKind.CHAT_MESSAGE,
      content: 'hi',
    );
    expect(result.isAccepted, isTrue);
    final sent = relay.of('EVENT').single[1] as Map<String, dynamic>;
    expect(sent['tags'], [
      ['h', 'g'],
      ['previous', '00000000', '00000000', '00000000'],
    ]);
  });

  test('a write refused for sign-in is sent again after it', () async {
    relay.refuseWritesUntilAuth = true;
    await service.open(group);
    auto = true;
    await eventually(() => relay.sockets.isNotEmpty);
    relay.sockets.single.add(jsonEncode(['AUTH', 'late']));
    await eventually(
      () => service.stateOf(relay.url).auth != GroupAuthStatus.none,
    );
    final result = await service.publish(group, kind: 9, content: 'hi');
    expect(result.isAccepted, isTrue);
  });

  test('after auth-required the event is signed again', () async {
    relay
      ..challengeOnRefusal = true
      ..refuseWritesUntilAuth = true;
    var now = 1700000000;
    await service.dispose();
    service = GroupRelayService(
      createCore: () => NostrCore(
        db: NostrDB()..setDatabaseForTesting(database),
        loadRemoteCache: false,
      ),
      signer: () => signer,
      autoSignIn: (_) => auto,
      isOwnRelay: (_) => own,
      loadDocument: (_) async => document,
      clock: GroupEventClock(
        nowSeconds: () => now++,
        waitForNextSecond: () async {},
      ),
    );
    own = true;
    auto = true;
    final result = await service.send(
      Nip29Builder.editMetadata(group, name: 'n'),
    );
    expect(result.isAccepted, isTrue);
    final sent = relay.of('EVENT').map((m) => m[1] as Map).toList();
    expect(sent, hasLength(2));
    expect(sent[0]['id'], isNot(sent[1]['id']));
    expect(sent[1]['created_at'], greaterThan(sent[0]['created_at'] as int));
  });

  test('signs in for own communities when none is open', () async {
    relay
      ..challenge = true
      ..private = true
      ..stored.add(chat(1, 'g'));
    auto = true;
    own = true;
    final result = await service.queryRelay(relay.url, content);
    expect(result.events, hasLength(1));
    expect(relay.of('AUTH'), hasLength(1));
  });

  test('own communities still respect the switch', () async {
    relay
      ..challenge = true
      ..private = true;
    own = true;
    expect((await service.query(group, content)).isLocked, isTrue);
    expect(relay.of('AUTH'), isEmpty);
  });

  test('signs in when a relay becomes the user\'s own later', () async {
    relay
      ..challenge = true
      ..private = true
      ..silentWhenPrivate = true
      ..stored.add(chat(1, 'g'));
    auto = true;
    expect((await service.query(group, content)).events, isEmpty);
    expect(relay.of('AUTH'), isEmpty);
    own = true;
    expect((await service.query(group, content)).events, hasLength(1));
  });

  test('community info counts only when signed by the relay', () async {
    final forged = chat(2, 'g', kind: 39000)..['pubkey'] = 'b' * 64;
    relay.stored.addAll([chat(1, 'g', kind: 39000), forged]);
    final filters = [
      Filter(kinds: [EventKind.GROUP_METADATA]),
    ];
    expect(
      (await service.query(group, filters)).events.map((e) => e.content),
      ['m1'],
    );
    expect((await service.queryRelay(relay.url, filters)).events, hasLength(1));

    final live = <Event>[];
    service.subscribe(group, filters, onEvent: live.add);
    await eventually(() => live.isNotEmpty);
    relay.push(
      chat(3, 'g', kind: 39000)..['pubkey'] = 'b' * 64,
    );
    relay.push(chat(4, 'g', kind: 39000));
    await eventually(() => live.length == 2);
    expect(live.map((e) => e.content), ['m1', 'm4']);
  });

  test('community info waits for the relay key', () async {
    document = null;
    relay.stored.add(chat(1, 'g', kind: 39000));
    final filters = [
      Filter(kinds: [EventKind.GROUP_METADATA]),
    ];
    final result = await service.query(group, filters);
    expect(result.status, GroupQueryStatus.unreachable);
    expect(result.events, isEmpty);

    document = GroupRelayDocument(relay: relay.url, self: 'a' * 64);
    expect((await service.query(group, filters)).events, hasLength(1));
  });

  test('counts replies only when the relay can count', () async {
    relay.count = 7;
    expect(await service.count(group, content), 7);

    await service.dispose();
    document = GroupRelayDocument(relay: relay.url, self: 'a' * 64);
    service = GroupRelayService(
      createCore: () => NostrCore(
        db: NostrDB()..setDatabaseForTesting(database),
        loadRemoteCache: false,
      ),
      signer: () => signer,
      autoSignIn: (_) => auto,
      loadDocument: (_) async => document,
    );
    expect(await service.count(group, content), isNull);
    expect(relay.of('COUNT'), hasLength(1));
  });

  test('one live feed can follow several communities of a relay', () async {
    final events = <Event>[];
    service.subscribeRelay(relay.url, content, onEvent: events.add);
    await eventually(() => relay.of('REQ').isNotEmpty);
    relay
      ..push(chat(1, 'g'))
      ..push(chat(2, 'other'));
    await eventually(() => events.length == 2);
  });

  test('an unreachable relay is reported, nothing is queued', () async {
    final dead = GroupId('g', 'ws://127.0.0.1:1');
    expect(
      (await service.query(dead, content)).status,
      GroupQueryStatus.unreachable,
    );
    final result = await service.send(Nip29Builder.removeUsers(dead, ['b' * 64]));
    expect(result.status, GroupSendStatus.timeout);
    expect(result.event, isNull);
  });

  test('coming back to the app reconnects and resumes at once', () async {
    final events = <Event>[];
    await service.open(group);
    service.subscribe(group, content, onEvent: events.add);
    await eventually(() => relay.of('REQ').length == 1);
    await service.reconnect();
    expect(service.stateOf(relay.url).isOnline, isTrue);
    await eventually(() => relay.of('REQ').length == 2);
    expect(relay.sockets, hasLength(2));
    relay.push(chat(1, 'g'));
    await eventually(() => events.length == 1);
  });

  test('leaving closes the connection and reopening works', () async {
    await service.open(group);
    unawaited(service.close(group));
    final state = await service.open(group);
    expect(state.isOnline, isTrue);
    expect((await service.query(group, content)).isComplete, isTrue);
    await service.close(group);
    await eventually(() => relay.sockets.every((s) => s.closeCode != null));
    expect(service.stateOf(relay.url).isOnline, isFalse);
  });

  test('a one-off query closes its connection when idle', () async {
    await service.queryRelay(relay.url, content);
    await eventually(() => relay.sockets.single.closeCode != null);
  });

  test('switching account starts from a clean connection', () async {
    relay
      ..challenge = true
      ..private = true;
    await service.open(group);
    await service.signIn(group);
    signer = newSigner();
    expect((await service.query(group, content)).isLocked, isTrue);
    expect(service.isOpened(group), isFalse);
    expect(relay.of('AUTH'), hasLength(1));
  });
}
