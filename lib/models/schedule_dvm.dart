import 'dart:convert';

import '../nostr/event.dart';
import '../utils/static_properties.dart';

class DvmMasterResponse {
  const DvmMasterResponse({
    required this.tag,
    required this.version,
    required this.kr,
    required this.mb,
    required this.relays,
  });

  factory DvmMasterResponse.fromJson(String json) =>
      DvmMasterResponse.fromMap(jsonDecode(json) as Map<String, dynamic>);

  factory DvmMasterResponse.fromMap(Map<String, dynamic> map) =>
      DvmMasterResponse(
        tag: map['t'] as String? ?? '',
        version: map['version'] as int? ?? 0,
        kr: map['kr'] as String? ?? '',
        mb: map['mb'] as String? ?? '',
        relays: map['relays'] != null ? List<String>.from(map['relays']) : [],
      );

  final String tag;
  final int version;
  final String kr;
  final String mb;
  final List<String> relays;

  Map<String, dynamic> toMap() => {
        't': tag,
        'version': version,
        'kr': kr,
        'mb': mb,
        'relays': relays,
      };
}

class DvmScheduleState {
  DvmScheduleState({
    required this.v,
    required this.rev,
    required this.relays,
    this.previewKeyCapsules,
    required this.counts,
    required this.support,
    required this.pendingPages,
    required this.bucketOrder,
    required this.buckets,
  });

  factory DvmScheduleState.fromJson(String str) =>
      DvmScheduleState.fromMap(jsonDecode(str) as Map<String, dynamic>);

  factory DvmScheduleState.fromMap(Map<String, dynamic> json) =>
      DvmScheduleState(
        v: json['v'] as int? ?? 1,
        rev: json['rev'] as int? ?? 0,
        relays: json['relays'] != null ? List<String>.from(json['relays']) : [],
        previewKeyCapsules: json['previewKeyCapsules'],
        counts: DvmScheduleCounts.fromMap(
          json['counts'] as Map<String, dynamic>? ?? {},
        ),
        support: DvmScheduleSupport.fromMap(
          json['support'] as Map<String, dynamic>? ?? {},
        ),
        pendingPages: json['pending_pages'] != null
            ? List<DvmPendingPage>.from(
                (json['pending_pages'] as List).map(
                  (x) => DvmPendingPage.fromMap(x as Map<String, dynamic>),
                ),
              )
            : [],
        bucketOrder: json['bucket_order'] as String? ?? 'desc',
        buckets:
            json['buckets'] != null ? List<String>.from(json['buckets']) : [],
      );

  final int v;
  final int rev;
  final List<String> relays;
  final dynamic previewKeyCapsules;
  final DvmScheduleCounts counts;
  final DvmScheduleSupport support;
  final List<DvmPendingPage> pendingPages;
  final String bucketOrder;
  final List<String> buckets;

  Map<String, dynamic> toMap() => {
        'v': v,
        'rev': rev,
        'relays': relays,
        'previewKeyCapsules': previewKeyCapsules,
        'counts': counts.toMap(),
        'support': support.toMap(),
        'pending_pages': pendingPages.map((x) => x.toMap()).toList(),
        'bucket_order': bucketOrder,
        'buckets': buckets,
      };
}

class DvmPendingPage {
  DvmPendingPage({
    required this.d,
    required this.count,
    required this.updatedAt,
    required this.hash,
  });

  factory DvmPendingPage.fromMap(Map<String, dynamic> json) => DvmPendingPage(
        d: json['d'] as String? ?? '',
        count: json['count'] as int? ?? 0,
        updatedAt: json['updated_at'] as int? ?? 0,
        hash: json['hash'] as String? ?? '',
      );

  final String d;
  final int count;
  final int updatedAt;
  final String hash;

  Map<String, dynamic> toMap() => {
        'd': d,
        'count': count,
        'updated_at': updatedAt,
        'hash': hash,
      };
}

class DvmScheduleCounts {
  DvmScheduleCounts({
    required this.queued,
    required this.posted,
    required this.error,
    required this.canceled,
  });

  factory DvmScheduleCounts.fromMap(Map<String, dynamic> json) =>
      DvmScheduleCounts(
        queued: json['queued'] as int? ?? 0,
        posted: json['posted'] as int? ?? 0,
        error: json['error'] as int? ?? 0,
        canceled: json['canceled'] as int? ?? 0,
      );

  final int queued;
  final int posted;
  final int error;
  final int canceled;

