// ignore_for_file: public_member_api_docs, sort_constructors_first, constant_identifier_names, avoid_print
// ignore_for_file: file_names

import 'dart:async';
import 'dart:convert';
import 'dart:core';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:nostr_core_enhanced/db/db_wrapper.dart';
import 'package:nostr_core_enhanced/db/nostr_cache_manager.dart';
import 'package:nostr_core_enhanced/models/models.dart';
import 'package:nostr_core_enhanced/models/tor_socket_reader.dart';
import 'package:nostr_core_enhanced/nostr/closed.dart';
import 'package:nostr_core_enhanced/nostr/event_signer/remote_event_signer.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/utils/regex.dart';
import 'package:nostr_core_enhanced/utils/utils.dart';
import 'package:uuid/uuid.dart';

import '../cache/remote_cache_service.dart';
import '../models/mute_list.dart';
import '../models/wot_models.dart';
import 'relay_event_parser.dart';

const Duration REFRESH_CONTACT_LIST_DURATION = Duration(days: 1);

const int DEFAULT_STREAM_IDLE_TIMEOUT = 5;

const int DEFAULT_BEST_RELAYS_MIN_COUNT = 2;

const int TIMER_TICKS = 10;

const int BATCH_SIZE = 100;

const Duration REFRESH_USER_RELAY_DURATION = Duration(minutes: 10);

const DEFAULT_BOOTSTRAP_RELAYS = <String>[
  "wss://relay.damus.io",
  'wss://nostr-01.yakihonne.com',
  'wss://nos.lol',
  'wss://indexer.coracle.social',
  'wss://purplepag.es',
];

const DEFAULT_DM_RELAYS = <String>[
  "wss://auth.nostr1.com",
  "wss://nostr-01.uid.ovh",
  'wss://relay.0xchat.com',
];

const DEFAULT_SEARCH_RELAYS = <String>[
  'wss://search.nos.today',
  'wss://relay.ditto.pub',
  'wss://nostr.polyserv.xyz',
];

const DEFAULT_TRENDING_RELAYS = <String>[
  'wss://pyramid.fiatjaf.com/popular',
  'wss://pyramid.fiatjaf.com/uppermost',
  'wss://spatia-arcana.com/lux',
  'wss://trending.relays.land',
];

const DEFAULT_SCHEDULE_DVM_PUBKEY =
    '9f543efb47f1c4812edb558da6e159f4fef89872c1f4510b38932ee0e17c37e4';

const DEFAULT_SCHEDULE_DVM_RELAYS = <String>[
  'wss://nostr-01.yakihonne.com',
  'wss://relay.damus.io',
  'wss://nos.lol',
  'wss://relay.primal.net',
];

const DEFAULT_SCHEDULE_DVM_MASTER_REQUEST = 'pidgeon-master-request';

const DEFAULT_SCHEDULE_DVM_MASTER_TAG = 'pidgeon-master-v3';

class NostrCore {
  late NostrDB db;
  late DbWrapper dbWrapper;
  late RemoteCacheService remoteCacheService;

  NostrCore({
    NostrDB? db,
    bool loadRemoteCache = true,
    bool loadCashu = false,
  }) {
    this.db = db ?? NostrDB();
    dbWrapper = DbWrapper(this.db);
    automaticFlush();

    if (loadRemoteCache) {
      initRemoteCache();
    }
  }

  EventSigner? currentSigner;

  Uuid uuid = const Uuid();

  NoticeCallBack? noticeCallBack;

  ConnectStatusCallBack? connectStatusCallBack;

  Map<String, WebSocket?> webSockets = {};

  Set<String> closedRelays = {};

  Map<String, int> connectStatus = {};

  Map<String, Requests> requestsMap = {};

  Map<String, Sends> sendsMap = {};

  Map<String, int> attempts = {};

  List<ConnectStatusCallBack> connectStatusListeners = [];

  // =====================================================================
  // MARK: Init remote cache
  // =====================================================================

  Future<void> initRemoteCache() async {
    await dotenv.load();
    final remoteCache = dotenv.env['REMOTE_CACHE']!;

    remoteCacheService = RemoteCacheService(cacheUrl: remoteCache);
  }
  // =====================================================================
  // MARK: SIGNER
  // =====================================================================

  bool _sweptOldEvents = false;

  void setSigner(EventSigner? signer) {
    currentSigner = signer;

    // Cache retention sweep, once per session. Runs here rather than at
    // db.init() because exempting the user's own events needs the signer's
    // pubkey. Fire-and-forget; sweepOldEvents swallows its own errors.
    if (!_sweptOldEvents && signer != null) {
      _sweptOldEvents = true;
      db.sweepOldEvents(exemptPubkey: signer.getPublicKey());
    }
  }

  // =====================================================================
  // MARK: Relay connectivity
  // =====================================================================

  @pragma('vm:entry-point')
  void relaysAutoReconnect() {
    for (final webSocketKey in webSockets.keys) {
      if (webSockets[webSocketKey] == null &&
          (attempts[webSocketKey] == null || attempts[webSocketKey]! <= 3)) {
        connect(webSocketKey);
      }
    }

    // Publishes are one-shot and their callers time out within seconds
    // (TIMER_TICKS * 500ms). Entries whose relays never replied OK used to
    // stay in sendsMap forever; sweep anything older than 2 minutes.
    final cutoff = DateTime.now().millisecondsSinceEpoch - 120000;
    sendsMap.removeWhere((_, sends) => sends.sendsTime < cutoff);
  }

  Timer? _flushPeriodicTimer;

  void automaticFlush() {
    _flushPeriodicTimer = Timer.periodic(Duration(seconds: 10), (_) {
      db.flushEventsSeenRelays(dbWrapper);
    });
  }

  bool _disposed = false;

  // Set when a relay sends an AUTH challenge, completed once our signed
  // AUTH event is acked. Lets connect() wait on the real handshake instead
  // of guessing a fixed delay.
  final Map<String, Future<void>> _pendingAuth = {};

  bool Function(String relay)? authPolicy;

  void Function(String relay)? authChallengeCallBack;

  void Function(String requestId, String relay, String message)?
  closedCallBack;

  final Expando<bool> _closedOnPurpose = Expando();

  bool _isReplaced(WebSocket socket, String relay) =>
      _closedOnPurpose[socket] == true && webSockets.containsKey(relay);

  final Map<String, String> _authChallenges = {};
  final Map<String, Future<bool>> _authAttempts = {};

  bool hasAuthChallenge(String relay) => _authChallenges.containsKey(relay);

  Future<bool> authenticate(String relay) {
    final challenge = _authChallenges[relay];
    if (challenge == null) {
      return Future.value(false);
    }
    final running = _authAttempts[relay];
    if (running != null) {
      return running;
    }
    late final Future<bool> attempt;
    attempt = _authenticateRelay(challenge, relay)
        .catchError((_) => false)
        .then((accepted) {
          if (!accepted && identical(_authAttempts[relay], attempt)) {
            _authAttempts.remove(relay);
          }
          return accepted;
        });
    _authAttempts[relay] = attempt;
    return attempt;
  }

  void _clearAuth(String relay) {
    _authChallenges.remove(relay);
    _authAttempts.remove(relay);
  }

