import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/nostr_core_repository.dart';
import '../models/schedule_dvm.dart';
import '../nostr/event.dart';
import '../nostr/event_signer/event_signer.dart';
import '../nostr/filter.dart';
import '../nostr/nips/nip_044_v2.dart';
import '../nostr/utils.dart';
import '../utils/enums.dart';
import '../utils/static_properties.dart';

export '../models/schedule_dvm.dart';

typedef ScheduleDvmFetch = Future<List<Event>> Function(Filter filter);

typedef ScheduleDvmPublish = Future<bool> Function(
  Event event, {
  List<String>? relays,
  required bool background,
});

enum ScheduleDvmStatus {
  success,
  unavailable,
  signingFailed,
  cancelFailed,
  publishFailed,
}

class ScheduleDvmResult {
  const ScheduleDvmResult(this.status, {this.event});

  final ScheduleDvmStatus status;
  final Event? event;

  bool get isSuccess => status == ScheduleDvmStatus.success;
}

class ScheduleDvmConfig {
  const ScheduleDvmConfig({
    this.dvmPubkey = DEFAULT_SCHEDULE_DVM_PUBKEY,
    this.masterTag = DEFAULT_SCHEDULE_DVM_MASTER_TAG,
    this.masterRequestType = DEFAULT_SCHEDULE_DVM_MASTER_REQUEST,
    this.namespace = 'pidgeon',
    this.protocolVersion = 3,
    this.responseTimeout = const Duration(seconds: 10),
    this.fetchTimeout = const Duration(seconds: 10),
    this.publishTimeout = const Duration(seconds: 20),
  });

  final String dvmPubkey;
  final String masterTag;
  final String masterRequestType;
  final String namespace;
  final int protocolVersion;
  final Duration responseTimeout;
  final Duration fetchTimeout;
  final Duration publishTimeout;

  String get prefix => '$namespace:v$protocolVersion';

  String mailboxIndexTag(String mb) => '$prefix:mb:$mb:index';
}

class ScheduleDvmService {
  ScheduleDvmService({
    required this.core,
    required this.fetch,
    required this.publish,
    this.config = const ScheduleDvmConfig(),
  });

  final NostrCore core;
  final ScheduleDvmFetch fetch;
  final ScheduleDvmPublish publish;
  final ScheduleDvmConfig config;

  final Map<String, DvmMasterResponse> _masters = {};
  final Map<String, Future<DvmMasterResponse?>> _pendingMasters = {};

  void clearCache([String? pubkey]) {
    if (pubkey == null) {
      _masters.clear();
    } else {
      _masters.remove(pubkey);
    }
  }

  Future<DvmMasterResponse?> getMaster(
    EventSigner signer, {
    bool forceRefresh = false,
  }) {
    final pubkey = signer.getPublicKey();

    if (!forceRefresh && _masters[pubkey] != null) {
      return Future.value(_masters[pubkey]);
    }

    return _pendingMasters[pubkey] ??= _loadMaster(signer).whenComplete(
      () => _pendingMasters.remove(pubkey),
    );
  }

  Future<ScheduleDvmResult> schedule({
    required EventSigner signer,
    required Event event,
    required List<String> relays,
  }) async {
    final master = await getMaster(signer);

    if (master == null) {
      return const ScheduleDvmResult(ScheduleDvmStatus.unavailable);
    }

    final request = await buildScheduleRequest(
      signer: signer,
      master: master,
      event: event,
      relays: relays,
    );

    if (request == null) {
      return const ScheduleDvmResult(ScheduleDvmStatus.signingFailed);
    }

    final sent = await _publish(
      request,
      relays: master.relays,
      background: false,
    );

    return ScheduleDvmResult(
      sent ? ScheduleDvmStatus.success : ScheduleDvmStatus.publishFailed,
      event: event,
    );
  }

  Future<Event?> buildScheduleRequest({
    required EventSigner signer,
    required DvmMasterResponse master,
    required Event event,
    required List<String> relays,
  }) async {
    final content = jsonEncode({
      'tags': [
        ['i', event.toJsonString(), 'text'],
      ],
      'cap': {'allowFree': true},
    });

    final encryptedContent = await Nip44v2.encrypt(
      content,
      submitKey(master),
    );

    final rumor = Event.withoutSignature(
      pubkey: signer.getPublicKey(),
      kind: EventKind.DVM_SCHEDULE_POST,
      content: encryptedContent,
      tags: [
        ['p', config.dvmPubkey],
        ['k', '${config.protocolVersion}'],
        ['relays', ...relays],
      ],
    );

    return signer.encrypt44Event(rumor, config.dvmPubkey);
  }

