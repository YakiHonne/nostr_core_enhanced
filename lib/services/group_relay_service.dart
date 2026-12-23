import 'dart:async';
import 'dart:math' as math;

import '../core/nostr_core_repository.dart';
import '../models/group_relay_document.dart';
import '../models/nip29_models.dart';
import '../nostr/event.dart';
import '../nostr/event_signer/event_signer.dart';
import '../nostr/filter.dart';
import '../nostr/nips/nip_020.dart';
import '../nostr/nips/nip_029.dart';

enum GroupRelayStatus { offline, connecting, online }

enum GroupAuthStatus { none, needed, signingIn, signedIn, failed }

class GroupRelayState {
  const GroupRelayState({
    this.status = GroupRelayStatus.offline,
    this.auth = GroupAuthStatus.none,
  });

  final GroupRelayStatus status;
  final GroupAuthStatus auth;

  bool get isOnline => status == GroupRelayStatus.online;

  GroupRelayState copyWith({GroupRelayStatus? status, GroupAuthStatus? auth}) =>
      GroupRelayState(status: status ?? this.status, auth: auth ?? this.auth);

  @override
  bool operator ==(Object other) =>
      other is GroupRelayState && other.status == status && other.auth == auth;

  @override
  int get hashCode => Object.hash(status, auth);
}

enum GroupQueryStatus { complete, authRequired, refused, unreachable, timeout }

class GroupQueryResult {
  const GroupQueryResult(
    this.status, {
    this.events = const [],
    this.message = '',
  });

  final GroupQueryStatus status;
  final List<Event> events;
  final String message;

  bool get isComplete => status == GroupQueryStatus.complete;

  bool get isLocked => status == GroupQueryStatus.authRequired;
}

class GroupSubscription {
  GroupSubscription._(
    this._service,
    this.relay,
    this.groupId,
    this._filters,
    this._onEvent,
    this._onClosed,
  );

  final GroupRelayService _service;
  final String relay;
  final GroupId? groupId;
  final List<Filter> _filters;
  final void Function(Event event) _onEvent;
  final void Function(GroupQueryStatus status, String message)? _onClosed;
  final Set<String> _seen = {};
  int _newest = 0;
  String? _requestId;
  bool _cancelled = false;

  bool get isActive => _requestId != null;

  bool get isCancelled => _cancelled;

  void cancel() => _service._cancel(this);
}

class GroupRelayService {
  GroupRelayService({
    required this.createCore,
    required this.signer,
    required this.autoSignIn,
    this.isOwnRelay = _never,
    this.loadDocument = GroupRelayDocument.fetch,
    GroupEventClock? clock,
    this.queryTimeout = const Duration(seconds: 8),
    this.connectTimeout = const Duration(seconds: 5),
    this.challengeWait = const Duration(milliseconds: 300),
    this.signInWait = const Duration(seconds: 30),
    this.okTimeout = const Duration(seconds: 10),
    this.reconnectDelay = const Duration(seconds: 2),
    this.idleTimeout = const Duration(seconds: 30),
  }) : clock = clock ?? GroupEventClock();

  static bool _never(String relay) => false;

  static const Duration maxReconnectDelay = Duration(seconds: 60);

  final NostrCore Function() createCore;
  final EventSigner? Function() signer;
  final bool Function(String relay) autoSignIn;
  final bool Function(String relay) isOwnRelay;
  final Future<GroupRelayDocument?> Function(String relay) loadDocument;
  final GroupEventClock clock;
  final Duration queryTimeout;
  final Duration connectTimeout;
  final Duration challengeWait;
  final Duration signInWait;
  final Duration okTimeout;
  final Duration reconnectDelay;
  final Duration idleTimeout;

  final GroupPreviousTracker tracker = GroupPreviousTracker();