  /// Releases this instance's sockets and timers. The database is NOT
  /// closed — it may be shared with other NostrCore instances (the app
  /// passes `nc.db` into secondary cores). Buffered events are flushed
  /// into it before the sockets go down.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _flushPeriodicTimer?.cancel();
    dbWrapper.dispose();
    await db.flushEventsSeenRelays(dbWrapper);
    // closeConnect marks each relay closed, so _onDisconnected won't
    // schedule reconnects for the dying sockets.
    await closeConnect(List.of(webSockets.keys));
    requestsMap.clear();
    sendsMap.clear();
    connectStatusListeners.clear();
  }

  Future<void> forceReconnect() async {
    remoteCacheService.reconnect();

    final nostrConnectRelays = List<String>.from(
      relays()..remove(remoteSignerRelays.first),
    );

    await closeConnect(nostrConnectRelays);

    await Future.wait(nostrConnectRelays.map((e) => connect(e)).toList());
  }

  void _setConnectStatus(String relay, int status) {
    connectStatus[relay] = status;
    connectStatusCallBack?.call(relay, status);
    for (var callBack in connectStatusListeners) {
      callBack(relay, status);
    }
  }

  void addConnectStatusListener(ConnectStatusCallBack callBack) {
    if (!connectStatusListeners.contains(callBack)) {
      connectStatusListeners.add(callBack);
    }
  }

  void removeConnectStatusListener(ConnectStatusCallBack callBack) {
    if (connectStatusListeners.contains(callBack)) {
      connectStatusListeners.remove(callBack);
    }
  }

  bool isWebSocketOpen(String url) {
    WebSocket? webSocket = webSockets[url];
    return webSocket != null && webSocket.closeCode == null;
  }

  List<String> relays() {
    return webSockets.keys.toList();
  }

  List<String> activeRelays() {
    return webSockets.keys.where((key) => webSockets[key] != null).toList();
  }

  List<String> currentUserActiveRelays(List<String> rs) {
    final keys = webSockets.keys
        .where((key) => rs.contains(key) && webSockets[key] != null)
        .toList();

    return keys.map((e) => Relay.clean(e)!).toList();
  }

  List<String> missingRelays(List<String> currentRelays) {
    return currentRelays
        .where((element) => !relays().contains(element))
        .toList();
  }

  Future<void> connect(
    String r, {
    bool? fromIdleState,
    bool? waitForAuth,
    Duration? connectTimeout,
  }) async {
    if (_disposed) return;
    try {
      WebSocket? socket;

      if (fromIdleState == null) {
        if ((connectStatus[r] == 0 && webSockets[r] != null) ||
            connectStatus[r] == 1 && webSockets[r] != null) {
          return;
        }

        if (webSockets.containsKey(r) && webSockets[r] != null) {
          socket = webSockets[r]!;
          _setConnectStatus(r, socket.readyState);
          printLog('status =  ${connectStatus[r]}');
          if (connectStatus[r] != 3) {
            return;
          }
        }
      }

      attempts[r] = (attempts[r] ?? 0) + 1;
      closedRelays.remove(r);
      _clearAuth(r);
      webSockets[r] = null;
      socket = await _connectWs(r, timeout: connectTimeout);

      if (socket != null) {
        final opened = socket;
        void disconnected() {
          if (!_isReplaced(opened, r)) {
            _onDisconnected(r);
          }
        }

        socket.done
            .then((dynamic _) => disconnected())
            .catchError((_) => disconnected());
        _listenEvent(socket, r);
        webSockets[r] = socket;
        printLog('$r socket connection initialized');
        // Reset so attempts counts consecutive failures only; otherwise a
        // relay that reconnected successfully a few times permanently falls
        // out of relaysAutoReconnect's `attempts <= 3` check.
        attempts.remove(r);
        _setConnectStatus(r, 1);
        if (waitForAuth != null) {
          await Future.delayed(const Duration(milliseconds: 300));
          final pending = _pendingAuth.remove(r);
          if (pending != null) {
            await pending.timeout(const Duration(seconds: 2), onTimeout: () {});
          }
        }
      } else {
        webSockets[r] = socket;
      }
    } catch (_) {}
  }

  Future<void> connectRelays(
    List<String> relays, {
    bool? fromIdleState,
    bool? waitForAuth,
    Duration? connectTimeout,
  }) async {
    final rs = relays.where((r) {
      final relay = Relay.clean(r);
      return relay != null && !this.relays().contains(relay);
    }).toList();

    await Future.wait(
      rs
          .map(
            (e) => connect(
              e,
              fromIdleState: fromIdleState,
              waitForAuth: waitForAuth,
              connectTimeout: connectTimeout,
            ),
          )
          .toList(),
    );
  }

  Future<void> connectNonConnectedRelays(
    Set<String> relays, {
    Duration? connectTimeout,
  }) async {
    final rs = relays.where((r) {
      final relay = Relay.clean(r);
      return relay != null &&
          !this.relays().contains(relay) &&
          (webSockets[relay] == null || connectStatus[relay] != 1);
    }).toList();

    await Future.wait(
      rs.map((e) => connect(e, connectTimeout: connectTimeout)).toList(),
    );
  }

  Future closeConnect(List<String> relays) async {
    final closes = <Future>[];

    for (final relay in relays) {
      if (webSockets.containsKey(relay)) {
        attempts.remove(relay);
        connectStatus.remove(relay);
        closedRelays.add(relay);
        _clearAuth(relay);
        final socket = webSockets.remove(relay);
        if (socket != null) {
          _closedOnPurpose[socket] = true;
          closes.add(socket.close());
        }
      }
    }

    await Future.wait(closes);
  }

  // =====================================================================
  // MARK: QUERIES AND SUBSCRIPTIONS
  // =====================================================================

  Timer? setTimerAndApply({
    required Timer? timer,
    required int timeOut,
    required bool shouldClose,
    required Function() onClose,
  }) {
    if (timer != null) {
      timer.cancel();
    }

    if (shouldClose) {
      onClose.call();
      return null;
    } else {
      return Timer(Duration(seconds: timeOut), onClose);
    }
  }

  Future<String> doQuery(
    List<Filter> filters,
    List<String> relays, {
    int timeOut = 5,
    bool includeExpired = true,
    EventsSource source = EventsSource.cacheFirst,
    void Function()? onFinished,
    void Function(Event, String)? eventCallBack,
    void Function(String, OKEvent, String, List<String>)? eoseCallBack,
    int? startingTimeout,
    Duration? connectTimeout,
  }) async {
    final completer = Completer<String>();
    Timer? timer;
    String id = '';

    // Filters actually sent to relays: cacheFirst substitutes copies with a
    // bumped `since`, so the caller's Filter objects are never mutated.
    var relayFilters = filters;

    if (source != EventsSource.relays) {
      final List<Event> events;

      if (source == EventsSource.cacheFirst) {
        final result = await _loadCacheAndBumpSince(
          filters,
          relays,
          includeExpired: includeExpired,
        );
        events = result.events;
        relayFilters = result.relayFilters;
      } else {
        events = await dbWrapper.loadEvents(
          filters: filters,
          relays: relays,
          db: db,
          includeExpired: includeExpired,
        );
      }

      for (final e in events) {
        eventCallBack?.call(e, '');
      }

      if (source == EventsSource.cache) {
        completer.complete('');
      }
    }

    if (source != EventsSource.cache) {
      final nonConnectedRelays = <String>[];

      if (relays.isNotEmpty) {
        nonConnectedRelays.addAll(getNonConnectedRelays(relays));

        if (nonConnectedRelays.isNotEmpty) {
          await connectNonConnectedRelays(
            nonConnectedRelays.toSet(),
            connectTimeout: connectTimeout,
          );
        }
      }

      void finish({bool closeAdHocRelays = false}) {
        if (completer.isCompleted) return;
        closeRequests(<String>[id]);
        completer.complete(id);
        db.flushEventsSeenRelays(dbWrapper);
        if (closeAdHocRelays && nonConnectedRelays.isNotEmpty) {
          closeConnect(nonConnectedRelays);
        }
      }

      id = addSubscription(
        relayFilters,
        relays,
        onConnectionStatus: (status) {
          if (!status) finish();
        },
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {
          closeSubscription(requestId, relay);

          timer = setTimerAndApply(
            timer: timer,
            timeOut: timeOut,
            shouldClose: unCompletedRelays.isEmpty,
            onClose: finish,
          );

          if (eoseCallBack != null) {
            eoseCallBack.call(requestId, ok, relay, unCompletedRelays);
          }
        },
        eventCallBack: (event, relay) {
          if (!includeExpired && event.hasExpired()) {
            return;
          }

          dbWrapper.markEvent(event, relay);
          eventCallBack?.call(event, relay);
        },
      );

      // Relays that never answer used to hang the query until the
      // timeOut + 10 fallback below (15s by default); the first EOSE
      // replaces this timer with the rolling per-EOSE one.
      timer?.cancel();
      timer = Timer(
        Duration(seconds: timeOut),
        () => finish(closeAdHocRelays: true),
      );

      // Fallback timeout to ensure completion
      Timer(
        Duration(seconds: timeOut + 10),
        () => finish(closeAdHocRelays: true),
      );

      if (startingTimeout != null) {
        timer = setTimerAndApply(
          timer: timer,
          timeOut: startingTimeout,
          shouldClose: false,
          onClose: () => finish(closeAdHocRelays: true),
        );
      }
    }

    return completer.future;
  }

  /// cacheFirst support: load cached events per filter and build the relay
  /// filters with `since` bumped past each filter's own cached data — one
  /// filter's warm cache must not bump another filter's `since` past events
  /// it never cached. The bump is inclusive (no +1): an uncached event in
  /// the same second as the newest cached one is re-sent rather than lost;
  /// duplicates are already the norm since every relay re-sends the same
  /// event. Callers' Filter objects are never mutated.
  Future<({List<Event> events, List<Filter> relayFilters})>
  _loadCacheAndBumpSince(
    List<Filter> filters,
    List<String> relays, {
    bool includeExpired = true,
  }) async {
    final perFilter = await Future.wait(
      filters.map(
        (f) => dbWrapper.loadEvents(
          filters: [f],
          relays: relays,
          db: db,
          includeExpired: includeExpired,
        ),
      ),
    );

    final relayFilters = <Filter>[];
    for (var i = 0; i < filters.length; i++) {
      final cached = perFilter[i];
      final limit = filters[i].limit;
      // Only bump when the cache plausibly satisfied the query: a partial
      // hit (fewer rows than the filter's limit) means holes below the
      // newest cached event, and bumping `since` would hide them from
      // relays forever. Filters without a limit give no completeness
      // signal, so they keep the bump (delta-sync) behavior.
      final cacheComplete = limit == null || cached.length >= limit;
      // Results are createdAt-descending, so first is the newest.
      final newest = cached.isEmpty ? 0 : cached.first.createdAt;
      relayFilters.add(
        cacheComplete && newest > (filters[i].since ?? 0)
            ? filters[i].copyWithSince(newest)
            : filters[i],
      );
    }

    return (
      events: [for (final evs in perFilter) ...evs],
      relayFilters: relayFilters,
    );
  }

  List<String> getNonConnectedRelays(List<String> relays) {
    final currentActiveRelays = activeRelays();
    return relays.where((r) => !currentActiveRelays.contains(r)).toList();
  }

  Future<String> doSubscribe(
    List<Filter> filters,
    List<String> relays, {
    EventsSource source = EventsSource.cacheFirst,
    void Function(Event, String)? eventCallBack,
    void Function(String, OKEvent, String, List<String>)? eoseCallBack,
  }) async {
    Timer? timer = Timer(Duration(seconds: 5), () {});

    var relayFilters = filters;

    if (source != EventsSource.relays) {
      final List<Event> events;

      if (source == EventsSource.cacheFirst) {
        final result = await _loadCacheAndBumpSince(filters, relays);
        events = result.events;
        relayFilters = result.relayFilters;
      } else {
        events = await dbWrapper.loadEvents(
          filters: filters,
          relays: relays,
          db: db,
        );
      }

      for (final e in events) {
        eventCallBack?.call(e, '');
      }

      if (source == EventsSource.cache) {
        return '';
      }
    }

    if (source != EventsSource.cache) {
      return addSubscription(
        relayFilters,
        relays,
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {
          eoseCallBack?.call(requestId, ok, relay, unCompletedRelays);

          timer = setTimerAndApply(
            timer: timer,
            timeOut: 5,
            shouldClose: unCompletedRelays.isEmpty,
            onClose: () {
              db.flushEventsSeenRelays(dbWrapper);
            },
          );
        },
        eventCallBack: (event, relay) {
          dbWrapper.markEvent(event, relay);
          eventCallBack?.call(event, relay);
        },
      );
    }

    return '';
  }

  String addSubscription(
    List<Filter> filters,
    List<String> relays, {
    EventCallBack? eventCallBack,
    EOSECallBack? eoseCallBack,
    Function(bool)? onConnectionStatus,
    bool removeRemoteSignerRelay = true,
  }) {
    Map<String, List<Filter>> result = {};

    final webSocketRelays = this.relays();

    for (var relay in webSocketRelays) {
      if (removeRemoteSignerRelay) {
        if (relay == remoteSignerRelays.first) {
          continue;
        }
      }

      if (relays.isNotEmpty && relays.contains(relay) || relays.isEmpty) {
        if (webSockets[relay] != null) {
          result[relay] = filters;
        }
      }
    }

    return addSubscriptions(
      result,
      eventCallBack: eventCallBack,
      eoseCallBack: eoseCallBack,
      onConnectionStatus: onConnectionStatus,
    );
  }

  String addSubscriptions(
    Map<String, List<Filter>> filters, {
    EventCallBack? eventCallBack,
    EOSECallBack? eoseCallBack,
    Function(bool)? onConnectionStatus,
  }) {
    String requestsId = generate64RandomHexChars();

    Requests requests = Requests(
      requestsId,
      filters.keys.toList(),
      DateTime.now().millisecondsSinceEpoch,
      {},
      eventCallBack,
      eoseCallBack,
    );

    bool status = false;

    for (String relay in filters.keys) {
      Request requestWithFilter = Request(
        generate64RandomHexChars(),
        filters[relay]!,
      );

      String subscriptionString = requestWithFilter.serialize();

      requests.subscriptions[relay] = requestWithFilter.subscriptionId;

      requestsMap[requestWithFilter.subscriptionId + relay] = requests;

      _send(subscriptionString, chosenRelays: [relay]);

      if (!status) {
        status = connectStatus[relay] == 1;
      }
    }

    onConnectionStatus?.call(status);
    return requestsId;
  }

  closeSubscriptions(String subscriptionId) {
    if (subscriptionId.isEmpty) {
      return;
    }

    for (var relay in relays()) {
      _send(Close(subscriptionId).serialize(), chosenRelays: [relay]);
      printLog('close $subscriptionId');
    }

    // Remove by prefix (keys are subscriptionId + relay, and ids are 64
    // random hex chars). This also clears entries for relays that have
    // disconnected since the subscription was opened — those entries, and
    // the callbacks they capture, used to leak forever.
    requestsMap.removeWhere((key, _) => key.startsWith(subscriptionId));
  }

  closeSubscription(String subscriptionId, String relay) {
    if (subscriptionId.isNotEmpty) {
      String close = Close(subscriptionId).serialize();
      _send(close, chosenRelays: [relay]);
      requestsMap.remove(subscriptionId + relay);
      printLog('close $subscriptionId');
    }
  }

  Future closeRequests(List<String> requestsIds) async {
    // Collect first: the same Requests object sits under one key per relay.
    final toClose = <Requests>{};

    for (var requests in requestsMap.values) {
      if (requestsIds.contains(requests.requestId)) {
        toClose.add(requests);
      }
    }

    for (var requests in toClose) {
      // Close against the request's own relay list, not the currently
      // connected ones — entries for since-disconnected relays used to be
      // skipped here and leak.
      requests.subscriptions.forEach((relay, subscriptionId) {
        _send(Close(subscriptionId).serialize(), chosenRelays: [relay]);
        printLog('close $subscriptionId');
      });

      requestsMap.removeWhere((_, v) => identical(v, requests));
    }
  }

  // =====================================================================
  // MARK: EVENT PUBLISH
  // =====================================================================

  Future<bool> publish(
    Event event,
    List<String> relays, {
    Function(List<String>, List<String>)? onProgress,
  }) {
    final completer = Completer<bool>();

    sendEvent(
      event,
      relays,
      sendCallBack: (ok, relay, unCompletedRelays) {
        onProgress?.call(relays, unCompletedRelays);

        if (ok.status && !completer.isCompleted) {
          completer.complete(true);
        }
      },
    );

    return completer.future.timeout(
      const Duration(milliseconds: TIMER_TICKS * 500),
      onTimeout: () => false,
    );
  }

  Future<bool> sendEventAsync({
    required Event event,
    required bool setProgress,
    List<String>? relays,
    int? timeout,
  }) async {
    final completer = Completer<bool>();

    sendEvent(
      event,
      relays ?? [],
      sendCallBack: (ok, relay, unCompletedRelays) {
        if (ok.status && !completer.isCompleted) {
          completer.complete(true);
        }
      },
    );

    // timeout is in 500ms ticks, kept for callers of the old polling loop.
    return completer.future.timeout(
      Duration(milliseconds: (timeout ?? TIMER_TICKS) * 500),
      onTimeout: () => false,
    );
  }

  void sendEvent(
    Event event,
    List<String> selectedRelays, {
    OKCallBack? sendCallBack,
    bool isAuth = false,
    bool removeRemoteSignerRelay = true,
  }) {
    List<String> toBeSentRelay = selectedRelays;

    if (removeRemoteSignerRelay &&
        selectedRelays.contains(remoteSignerRelays.first)) {
      toBeSentRelay = List<String>.from(selectedRelays)
        ..remove(remoteSignerRelays.first);

      if (selectedRelays.isEmpty) {
        toBeSentRelay = List.from(relays())..remove(remoteSignerRelays.first);
      }
    } else {
      toBeSentRelay = selectedRelays.isEmpty ? relays() : selectedRelays;
    }

    Sends sends = Sends(
      generate64RandomHexChars(),
      toBeSentRelay,
      DateTime.now().millisecondsSinceEpoch,
      event.id,
      sendCallBack,
    );

    sendsMap[event.id] = sends;

    _send(
      isAuth ? event.serializeAuth() : event.serialize(),
      chosenRelays: selectedRelays.isNotEmpty ? selectedRelays : null,
    );
  }

  void _send(String data, {List<String>? chosenRelays}) {
    try {
      if (chosenRelays != null) {
        for (final relay in chosenRelays) {
          if (webSockets.containsKey(relay)) {
            var socket = webSockets[relay];
            if (connectStatus[relay] == 1 && socket != null) {
              socket.add(data);
            }
          }
        }
      } else {
        webSockets.forEach((url, socket) {
          if (connectStatus[url] == 1 && socket != null) {
            socket.add(data);
          }
        });
      }
    } catch (_) {}
  }

  // =====================================================================
  // MARK: MESSAGES AND EVENTS HANDLING
  // =====================================================================

  Future<bool> _authenticateRelay(String message, String relay) async {
    if (!(currentSigner?.canSign() ?? false)) return false;
    final dm = jsonDecode(message);
    if (dm is! List || dm.length < 2) return false;

    final ev = await Event.genEvent(
      kind: EventKind.AUTHENTICATION,
      tags: [
        ['relay', Relay.clean(relay) ?? relay],
        ['challenge', dm[1]],
      ],
      content: '',
      signer: currentSigner,
    );

    if (ev == null) return false;

    final completer = Completer<bool>();
    sendEvent(
      ev,
      [relay],
      isAuth: true,
      sendCallBack: (ok, relay, unCompletedRelays) {
        if (!completer.isCompleted) completer.complete(ok.status);
      },
    );

    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => false,
    );
  }

  late final RelayEventParser _eventParser = RelayEventParser(
    onMessage: _dispatchParsedMessage,
    onUnparsable: (message, relay) =>
        printLog('Received message not supported: $message'),
  );

  void _handleMessage(String message, String relay) {
    // Every frame (EVENT/EOSE/NOTICE/OK/AUTH) is batched onto the parser
    // isolate, in wire order, to keep jsonDecode + Event construction off
    // the UI isolate. Dispatch below preserves relay wire order — EOSE must
    // never run before the EVENTs that preceded it, or its subscription
    // cleanup would drop them.
    _eventParser.add(message, relay);
  }

  void _dispatchParsedMessage(Message m, String raw, String relay) {
    switch (m.type) {
      case 'EVENT':
        _handleEvent(m.message, relay);
        break;
      case 'EOSE':
        _handleEOSE(m.message, relay);
        break;
      case 'NOTICE':
        _handleNotice(m.message, relay);
        break;
      case 'OK':
        _handleOk(raw, relay);
        break;
      case 'AUTH':
        _authChallenges[relay] = raw;
        _authAttempts.remove(relay);
        if (authPolicy?.call(relay) ?? true) {
          _pendingAuth[relay] = authenticate(relay).then<void>((_) {});
        }
        authChallengeCallBack?.call(relay);
        break;
      case 'CLOSED':
        _handleClosed(m.message, relay);
        break;
      case 'COUNT':
        _handleCount(m.message, relay);
        break;

      default:
        printLog('Received message not supported: $raw');
        break;
    }
  }

  void _handleEvent(Event event, String relay) {
    String? subscriptionId = event.subscriptionId;
    if (subscriptionId != null) {
      String requestsMapKey = subscriptionId + relay;

      if (subscriptionId.isNotEmpty &&
          requestsMap.containsKey(requestsMapKey)) {
        EventCallBack? callBack = requestsMap[requestsMapKey]?.eventCallBack;
        if (callBack != null) {
          callBack(event, relay);
        }
      }
    }
  }

  void _handleEOSE(String eose, String relay) {
    printLog('receive EOSE: $eose in $relay');
    String subscriptionId = jsonDecode(eose)[0];
    String requestsMapKey = subscriptionId + relay;
    if (subscriptionId.isNotEmpty && requestsMap.containsKey(requestsMapKey)) {
      var relays = requestsMap[requestsMapKey]!.relays;
      relays.remove(relay);
      EOSECallBack? callBack = requestsMap[requestsMapKey]!.eoseCallBack;
      OKEvent ok = OKEvent(subscriptionId, true, '');

      if (callBack != null) callBack(subscriptionId, ok, relay, relays);
    }
  }

  final Map<String, Completer<int?>> _counts = {};

  Future<int?> countEvents(
    List<Filter> filters,
    String relay, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final request = Request(generate64RandomHexChars(), filters);
    final key = request.subscriptionId + relay;
    final completer = Completer<int?>();
    _counts[key] = completer;
    final frame = jsonDecode(request.serialize()) as List;
    _send(jsonEncode(['COUNT', ...frame.skip(1)]), chosenRelays: [relay]);
    final count = await completer.future.timeout(
      timeout,
      onTimeout: () => null,
    );
    _counts.remove(key);
    return count;
  }

  void _handleCount(String message, String relay) {
    final data = jsonDecode(message) as List;
    if (data.length < 2 || data[1] is! Map) return;
    final count = (data[1] as Map)['count'];
    final completer = _counts['${data[0]}$relay'];
    if (completer != null && !completer.isCompleted) {
      completer.complete(count is int ? count : null);
    }
  }

  void _handleClosed(Closed closed, String relay) {
    final count = _counts[closed.subscriptionId + relay];
    if (count != null && !count.isCompleted) {
      count.complete(null);
      return;
    }
    final requests = requestsMap[closed.subscriptionId + relay];
    if (requests != null) {
      closedCallBack?.call(requests.requestId, relay, closed.message ?? '');
    }
  }

  void _handleNotice(String notice, String relay) {
    printLog('receive notice <$relay>: $notice');
    String n = jsonDecode(notice)[0];
    noticeCallBack?.call(n, relay);
  }

  void _handleOk(String message, String relay) {
    OKEvent? ok = Nip20.getOk(message);
    if (ok != null && sendsMap.containsKey(ok.eventId)) {
      if (sendsMap[ok.eventId]!.okCallBack != null) {
        List<String> relays = List.from(sendsMap[ok.eventId]!.relays)
          ..remove(relay);

        sendsMap[ok.eventId]!.relays = relays;
        sendsMap[ok.eventId]!.okCallBack!(ok, relay, relays);
        if (relays.isEmpty) sendsMap.remove(ok.eventId);
        if (ok.message == "restricted: user unauthorized") {
          closeConnect([relay]);
        }
      }
    }
  }

  void _listenEvent(WebSocket socket, String relay) {
    try {
      socket.listen(
        (message) {
          if (message is! String) {
            printLog('receive invalid message $message in $relay');
            return;
          }

          _handleMessage(message, relay);
        },
        onDone: () {
          printLog('connect aborted');
          if (_isReplaced(socket, relay)) return;
          _setConnectStatus(relay, 3);
          if (!closedRelays.contains(relay)) {
            connect(relay);
          }
        },
        onError: (e) {
          printLog('Server error: $e');
          if (_isReplaced(socket, relay)) return;
          _setConnectStatus(relay, 3);
          connect(relay);
        },
      );
    } catch (_) {}
  }

  Future<WebSocket?> _connectWs(String relay, {Duration? timeout}) async {
    try {
      _setConnectStatus(relay, 0);

      final uri = Uri.parse(relay);
      final isOnionRelay = uri.host.endsWith('.onion');

      if (isOnionRelay) {
        // Use SOCKS5 proxy for Tor (not HTTP PROXY)
        return _connectTorSocket(uri);
      } else {
        // Regular WebSocket connection for non-onion relays
        return await WebSocket.connect(
          relay,
        ).timeout(timeout ?? const Duration(seconds: 5));
      }
    } catch (e) {
      _setConnectStatus(relay, 3);
      printLog('Error connecting to $relay: $e');
      return null;
    }
  }

  Future<WebSocket?> _connectTorSocket(Uri uri) async {
    printLog('Connecting to onion relay through Tor SOCKS5: ${uri.toString()}');

    final host = uri.host;
    final port = uri.port;
    final path = uri.path.isEmpty ? '/' : uri.path;

    Socket? socket;
    TorByteStream? byteStream;

    try {
      socket = await Socket.connect(
        '127.0.0.1',
        9050,
        timeout: Duration(seconds: 10),
      );
      printLog(
        'Connected to Tor proxy: ${socket.remoteAddress}:${socket.remotePort}',
      );

      byteStream = TorByteStream(socket);

      // === SOCKS5 HANDSHAKE ===
      socket.add([0x05, 0x01, 0x00]);
      await socket.flush();
      final greeting = await byteStream.read(2);
      if (greeting[0] != 0x05 || greeting[1] != 0x00) {
        throw Exception('SOCKS5 auth failed');
      }

      final hostBytes = utf8.encode(host);
      final connectRequest = Uint8List.fromList([
        0x05,
        0x01,
        0x00,
        0x03,
        hostBytes.length,
        ...hostBytes,
        (port >> 8) & 0xFF,
        port & 0xFF,
      ]);
      socket.add(connectRequest);
      await socket.flush();

      final header = await byteStream.read(4);
      if (header[0] != 0x05 || header[1] != 0x00) {
        return null;
      }

      final atyp = header[3];
      switch (atyp) {
        case 0x01:
          await byteStream.read(6);
          break;
        case 0x03:
          final len = (await byteStream.read(1))[0];
          await byteStream.read(len + 2);
          break;
        case 0x04:
          await byteStream.read(18);
          break;
        default:
          return null;
      }

      printLog('SOCKS5 handshake complete!');

      // === WEBSOCKET UPGRADE ===
      final key = _generateWebSocketKey();
      final upgrade = [
        'GET $path HTTP/1.1',
        'Host: $host:$port',
        'Upgrade: websocket',
        'Connection: Upgrade',
        'Sec-WebSocket-Key: $key',
        'Sec-WebSocket-Version: 13',
        '\r\n',
      ].join('\r\n');

      socket.add(utf8.encode(upgrade));
      await socket.flush();

      // Read HTTP response
      final responseBuffer = <int>[];
      while (!String.fromCharCodes(responseBuffer).contains('\r\n\r\n')) {
        final byte = await byteStream.read(1);
        responseBuffer.add(byte[0]);
      }

      final response = String.fromCharCodes(responseBuffer);
      printLog('HTTP response received: $response');

      if (!response.contains('101 Switching Protocols')) {
        throw Exception('WebSocket upgrade failed: $response');
      }

      printLog('WebSocket upgrade successful!');

      // === DETACH AND CREATE WEBSOCKET ===
      final wrappedSocket = byteStream.detachSocket();
      byteStream = null; // Don't close it!

      logger.i('Before fromUpgradedSocket');
      final ws = WebSocket.fromUpgradedSocket(wrappedSocket, serverSide: false);
      logger.i('After fromUpgradedSocket — SUCCESS');

      return ws;
    } catch (e, stack) {
      printLog('Connection failed: $e');
      printLog('Stack trace: $stack');
      await byteStream?.close();
      await socket?.close();
      return null;
    }
  }

  String _generateWebSocketKey() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64.encode(bytes);
  }

  Future<bool> checkRelayConnectivity(String relay) async {
    WebSocket? ws;
    try {
      final uri = Uri.parse(relay);
      final isOnion = uri.host.endsWith('.onion');

      if (isOnion) {
        ws = await _connectTorSocket(uri);
      } else {
        if (rRegExp.hasMatch(relay)) {
          ws = await WebSocket.connect(relay).timeout(Duration(seconds: 2));
        } else {
          ws = null;
        }
      }

      if (ws == null) {
        logger.e('WebSocket is null');
        return false;
      }

      // SAFE: Use WebSocket, not raw socket
      bool responded = false;
      final sub = ws.listen(
        (data) => responded = true,
        onDone: () => responded = true,
        onError: (e) => logger.e('checkRelayConnectivity socket error: $e'),
      );

      ws.add('ping');
      await Future.delayed(Duration(seconds: 2));
      await sub.cancel();
      await ws.close();

      return responded;
    } catch (e, st) {
      logger.e('Check failed: $e', stackTrace: st);
      await ws?.close();
      return false;
    }
  }

  Future<void> _onDisconnected(String relay) async {
    printLog('_onDisconnected');
    _setConnectStatus(relay, 3);
    if (!closedRelays.contains(relay)) {
      // Exponential backoff on consecutive failures: 1s, 2s, 4s ... 32s cap.
      final failures = (attempts[relay] ?? 0).clamp(0, 5);
      await Future.delayed(Duration(seconds: 1 << failures));
      connect(relay);
    }
  }

  void printLog(String log) {
    if (kDebugMode) {
      print(log);
    }
  }

  // =====================================================================
  // MARK: CONTACT LISTS
  // =====================================================================

  Future<ContactList> ensureUpToDateContactListOrEmpty(
    EventSigner signer,
  ) async {
    ContactList? contactList = await db.loadContactList(signer.getPublicKey());

    int sometimeAgo =
        DateTime.now()
            .subtract(REFRESH_CONTACT_LIST_DURATION)
            .millisecondsSinceEpoch ~/
        1000;

    bool refresh =
        contactList == null ||
        contactList.loadedTimestamp == null ||
        contactList.loadedTimestamp! < sometimeAgo;

    if (refresh) {
      contactList = await loadContactList(
        signer.getPublicKey(),
        forceRefresh: true,
      );
    }

    contactList ??= ContactList(pubkey: signer.getPublicKey(), contacts: []);

    return contactList;
  }

  Future<ContactList?> loadContactList(
    String pubkey, {
    bool forceRefresh = false,
    int idleTimeout = DEFAULT_STREAM_IDLE_TIMEOUT,
  }) async {
    final completer = Completer<ContactList?>();

    ContactList? contactList = await db.loadContactList(pubkey);

    if (contactList == null || forceRefresh) {
      ContactList? loadedContactList;

      final id = await doQuery(
        [
          Filter(kinds: [EventKind.CONTACT_LIST], authors: [pubkey], limit: 1),
        ],
        [],
        timeOut: 2,
        eventCallBack: (event, relay) {
          if (loadedContactList == null ||
              loadedContactList!.createdAt < event.createdAt) {
            loadedContactList = ContactList.fromEvent(event);
          }
        },
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {},
      );

      closeRequests([id]);

      if (loadedContactList != null &&
          (contactList == null ||
              contactList.createdAt < loadedContactList!.createdAt)) {
        loadedContactList!.loadedTimestamp =
            DateTime.now().millisecondsSinceEpoch ~/ 1000;

        await db.saveContactList(loadedContactList!);
        contactList = loadedContactList;
        completer.complete(contactList);
      } else if (contactList != null) {
        completer.complete(contactList);
      } else {
        completer.complete(null);
      }
    } else {
      completer.complete(contactList);
    }

    return completer.future;
  }

  Future<List<ContactList>> loadContactLists(
    List<String> pubkeys, {
    bool forceRefresh = false,
    int idleTimeout = DEFAULT_STREAM_IDLE_TIMEOUT,
    EventsSource source = EventsSource.cacheFirst,
  }) async {
    // Load existing ones from DB

    final localLists = await db.loadContactLists(pubkeys);
    final localMap = {for (final cl in localLists) cl.pubkey: cl};

    // Figure out which pubkeys still need fetching
    final toFetch = forceRefresh
        ? pubkeys
        : pubkeys.where((p) => !localMap.containsKey(p)).toList();

    final fetchedMap = <String, ContactList>{};

    if (toFetch.isNotEmpty) {
      final id = await doQuery(
        [
          Filter(kinds: [EventKind.CONTACT_LIST], authors: toFetch),
        ],
        [],
        timeOut: 3,
        source: source,
        eventCallBack: (event, relay) {
          final existing = fetchedMap[event.pubkey];
          if (existing == null || existing.createdAt < event.createdAt) {
            fetchedMap[event.pubkey] = ContactList.fromEvent(event);
          }
        },
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {},
      );

      closeRequests([id]);

      if (fetchedMap.isNotEmpty) {
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        for (final cl in fetchedMap.values) {
          cl.loadedTimestamp = now;
        }

        await db.saveContactLists(fetchedMap.values.toList());
      }
    }

    // Merge local and fetched, keeping freshest per pubkey
    final merged = {
      for (final cl in [...localMap.values, ...fetchedMap.values])
        cl.pubkey: cl,
    }.values.toList();

    return merged;
  }

  Future<MuteList?> loadMutesList(
    String pubkey, {
    bool forceRefresh = false,
    int idleTimeout = DEFAULT_STREAM_IDLE_TIMEOUT,
  }) async {
    final completer = Completer<MuteList?>();

    MuteList? muteList = await db.loadMuteList(pubkey);

    if (muteList == null || forceRefresh) {
      MuteList? loadedMuteList;

      final id = await doQuery(
        [
          Filter(kinds: [EventKind.CONTACT_LIST], authors: [pubkey], limit: 1),
        ],
        [],
        timeOut: 2,
        eventCallBack: (event, relay) {
          if (loadedMuteList == null ||
              loadedMuteList!.createdAt < event.createdAt) {
            loadedMuteList = MuteList.fromEvent(event);
          }
        },
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {},
      );

      closeRequests([id]);

      if (loadedMuteList != null &&
          (muteList == null ||
              muteList.createdAt < loadedMuteList!.createdAt)) {
        loadedMuteList!.loadedTimestamp =
            DateTime.now().millisecondsSinceEpoch ~/ 1000;

        await db.saveMuteList(loadedMuteList!);
        muteList = loadedMuteList;
        completer.complete(muteList);
      } else if (muteList != null) {
        completer.complete(muteList);
      } else {
        completer.complete(null);
      }
    } else {
      completer.complete(muteList);
    }

    return completer.future;
  }

  Future<bool> loadWotDataByBatch(
    List<String> pubkeys, {
    bool forceRefresh = false,
    int idleTimeout = 5000,
  }) async {
    final completer = Completer<bool>();

    List<String> remainingContactsPubkeys = List.from(pubkeys);
    List<String> remainingMutesPubkeys = List.from(pubkeys);

    for (final pubkey in pubkeys) {
      final contactList = await db.loadContactList(pubkey);
      final muteList = await db.loadMuteList(pubkey);

      if (contactList != null) {
        remainingContactsPubkeys.remove(pubkey);
      }

      if (muteList != null) {
        remainingMutesPubkeys.remove(pubkey);
      }
    }

    if (remainingContactsPubkeys.isNotEmpty ||
        remainingMutesPubkeys.isNotEmpty) {
      final id = await doQuery(
        [
          if (remainingContactsPubkeys.isNotEmpty)
            Filter(
              kinds: [EventKind.CONTACT_LIST],
              authors: remainingContactsPubkeys,
            ),
          if (remainingMutesPubkeys.isNotEmpty)
            Filter(
              kinds: [EventKind.MUTE_LIST],
              authors: remainingMutesPubkeys,
            ),
        ],
        [],
        timeOut: 2,
        eventCallBack: (event, relay) {
          if (remainingContactsPubkeys.contains(event.pubkey) &&
              event.kind == EventKind.CONTACT_LIST) {
            db.saveContactList(ContactList.fromEvent(event));
            remainingContactsPubkeys.remove(event.pubkey);
          }

          if (remainingMutesPubkeys.contains(event.pubkey) &&
              event.kind == EventKind.MUTE_LIST) {
            db.saveMuteList(MuteList.fromEvent(event));
            remainingMutesPubkeys.remove(event.pubkey);
          }
        },
        eoseCallBack: (requestId, ok, relay, unCompletedRelays) {},
      );

      closeRequests([id]);

      completer.complete(true);
    } else {
      completer.complete(false);
    }

    return completer.future;
  }

  Future<bool> buildWotData({required String pubkey}) async {
    try {
      final contactList = await loadContactList(pubkey);
      final cs = Set<String>.from(contactList?.contacts ?? []);

      if (cs.isEmpty) {
        return false;
      }

      const int batchSize = 50;

      final csList = cs.toList();
      for (var i = 0; i < csList.length; i += batchSize) {
        final batch = csList.sublist(
          i,
          i + batchSize < csList.length ? i + batchSize : csList.length,
        );

        await loadWotDataByBatch(batch);
      }

      return true;
    } catch (e) {
      return false;
    }
  }

  Future<Map<String, num?>> calculatePeerPubkeyWotList({
    required List<String> peerPubkeys,
    required String originPubkey,
  }) async {
    if (peerPubkeys.isEmpty) return {};

    final scores = <String, num?>{};

    try {
      // Step 1: Batch load existing scores using the new Map method
      final existingScores = await db.loadWotScoreMap(
        peerPubkeys,
        originPubkey,
      );

      final needCalculation = <String>[];

      for (final pubkey in peerPubkeys) {
        final existing = existingScores[pubkey]; // O(1) lookup!
        if (existing != null) {
          scores[pubkey] = existing.score;
        } else {
          needCalculation.add(pubkey);
        }
      }

      if (needCalculation.isEmpty) return scores;

      // Step 2: Load contact list once
      final contactsList = await db.loadContactList(originPubkey);
      if (contactsList == null || contactsList.contacts.isEmpty) {
        for (final pubkey in needCalculation) {
          scores[pubkey] = null;
        }
        return scores;
      }

      final contacts = contactsList.contacts;
      final newScores = <WotScore>[];
      final needWotCalculation = <String>[];

      // Step 3: Check direct follows
      for (final pubkey in needCalculation) {
        if (contacts.contains(pubkey)) {
          scores[pubkey] = 10;
          newScores.add(
            WotScore(
              id: uuid.v4(),
              pubkey: pubkey,
              score: 10,
              createdAt: currentUnixTimestampSeconds(),
              originPubkey: originPubkey,
            ),
          );
        } else {
          needWotCalculation.add(pubkey);
        }
      }

      // Step 4: Batch calculate WoT using the new batch method
      if (needWotCalculation.isNotEmpty) {
        final wotResults = await db.getWotAvailabilityBatch(
          originPubkeyList: contacts,
          peerPubkeys: needWotCalculation,
        );

        for (final pubkey in needWotCalculation) {
          final result = wotResults[pubkey];
          if (result != null) {
            final following = result['following'] ?? 0;
            final mutes = result['mutes'] ?? 0;

            final ratio = following / contacts.length;
            final mutesPenalty = (mutes / contacts.length) * 0.5;

            // Logarithmic scaling for max 8 for indirect
            final baseScore = math.log(1 + ratio * 10) / math.log(11) * 8;
            final calculatedScore = (baseScore - mutesPenalty).clamp(0.0, 8.0);

            scores[pubkey] = calculatedScore;
            newScores.add(
              WotScore(
                id: uuid.v4(),
                pubkey: pubkey,
                score: calculatedScore,
                createdAt: currentUnixTimestampSeconds(),
                originPubkey: originPubkey,
              ),
            );
          }
        }
      }

      if (newScores.isNotEmpty) {
        db.saveWotScoresBatch(newScores);
      }

      return scores;
    } catch (e) {
      logger.i('Error in batch WoT calculation: $e');
      return _fallbackIndividualCalculation(peerPubkeys, originPubkey);
    }
  }

  Future<Map<String, num?>> _fallbackIndividualCalculation(
    List<String> peerPubkeys,
    String originPubkey,
  ) async {
    final scores = <String, num?>{};

    for (final pubkey in peerPubkeys) {
      scores[pubkey] =
          (await calculatePeerPubkeyWot(
            peerPubkey: pubkey,
            originPubkey: originPubkey,
          ))?.score ??
          0;
    }

    return scores;
  }

  Future<WotScore?> calculatePeerPubkeyWot({
    required String peerPubkey,
    required String originPubkey,
  }) async {
    final batchResult = await calculatePeerPubkeyWotList(
      peerPubkeys: [peerPubkey],
      originPubkey: originPubkey,
    );

    final score = batchResult[peerPubkey];
    if (score == null) return null;

    return db.loadWotScore(peerPubkey, originPubkey);
  }

  Future<Map<String, double>> calculateWot({
    required String pubkey,
    required Set<String> mutes,
    bool forceRefresh = false,
  }) async {
    final currentWot = await db.loadUserWot(pubkey);

    if (currentWot != null && !forceRefresh) {
      return currentWot.wot;
    }

    // const int batchSize = 50;
    final Map<String, Set<String>> followings = {};

    final contactList = await loadContactList(pubkey);
    final cs = Set<String>.from(contactList?.contacts ?? []);

    if (cs.isEmpty) {
      return {};
    }

    final csList = cs.take(200).toList();

    final followingsContactList = await loadContactDataByBatch(
      csList,
      forceRefresh: forceRefresh,
    );

    for (final key in followingsContactList.keys) {
      followings[key] = Set<String>.from(followingsContactList[key] ?? []);
    }

    // for (var i = 0; i < csList.length; i += batchSize) {
    //   final batch = csList.sublist(
    //     i,
    //     i + batchSize < csList.length ? i + batchSize : csList.length,
    //   );

    //   final followingsContactList = await loadContactDataByBatch(
    //     batch,
    //     forceRefresh: forceRefresh,
    //   );

    //   for (final key in followingsContactList.keys) {
    //     followings[key] = Set<String>.from(followingsContactList[key] ?? []);
    //   }

    //   await Future.delayed(const Duration(milliseconds: 300));
    // }

    // Create a calculation data object containing only serializable data
    final calculationData = WotCalculationData(
      pubkey: pubkey,
      mutes: Set<String>.from(mutes),
      followings: Map<String, Set<String>>.from(followings),
      contacts: csList.toSet(),
    );

    // Serialize the data completely before spawning the isolate
    final serializedData = calculationData.toJson();

    // Spawn isolate for WoT calculation using a top-level function
    final receivePort = ReceivePort();
    final isolate = await Isolate.spawn(
      calculateWotIsolate,
      receivePort.sendPort,
    );

    try {
      final sendPort = await receivePort.first as SendPort;

      final completer = Completer<Map<String, double>>();

      final responsePort = ReceivePort();

      responsePort.listen((message) {
        if (message is Map<String, dynamic>) {
          if (message.containsKey('error')) {
            logger.e('Error in isolate: ${message['error']}');
            completer.complete({});
          } else {
            db.saveUserWot(
              WotModel(
                pubkey: pubkey,
                wot: Map<String, double>.from(message),
                createdAt: DateTime.now().toSecondsSinceEpoch(),
              ),
            );

            completer.complete(message.cast<String, double>());
          }
          responsePort.close();
          isolate.kill(priority: Isolate.immediate);
        }
      });

      sendPort.send({...serializedData, 'responsePort': responsePort.sendPort});

      return await completer.future;
    } catch (e) {
      logger.e('Error in WoT calculation: $e');
      return {};
    } finally {
      isolate.kill(priority: Isolate.immediate);
      receivePort.close();
    }
  }

  // Placeholder for loadContactListByBatch
  Future<Map<String, List<String>>> loadContactDataByBatch(
    List<String> pubkeys, {
    bool forceRefresh = false,
    int idleTimeout = 5000,
  }) async {
    final loadedContactLists = await loadContactLists(
      pubkeys,
      forceRefresh: forceRefresh,
      idleTimeout: idleTimeout,
      source: EventsSource.relays,
    );

    return {for (final c in loadedContactLists) c.pubkey: c.contacts};
  }

  Future<ContactList?> publishRemoveContacts(
    List<String> toRemove,
    List<String> relays,
    EventSigner signer,
  ) async {
    ContactList? contactList = await ensureUpToDateContactListOrEmpty(signer);
    toRemove.removeWhere((element) => !contactList.contacts.contains(element));

    if (toRemove.isNotEmpty) {
      for (final p in toRemove) {
        contactList.contacts.remove(p);
        contactList.loadedTimestamp = Helpers.now;
        contactList.createdAt = Helpers.now;
      }

      final e = await Event.genEvent(
        kind: EventKind.CONTACT_LIST,
        tags: contactList.toAllTags(),
        content: "",
        signer: signer,
      );

      if (e == null) {
        return null;
      }

      final isSuccessful = await publish(e, relays);

      if (isSuccessful) {
        await db.saveContactList(contactList);
      } else {
        return null;
      }
    }

    return contactList;
  }

  Future<ContactList?> publishAddContacts(
    List<String> toAdd,
    List<String> relays,
    EventSigner signer,
  ) async {
    ContactList contactList = await ensureUpToDateContactListOrEmpty(signer);

    if (toAdd.isNotEmpty) {
      for (final p in toAdd) {
        if (!contactList.contacts.contains(p)) {
          contactList.contacts.add(p);
          contactList.loadedTimestamp = Helpers.now;
          contactList.createdAt = Helpers.now;
        }
      }

      final e = await Event.genEvent(
        kind: EventKind.CONTACT_LIST,
        tags: contactList.toAllTags(),
        content: "",
        signer: signer,
      );

      if (e == null) {
        return null;
      }

      final isSuccessful = await publish(e, relays);

      if (isSuccessful) {
        await db.saveContactList(contactList);
      } else {
        return null;
      }
    }

    return contactList;
  }

  Future<ContactList?> publishUpdateContacts(
    List<String> pubkeys,
    List<String> relays,
    EventSigner signer,
    Set<String> mutes,
  ) async {
    ContactList contactList = await ensureUpToDateContactListOrEmpty(signer);

    if (pubkeys.isNotEmpty) {
      for (final p in pubkeys) {
        if (!contactList.contacts.contains(p)) {
          contactList.contacts.add(p);
          contactList.loadedTimestamp = Helpers.now;
          contactList.createdAt = Helpers.now;
        } else {
          contactList.contacts.remove(p);
          contactList.loadedTimestamp = Helpers.now;
          contactList.createdAt = Helpers.now;
        }
      }

      final e = await Event.genEvent(
        kind: EventKind.CONTACT_LIST,
        tags: contactList.toAllTags(),
        content: "",
        signer: signer,
      );

      if (e == null) {
        return null;
      }

      final isSuccessful = await publish(e, relays);

      if (isSuccessful) {
        calculateWot(
          pubkey: signer.getPublicKey(),
          mutes: mutes,
          forceRefresh: true,
        );
        await db.saveContactList(contactList);
      } else {
        return null;
      }
    }

    return contactList;
  }

  // =====================================================================
  // MARK: METADATA HANDLING
  // =====================================================================

  Future<List<Metadata>> loadMissingMetadatas(
    List<String> pubKeys,
    List<String> relays, {
    Function(Set<String>)? onRefresh,
    bool? forceSeach,
  }) async {
    List<String> missingPubKeys = [];

    if (forceSeach != null) {
      missingPubKeys = pubKeys;
    } else {
      missingPubKeys = await db.getMissingMetadatas(pubKeys);
    }

    Map<String, Metadata> metadatas = {};

    if (missingPubKeys.isNotEmpty) {
      final id = await doQuery(
        [
          Filter(authors: missingPubKeys, kinds: [EventKind.METADATA]),
        ],
        relays,
        eventCallBack: (event, relay) async {
          if (metadatas[event.pubkey] == null ||
              metadatas[event.pubkey]!.createdAt < event.createdAt) {
            final m = Metadata.fromEvent(event);

            if (m != null) {
              metadatas[event.pubkey] = m.copyWith(
                refreshedTimestamp: Helpers.now,
              );
            }
          }
        },
        timeOut: 2,
        eoseCallBack: (p0, p1, p2, p3) {
          onRefresh?.call(metadatas.keys.toSet());
        },
      );

      closeRequests([id]);
    }

    final ms = metadatas.values.toList();
    await db.saveMetadatas(ms);

    return ms;
  }

  Future<Metadata?> broadcastMetadata(
    Metadata metadata,
    List<String> relays,
    EventSigner signer,
    Function(List<String>, List<String>)? onProgress,
  ) async {
    final event = await metadata.toEvent(signer);

    if (event != null) {
      final isSuccessful = await publish(event, relays, onProgress: onProgress);

      if (isSuccessful) {
        final newMetadata = metadata.copyWith(
          createdAt: Helpers.now,
          refreshedTimestamp: Helpers.now,
        );

        await db.saveMetadata(newMetadata);

        return newMetadata;
      }

      return null;
    }

    return null;
  }

  // =====================================================================
  // MARK: USER RELAY LIST
  // =====================================================================

  Future<RelaySet?> getRelaySet(String name, String pubKey) async {
    return await db.loadRelaySet(name, pubKey);
  }

  Future<void> saveRelaySet(RelaySet relaySet) async {
    return await db.saveRelaySet(relaySet);
  }

  Future<RelaySet> calculateRelaySet({
    required String name,
    required String ownerPubKey,
    required List<String> pubKeys,
    required RelayDirection direction,
    required int relayMinCountPerPubKey,
    Function(String, int, int)? onProgress,
  }) async {
    RelaySet byScore = await _relaysByPopularity(
      name: name,
      ownerPubKey: ownerPubKey,
      pubKeys: pubKeys,
      direction: direction,
      relayMinCountPerPubKey: relayMinCountPerPubKey,
      onProgress: onProgress,
    );

    if (byScore.relaysMap.isNotEmpty) {
      return byScore;
    }

    return RelaySet(
      name: name,
      pubkey: ownerPubKey,
      relayMinCountPerPubkey: relayMinCountPerPubKey,
      direction: direction,
      relaysMap: _allConnectedRelays(pubKeys),
    );
  }

  Map<String, List<PubkeyMapping>> _allConnectedRelays(List<String> pubKeys) {
    Map<String, List<PubkeyMapping>> map = {};
    for (var relay in relays()) {
      if (isWebSocketOpen(relay)) {
        map[relay] = pubKeys
            .map(
              (pubKey) => PubkeyMapping(
                pubKey: pubKey,
                rwMarker: ReadWriteMarker.readWrite,
              ),
            )
            .toList();
      }
    }
    return map;
  }

  Future<RelaySet> _relaysByPopularity({
    required String name,
    required String ownerPubKey,
    required List<String> pubKeys,
    required RelayDirection direction,
    required int relayMinCountPerPubKey,
    Function(String stepName, int count, int total)? onProgress,
  }) async {
    await loadMissingRelayListsFromNip65OrNip02(
      pubKeys,
      onProgress: onProgress,
    );

    Map<String, Set<PubkeyMapping>> pubKeysByRelayUrl =
        await _buildPubKeysMapFromRelayLists(pubKeys, direction);

    Map<String, Set<String>> minimumRelaysCoverageByPubkey = {};
    Map<String, List<PubkeyMapping>> bestRelays = {};

    if (onProgress != null) {
      if (kDebugMode) {
        print("Calculating best relays...");
      }

      onProgress.call(
        "Calculating best relays",
        minimumRelaysCoverageByPubkey.length,
        pubKeysByRelayUrl.length,
      );
    }

    for (String url in pubKeysByRelayUrl.keys) {
      if (!pubKeysByRelayUrl[url]!.any(
        (pubKey) =>
            minimumRelaysCoverageByPubkey[pubKey.pubKey] == null ||
            minimumRelaysCoverageByPubkey[pubKey.pubKey]!.length <
                relayMinCountPerPubKey,
      )) {
        continue;
      }

      if (url.contains('wot')) {
        continue;
      }

      await connect(url);

      if (bestRelays[url] == null) {
        bestRelays[url] = [];
      }

      for (PubkeyMapping pubKey in pubKeysByRelayUrl[url]!) {
        Set<String>? relays = minimumRelaysCoverageByPubkey[pubKey.pubKey];
        if (relays == null) {
          relays = {};
          minimumRelaysCoverageByPubkey[pubKey.pubKey] = relays;
        }

        relays.add(url);

        if (!bestRelays[url]!.contains(pubKey)) {
          bestRelays[url]!.add(pubKey);
        }
      }

      if (onProgress != null) {
        onProgress.call(
          "Calculating best relays",
          minimumRelaysCoverageByPubkey.length,
          pubKeys.length,
        );
      }
    }

    return RelaySet(
      name: name,
      pubkey: ownerPubKey,
      relayMinCountPerPubkey: relayMinCountPerPubKey,
      direction: direction,
      relaysMap: bestRelays,
    );
  }

  _buildPubKeysMapFromRelayLists(
    List<String> pubKeys,
    RelayDirection direction,
  ) async {
    Map<String, Set<PubkeyMapping>> pubKeysByRelayUrl = {};
    int foundCount = 0;
    for (String pubKey in pubKeys) {
      UserRelayList? userRelayList = await db.loadUserRelayList(pubKey);
      if (userRelayList != null) {
        if (userRelayList.relays.isNotEmpty) {
          foundCount++;
        }

        for (var entry in userRelayList.relays.entries) {
          _handleRelayUrlForPubKey(
            pubKey,
            direction,
            entry.key,
            entry.value,
            pubKeysByRelayUrl,
          );
        }
      } else {
        int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

        await db.saveUserRelayList(
          UserRelayList(
            pubkey: pubKey,
            relays: {},
            createdAt: now,
            refreshedTimestamp: now,
          ),
        );
      }
    }

    printLog(
      "Have lists of relays for $foundCount/${pubKeys.length} pubKeys ${foundCount < pubKeys.length ? "(missing ${pubKeys.length - foundCount})" : ""}",
    );

    List<MapEntry<String, Set<PubkeyMapping>>> sortedEntries =
        pubKeysByRelayUrl.entries.toList()..sort((a, b) {
          int rr = b.value.length.compareTo(a.value.length);
          if (rr == 0) {
            bool aC = isWebSocketOpen(a.key);
            bool bC = isWebSocketOpen(b.key);

            if (aC != bC) {
              return aC ? -1 : 1;
            }
            return 0;
          }
          return rr;
        });

    return Map<String, Set<PubkeyMapping>>.fromEntries(sortedEntries);
  }

  _handleRelayUrlForPubKey(
    String pubKey,
    RelayDirection direction,
    String url,
    ReadWriteMarker marker,
    Map<String, Set<PubkeyMapping>> pubKeysByRelayUrl,
  ) {
    String? cleanUrl = Relay.clean(url);

    if (cleanUrl != null) {
      if (direction.matchesMarker(marker)) {
        Set<PubkeyMapping>? set = pubKeysByRelayUrl[cleanUrl];
        if (set == null) {
          pubKeysByRelayUrl[cleanUrl] = {};
        }
        pubKeysByRelayUrl[cleanUrl]!.add(
          PubkeyMapping(pubKey: pubKey, rwMarker: marker),
        );
      }
    }
  }

  Future<UserRelayList?> ensureUpToDateUserRelayList(EventSigner signer) async {
    UserRelayList? userRelayList = await db.loadUserRelayList(
      signer.getPublicKey(),
    );

    int sometimeAgo =
        DateTime.now()
            .subtract(REFRESH_USER_RELAY_DURATION)
            .millisecondsSinceEpoch ~/
        1000;

    bool refresh =
        userRelayList == null || userRelayList.refreshedTimestamp < sometimeAgo;

    if (refresh) {
      userRelayList = await getSingleUserRelayList(
        signer.getPublicKey(),
        forceRefresh: true,
      );
    }

    return userRelayList;
  }

  Future<UserRelayList?> getSingleUserRelayList(
    String pubKey, {
    bool forceRefresh = false,
  }) async {
    UserRelayList? userRelayList = await db.loadUserRelayList(pubKey);

    if (userRelayList == null || forceRefresh) {
      await loadMissingRelayListsFromNip65OrNip02([
        pubKey,
      ], forceRefresh: forceRefresh);

      userRelayList = await db.loadUserRelayList(pubKey);
    }
    return userRelayList;
  }

  Future<UserRelayList?> setNip65Relays(
    Map<String, ReadWriteMarker> newRelays,
    List<String> relays,
    EventSigner signer,
    OKCallBack okCallBack,
  ) async {
    int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final userRelayList = UserRelayList(
      pubkey: signer.getPublicKey(),
      relays: newRelays,
      createdAt: now,
      refreshedTimestamp: now,
    );

    final event = await userRelayList.toNip65().toEvent(signer);

    if (event != null) {
      final isSuccessful = await publish(event, relays);

      if (isSuccessful) {
        await db.saveUserRelayList(userRelayList);
        return userRelayList;
      }

      return null;
    }

    return null;
  }

  Future<void> loadMissingRelayListsFromNip65OrNip02(
    List<String> pubKeys, {
    Function(String stepName, int count, int total)? onProgress,
    bool forceRefresh = false,
  }) async {
    Set<String> missingPubKeys = {};

    for (var pubKey in pubKeys) {
      UserRelayList? userRelayList = await db.loadUserRelayList(pubKey);
      if (userRelayList == null || forceRefresh) {
        missingPubKeys.add(pubKey);
      }
    }

    Map<String, UserRelayList> fromNip65s = {};
    Map<String, UserRelayList> fromNip02Contacts = {};
    Set<ContactList> contactLists = {};
    Set<String> found = {};

    if (missingPubKeys.isNotEmpty) {
      printLog("loading missing relay lists ${missingPubKeys.length}");
      if (onProgress != null) {
        onProgress.call(
          "loading missing relay lists",
          0,
          missingPubKeys.length,
        );
      }

      final id = await doQuery(
        [
          Filter(
            authors: missingPubKeys.toList(),
            kinds: [EventKind.RELAY_LIST_METADATA, EventKind.CONTACT_LIST],
          ),
        ],
        DEFAULT_BOOTSTRAP_RELAYS,
        eventCallBack: (event, relay) {
          switch (event.kind) {
            case EventKind.RELAY_LIST_METADATA:
              Nip65 nip65 = Nip65.fromEvent(event);
              if (nip65.relays.isNotEmpty) {
                UserRelayList fromNip65 = UserRelayList.fromNip65(nip65);
                if (fromNip65s[event.pubkey] == null ||
                    fromNip65s[event.pubkey]!.createdAt < event.createdAt) {
                  fromNip65s[event.pubkey] = fromNip65;
                }
                if (onProgress != null) {
                  found.add(event.pubkey);
                  onProgress.call(
                    "loading missing relay lists",
                    found.length,
                    missingPubKeys.length,
                  );
                }
              }
            case EventKind.CONTACT_LIST:
              ContactList contactList = ContactList.fromEvent(event);
              contactLists.add(contactList);
              if (event.content.isNotEmpty) {
                if (fromNip02Contacts[event.pubkey] == null ||
                    fromNip02Contacts[event.pubkey]!.createdAt <
                        event.createdAt) {
                  fromNip02Contacts[event.pubkey] =
                      UserRelayList.fromNip02EventContent(event);
                }
                if (onProgress != null) {
                  found.add(event.pubkey);
                  onProgress.call(
                    "loading missing relay lists",
                    found.length,
                    missingPubKeys.length,
                  );
                }
              }
          }
        },
      );

      closeRequests([id]);

      Set<UserRelayList> relayLists = Set.of(fromNip65s.values);

      for (MapEntry<String, UserRelayList> entry in fromNip02Contacts.entries) {
        if (!fromNip65s.containsKey(entry.key)) {
          relayLists.add(entry.value);
        }
      }

      await db.saveUserRelayLists(relayLists.toList());

      List<ContactList> contactListsSave = [];

      for (ContactList contactList in contactLists) {
        ContactList? existing = await db.loadContactList(contactList.pubkey);
        if (existing == null || existing.createdAt < contactList.createdAt) {
          contactListsSave.add(contactList);
        }
      }

      await db.saveContactLists(contactListsSave);

      if (onProgress != null) {
        onProgress.call(
          "loading missing relay lists",
          found.length,
          missingPubKeys.length,
        );
      }
    }
  }
}