  Map<String, dynamic> toMap() => {
        'queued': queued,
        'posted': posted,
        'error': error,
        'canceled': canceled,
      };
}

class DvmScheduleSupport {
  DvmScheduleSupport({
    required this.v,
    required this.policy,
    required this.state,
    this.prompt,
    this.invoice,
  });

  factory DvmScheduleSupport.fromMap(Map<String, dynamic> json) =>
      DvmScheduleSupport(
        v: json['v'] as int? ?? 1,
        policy: DvmSchedulePolicy.fromMap(
          json['policy'] as Map<String, dynamic>? ?? {},
        ),
        state: DvmScheduleSupportState.fromMap(
          json['state'] as Map<String, dynamic>? ?? {},
        ),
        prompt: json['prompt'],
        invoice: json['invoice'],
      );

  final int v;
  final DvmSchedulePolicy policy;
  final DvmScheduleSupportState state;
  final dynamic prompt;
  final dynamic invoice;

  Map<String, dynamic> toMap() => {
        'v': v,
        'policy': policy.toMap(),
        'state': state.toMap(),
        'prompt': prompt,
        'invoice': invoice,
      };
}

class DvmSchedulePolicy {
  DvmSchedulePolicy({
    required this.v,
    required this.horizonDays,
    required this.windowSchedules,
    required this.gatedFeatures,
    required this.cta,
    required this.payment,
  });

  factory DvmSchedulePolicy.fromMap(Map<String, dynamic> json) =>
      DvmSchedulePolicy(
        v: json['v'] as int? ?? 2,
        horizonDays: json['horizonDays'] as int? ?? 7,
        windowSchedules: json['windowSchedules'] as int? ?? 10,
        gatedFeatures: json['gatedFeatures'] != null
            ? List<String>.from(json['gatedFeatures'])
            : [],
        cta: DvmScheduleCta.fromMap(
          json['cta'] as Map<String, dynamic>? ?? {},
        ),
        payment: DvmSchedulePayment.fromMap(
          json['payment'] as Map<String, dynamic>? ?? {},
        ),
      );

  final int v;
  final int horizonDays;
  final int windowSchedules;
  final List<String> gatedFeatures;
  final DvmScheduleCta cta;
  final DvmSchedulePayment payment;

  Map<String, dynamic> toMap() => {
        'v': v,
        'horizonDays': horizonDays,
        'windowSchedules': windowSchedules,
        'gatedFeatures': gatedFeatures,
        'cta': cta.toMap(),
        'payment': payment.toMap(),
      };
}

class DvmScheduleCta {
  DvmScheduleCta({required this.lud16, required this.message});

  factory DvmScheduleCta.fromMap(Map<String, dynamic> json) => DvmScheduleCta(
        lud16: json['lud16'] as String? ?? '',
        message: json['message'] as String? ?? '',
      );

  final String lud16;
  final String message;

  Map<String, dynamic> toMap() => {'lud16': lud16, 'message': message};
}

class DvmSchedulePayment {
  DvmSchedulePayment({
    required this.mode,
    required this.invoiceSats,
    required this.minSats,
    required this.supporterDays,
    required this.invoiceTtlSec,
  });

  factory DvmSchedulePayment.fromMap(Map<String, dynamic> json) =>
      DvmSchedulePayment(
        mode: json['mode'] as String? ?? 'nwc',
        invoiceSats: json['invoiceSats'] as int? ?? 15000,
        minSats: json['minSats'] as int? ?? 0,
        supporterDays: json['supporterDays'] as int? ?? 100,
        invoiceTtlSec: json['invoiceTtlSec'] as int? ?? 3600,
      );

  final String mode;
  final int invoiceSats;
  final int minSats;
  final int supporterDays;
  final int invoiceTtlSec;

  Map<String, dynamic> toMap() => {
        'mode': mode,
        'invoiceSats': invoiceSats,
        'minSats': minSats,
        'supporterDays': supporterDays,
        'invoiceTtlSec': invoiceTtlSec,
      };
}

class DvmScheduleSupportState {
  DvmScheduleSupportState({
    required this.scheduleCount,
    required this.freeUntilCount,
    required this.nextPromptAtCount,
    required this.supporterUntil,
    required this.isSupporter,
    required this.isUnlocked,
  });

  factory DvmScheduleSupportState.fromMap(Map<String, dynamic> json) =>
      DvmScheduleSupportState(
        scheduleCount: json['scheduleCount'] as int? ?? 0,
        freeUntilCount: json['freeUntilCount'] as int? ?? 0,
        nextPromptAtCount: json['nextPromptAtCount'] as int? ?? 0,
        supporterUntil: json['supporterUntil'] as int? ?? 0,
        isSupporter: json['isSupporter'] as bool? ?? false,
        isUnlocked: json['isUnlocked'] as bool? ?? false,
      );

