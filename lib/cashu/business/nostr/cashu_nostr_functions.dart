import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:nostr_core_enhanced/cashu/business/wallet/cashu_manager.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_pending.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_spending_data.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_token_data.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_wallet.dart';
import 'package:nostr_core_enhanced/cashu/models/proof.dart';
import 'package:nostr_core_enhanced/core/nostr_core_repository.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/amber_event_signer.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/bip340_event_signer.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/event_signer.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/keychain.dart';
import 'package:nostr_core_enhanced/utils/utils.dart';

import '../../../nostr/filter.dart';
import '../../../nostr/utils.dart';
import '../../models/nutzap_information_event.dart';

class NostrCashuFunctions {
  static final NostrCashuFunctions shared = NostrCashuFunctions._internal();
  NostrCashuFunctions._internal();

  late NostrCore nc;
  late String pubkey;

  void setup(NostrCore nc, String pubkey) {
    this.nc = nc;
    this.pubkey = pubkey;
  }

  Future<void> initializeData({Function(String)? log}) async {
    log?.call('[Cashu - initializeData] starting');
    final initialData = await Future.wait([
      nc.db.getCashuTokensByFilter(pubkey: pubkey),
      nc.db.getCashuSpendingsByPubkey(pubkey),
    ]);
    final tokens = initialData[0] as List<CashuTokenData>;
    final spendings = initialData[1] as List<CashuSpendingData>;
    log?.call('[Cashu - initializeData] fetched tokens and spendings');
    final tokensMap = <String, Event>{};
    final spendingsMap = <String, Event>{};

    log?.call('[Cashu - initializeData] fetching events');
    await nc.doQuery(
      [
        Filter(
          kinds: [
            EventKind.CASHU_TOKEN,
          ],
          authors: [pubkey],
          since: tokens.isNotEmpty ? tokens.last.createdAt + 1 : null,
        ),
        Filter(
          kinds: [
            EventKind.CASHU_SPENDING,
          ],
          authors: [pubkey],
          since: spendings.isNotEmpty ? spendings.last.createdAt + 1 : null,
        ),
        Filter(
          kinds: [
            EventKind.CASHU_NUTZAP_INFORMATION,
          ],
          authors: [pubkey],
        ),
      ],
      [],
      timeOut: 2,
      eventCallBack: (e, r) {
        if (e.kind == EventKind.CASHU_TOKEN) {
          tokensMap[e.id] = e;
        }

        if (e.kind == EventKind.CASHU_SPENDING) {
          spendingsMap[e.id] = e;
        }
      },
    );
    log?.call('[Cashu - initializeData] fetched events');

    // broadcastDeletion(tokensMap.values.map((e) => e.id).toList());

    await handleEvents(
      tokensMap: tokensMap,
      savedTokens: tokens,
      spendingsMap: spendingsMap,
      log: log,
    );
  }

  Future<bool> deleteWallet() async {
    CashuWallet? wallet = await nc.db.getCashuWallet(pubkey);

    if (wallet != null) {
      final ev = await Event.genEvent(
        kind: EventKind.EVENT_DELETION,
        tags: [
          ['e', wallet.id]
        ],
        content: 'wallet',
        signer: nc.currentSigner,
      );

      logger.i(ev);

      if (ev != null) {
        final isSuccessful = await nc.sendEventAsync(
          event: ev,
          setProgress: false,
        );

        if (isSuccessful) {
          await nc.db.removeCashuWallet(pubkey);

          return true;
        }
      }
    }

    return false;
  }

  Future<void> syncMintTokens(String mintURL) async {
    final currentTokens =
        await nc.db.getCashuTokensByFilter(mintURL: mintURL, pubkey: pubkey);
    final latestTokenTime = currentTokens.isNotEmpty
        ? currentTokens.map((e) => e.createdAt).reduce((a, b) => a > b ? a : b)
        : null;

    final currentSpendings = await nc.db.getCashuSpendingsByPubkey(pubkey);
    final latestSpendingTime = currentSpendings.isNotEmpty
        ? currentSpendings
            .map((e) => e.createdAt)
            .reduce((a, b) => a > b ? a : b)
        : null;

    final tokensMap = <String, Event>{};
    final spendingsMap = <String, Event>{};

    await nc.doQuery(
      [
        Filter(
          kinds: [EventKind.CASHU_TOKEN],
          authors: [pubkey],
          since: latestTokenTime != null ? latestTokenTime + 1 : null,
        ),
        Filter(
          kinds: [EventKind.CASHU_SPENDING],
          authors: [pubkey],
          since: latestSpendingTime != null ? latestSpendingTime + 1 : null,
        ),
      ],
      [],
      eventCallBack: (e, r) {
        if (e.kind == EventKind.CASHU_TOKEN) {
          tokensMap[e.id] = e;
        } else if (e.kind == EventKind.CASHU_SPENDING) {
          spendingsMap[e.id] = e;
        }
      },
      timeOut: 5,
    );

    await handleEvents(
      tokensMap: tokensMap,
      savedTokens: await nc.db.getCashuTokensByFilter(pubkey: pubkey),
      spendingsMap: spendingsMap,
    );
  }

