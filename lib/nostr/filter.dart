// ignore_for_file: public_member_api_docs, sort_constructors_first
/// filter is a JSON object that determines what events will be sent in that subscription
class Filter {
  /// a list of event ids or prefixes
  List<String>? ids;

  /// a list of pubkeys or prefixes, the pubkey of an event must be one of these
  List<String>? authors;

  /// a list of a kind numbers
  List<int>? kinds;

  /// a list of event ids that are referenced in an "e" tag
  List<String>? e;

  List<String>? capitalE;

  List<String>? capitalA;

  /// a list of event ids that are referenced in an "l" tag
  List<String>? l;

  /// a list of pubkeys that are referenced in a "p" tag
  List<String>? p;

  /// a list of identifiers that are referenced in a "d" tag
  List<String>? d;

  List<String>? h;

  /// a list of identifiers that are referenced in a "c" tag
  List<String>? c;

  /// a list of identifiers that are referenced in a "a" tag
  List<String>? a;

  /// a list of identifiers that are referenced in a "a" tag
  List<String>? k;

  /// a list of identifiers that are referenced in a "q" tag
  List<String>? q;

  /// a list of identifiers that are referenced in a "t" tag
  List<String>? t;

  /// a list of identifiers that are referenced in an "m" tag
  List<String>? m;

  /// a list of identifiers that are referenced in a "search" tag
  String? search;

  /// a list of identifiers that are referenced in a "bolt11" tag
  List<String>? bolt11;

  /// a timestamp, events must be newer than this to pass
  int? since;

  /// a timestamp, events must be older than this to pass
  int? until;

  /// maximum number of events to be returned in the initial query
  int? limit;

  /// Default constructor
  Filter({
    this.ids,
    this.authors,
    this.kinds,
    this.e,
    this.capitalE,
    this.capitalA,
    this.p,
    this.l,
    this.d,
    this.h,
    this.search,
    this.k,
    this.c,
    this.a,
    this.t,
    this.q,
    this.m,
    this.bolt11,
    this.since,
    this.until,
    this.limit,
  });

  /// Shallow copy with an overridden `since`; list fields are shared, which
  /// is fine as long as callers treat filters as immutable after creation.
  Filter copyWithSince(int since) {
    return Filter(
      ids: ids,
      authors: authors,
      kinds: kinds,
      e: e,
      capitalE: capitalE,
      capitalA: capitalA,
      p: p,
      l: l,
      d: d,
      h: h,
      search: search,
      k: k,
      c: c,
      a: a,
      t: t,
      q: q,
      m: m,
      bolt11: bolt11,
      since: since,
      until: until,
      limit: limit,
    );
  }

  /// Deserialize a filter from a JSON
  Filter.fromJson(Map<String, dynamic> json) {
    ids = json['ids'] == null ? null : List<String>.from(json['ids']);
    authors = json['authors'] == null
        ? null
        : List<String>.from(json['authors']);
    kinds = json['kinds'] == null ? null : List<int>.from(json['kinds']);
    e = json['#e'] == null ? null : List<String>.from(json['#e']);
    capitalE = json['#E'] == null ? null : List<String>.from(json['#E']);
    capitalA = json['#A'] == null ? null : List<String>.from(json['#A']);
    p = json['#p'] == null ? null : List<String>.from(json['#p']);
    d = json['#d'] == null ? null : List<String>.from(json['#d']);
    h = json['#h'] == null ? null : List<String>.from(json['#h']);
    c = json['#c'] == null ? null : List<String>.from(json['#c']);
    a = json['#a'] == null ? null : List<String>.from(json['#a']);
    t = json['#t'] == null ? null : List<String>.from(json['#t']);
    l = json['#l'] == null ? null : List<String>.from(json['#l']);
    q = json['#q'] == null ? null : List<String>.from(json['#q']);
    k = json['#k'] == null ? null : List<String>.from(json['#k']);
    m = json['#m'] == null ? null : List<String>.from(json['#m']);
    // toJson writes 'search'; accept the legacy '#search' key too. The old
    // read produced the literal string "null" when the key was absent.
    search = (json['search'] ?? json['#search'])?.toString();
    bolt11 = json['#bolt11'] == null
        ? null
        : List<String>.from(json['#bolt11']);
    since = json['since'];
    until = json['until'];
    limit = json['limit'];
  }