typedef NoticeCallBack = void Function(String notice, String relay);

typedef OKCallBack =
    void Function(OKEvent ok, String relay, List<String> unCompletedRelays);

typedef EventCallBack = void Function(Event event, String relay);

typedef EOSECallBack =
    void Function(
      String requestId,
      OKEvent ok,
      String relay,
      List<String> unCompletedRelays,
    );

typedef ConnectStatusCallBack = void Function(String relay, int status);

class Sends {
  String sendsId;
  List<String> relays;
  int sendsTime;
  String eventId;
  OKCallBack? okCallBack;

  Sends(
    this.sendsId,
    this.relays,
    this.sendsTime,
    this.eventId,
    this.okCallBack,
  );
}

class Requests {
  String requestId;
  List<String> relays;
  int requestTime;
  Map<String, String> subscriptions;
  EventCallBack? eventCallBack;
  EOSECallBack? eoseCallBack;

  Requests(
    this.requestId,
    this.relays,
    this.requestTime,
    this.subscriptions,
    this.eventCallBack,
    this.eoseCallBack,
  );
}

@pragma('vm:entry-point')
void calculateWotIsolate(SendPort sendPort) {
  final receivePort = ReceivePort();
  sendPort.send(receivePort.sendPort);

  receivePort.listen((message) {
    if (message is Map<String, dynamic>) {
      try {
        final wot = <String, double>{};
        final cs = Set<String>.from(message['contacts']);
        final followings = Map<String, Set<String>>.from(message['followings']);
        final mutes = Set<String>.from(message['mutes']);
        final sp = message['responsePort'] as SendPort;

        for (final p in cs) {
          if (!mutes.contains(p)) {
            int count = 0;
            for (final f in followings.values) {
              if (f.contains(p)) {
                count++;
              }
            }

            final score = cs.isNotEmpty ? (count * 10) / cs.length : 0.0;
            if (score >= 2) {
              wot[p] = score.clamp(0, 10);
            }
          }
        }

        for (final f in followings.values) {
          if (f.isNotEmpty) {
            for (final p in f) {
              if (!mutes.contains(p) && !wot.containsKey(p)) {
                int count = 0;
                for (final f2 in followings.values) {
                  if (f2.contains(p)) {
                    count++;
                  }
                }

                final score = cs.isNotEmpty ? (count * 10) / cs.length : 0.0;
                if (score >= 2) {
                  wot[p] = score.clamp(0, 10);
                }
              }
            }
          }
        }

        final sortedEntries = wot.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));

        final result = Map<String, double>.fromEntries(sortedEntries.take(100));

        sp.send(result);
      } catch (e) {
        // Send back the error as a string
        sendPort.send({'error': e.toString()});
      }
    }
  });
}