  Future<CashuWallet?> initializeWallet() async {
    // return null;
    CashuWallet? wallet = await nc.db.getCashuWallet(pubkey);

    int? walletCreatedAt = wallet?.createdAt;
    Event? walletEvent;
    await nc.doQuery(
      [
        Filter(
          kinds: [EventKind.CASHU_WALLET],
          authors: [pubkey],
          since: walletCreatedAt != null ? walletCreatedAt + 1 : null,
        ),
      ],
      [],
      eventCallBack: (e, r) {
        if (e.kind == EventKind.CASHU_WALLET) {
          if (walletCreatedAt == null || walletCreatedAt! < e.createdAt) {
            walletCreatedAt = e.createdAt;
            walletEvent = e;
          }
        }
      },
    );

    if (walletEvent != null) {
      wallet = await CashuWallet.fromEvent(walletEvent!, nc);
      if (wallet != null) {
        await nc.db.saveCashuWallet(wallet);
      }
    }

    return wallet;
  }

  Future<CashuWallet?> createWallet({
    required List<String> mints,
  }) async {
    final privkey = Keychain.generate().private;

    final signer = nc.currentSigner;
    if (signer == null) return null;

    final content = await signer.encrypt44(
      jsonEncode([
        ['privkey', privkey],
        ...mints.isNotEmpty
            ? mints.map((mint) => ['mint', mint])
            : defaultMints.map((mint) => ['mint', mint]),
      ]),
      pubkey,
    );

    if (content != null) {
      final ev = await Event.genEvent(
        kind: EventKind.CASHU_WALLET,
        tags: [],
        content: content,
        signer: nc.currentSigner,
      );

      if (ev != null) {
        final isSuccessful = await nc.sendEventAsync(
          event: ev,
          setProgress: false,
        );

        if (isSuccessful) {
          await nc.db.saveEvent(ev);

          final w = CashuWallet(
            id: ev.id,
            createdAt: ev.createdAt,
            pubkey: pubkey,
            signSecret: privkey,
            mints: mints.isNotEmpty ? mints : defaultMints,
          );

          setNutzapInformationEvent(w);

          return w;
        }
      }
    }

    return null;
  }

  Future<CashuWallet?> updateWallet({
    required List<String> mints,
    required String privkey,
  }) async {
    final signer = nc.currentSigner;
    if (signer == null) return null;

    final content = await signer.encrypt44(
      jsonEncode([
        ['privkey', privkey],
        ...mints.map((mint) => ['mint', mint]),
      ]),
      pubkey,
    );

    if (content != null) {
      final ev = await Event.genEvent(
        kind: EventKind.CASHU_WALLET,
        tags: [],
        content: content,
        signer: nc.currentSigner,
      );

      if (ev != null) {
        final isSuccessful = await nc.sendEventAsync(
          event: ev,
          setProgress: false,
        );

        if (isSuccessful) {
          await nc.db.saveEvent(ev);

          final w = CashuWallet(
            id: ev.id,
            createdAt: ev.createdAt,
            pubkey: pubkey,
            signSecret: privkey,
            mints: mints,
          );

          setNutzapInformationEvent(w);

          return w;
        }
      }
    }

    return null;
  }

  Future<void> setNutzapInformationEvent(CashuWallet wallet) async {
    final mints = CashuManager.shared.mints;
    final relays = (await nc.getSingleUserRelayList(pubkey))?.urls ?? [];

    final relayList = relays.isNotEmpty ? relays : DEFAULT_BOOTSTRAP_RELAYS;

    final ev = await Event.genEvent(
      kind: EventKind.CASHU_NUTZAP_INFORMATION,
      tags: [
        ['pubkey', Keychain.getPublicKey(wallet.signSecret)],
        ...wallet.mints.map((mint) => [
              'mint',
              mint,
              if (mints.containsKey(mint) &&
                  mints[mint]!.info != null &&
                  mints[mint]!.info!.units.isNotEmpty)
                ...mints[mint]!.info!.units,
            ]),
        ...relayList.map((url) => ['relay', url]),
      ],
      content: '',
      signer: nc.currentSigner,
    );

    if (ev != null) {
      final isSuccessful = await nc.sendEventAsync(
        event: ev,
        setProgress: false,
      );

      if (isSuccessful) {
        await nc.db.saveEvent(ev);
      }
    }
  }

