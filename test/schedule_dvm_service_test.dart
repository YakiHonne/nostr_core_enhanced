import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/remote_event_signer.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/nostr_core.dart';
import 'package:nostr_core_enhanced/services/schedule_dvm_service.dart';
import 'package:nostr_core_enhanced/utils/static_properties.dart';

class _FakeCore implements NostrCore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Amber extends AmberEventSigner {
  _Amber(this.local) : super(local.getPublicKey());

  final Bip340EventSigner local;

  @override
  Future<String?> decrypt44(String msg, String destPubKey, {String? id}) =>
      local.decrypt44(msg, destPubKey);
}

class _Remote extends RemoteEventSigner {
  _Remote(this.local) : super(nc: _FakeCore()) {
    publicKey = local.getPublicKey();
  }

  final Bip340EventSigner local;

  @override
  Future<String?> decrypt44(String msg, String destPubKey, {String? id}) =>
      local.decrypt44(msg, destPubKey);
}

Bip340EventSigner newSigner() {
  final keys = Keychain.generate();
  return Bip340EventSigner(keys.private, keys.public);
}

void main() {
  const userRelays = ['wss://one.example', 'wss://two.example'];

  late Bip340EventSigner user;
  late Bip340EventSigner dvm;
  late Bip340EventSigner oldDvm;
  late List<Event> stored;
  late List<({Event event, List<String>? relays})> sent;
  late ScheduleDvmService service;

  Future<Event> master(
    Bip340EventSigner sealedBy, {
    String? claims,
    required String mb,
    required int createdAt,
  }) async {
    final rumor = Event.withoutSignature(
      pubkey: claims ?? sealedBy.getPublicKey(),
      kind: 1,
      tags: [],
      content: jsonEncode({
        't': 'pidgeon-master-response',
        'kr': 'a' * 64,
        'mb': mb,
        'relays': <String>[],
      }),
    );
    final seal = await Event.genEvent(
      kind: EventKind.SEALED_EVENT,
      tags: [],
      content: (await sealedBy.encrypt44(
        jsonEncode(rumor.toJson()),
        user.getPublicKey(),
      ))!,
      signer: sealedBy,
    );
    return Nip59.encode(seal!, user.getPublicKey(), createAt: createdAt);
  }

  setUp(() {
    user = newSigner();
    dvm = newSigner();
    oldDvm = newSigner();
    stored = [];
    sent = [];
    service = ScheduleDvmService(
      core: _FakeCore(),
      config: ScheduleDvmConfig(
        dvmPubkey: dvm.getPublicKey(),
        dvmRelays: const ['wss://dvm.example'],
      ),
      fetch: (_, {relays}) async => List.of(stored),
      publish: (event, {relays, required background}) async {
        sent.add((event: event, relays: relays));
        return true;
      },
    );
  });

  final signers = <String, EventSigner Function()>{
    'local': () => user,
    'amber': () => _Amber(user),
    'remote': () => _Remote(user),
  };

  for (final entry in signers.entries) {
    test('${entry.key} signer: only the DVM\'s own master key counts', () async {
      stored = [
        await master(dvm, mb: 'real', createdAt: 100),
        await master(oldDvm, mb: 'old', createdAt: 200),
        await master(
          oldDvm,
          claims: dvm.getPublicKey(),
          mb: 'forged',
          createdAt: 300,
        ),
      ];
      final result = await service.getMaster(entry.value());
      expect(result?.mb, 'real');
    });
  }

  test('relays are inside the encrypted request and on the outside', () async {
    stored = [await master(dvm, mb: 'real', createdAt: 100)];
    final note = await Event.genEvent(
      kind: EventKind.TEXT_NOTE,
      tags: [],
      content: 'later',
      signer: user,
    );
    final result = await service.schedule(
      signer: user,
      event: note!,
      relays: userRelays,
    );
    expect(result.isSuccess, isTrue);

    final request = await dvm.decrypt44Event(sent.single.event);
    expect(request!.kind, EventKind.DVM_SCHEDULE_POST);
    expect(request.tags, contains(equals(['relays', ...userRelays])));

    final key = service.submitKey((await service.getMaster(user))!);
    final payload = jsonDecode(await Nip44v2.decrypt(request.content, key));
    expect(payload['tags'], contains(equals(['relays', ...userRelays])));
    expect((payload['tags'] as List).first.first, 'i');
    expect(sent.single.relays, ['wss://dvm.example']);
  });

  test('a cancel goes to the DVM relays', () async {
    stored = [await master(dvm, mb: 'real', createdAt: 100)];
    await service.cancel(signer: user, jobId: 'job');
    expect(sent.single.event.kind, EventKind.EVENT_DELETION);
    expect(sent.single.event.tags, contains(equals(['p', dvm.getPublicKey()])));
    expect(sent.single.relays, ['wss://dvm.example']);
  });
}
