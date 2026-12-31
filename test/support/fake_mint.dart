// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';
import 'dart:io';

import 'package:bech32/bech32.dart';
import 'package:nostr_core_enhanced/cashu/core/dhke_helper.dart';
import 'package:nostr_core_enhanced/cashu/models/proof.dart';
import 'package:nostr_core_enhanced/cashu/utils/crypto_utils.dart';

String fakeInvoice(int sats, {int seed = 0}) => const Bech32Codec().encode(
  Bech32('lnbc${sats * 10}n', [
    for (var i = 0; i < 7; i++) (seed >> (5 * (6 - i))) & 31,
    ...List.filled(104, 0),
  ]),
  1000,
);

enum MeltAnswer { paid, pending, unpaid, refused, hangUpPaid, hangUp }

class FakeMint {
  static const keysetId = '00aabbccddeeff00';

  late HttpServer server;
  String get url => 'http://${server.address.host}:${server.port}';

  MeltAnswer answer = MeltAnswer.paid;
  int reserve = 0;
  int realFee = 0;
  int inputFeePPK = 0;
  int? quotedAmount;
  bool reportsState = true;
  bool canCheckQuote = true;
  bool canRestore = true;
  bool canMint = true;
  Future<void> Function()? onCheckState;
  int melts = 0;
  int swaps = 0;
  int _count = 0;

  final spent = <String>{};
  final inFlight = <String>{};
  final signed = <String, Map<String, dynamic>>{};
  final quotes = <String, Map<String, dynamic>>{};
  final mintQuotes = <String, Map<String, dynamic>>{};
  static final invoices = <String, void Function()>{};

  static final _amounts = [for (var i = 0; i < 16; i++) 1 << i];
  BigInt _key(num amount) => BigInt.from(1000003 + amount.toInt());