  final StreamController<String> _changes = StreamController.broadcast();
  final Map<String, GroupRelayState> _states = {};
  final Map<String, Future<bool>> _connecting = {};
  final Map<String, Future<void>> _closing = {};
  final Map<String, int> _busy = {};
  final Map<String, Timer> _idleTimers = {};
  final Map<String, Timer> _retryTimers = {};
  final Map<String, int> _retries = {};
  final Map<String, void Function(String message)> _queries = {};
  final Set<GroupSubscription> _subscriptions = {};
  final Set<GroupId> _opened = {};
  final Set<String> _approved = {};
  final Map<String, Future<GroupRelayDocument?>> _documents = {};

  NostrCore? _core;
  EventSigner? _signer;

  Stream<String> get changes => _changes.stream;

  GroupRelayState stateOf(String relay) =>
      _states[GroupId.normalizeRelay(relay)] ?? const GroupRelayState();

  Future<GroupRelayDocument?> documentOf(String relay) {
    final key = GroupId.normalizeRelay(relay);
    final known = _documents[key];
    if (known != null) {
      return known;
    }
    final loading = loadDocument(key).catchError((_) => null);
    _documents[key] = loading;
    unawaited(
      loading.then((document) {
        if (document == null && identical(_documents[key], loading)) {
          _documents.remove(key);
        }
      }),
    );
    return loading;
  }

  bool isOpened(GroupId groupId) => _opened.contains(groupId);

  Future<GroupRelayState> open(GroupId groupId) async {
    final core = _activeCore();
    _opened.add(groupId);
    final relay = groupId.relay;
    if (await _connect(core, relay) &&
        core.hasAuthChallenge(relay) &&
        _maySignIn(relay)) {
      await _signIn(core, relay);
    }
    return stateOf(relay);
  }

  Future<void> close(GroupId groupId) async {
    _opened.remove(groupId);
    for (final subscription in _subscriptions.toList()) {
      if (subscription.groupId == groupId) {
        subscription.cancel();
      }
    }
    await _releaseRelay(groupId.relay);
  }

  Future<bool> signIn(GroupId groupId) async {
    final core = _activeCore();
    final relay = groupId.relay;
    if (!_opened.contains(groupId) || !(_signer?.canSign() ?? false)) {
      return false;
    }
    _approved.add(relay);
    if (!await _connect(core, relay)) {
      return false;
    }
    await _waitForChallenge(core, relay);
    return _signIn(core, relay);
  }

  Future<GroupQueryResult> query(
    GroupId groupId,
    List<Filter> filters,
  ) async {
    final result = await _query(groupId.relay, _scope(groupId, filters));
    final events = result.events.where((e) => _belongsTo(groupId, e)).toList();
    for (final event in events) {
      _track(groupId, event);
    }
    return GroupQueryResult(
      result.status,
      events: events,
      message: result.message,
    );
  }

  Future<GroupQueryResult> queryRelay(String relay, List<Filter> filters) =>
      _query(GroupId.normalizeRelay(relay), filters);

  Future<int?> count(GroupId groupId, List<Filter> filters) async {
    final relay = groupId.relay;
    if (!((await documentOf(relay))?.supportsCount ?? false)) {
      return null;
    }
    final core = _activeCore();
    return _whileBusy(
      relay,
      () async => await _connect(core, relay)
          ? core.countEvents(
              _scope(groupId, filters),
              relay,
              timeout: queryTimeout,
            )
          : null,
    );
  }

  GroupSubscription subscribe(
    GroupId groupId,
    List<Filter> filters, {
    required void Function(Event event) onEvent,
    void Function(GroupQueryStatus status, String message)? onClosed,
  }) => _subscribe(
    groupId.relay,
    groupId,
    _scope(groupId, filters),
    onEvent,
    onClosed,
  );

  GroupSubscription subscribeRelay(
    String relay,
    List<Filter> filters, {
    required void Function(Event event) onEvent,
    void Function(GroupQueryStatus status, String message)? onClosed,
  }) => _subscribe(
    GroupId.normalizeRelay(relay),
    null,
    filters,
    onEvent,
    onClosed,
  );