  Future<DvmScheduleState?> getScheduleState(EventSigner signer) async {
    final master = await getMaster(signer);

    if (master == null) {
      return null;
    }

    return _readScheduleState(master);
  }

  Future<List<DvmPendingItem>> getPending(
    EventSigner signer, {
    String? jobType = 'note',
  }) async {
    final master = await getMaster(signer);

    if (master == null) {
      return [];
    }

    final state = await _readScheduleState(master);

    if (state == null || state.pendingPages.isEmpty) {
      return [];
    }

    final events = await _fetch(
      Filter(
        kinds: [EventKind.APP_CUSTOM],
        authors: [config.dvmPubkey],
        d: state.pendingPages.map((e) => e.d).toList(),
      ),
    );

    final items = <DvmPendingItem>[];
    final key = mailboxKey(master);

    for (final event in events) {
      try {
        final page = DvmPendingPagesResult.fromJson(
          await Nip44v2.decrypt(event.content, key),
        );

        if (page.rev != state.rev) {
          continue;
        }

        for (final item in page.pending) {
          if (jobType == null || item.jobType == jobType) {
            items.add(item);
          }
        }
      } catch (_) {}
    }

    final seen = <String>{};
    items.retainWhere((e) => seen.add(e.jobId));
    items.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));

    return items;
  }

  Future<ScheduleDvmResult> cancel({
    required EventSigner signer,
    required String jobId,
  }) async {
    final master = await getMaster(signer);

    final deletion = await Event.genEvent(
      kind: EventKind.EVENT_DELETION,
      tags: [
        ['e', jobId],
        ['p', config.dvmPubkey],
      ],
      content: '',
      signer: signer,
    );

    if (deletion == null) {
      return const ScheduleDvmResult(ScheduleDvmStatus.signingFailed);
    }

    final sent = await _publish(
      deletion,
      relays: master?.relays,
      background: true,
    );

    return ScheduleDvmResult(
      sent ? ScheduleDvmStatus.success : ScheduleDvmStatus.cancelFailed,
      event: deletion,
    );
  }

  Future<ScheduleDvmResult> reschedule({
    required EventSigner signer,
    required DvmPendingItem item,
    required DateTime at,
  }) async {
    final cancelled = await cancel(signer: signer, jobId: item.jobId);

    if (!cancelled.isSuccess) {
      return cancelled;
    }

    final event = await Event.genEvent(
      kind: EventKind.TEXT_NOTE,
      tags: item.notePreview.tags,
      content: item.notePreview.content,
      signer: signer,
      createdAt: at.millisecondsSinceEpoch ~/ 1000,
    );

    if (event == null) {
      return const ScheduleDvmResult(ScheduleDvmStatus.signingFailed);
    }

    return schedule(signer: signer, event: event, relays: item.relays);
  }

  Future<ScheduleDvmResult> publishNow({
    required EventSigner signer,
    required DvmPendingItem item,
  }) async {
    final cancelled = await cancel(signer: signer, jobId: item.jobId);

    if (!cancelled.isSuccess) {
      return cancelled;
    }

    final event = await Event.genEvent(
      kind: EventKind.TEXT_NOTE,
      tags: item.notePreview.tags,
      content: item.notePreview.content,
      signer: signer,
    );

    if (event == null) {
      return const ScheduleDvmResult(ScheduleDvmStatus.signingFailed);
    }

    final sent = await _publish(
      event,
      relays: item.relays.isEmpty ? null : item.relays,
      background: false,
    );

    return ScheduleDvmResult(
      sent ? ScheduleDvmStatus.success : ScheduleDvmStatus.publishFailed,
      event: event,
    );
  }

  Future<List<Event>> _fetch(Filter filter) async {
    try {
      return await fetch(filter).timeout(config.fetchTimeout);
    } catch (_) {
      return [];
    }
  }

  Future<bool> _publish(
    Event event, {
    List<String>? relays,
    required bool background,
  }) async {
    try {
      return await publish(event, relays: relays, background: background)
          .timeout(config.publishTimeout);
    } catch (_) {
      return false;
    }
  }

  Uint8List submitKey(DvmMasterResponse master) =>
      _deriveKey(master, 'submit');

  Uint8List mailboxKey(DvmMasterResponse master) =>
      _deriveKey(master, 'mailbox');

  Uint8List _deriveKey(DvmMasterResponse master, String purpose) {
    final prk = Nip44v2.hkdfExtract(Uint8List(0), _decodeKr(master.kr));

    return Nip44v2.hkdfExpand(
      prk,
      Uint8List.fromList(utf8.encode('${config.prefix}:key:$purpose')),
      32,
    );
  }

  Uint8List _decodeKr(String kr) {
    if (kr.length == 64 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(kr)) {
      return hexToBytes(kr);
    }

    return Uint8List.fromList(base64Url.decode(base64Url.normalize(kr)));
  }

  Future<DvmScheduleState?> _readScheduleState(
    DvmMasterResponse master,
  ) async {
    final events = await _fetch(
      Filter(
        kinds: [EventKind.APP_CUSTOM],
        authors: [config.dvmPubkey],
        d: [config.mailboxIndexTag(master.mb)],
      ),
    );

    if (events.isEmpty) {
      return null;
    }

    events.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    try {
      return DvmScheduleState.fromJson(
        await Nip44v2.decrypt(events.first.content, mailboxKey(master)),
      );
    } catch (_) {
      return null;
    }
  }

  Future<DvmMasterResponse?> _loadMaster(EventSigner signer) async {
    final pubkey = signer.getPublicKey();
    final filter = Filter(
      kinds: [EventKind.GIFT_WRAP],
      p: [pubkey],
      t: [config.masterTag],
    );

    var master = await _unwrapMaster(signer, await _fetch(filter));
    master ??= await _requestMaster(signer, filter);

    if (master != null) {
      _masters[pubkey] = master;
    }

    return master;
  }

  Future<DvmMasterResponse?> _requestMaster(
    EventSigner signer,
    Filter responseFilter,
  ) async {
    final request = Event.withoutSignature(
      pubkey: signer.getPublicKey(),
      kind: EventKind.DVM_SCHEDULE_MASTER_REQUEST,
      tags: [
        ['p', config.dvmPubkey],
        ['k', '${config.protocolVersion}'],
      ],
      content: jsonEncode({
        't': config.masterRequestType,
        'v': config.protocolVersion,
      }),
    );

    final wrapped = await signer.encrypt44Event(request, config.dvmPubkey);

    if (wrapped == null) {
      return null;
    }

    final response = _waitForMaster(signer, responseFilter);
    unawaited(_publish(wrapped, background: true));

    return response;
  }

  Future<DvmMasterResponse?> _unwrapMaster(
    EventSigner signer,
    List<Event> events,
  ) async {
    for (final event in events) {
      try {
        final unwrapped = await signer.decrypt44Event(event);

        if (unwrapped != null && unwrapped.pubkey == config.dvmPubkey) {
          return DvmMasterResponse.fromJson(unwrapped.content);
        }
      } catch (_) {}
    }

    return null;
  }

  Future<DvmMasterResponse?> _waitForMaster(
    EventSigner signer,
    Filter filter,
  ) async {
    final completer = Completer<DvmMasterResponse?>();
    final seen = <String>{};
    String? subscriptionId;

    void finish(DvmMasterResponse? master) {
      if (!completer.isCompleted) {
        completer.complete(master);
      }
    }

    final timer = Timer(config.responseTimeout, () => finish(null));

    core
        .doSubscribe(
          [filter],
          [],
          source: EventsSource.relays,
          eventCallBack: (event, relay) async {
            if (completer.isCompleted || !seen.add(event.id)) {
              return;
            }

            final master = await _unwrapMaster(signer, [event]);

            if (master != null) {
              finish(master);
            }
          },
        )
        .then(
          (id) {
            subscriptionId = id;

            if (completer.isCompleted) {
              core.closeSubscriptions(id);
            }
          },
          onError: (_) => finish(null),
        );

    final master = await completer.future;
    timer.cancel();

    if (subscriptionId != null) {
      core.closeSubscriptions(subscriptionId!);
    }

    return master;
  }
}