  Future<NutzapInformationEvent?> fetchNutzapInformation(String pubkey) async {
    Event? nutzapEvent;
    await nc.doQuery(
      [
        Filter(
          kinds: [EventKind.CASHU_NUTZAP_INFORMATION],
          authors: [pubkey],
          limit: 1,
        ),
      ],
      [],
      eventCallBack: (e, r) {
        if (e.kind == EventKind.CASHU_NUTZAP_INFORMATION) {
          if (nutzapEvent == null || e.createdAt > nutzapEvent!.createdAt) {
            nutzapEvent = e;
          }
        }
      },
    );

    if (nutzapEvent != null) {
      return NutzapInformationEvent.fromEvent(nutzapEvent!);
    }
    return null;
  }

  static const _localTokenPrefix = 'local:';

  static bool _isPublished(String tokenId) =>
      !tokenId.startsWith(_localTokenPrefix);

  bool _isSigner(String owner) => nc.currentSigner?.getPublicKey() == owner;

  Future<bool> _publish(Event ev) async {
    await nc.db.replaceCashuTokens(pending: [CashuPendingRow.fromEvent(ev)]);
    return _sendPending(ev);
  }

  Future<bool> _sendPending(Event ev) async {
    final isSuccessful = await nc.sendEventAsync(
      event: ev,
      setProgress: false,
    );

    if (isSuccessful) {
      await nc.db.replaceCashuTokens(finishedPendingIds: [ev.id]);
    }

    return isSuccessful;
  }

  Future<bool> publishPending({bool signTokens = false}) async {
    final owner = pubkey;

    if (signTokens && _isSigner(owner)) {
      final tokens = await nc.db.getCashuTokensByFilter(pubkey: owner);
      for (final token in tokens.where((e) => !_isPublished(e.id))) {
        await publishToken(token);
      }
    }

    final rows = await nc.db.getCashuPending(owner, CashuPendingType.event);
    final results = await Future.wait(
      rows.map((row) => _sendPending(row.toEvent())),
    );
    return results.every((isSent) => isSent);
  }

  Future<CashuTokenData> saveToken({
    required String mintUrl,
    required String unit,
    required List<Proof> proofs,
    List<String> deletedTokenIds = const [],
    List<CashuPendingRow> pending = const [],
    List<String> finishedPendingIds = const [],
    String? owner,
  }) async {
    final tokenOwner = owner ?? pubkey;
    final token = CashuTokenData(
      id: '$_localTokenPrefix${uuid.v4()}',
      mintUrl: mintUrl,
      unit: unit,
      pubkey: tokenOwner,
      createdAt: currentUnixTimestampSeconds(),
      proofs: proofs,
      deletedTokensIds: await _publishedIds(deletedTokenIds, tokenOwner),
    );

    await nc.db.replaceCashuTokens(
      token: token,
      removedIds: deletedTokenIds,
      pending: pending,
      finishedPendingIds: finishedPendingIds,
    );

    return token;
  }

  Future<List<String>> _publishedIds(List<String> ids, String owner) async {
    if (ids.every(_isPublished)) return ids;

    final tokens = await nc.db.getCashuTokensByFilter(pubkey: owner);
    return {
      for (final id in ids)
        if (_isPublished(id))
          id
        else
          ...tokens
              .where((token) => token.id == id)
              .expand((token) => token.deletedTokensIds),
    }.toList();
  }