  GroupSubscription _subscribe(
    String relay,
    GroupId? groupId,
    List<Filter> filters,
    void Function(Event event) onEvent,
    void Function(GroupQueryStatus status, String message)? onClosed,
  ) {
    final core = _activeCore();
    final subscription = GroupSubscription._(
      this,
      relay,
      groupId,
      filters,
      onEvent,
      onClosed,
    );
    _subscriptions.add(subscription);
    unawaited(_startSubscription(core, subscription));
    return subscription;
  }

  Future<GroupSendResult> publish(
    GroupId groupId, {
    required int kind,
    String content = '',
    List<List<String>> tags = const [],
  }) => send(
    Nip29Builder.groupEvent(
      groupId,
      kind: kind,
      content: content,
      tags: tags,
      tracker: tracker,
    ),
  );

  Future<GroupSendResult> send(GroupEventTemplate template) {
    final core = _activeCore();
    return _whileBusy(template.groupId.relay, () => _send(core, template));
  }

  Future<GroupSendResult> _send(
    NostrCore core,
    GroupEventTemplate template,
  ) async {
    final currentSigner = _signer;
    if (currentSigner == null || !currentSigner.canSign()) {
      return GroupSendResult(GroupSendStatus.signFailed, template);
    }
    final relay = template.groupId.relay;
    if (!await _connect(core, relay)) {
      return GroupSendResult(GroupSendStatus.timeout, template);
    }
    await _signInIfAllowed(core, relay);
    final sender = GroupModerationSender(
      signer: currentSigner,
      okTimeout: okTimeout,
      nowSeconds: clock.nowSeconds,
      clock: clock,
      send: (event, _, timeout) => _sendEvent(core, event, relay, timeout),
    );
    final result = await sender.sendOne(template);
    if (result.refusal?.code == GroupRefusalCode.authRequired &&
        _maySignIn(relay) &&
        await _signIn(core, relay)) {
      return sender.sendOne(template);
    }
    return result;
  }

  Future<void> reconnect() async {
    final core = _core;
    if (core == null) {
      return;
    }
    final inUse = {
      ..._opened.map((g) => g.relay),
      ..._subscriptions.map((s) => s.relay),
    };
    await Future.wait(inUse.map((relay) => _reconnectRelay(core, relay)));
  }

  Future<void> _reconnectRelay(NostrCore core, String relay) async {
    _retryTimers.remove(relay)?.cancel();
    _retries.remove(relay);
    for (final subscription in _subscriptions) {
      final requestId = subscription._requestId;
      if (subscription.relay == relay && requestId != null) {
        subscription._requestId = null;
        unawaited(core.closeRequests([requestId]));
      }
    }
    await core
        .closeConnect([relay])
        .timeout(const Duration(seconds: 2), onTimeout: () {});
    if (!_isCurrent(core)) {
      return;
    }
    _setState(
      relay,
      status: GroupRelayStatus.offline,
      auth: GroupAuthStatus.none,
    );
    await _connect(core, relay);
  }