  /// Serialize a filter in JSON
  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    if (ids != null) {
      data['ids'] = ids;
    }
    if (authors != null) {
      data['authors'] = authors;
    }
    if (kinds != null) {
      data['kinds'] = kinds;
    }
    if (search != null) {
      data['search'] = search;
    }
    if (e != null) {
      data['#e'] = e;
    }
    if (capitalE != null) {
      data['#E'] = capitalE;
    }
    if (capitalA != null) {
      data['#A'] = capitalA;
    }
    if (l != null) {
      data['#l'] = l;
    }
    if (p != null) {
      data['#p'] = p;
    }
    if (d != null) {
      data['#d'] = d;
    }
    if (h != null) {
      data['#h'] = h;
    }
    if (c != null) {
      data['#c'] = c;
    }
    if (a != null) {
      data['#a'] = a;
    }
    if (t != null) {
      data['#t'] = t;
    }
    if (q != null) {
      data['#q'] = q;
    }
    if (k != null) {
      data['#k'] = k;
    }
    if (m != null) {
      data['#m'] = m;
    }
    if (bolt11 != null) {
      data['#bolt11'] = bolt11;
    }
    if (since != null) {
      data['since'] = since;
    }
    if (until != null) {
      data['until'] = until;
    }
    if (limit != null) {
      data['limit'] = limit;
    }

    return data;
  }
}

class RemoteCacheFilter {
  final String type;
  final String? eventId;
  final String? pubkey;
  final bool? extendedResponse;
  final int? limit;
  final String? userPubkey;
  final List<String>? pubkeys;
  final List<String>? eventIds;
  final int? until;
  final int? createdAfter;
  final String? selector;
  final String? timeFrame;
  final String? scope;
  final String? query;

  RemoteCacheFilter({
    required this.type,
    this.eventId,
    this.pubkey,
    this.extendedResponse,
    this.limit,
    this.userPubkey,
    this.pubkeys,
    this.eventIds,
    this.until,
    this.selector,
    this.timeFrame,
    this.scope,
    this.createdAfter,
    this.query,
  });

  Map<String, dynamic> toMap() {
    return {
      'cache': [
        type,
        <String, dynamic>{
          if (eventId != null) 'event_id': eventId,
          if (pubkey != null) 'pubkey': pubkey,
          if (extendedResponse != null) 'extended_response': extendedResponse,
          if (limit != null) 'limit': limit,
          if (userPubkey != null) 'user_pubkey': userPubkey,
          if (pubkeys != null) 'pubkeys': pubkeys,
          if (eventIds != null) 'event_ids': eventIds,
          if (until != null) 'until': until,
          if (selector != null) 'selector': selector,
          if (timeFrame != null) 'timeframe': timeFrame,
          if (scope != null) 'scope': scope,
          if (query != null) 'query': query,
          if (createdAfter != null) 'created_after': createdAfter,
        },
      ],
    };
  }

  factory RemoteCacheFilter.fromString(Map<String, dynamic> data) {
    final d = data['cache'];
    final type = d[0];
    final usedInfos = d[1];

    return RemoteCacheFilter(
      type: type,
      eventId: usedInfos['event_id'],
      eventIds: usedInfos['event_ids'],
      extendedResponse: usedInfos['extended_response'],
      limit: usedInfos['limit'],
      pubkey: usedInfos['pubkey'],
      pubkeys: usedInfos['pubkeys'],
      userPubkey: usedInfos['user_pubkey'],
      until: usedInfos['until'],
      selector: usedInfos['selector'],
      timeFrame: usedInfos['timeframe'],
      scope: usedInfos['scope'],
      createdAfter: usedInfos['created_after'],
      query: usedInfos['query'],
    );
  }
}