  Future<String> publishToken(CashuTokenData token) async {
    if (!_isSigner(token.pubkey)) return token.id;

    try {
      final signer = nc.currentSigner!;
      final content = await signer.encrypt44(
        jsonEncode({
          'mint': token.mintUrl,
          'unit': token.unit,
          'proofs': token.proofs.map((p) => p.toEventMapRaw()).toList(),
          if (token.deletedTokensIds.isNotEmpty) 'del': token.deletedTokensIds,
        }),
        token.pubkey,
      );
      if (content == null) return token.id;

      final ev = await Event.genEvent(
        kind: EventKind.CASHU_TOKEN,
        tags: [],
        content: content,
        signer: signer,
      );
      if (ev == null || ev.pubkey != token.pubkey) return token.id;

      final isCurrent = await nc.db.replaceCashuTokens(
        token: CashuTokenData(
          id: ev.id,
          mintUrl: token.mintUrl,
          unit: token.unit,
          pubkey: token.pubkey,
          createdAt: ev.createdAt,
          proofs: token.proofs,
          deletedTokensIds: token.deletedTokensIds,
        ),
        pending: [CashuPendingRow.fromEvent(ev)],
        onlyIfPresent: token.id,
      );
      if (!isCurrent) return token.id;

      await nc.db.saveEvent(ev);
      await _sendPending(ev);
      await broadcastDeletion(token.deletedTokensIds);
      return ev.id;
    } catch (e) {
      logger.e(() => '[Cashu - publishToken] ${e.runtimeType}');
      return token.id;
    }
  }

  Future<String?> sendTokenEvent({
    required String mintUrl,
    required String unit,
    required List<Proof> proofs,
    List<String> deletedTokenIds = const [],
  }) async {
    final token = await saveToken(
      mintUrl: mintUrl,
      unit: unit,
      proofs: proofs,
      deletedTokenIds: deletedTokenIds,
    );
    return publishToken(token);
  }

  Future<String?> sendTokenToPubkey({
    required String recipientPubkey,
    required String mintUrl,
    required String unit,
    required List<Proof> proofs,
  }) async {
    final contentMap = {
      'mint': mintUrl,
      'unit': unit,
      'proofs': proofs.map((p) => p.toEventMapRaw()).toList(),
    };

    final content = await nc.currentSigner!.encrypt44(
      jsonEncode(contentMap),
      recipientPubkey,
    );

    if (content != null) {
      final ev = await Event.genEvent(
        kind: EventKind.CASHU_TOKEN,
        tags: [
          ['p', recipientPubkey]
        ],
        content: content,
        signer: nc.currentSigner,
      );

      if (ev != null) {
        final isSuccessful = await nc.sendEventAsync(
          event: ev,
          setProgress: false,
        );

        if (isSuccessful) {
          // We don't save it to our own local token DB as it's for someone else,
          // but we might want to track it in history (handled by CashuManager)
          return ev.id;
        }
      }
    }
    return null;
  }

  Future<String?> sendNutzapEvent({
    required String recipientPubkey,
    required String mintUrl,
    required String unit,
    required List<Proof> proofs,
    required String content,
  }) async {
    final proofTags =
        proofs.map((p) => ['proof', jsonEncode(p.toEventMapRaw())]).toList();

    final tags = [
      ...proofTags,
      ['unit', unit],
      ['u', mintUrl],
      ['p', recipientPubkey],
    ];

    final ev = await Event.genEvent(
      kind: 9321,
      tags: tags,
      content: content,
      signer: nc.currentSigner,
    );

    if (ev == null) return null;

    await _publish(ev);
    return ev.id;
  }

  Future<bool> sendSpendingEvent({
    required int amount,
    required String unit,
    required Map<String, CashuTokenStatus> tokenStates,
    required CashuSpendingDirection direction,
    String? senderPubkey,
    String? owner,
  }) async {
    final signer = nc.currentSigner;
    if (signer == null || !_isSigner(owner ?? pubkey)) return false;

    final content = [
      ['amount', amount.toString()],
      ['unit', unit],
      [
        'direction',
        direction == CashuSpendingDirection.incoming ? 'in' : 'out'
      ],
    ];

    final tags = <List<String>>[];

    for (final entry in tokenStates.entries) {
      if (!_isPublished(entry.key)) continue;
      final t =['e', entry.key, '', entry.value.name];

      if (entry.value == CashuTokenStatus.redeemed) {
        tags.add(t);
      } else {
        content.add(t);
      }
    }

    if (senderPubkey != null) {
      tags.add(['p', senderPubkey]);
    }

    try {
      final contentJson = await signer.encrypt44(
        jsonEncode(content),
        signer.getPublicKey(),
      );
      if (contentJson == null) return false;

      final ev = await Event.genEvent(
        kind: EventKind.CASHU_SPENDING,
        tags: tags,
        content: contentJson,
        signer: signer,
      );
      if (ev == null) return false;

      await nc.db.saveEvent(ev);
      await nc.db.saveCashuSpending(
        CashuSpendingData.fromEventMap(content: content, event: ev, tags: tags),
      );
      return await _publish(ev);
    } catch (e) {
      logger.e(() => '[Cashu - sendSpendingEvent] ${e.runtimeType}');
      return false;
    }
  }

