import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/models/nip29_models.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/bip340.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/bip340_event_signer.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/event_signer.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_020.dart';
import 'package:nostr_core_enhanced/nostr/nips/nip_029.dart';

const me = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

class FakeClock {
  int now = 1000;
  int call() => now;
}

class FakeSigner implements EventSigner {
  final FakeClock clock;
  final List<String> log;
  int delaySeconds;
  bool fail;

  FakeSigner(this.clock, this.log, {this.delaySeconds = 0, this.fail = false});

  @override
  Future<void> sign(Event event) async {
    log.add('sign ${event.kind}');
    clock.now += delaySeconds;
    if (!fail) {
      event.sig = 'sig';
    }
  }

  @override
  String getPublicKey() => me;

  @override
  bool canSign() => true;

  @override
  bool isGuest() => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final g = GroupId('g', 'wss://relay.one');
  final templates = [
    Nip29Builder.putUsers(g, {me: []}),
    Nip29Builder.removeUsers(g, ['a' * 64]),
    Nip29Builder.createInvites(g, ['c1', 'c2']),
  ];

  late FakeClock clock;
  late List<String> log;

  setUp(() {
    clock = FakeClock();
    log = [];
  });

  GroupEventSender relay(
    OKEvent? Function(Event e) answer, {
    int networkSeconds = 1,
  }) =>
      (event, url, timeout) async {
        log.add('send ${event.kind} $url age=${clock.now - event.createdAt}');
        clock.now += networkSeconds;
        await Future<void>.delayed(Duration.zero);
        final ok = answer(event);
        log.add('ok ${event.kind}');
        return ok;
      };

  test('sign, send and wait for OK one event at a time', () async {
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log, delaySeconds: 2),
      send: relay((e) => OKEvent(e.id, true, '')),
      nowSeconds: clock.call,
    );
    final results = await sender.sendAll(templates);
    expect(results.every((r) => r.isAccepted), isTrue);
    expect(log, [
      'sign 9000',
      'send 9000 wss://relay.one age=2',
      'ok 9000',
      'sign 9001',
      'send 9001 wss://relay.one age=2',
      'ok 9001',
      'sign 9009',
      'send 9009 wss://relay.one age=2',
      'ok 9009',
    ]);
    expect(results[1].event!.createdAt, 1003);
    expect(results[2].event!.createdAt, 1006);
  });

  test('created_at is stamped at signing time, not at build time', () async {
    clock.now = 5000;
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => OKEvent(e.id, true, '')),
      nowSeconds: clock.call,
    );
    final r = await sender.sendOne(templates.first);
    expect(r.event!.createdAt, 5000);
    expect(r.event!.tags.first, ['h', 'g']);
  });

  test('a refusal carries the relay message and its code', () async {
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => OKEvent(
          e.id, false, 'restricted: group is closed, you need an invite code')),
      nowSeconds: clock.call,
    );
    final r = await sender.sendOne(Nip29Builder.joinRequest(g));
    expect(r.status, GroupSendStatus.refused);
    expect(r.refusal!.code, GroupRefusalCode.closed);
    expect(r.message, 'restricted: group is closed, you need an invite code');
  });

  test('stops at the first failure by default', () async {
    var n = 0;
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => OKEvent(e.id, ++n != 2, 'blocked: nope')),
      nowSeconds: clock.call,
    );
    final indices = <int>[];
    final results = await sender.sendAll(
      templates,
      onResult: (i, _) => indices.add(i),
    );
    expect(results.map((e) => e.status),
        [GroupSendStatus.accepted, GroupSendStatus.refused]);
    expect(indices, [0, 1]);
    expect(log.where((e) => e.startsWith('sign')).length, 2);
  });

  test('can continue past failures', () async {
    var n = 0;
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => OKEvent(e.id, ++n != 2, 'x')),
      nowSeconds: clock.call,
    );
    final results = await sender.sendAll(templates, stopOnFailure: false);
    expect(results.map((e) => e.isAccepted), [true, false, true]);
  });

  test('a signature that took too long is not sent', () async {
    final sender = GroupModerationSender(
      signer: FakeSigner(clock, log, delaySeconds: 55),
      send: relay((e) => OKEvent(e.id, true, '')),
      nowSeconds: clock.call,
    );
    final r = await sender.sendOne(templates.first);
    expect(r.status, GroupSendStatus.expired);
    expect(log, ['sign 9000']);
  });

  test('sign failure and missing OK', () async {
    final failing = GroupModerationSender(
      signer: FakeSigner(clock, log, fail: true),
      send: relay((e) => OKEvent(e.id, true, '')),
      nowSeconds: clock.call,
    );
    expect((await failing.sendOne(templates.first)).status,
        GroupSendStatus.signFailed);

    final silent = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => null),
      nowSeconds: clock.call,
    );
    expect((await silent.sendOne(templates.first)).status,
        GroupSendStatus.timeout);

    final throwing = GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: (e, r, t) async => throw StateError('socket closed'),
      nowSeconds: clock.call,
    );
    expect((await throwing.sendOne(templates.first)).status,
        GroupSendStatus.timeout);
  });

  group('one second per admin event', () {
    late int waits;
    late GroupEventClock spaced;

    setUp(() {
      waits = 0;
      spaced = GroupEventClock(
        nowSeconds: clock.call,
        waitForNextSecond: () async {
          waits++;
          clock.now++;
        },
      );
    });

    GroupModerationSender sender() => GroupModerationSender(
      signer: FakeSigner(clock, log),
      send: relay((e) => OKEvent(e.id, true, ''), networkSeconds: 0),
      nowSeconds: clock.call,
      clock: spaced,
    );

    test('create and edit never share a second, also in parallel', () async {
      final results = await Future.wait([
        sender().sendOne(Nip29Builder.createGroup(g)),
        sender().sendOne(Nip29Builder.editMetadata(g, name: 'n')),
        sender().sendOne(Nip29Builder.updatePins(g, const [])),
      ]);
      expect(results.map((r) => r.event!.createdAt), [1000, 1001, 1002]);
      expect(waits, 2);
      expect(clock.now, 1002);
    });

    test('messages, invites and other communities do not wait', () async {
      final other = GroupId('g', 'wss://relay.two');
      await sender().sendOne(Nip29Builder.createGroup(g));
      await sender().sendOne(Nip29Builder.createInvites(g, ['c']));
      await sender().sendOne(Nip29Builder.groupEvent(g, kind: 9));
      await sender().sendOne(Nip29Builder.createGroup(other));
      expect(waits, 0);
    });

    test('a clock set back does not block', () async {
      await sender().sendOne(Nip29Builder.createGroup(g));
      clock.now = 500;
      final r = await sender().sendOne(
        Nip29Builder.editMetadata(g, name: 'n'),
      );
      expect(r.event!.createdAt, 500);
      expect(waits, 0);
    });
  });

  test('works with a local key signer', () async {
    const priv =
        '0000000000000000000000000000000000000000000000000000000000000003';
    final pub = Bip340.getPublicKey(priv);
    Event? sent;
    final sender = GroupModerationSender(
      signer: Bip340EventSigner(priv, pub),
      send: (e, r, t) async {
        sent = e;
        return OKEvent(e.id, true, '');
      },
    );
    final r = await sender.sendOne(Nip29Builder.deleteGroup(g));
    expect(r.isAccepted, isTrue);
    expect(sent!.pubkey, pub);
    expect(sent!.sig.length, 128);
  });
}