  final int scheduleCount;
  final int freeUntilCount;
  final int nextPromptAtCount;
  final int supporterUntil;
  final bool isSupporter;
  final bool isUnlocked;

  Map<String, dynamic> toMap() => {
        'scheduleCount': scheduleCount,
        'freeUntilCount': freeUntilCount,
        'nextPromptAtCount': nextPromptAtCount,
        'supporterUntil': supporterUntil,
        'isSupporter': isSupporter,
        'isUnlocked': isUnlocked,
      };
}

class DvmPendingPagesResult {
  DvmPendingPagesResult({
    required this.v,
    required this.rev,
    required this.page,
    required this.pending,
  });

  factory DvmPendingPagesResult.fromJson(String str) =>
      DvmPendingPagesResult.fromMap(jsonDecode(str) as Map<String, dynamic>);

  factory DvmPendingPagesResult.fromMap(Map<String, dynamic> json) =>
      DvmPendingPagesResult(
        v: json['v'] as int? ?? 1,
        rev: json['rev'] as int? ?? 0,
        page: json['page'] as int? ?? 0,
        pending: json['pending'] != null
            ? List<DvmPendingItem>.from(
                (json['pending'] as List).map(
                  (x) => DvmPendingItem.fromMap(x as Map<String, dynamic>),
                ),
              )
            : [],
      );

  final int v;
  final int rev;
  final int page;
  final List<DvmPendingItem> pending;

  Map<String, dynamic> toMap() => {
        'v': v,
        'rev': rev,
        'page': page,
        'pending': pending.map((x) => x.toMap()).toList(),
      };
}

class DvmPendingItem {
  DvmPendingItem({
    required this.jobType,
    required this.jobId,
    required this.status,
    required this.scheduledAt,
    this.updatedAt = 0,
    required this.noteId,
    required this.notePreview,
    this.noteBlob,
    required this.relays,
  });

  factory DvmPendingItem.fromMap(Map<String, dynamic> json) => DvmPendingItem(
        jobType: json['jobType'] as String? ?? 'note',
        jobId: json['jobId'] as String? ?? '',
        status: json['status'] as String? ?? '',
        scheduledAt: json['scheduledAt'] as int? ?? 0,
        updatedAt: json['updatedAt'] as int? ?? 0,
        noteId: json['noteId'] as String? ?? '',
        notePreview: DvmNotePreview.fromMap(
          json['notePreview'] as Map<String, dynamic>? ?? {},
        ),
        noteBlob: json['noteBlob'],
        relays: json['relays'] != null ? List<String>.from(json['relays']) : [],
      );

  final String jobType;
  final String jobId;
  final String status;
  final int scheduledAt;
  final int updatedAt;
  final String noteId;
  final DvmNotePreview notePreview;
  final dynamic noteBlob;
  final List<String> relays;

  DateTime get scheduledDateTime =>
      DateTime.fromMillisecondsSinceEpoch(scheduledAt * 1000);

  Event toPreviewEvent(String pubkey) {
    final event = Event.withoutSignature(
      pubkey: pubkey,
      kind: EventKind.TEXT_NOTE,
      tags: notePreview.tags,
      content: notePreview.content,
      createdAt: scheduledAt,
    );

    if (noteId.isNotEmpty) {
      event.id = noteId;
    }

    return event;
  }

  Map<String, dynamic> toMap() => {
        'jobType': jobType,
        'jobId': jobId,
        'status': status,
        'scheduledAt': scheduledAt,
        'updatedAt': updatedAt,
        'noteId': noteId,
        'notePreview': notePreview.toMap(),
        'noteBlob': noteBlob,
        'relays': relays,
      };
}

class DvmNotePreview {
  DvmNotePreview({required this.content, required this.tags});

  factory DvmNotePreview.fromMap(Map<String, dynamic> json) => DvmNotePreview(
        content: json['content'] as String? ?? '',
        tags: json['tags'] != null
            ? List<List<String>>.from(
                (json['tags'] as List).map(
                  (x) => List<String>.from(
                    (x as List).map((y) => y.toString()),
                  ),
                ),
              )
            : [],
      );

  final String content;
  final List<List<String>> tags;

  Map<String, dynamic> toMap() => {'content': content, 'tags': tags};
}