  Future<bool> broadcastDeletion(List<String> eventIds) async {
    if (eventIds.isEmpty) return true;

    final publishedIds = await _publishedIds(eventIds, pubkey);
    await nc.db.replaceCashuTokens(removedIds: eventIds);
    await nc.db.removeEvents(eventIds);
    if (publishedIds.isEmpty) return true;

    final ev = await Event.genEvent(
      kind: EventKind.EVENT_DELETION,
      tags: publishedIds.map((id) => ['e', id]).toList(),
      content: 'Consuming Cashu tokens',
      signer: nc.currentSigner,
    );

    return ev != null && await _publish(ev);
  }

  // Future<void> handleEvents({
  //   required Map<String, Event> tokensMap,
  //   required List<CashuTokenData> savedTokens,
  //   required Map<String, Event> spendingsMap,
  // }) async {
  //   final tokensData = await computeData(tokensMap.values.toList());

  //   if (tokensData.isNotEmpty) {
  //     final tokens = <CashuTokenData>[];

  //     for (final t in tokensData.entries) {
  //       final e = tokensMap[t.key]!;
  //       tokens.add(CashuTokenData.fromEventMap({
  //         ...jsonDecode(t.value),
  //         'id': e.id,
  //         'pubkey': e.pubkey,
  //         'created_at': e.createdAt,
  //       }));
  //     }

  //     final deletedTokens = [
  //       ...savedTokens.map(
  //         (e) => e.deletedTokensIds,
  //       ),
  //       ...tokens.map(
  //         (e) => e.deletedTokensIds,
  //       ),
  //     ]
  //         .expand(
  //           (element) => element,
  //         )
  //         .toSet()
  //         .toList();

  //     if (deletedTokens.isNotEmpty) {
  //       await nc.db.removeCashuTokens(deletedTokens);
  //     }

  //     // Filter out tokens that should be deleted
  //     final tokensToSave =
  //         tokens.where((t) => !deletedTokens.contains(t.id)).toList();

  //     if (tokensToSave.isNotEmpty) {
  //       await nc.db.saveCashuTokens(tokensToSave);
  //     }
  //   }

  //   final spendingsData = await computeData(spendingsMap.values.toList());

  //   if (spendingsData.isNotEmpty) {
  //     await nc.db.saveCashuSpendingList(
  //       spendingsData.entries
  //           .map(
  //             (e) => CashuSpendingData.fromEventMap(
  //               content: jsonDecode(e.value),
  //               event: spendingsMap[e.key]!,
  //               tags: spendingsMap[e.key]!.tags,
  //             ),
  //           )
  //           .toList(),
  //     );
  //   }
  // }

  Future<void> handleEvents({
    required Map<String, Event> tokensMap,
    required List<CashuTokenData> savedTokens,
    required Map<String, Event> spendingsMap,
    Function(String)? log,
  }) async {
    log?.call('[Cashu - handleEvents] handling tokens and spendings starting');
    final data = await Future.wait([
      computeData(tokensMap.values.toList()),
      computeData(spendingsMap.values.toList()),
    ]);

    final tokensData = data[0];
    final spendingsData = data[1];
    log?.call('[Cashu - handleEvents] handling tokens and spendings computed');

    if (tokensData.isNotEmpty) {
      final tokens = <CashuTokenData>[];
      final mints = <String>{};

      for (final t in tokensData.entries) {
        final e = tokensMap[t.key]!;
        final token = CashuTokenData.fromEventMap({
          ...jsonDecode(t.value),
          'id': e.id,
          'pubkey': e.pubkey,
          'created_at': e.createdAt,
        });

        tokens.add(token);
        mints.add(token.mintUrl);
      }

      if (mints.isNotEmpty) {
        final mintsFromDb = (await nc.db.loadMintsByPubkey(pubkey))
            .map((e) => e.mintURL)
            .toList();

        final unavailableMints =
            mints.where((element) => !mintsFromDb.contains(element)).toList();

        if (unavailableMints.isNotEmpty) {
          final mintsList =
              await CashuManager.shared.addMints(unavailableMints);

          if (mintsList.isNotEmpty) {
            await nc.db.saveMintsWithoutUpdate(mintsList);
          }
        }
      }

      final unsent = await nc.db.getCashuPending(
        pubkey,
        CashuPendingType.event,
      );

      final deletedTokens = [
        for (final ev in unsent.map((e) => e.toEvent()))
          if (ev.kind == EventKind.EVENT_DELETION)
            ev.tags.where((tag) => tag.length > 1).map((tag) => tag[1]),
        ...savedTokens.map(
          (e) => e.deletedTokensIds,
        ),
        ...tokens.map(
          (e) => e.deletedTokensIds,
        ),
      ]
          .expand(
            (element) => element,
          )
          .toSet()
          .toList();

      if (deletedTokens.isNotEmpty) {
        await nc.db.removeCashuTokens(deletedTokens);
      }

      // Filter out tokens that should be deleted
      final tokensToSave =
          tokens.where((t) => !deletedTokens.contains(t.id)).toList();

      if (tokensToSave.isNotEmpty) {
        await nc.db.saveCashuTokens(tokensToSave);
      }
    }

    if (spendingsData.isNotEmpty) {
      log?.call('[Cashu - handleEvents] saving spendings');
      await nc.db.saveCashuSpendingList(
        spendingsData.entries
            .map(
              (e) => CashuSpendingData.fromEventMap(
                content: jsonDecode(e.value),
                event: spendingsMap[e.key]!,
                tags: spendingsMap[e.key]!.tags,
              ),
            )
            .toList(),
      );
      log?.call('[Cashu - handleEvents] spendings saved');
    }
  }

