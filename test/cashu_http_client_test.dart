import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_wallet.dart';
import 'package:nostr_core_enhanced/cashu/utils/network/http_client.dart';

const _sent = 'made-up-proof-secret';
const _received = 'made-up-blind-signature';

void main() {
  late HttpServer server;
  late int status;
  late String answer;
  late List<String> requests;
  late List<String> printed;
  late DebugPrintCallback originalDebugPrint;

  String url() => 'http://${server.address.host}:${server.port}/v1/swap';

  Future<T> recordPrints<T>(Future<T> Function() body) => runZoned(
        body,
        zoneSpecification: ZoneSpecification(
          print: (_, __, ___, line) => printed.add(line),
        ),
      );

  Future<CashuResponse<String>> swap() => HTTPClient.post<String>(
        url(),
        params: {
          'inputs': [
            {'secret': _sent}
          ]
        },
        modelBuilder: (json) => (json as Map)['signature'] as String?,
      );

  setUp(() async {
    status = HttpStatus.ok;
    answer = jsonEncode({'signature': _received});
    requests = [];
    printed = [];
    originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(await utf8.decodeStream(request));
      request.response
        ..statusCode = status
        ..write(answer);
      await request.response.close();
    });
  });

  tearDown(() async {
    debugPrint = originalDebugPrint;
    await server.close(force: true);
  });

  void expectNothingLeaked() {
    final output = printed.join('\n');
    expect(output, isNot(contains(_sent)));
    expect(output, isNot(contains(_received)));
  }

  test('a post sends and reads its data without printing it', () async {
    final response = await recordPrints(swap);

    expect(requests.single, contains(_sent));
    expect(response.isSuccess, isTrue);
    expect(response.data, _received);
    expectNothingLeaked();
  });

  test('a get reads its data without printing it', () async {
    final response = await recordPrints(
      () => HTTPClient.get<String>(
        url(),
        modelBuilder: (json) => (json as Map)['signature'] as String?,
      ),
    );

    expect(response.data, _received);
    expectNothingLeaked();
  });

  test('a refused request is not printed', () async {
    status = HttpStatus.badRequest;
    answer = jsonEncode({'code': 11001, 'detail': _received});

    final response = await recordPrints(swap);

    expect(requests.single, contains(_sent));
    expect(response.isSuccess, isFalse);
    expectNothingLeaked();
  });

  test('a broken answer fails without repeating what it said', () async {
    answer = '{"signature": "$_received';

    final posted = await recordPrints(swap);
    final got = await recordPrints(() => HTTPClient.get<String>(url()));

    for (final response in [posted, got]) {
      expect(response.isSuccess, isFalse);
      expect(response.errorMsg, isNotEmpty);
      expect(response.errorMsg, isNot(contains(_received)));
    }
    expectNothingLeaked();
  });

  test('the text of a wallet leaves out its private key', () {
    final wallet = CashuWallet(
      id: 'id',
      createdAt: 1,
      pubkey: 'made-up-pubkey',
      signSecret: _sent,
      mints: ['https://mint.example'],
    );

    expect('$wallet', contains('made-up-pubkey'));
    expect('$wallet', isNot(contains(_sent)));
    expect(wallet.toJson()['sign_secret'], _sent);
  });

  test('a request to a mint that does not answer is not printed', () async {
    final target = url();
    await server.close(force: true);

    final response = await recordPrints(
      () => HTTPClient.post<String>(target, params: {'secret': _sent}),
    );

    expect(response.isSuccess, isFalse);
    expectNothingLeaked();
  });
}