  Future<void> reset() async {
    final core = _core;
    _core = null;
    _signer = null;
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    for (final timer in _idleTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _idleTimers.clear();
    _busy.clear();
    _closing.clear();
    _retries.clear();
    for (final finish in _queries.values.toList()) {
      finish('');
    }
    _queries.clear();
    for (final subscription in _subscriptions) {
      subscription._cancelled = true;
      subscription._requestId = null;
    }
    _subscriptions.clear();
    _opened.clear();
    _approved.clear();
    _connecting.clear();
    _states.clear();
    tracker.clearAll();
    if (core != null) {
      core.authPolicy = null;
      core.authChallengeCallBack = null;
      core.closedCallBack = null;
      core.connectStatusCallBack = null;
      core.currentSigner = null;
      await core.dispose();
    }
  }

  Future<void> dispose() async {
    await reset();
    await _changes.close();
  }

  NostrCore _activeCore() {
    final currentSigner = signer();
    if (_core != null && !identical(currentSigner, _signer)) {
      unawaited(reset());
    }
    final existing = _core;
    if (existing != null) {
      return existing;
    }
    final core = createCore();
    core.currentSigner = currentSigner;
    core.authPolicy = (_) => false;
    core.authChallengeCallBack = (relay) => _onChallenge(core, relay);
    core.closedCallBack = (requestId, relay, message) =>
        _onRequestClosed(core, requestId, relay, message);
    core.connectStatusCallBack = (relay, status) =>
        _onConnectStatus(core, relay, status);
    _signer = currentSigner;
    _core = core;
    return core;
  }

  bool _isCurrent(NostrCore core) => identical(core, _core);

  bool _maySignIn(String relay) =>
      (_signer?.canSign() ?? false) &&
      stateOf(relay).auth != GroupAuthStatus.failed &&
      (_opened.any((g) => g.relay == relay) || isOwnRelay(relay)) &&
      (_approved.contains(relay) || autoSignIn(relay));

  Future<T> _whileBusy<T>(String relay, Future<T> Function() run) async {
    _idleTimers.remove(relay)?.cancel();
    _busy[relay] = (_busy[relay] ?? 0) + 1;
    try {
      return await run();
    } finally {
      final left = (_busy[relay] ?? 1) - 1;
      if (left > 0) {
        _busy[relay] = left;
      } else {
        _busy.remove(relay);
        if (_core != null && !_isInUse(relay)) {
          _idleTimers.remove(relay)?.cancel();
          _idleTimers[relay] = Timer(idleTimeout, () {
            _idleTimers.remove(relay);
            unawaited(_releaseRelay(relay));
          });
        }
      }
    }
  }

  bool _isInUse(String relay) =>
      _busy.containsKey(relay) ||
      _opened.any((g) => g.relay == relay) ||
      _subscriptions.any((s) => s.relay == relay);

  void _setState(
    String relay, {
    GroupRelayStatus? status,
    GroupAuthStatus? auth,
  }) {
    final previous = stateOf(relay);
    final next = previous.copyWith(status: status, auth: auth);
    if (next != previous) {
      _states[relay] = next;
      if (!_changes.isClosed) {
        _changes.add(relay);
      }
    }
  }

  static bool _isAuthRequired(String message) =>
      message.trim().toLowerCase().startsWith('auth-required:');

  static bool _belongsTo(GroupId groupId, Event event) =>
      Nip29.groupIdOf(event) == groupId.id;

  static List<Filter> _scope(GroupId groupId, List<Filter> filters) {
    final scoped = <Filter>[];
    for (final filter in filters) {
      final json = filter.toJson()
        ..remove('#h')
        ..remove('#d');
      final kinds = filter.kinds;
      final metadata = (kinds ?? const <int>[])
          .where(Nip29.metadataKinds.contains)
          .toList();
      final content = kinds
          ?.where((k) => !Nip29.metadataKinds.contains(k))
          .toList();
      if (metadata.isNotEmpty) {
        scoped.add(
          Filter.fromJson({
            ...json,
            'kinds': metadata,
            '#d': [groupId.id],
          }),
        );
      }
      if (content == null || content.isNotEmpty) {
        scoped.add(
          Filter.fromJson({
            ...json,
            if (content != null) 'kinds': content,
            if (filter.d != null) '#d': filter.d,
            '#h': [groupId.id],
          }),
        );
      }
    }
    return scoped;
  }

  void _track(GroupId groupId, Event event) {
    tracker.seen(
      groupId,
      event,
      userPubkey: _signer?.getPublicKey() ?? '',
    );
  }

  Future<bool> _connect(NostrCore core, String relay) {
    if (!_isCurrent(core)) {
      return Future.value(false);
    }
    final running = _connecting[relay];
    if (running != null) {
      return running;
    }
    if (_isOpen(core, relay)) {
      return Future.value(true);
    }
    late final Future<bool> attempt;
    attempt = _openRelay(core, relay).whenComplete(() {
      if (identical(_connecting[relay], attempt)) {
        _connecting.remove(relay);
      }
    });
    _connecting[relay] = attempt;
    return attempt;
  }

  static bool _isOpen(NostrCore core, String relay) =>
      core.isWebSocketOpen(relay) && core.connectStatus[relay] == 1;

  Future<bool> _openRelay(NostrCore core, String relay) async {
    _setState(relay, status: GroupRelayStatus.connecting);
    await _closing[relay];
    await core.connect(relay, connectTimeout: connectTimeout);
    if (!_isCurrent(core)) {
      return false;
    }
    if (!_isOpen(core, relay)) {
      _setState(relay, status: GroupRelayStatus.offline);
      _scheduleRetry(core, relay);
      return false;
    }
    if (_maySignIn(relay)) {
      await _waitForChallenge(core, relay);
      if (_isCurrent(core) &&
          core.hasAuthChallenge(relay) &&
          _maySignIn(relay)) {
        await _signIn(core, relay);
      }
    }
    return _isCurrent(core) && _isOpen(core, relay);
  }

  Future<void> _waitForChallenge(NostrCore core, String relay) async {
    const step = Duration(milliseconds: 20);
    var waited = Duration.zero;
    while (_isCurrent(core) &&
        _isOpen(core, relay) &&
        !core.hasAuthChallenge(relay) &&
        waited < challengeWait) {
      await Future<void>.delayed(step);
      waited += step;
    }
  }

  Future<void> _releaseRelay(String relay) async {
    final core = _core;
    if (core == null || _isInUse(relay)) {
      return;
    }
    _retryTimers.remove(relay)?.cancel();
    _retries.remove(relay);
    _idleTimers.remove(relay)?.cancel();
    final closing = core
        .closeConnect([relay])
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .then<void>((_) {});
    _closing[relay] = closing;
    await closing;
    if (identical(_closing[relay], closing)) {
      _closing.remove(relay);
    }
    if (_isCurrent(core) && !_isInUse(relay)) {
      _setState(
        relay,
        status: GroupRelayStatus.offline,
        auth: GroupAuthStatus.none,
      );
    }
  }

  void _scheduleRetry(NostrCore core, String relay) {
    if (!_isCurrent(core) ||
        !_isInUse(relay) ||
        (_retryTimers[relay]?.isActive ?? false)) {
      return;
    }
    final retries = _retries[relay] ?? 0;
    _retries[relay] = retries + 1;
    final delay = reconnectDelay * math.pow(2, math.min(retries, 5));
    _retryTimers[relay] = Timer(
      delay > maxReconnectDelay ? maxReconnectDelay : delay,
      () {
        if (_isCurrent(core) && _isInUse(relay)) {
          unawaited(_connect(core, relay));
        }
      },
    );
  }

  void _onConnectStatus(NostrCore core, String relay, int status) {
    if (!_isCurrent(core)) {
      return;
    }
    if (status == 1) {
      _retries.remove(relay);
      _retryTimers.remove(relay)?.cancel();
      _setState(
        relay,
        status: GroupRelayStatus.online,
        auth: GroupAuthStatus.none,
      );
      _resumeSubscriptions(core, relay);
      return;
    }
    if (status == 3) {
      for (final subscription in _subscriptions) {
        if (subscription.relay == relay) {
          subscription._requestId = null;
        }
      }
      _setState(
        relay,
        status: GroupRelayStatus.offline,
        auth: GroupAuthStatus.none,
      );
      _scheduleRetry(core, relay);
    }
  }

  void _onChallenge(NostrCore core, String relay) {
    if (!_isCurrent(core)) {
      return;
    }
    if (_maySignIn(relay)) {
      unawaited(_signIn(core, relay));
    } else {
      _setState(relay, auth: GroupAuthStatus.needed);
    }
  }

  Future<void> _signInIfAllowed(NostrCore core, String relay) async {
    if (_isCurrent(core) &&
        core.hasAuthChallenge(relay) &&
        stateOf(relay).auth != GroupAuthStatus.signedIn &&
        _maySignIn(relay)) {
      await _signIn(core, relay);
    }
  }

  Future<bool> _signIn(NostrCore core, String relay) async {
    if (!core.hasAuthChallenge(relay)) {
      return false;
    }
    if (stateOf(relay).auth != GroupAuthStatus.signedIn) {
      _setState(relay, auth: GroupAuthStatus.signingIn);
    }
    final accepted = await core
        .authenticate(relay)
        .timeout(signInWait, onTimeout: () => false);
    if (!_isCurrent(core) || !_isOpen(core, relay)) {
      return false;
    }
    final wasSignedIn = stateOf(relay).auth == GroupAuthStatus.signedIn;
    _setState(
      relay,
      auth: accepted ? GroupAuthStatus.signedIn : GroupAuthStatus.failed,
    );
    if (accepted && !wasSignedIn) {
      _restartSubscriptions(core, relay);
    }
    return accepted;
  }

  void _onRequestClosed(
    NostrCore core,
    String requestId,
    String relay,
    String message,
  ) {
    if (!_isCurrent(core)) {
      return;
    }
    final finish = _queries[requestId];
    if (finish != null) {
      finish(message);
      return;
    }
    for (final subscription in _subscriptions.toList()) {
      if (subscription._requestId != requestId) {
        continue;
      }
      subscription._requestId = null;
      unawaited(core.closeRequests([requestId]));
      final authRequired = _isAuthRequired(message);
      if (authRequired &&
          _maySignIn(relay) &&
          stateOf(relay).auth != GroupAuthStatus.signedIn) {
        unawaited(_retryAfterSignIn(core, subscription, message));
      } else {
        subscription._onClosed?.call(
          authRequired
              ? GroupQueryStatus.authRequired
              : GroupQueryStatus.refused,
          message,
        );
      }
    }
  }

  Future<void> _retryAfterSignIn(
    NostrCore core,
    GroupSubscription subscription,
    String message,
  ) async {
    final accepted = await _signIn(core, subscription.relay);
    if (!accepted && !subscription._cancelled && !subscription.isActive) {
      subscription._onClosed?.call(GroupQueryStatus.authRequired, message);
    }
  }

  Future<GroupQueryResult> _query(String relay, List<Filter> filters) {
    final core = _activeCore();
    return _whileBusy(
      relay,
      () async =>
          _keepSignedByRelay(relay, await _runQuery(core, relay, filters)),
    );
  }

  Future<GroupQueryResult> _runQuery(
    NostrCore core,
    String relay,
    List<Filter> filters,
  ) async {
    if (!await _connect(core, relay)) {
      return const GroupQueryResult(GroupQueryStatus.unreachable);
    }
    await _signInIfAllowed(core, relay);
    final result = await _request(core, relay, filters);
    if (result.isLocked &&
        _isCurrent(core) &&
        _maySignIn(relay) &&
        await _signIn(core, relay)) {
      return _request(core, relay, filters);
    }
    return result;
  }

  Future<GroupQueryResult> _request(
    NostrCore core,
    String relay,
    List<Filter> filters,
  ) async {
    final completer = Completer<GroupQueryResult>();
    final events = <String, Event>{};

    void finish(GroupQueryStatus status, [String message = '']) {
      if (!completer.isCompleted) {
        completer.complete(
          GroupQueryResult(
            status,
            events: events.values.toList()
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
            message: message,
          ),
        );
      }
    }

    final requestId = core.addSubscription(
      filters,
      [relay],
      removeRemoteSignerRelay: false,
      eventCallBack: (event, _) => events[event.id] = event,
      eoseCallBack: (_, _, _, _) => finish(GroupQueryStatus.complete),
    );
    _queries[requestId] = (message) {
      if (message.isEmpty) {
        finish(GroupQueryStatus.unreachable);
      } else {
        finish(
          _isAuthRequired(message)
              ? GroupQueryStatus.authRequired
              : GroupQueryStatus.refused,
          message,
        );
      }
    };
    final timer = Timer(queryTimeout, () => finish(GroupQueryStatus.timeout));

    final result = await completer.future;
    timer.cancel();
    _queries.remove(requestId);
    unawaited(core.closeRequests([requestId]));
    return result;
  }

  Future<void> _startSubscription(
    NostrCore core,
    GroupSubscription subscription,
  ) async {
    if (await _connect(core, subscription.relay)) {
      await _signInIfAllowed(core, subscription.relay);
      _activate(core, subscription);
    }
  }

  void _resumeSubscriptions(NostrCore core, String relay) {
    for (final subscription in _subscriptions.toList()) {
      if (subscription.relay == relay) {
        _activate(core, subscription);
      }
    }
  }

  void _restartSubscriptions(NostrCore core, String relay) {
    for (final subscription in _subscriptions.toList()) {
      if (subscription.relay != relay) {
        continue;
      }
      final requestId = subscription._requestId;
      if (requestId != null) {
        subscription._requestId = null;
        unawaited(core.closeRequests([requestId]));
      }
      subscription._newest = 0;
      _activate(core, subscription);
    }
  }

  void _activate(NostrCore core, GroupSubscription subscription) {
    if (!_isCurrent(core) ||
        subscription._cancelled ||
        subscription.isActive ||
        !_isOpen(core, subscription.relay)) {
      return;
    }
    final newest = subscription._newest;
    subscription._requestId = core.addSubscription(
      newest == 0
          ? subscription._filters
          : subscription._filters
                .map((f) => f.copyWithSince(math.max(newest, f.since ?? 0)))
                .toList(),
      [subscription.relay],
      removeRemoteSignerRelay: false,
      eventCallBack: (event, _) {
        final groupId = subscription.groupId;
        if (subscription._cancelled ||
            (groupId != null && !_belongsTo(groupId, event)) ||
            !subscription._seen.add(event.id)) {
          return;
        }
        if (Nip29.metadataKinds.contains(event.kind)) {
          unawaited(_deliverMetadata(core, subscription, event));
          return;
        }
        subscription._newest = math.max(
          subscription._newest,
          math.min(
            event.createdAt,
            DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ),
        );
        if (groupId != null) {
          _track(groupId, event);
        }
        subscription._onEvent(event);
      },
    );
  }

  Future<void> _deliverMetadata(
    NostrCore core,
    GroupSubscription subscription,
    Event event,
  ) async {
    final document = await documentOf(subscription.relay);
    if (!_isCurrent(core) || subscription._cancelled) {
      return;
    }
    if (Nip29.isSignedByRelay(event, document?.self)) {
      subscription._onEvent(event);
    } else if (document == null) {
      subscription._seen.remove(event.id);
    }
  }

  Future<GroupQueryResult> _keepSignedByRelay(
    String relay,
    GroupQueryResult result,
  ) async {
    if (!result.events.any((e) => Nip29.metadataKinds.contains(e.kind))) {
      return result;
    }
    final document = await documentOf(relay);
    return GroupQueryResult(
      document == null ? GroupQueryStatus.unreachable : result.status,
      events: result.events
          .where((e) => Nip29.isSignedByRelay(e, document?.self))
          .toList(),
      message: result.message,
    );
  }

  void _cancel(GroupSubscription subscription) {
    if (subscription._cancelled) {
      return;
    }
    subscription._cancelled = true;
    _subscriptions.remove(subscription);
    final requestId = subscription._requestId;
    subscription._requestId = null;
    final core = _core;
    if (core != null && requestId != null) {
      unawaited(core.closeRequests([requestId]));
    }
    unawaited(_releaseRelay(subscription.relay));
  }

  static Future<OKEvent?> _sendEvent(
    NostrCore core,
    Event event,
    String relay,
    Duration timeout,
  ) async {
    final completer = Completer<OKEvent?>();
    core.sendEvent(
      event,
      [relay],
      removeRemoteSignerRelay: false,
      sendCallBack: (ok, _, _) {
        if (!completer.isCompleted) {
          completer.complete(ok);
        }
      },
    );
    final ok = await completer.future.timeout(timeout, onTimeout: () => null);
    core.sendsMap.remove(event.id);
    return ok;
  }
}