  static Future<Map<String, String>> _handleEventsDecryptionInIsolate(
    Map<String, dynamic> params,
  ) async {
    final events = params['events'] as List<dynamic>;
    final signerData = params['signerData'] as Map<String, dynamic>;

    // Reconstruct events
    final eventsJson = events.map((json) => Event.fromJson(json)).toList();

    // Reconstruct signer (you'll need to adapt this based on your signer types)
    final signer = _reconstructSigner(signerData);

    if (signer == null) {
      return {};
    }

    return _handleDecryption(eventsJson, signer);
  }

  static Future<Map<String, String>> _handleDecryption(
    List<Event> events,
    EventSigner signer,
  ) async {
    final processedEvents = <String, String>{};

    final results = await Future.wait(events.map((event) async {
      final decryptedEvent = await signer.decrypt44(
        event.content,
        event.pubkey,
      );
      return {'id': event.id, 'decrypted': decryptedEvent};
    }));

    for (final res in results) {
      if (res['decrypted'] != null) {
        processedEvents[res['id'] as String] = res['decrypted'] as String;
      }
    }

    return processedEvents;
  }

  Future<Map<String, String>> computeData(
    List<Event> toBeProcessedEvents,
  ) async {
    try {
      if (toBeProcessedEvents.isEmpty) return {};

      final currentSigner = nc.currentSigner!;

      // AmberEventSigner uses platform channels, which cannot be used in a background isolate
      // created by compute() unless initialized, but Amber sdk doesn't support it yet easily.

      if (currentSigner is AmberEventSigner) {
        logger
            .i('[Cashu - computeData] bypassing compute for AmberEventSigner');
        return _handleDecryption(toBeProcessedEvents, currentSigner);
      }

      logger.i('[Cashu - computeData] using compute isolate for decryption');
      return await compute(
        _handleEventsDecryptionInIsolate,
        {
          'events': toBeProcessedEvents.map((e) => e.toJson()).toList(),
          'signerData': _getCurrentSignerData(),
        },
      );
    } catch (e) {
      if (kDebugMode) {
        print('======> ${e.toString()}');
      }
      return {};
    }
  }

  Map<String, dynamic> _getCurrentSignerData() {
    final currentSigner = nc.currentSigner!;
    return {
      'signerType': currentSigner.runtimeType.toString(),
      'publicKey': currentSigner.getPublicKey(),
      'privateKey': currentSigner is AmberEventSigner
          ? ''
          : (currentSigner as Bip340EventSigner).privateKey,
    };
  }

  static EventSigner? _reconstructSigner(Map<String, dynamic> signerData) {
    // Based on signerType, reconstruct the appropriate signer
    switch (signerData['signerType']) {
      case 'Bip340EventSigner':
        return Bip340EventSigner(
          signerData['privateKey'],
          signerData['publicKey'],
        );
      case 'AmberEventSigner':
        return AmberEventSigner(signerData['publicKey']);
      // Add other signer types as needed
      default:
        return null;
    }
  }
}