  Future<void> start([int port = 0]) async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    server.listen(_handle);
  }

  Future<void> stop() => server.close(force: true);

  List<Proof> proofs(List<int> amounts) => [
    for (final amount in amounts) _proof(amount, 'coin-${_count++}'),
  ];

  Proof _proof(int amount, String secret) => Proof(
    id: '$secret+$keysetId',
    keysetId: keysetId,
    amount: '$amount',
    secret: secret,
    C: (secret.hashToCurve() * _key(amount))!.ecPointToHex(),
  );

  Map<String, dynamic> _sign(Map output, int amount) {
    final signature = {
      'id': output['id'],
      'amount': amount,
      'C_': ((output['B_'] as String).pointFromHex() * _key(amount))!
          .ecPointToHex(),
    };
    signed[output['B_']] = signature;
    return signature;
  }

  void _checkInputs(List inputs) {
    for (final input in inputs) {
      final secret = input['secret'] as String;
      final expected = (secret.hashToCurve() * _key(input['amount']))!;
      final received = (input['C'] as String).toLowerCase();
      if (expected.ecPointToHex() != received) {
        throw 'invalid proof';
      }
      if (spent.contains(secret)) throw 'Token already spent';
    }
  }

  int _sum(List items) => items.fold(0, (sum, e) => sum + (e['amount'] as int));

  void _payQuote(Map<String, dynamic> quote) {
    final inputs = quote['inputs'] as List;
    final outputs = quote['outputs'] as List;
    final secrets = inputs.map((e) => e['secret'] as String);
    spent.addAll(secrets);
    inFlight.removeAll(secrets);
    final fee = (inputs.length * inputFeePPK + 999) ~/ 1000;
    final change = DhkeHelper.splitAmount(
      _sum(inputs) - (quote['amount'] as int) - realFee - fee,
    ).reversed.toList();
    quote['change'] = [
      for (var i = 0; i < change.length && i < outputs.length; i++)
        _sign(outputs[i], change[i]),
    ];
    quote['state'] = 'PAID';
    invoices[quote['request']]?.call();
  }

  void payPending() =>
      quotes.values.where((e) => e['state'] == 'PENDING').forEach(_payQuote);

  void failPending() {
    for (final quote in quotes.values.where((e) => e['state'] == 'PENDING')) {
      quote['state'] = 'UNPAID';
    }
    inFlight.clear();
  }

  Map<String, dynamic> _quoteAnswer(Map<String, dynamic> quote) => {
    'quote': quote['quote'],
    'amount': quotedAmount ?? quote['amount'],
    'fee_reserve': reserve,
    'expiry': 0,
    if (reportsState)
      'state': quote['state']
    else
      'paid': quote['state'] == 'PAID',
  };

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final text = await utf8.decodeStream(request);
    final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    Object? result;
    var status = 200;
    var hangUp = false;

    try {
      if (path == '/v1/info') {
        result = {'name': 'fake', 'nuts': {}};
      } else if (path.startsWith('/v1/keysets')) {
        result = {
          'keysets': [
            {
              'id': keysetId,
              'unit': 'sat',
              'active': true,
              'input_fee_ppk': inputFeePPK,
            },
          ],
        };
      } else if (path.startsWith('/v1/keys')) {
        result = {
          'keysets': [
            {
              'id': keysetId,
              'unit': 'sat',
              'keys': {
                for (final amount in _amounts)
                  '$amount': (CryptoUtils.getG() * _key(amount))!
                      .ecPointToHex(),
              },
            },
          ],
        };
      } else if (path == '/v1/mint/quote/bolt11') {
        final id = 'mint-${_count++}';
        final invoice = fakeInvoice(body['amount'], seed: _count + server.port);
        final quote = {
          'quote': id,
          'request': invoice,
          'amount': body['amount'],
          'state': 'UNPAID',
        };
        mintQuotes[id] = quote;
        invoices[invoice] = () => quote['state'] = 'PAID';
        result = quote;
      } else if (path == '/v1/mint/bolt11') {
        final quote = mintQuotes[body['quote']]!;
        if (quote['state'] == 'ISSUED') throw 'quote already issued';
        if (quote['state'] != 'PAID') throw 'quote not paid';
        if (!canMint) throw 'mint is busy';
        if (_sum(body['outputs']) != quote['amount']) throw 'wrong amount';
        quote['state'] = 'ISSUED';
        result = {
          'signatures': [
            for (final output in body['outputs'])
              _sign(output, output['amount']),
          ],
        };
      } else if (path == '/v1/melt/quote/bolt11') {
        final id = 'melt-${_count++}';
        final request = body['request'] as String;
        final code = request.substring(0, request.lastIndexOf('1'));
        quotes[id] = {
          'quote': id,
          'request': body['request'],
          'amount': int.parse(code.replaceAll(RegExp('[^0-9]'), '')) ~/ 10,
          'state': 'UNPAID',
        };
        result = _quoteAnswer(quotes[id]!);
      } else if (path.startsWith('/v1/melt/quote/bolt11/')) {
        if (!canCheckQuote) throw 'not now';
        result = _quoteAnswer(quotes[path.split('/').last]!);
      } else if (path == '/v1/melt/bolt11') {
        melts++;
        final quote = quotes[body['quote']]!;
        _checkInputs(body['inputs']);
        final needed =
            (quote['amount'] as int) +
            reserve +
            ((body['inputs'] as List).length * inputFeePPK + 999) ~/ 1000;
        if (_sum(body['inputs']) < needed) throw 'not enough inputs';
        quote['inputs'] = body['inputs'];
        quote['outputs'] = body['outputs'];
        switch (answer) {
          case MeltAnswer.paid:
            _payQuote(quote);
          case MeltAnswer.hangUpPaid:
            _payQuote(quote);
            hangUp = true;
          case MeltAnswer.pending:
            quote['state'] = 'PENDING';
            inFlight.addAll([
              for (final input in body['inputs']) input['secret'] as String,
            ]);
          case MeltAnswer.unpaid:
            break;
          case MeltAnswer.refused:
            throw 'no route';
          case MeltAnswer.hangUp:
            hangUp = true;
        }
        result = {
          ..._quoteAnswer(quote),
          'payment_preimage': null,
          if (quote['change'] != null) 'change': quote['change'],
        };
      } else if (path == '/v1/checkstate') {
        await onCheckState?.call();
        String stateOf(String y) {
          bool has(Set<String> secrets) =>
              secrets.any((e) => DhkeHelper.hashToCurve(e) == y);
          return has(spent)
              ? 'SPENT'
              : has(inFlight)
              ? 'PENDING'
              : 'UNSPENT';
        }

        result = {
          'states': [
            for (final y in body['Ys']) {'Y': y, 'state': stateOf(y)},
          ],
        };
      } else if (path == '/v1/restore') {
        if (!canRestore) throw 'not now';
        final known = [
          for (final output in body['outputs'])
            if (signed.containsKey(output['B_'])) output,
        ];
        result = {
          'outputs': known,
          'signatures': [for (final output in known) signed[output['B_']]],
        };
      } else if (path == '/v1/swap') {
        swaps++;
        _checkInputs(body['inputs']);
        final fee =
            ((body['inputs'] as List).length * inputFeePPK + 999) ~/ 1000;
        if (_sum(body['inputs']) - fee != _sum(body['outputs'])) {
          throw 'not balanced';
        }
        spent.addAll([
          for (final input in body['inputs']) input['secret'] as String,
        ]);
        result = {
          'signatures': [
            for (final output in body['outputs'])
              _sign(output, output['amount']),
          ],
        };
      }
    } catch (e) {
      status = 400;
      result = {'code': 20000, 'detail': '$e'};
    }

    if (hangUp) {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.destroy();
      return;
    }
    request.response
      ..statusCode = status
      ..write(jsonEncode(result));
    await request.response.close();
  }
}
