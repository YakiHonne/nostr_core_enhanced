import 'package:nostr_core_enhanced/cashu/models/proof.dart';

import '../../../utils/network/http_client.dart';
import '../../../utils/tools.dart';
import '../define.dart';
import '../nut_00.dart';

enum MeltState { unpaid, pending, paid }

MeltState meltStateOf(Map json) {
  final state = json['state'];
  if (state is String) {
    return switch (state.toUpperCase()) {
      'PAID' => MeltState.paid,
      'UNPAID' => MeltState.unpaid,
      _ => MeltState.pending,
    };
  }
  return json['paid'] == true ? MeltState.paid : MeltState.unpaid;
}

List<BlindedSignature> meltChangeOf(Map json) => [
      for (final map in Tools.getValueAs<List>(json, 'change', []))
        if (map is Map) BlindedSignature.fromServerMap(map),
    ];

class MeltQuotePayload {
  MeltQuotePayload(
    this.quote,
    this.amount,
    this.fee,
    this.state,
    this.change,
    this.expiry,
  );
  final String quote;
  final String amount;
  final String fee;
  final MeltState state;
  final List<BlindedSignature> change;
  final int? expiry;

  static MeltQuotePayload? fromServerMap(Map json) {
    final quote = Tools.getValueAs<String>(json, 'quote', '');
    final amount = json['amount'];
    final fee = json['fee_reserve'];
    final expiry = Tools.getValueAs<int?>(json, 'expiry', null);
    if (quote.isEmpty || amount is! int || fee is! int) return null;
    if (amount <= 0 || fee < 0) return null;
    return MeltQuotePayload(
      quote,
      '$amount',
      '$fee',
      meltStateOf(json),
      meltChangeOf(json),
      expiry,
    );
  }
}

class Nut5 {
  static Future<CashuResponse<MeltQuotePayload>> requestMeltQuote({
    required String mintURL,
    required String request,
    String method = 'bolt11',
    String unit = 'sat',
  }) async {
    return HTTPClient.post(
      nutURLJoin(mintURL, 'melt/quote/$method'),
      params: {
        'request': request.toString(),
        'unit': unit,
      },
      modelBuilder: (json) {
        if (json is! Map) return null;
        return MeltQuotePayload.fromServerMap(json);
      },
    );
  }

  static Future<CashuResponse<MeltQuotePayload>> checkMeltQuoteState({
    required String mintURL,
    required String quoteID,
    String method = 'bolt11',
  }) async {
    return HTTPClient.get(
      nutURLJoin(mintURL, 'melt/quote/$method/$quoteID'),
      modelBuilder: (json) {
        if (json is! Map) return null;
        return MeltQuotePayload.fromServerMap(json);
      },
    );
  }

  @Deprecated('Use Nut8.payingTheQuote instead.')
  static Future<CashuResponse<(bool paid, String paymentPreimage)>> meltToken({
    required String mintURL,
    required String quote,
    required List<Proof> inputs,
    required List<BlindedMessage> outputs,
    String method = 'bolt11',
  }) async {
    return HTTPClient.post(
      nutURLJoin(mintURL, 'melt/quote/$method'),
      params: {
        'quote': quote,
        'inputs': inputs.map((e) => e.toJson()).toList(),
      },
      modelBuilder: (json) {
        if (json is! Map) return null;
        final paid = Tools.getValueAs<bool>(json, 'paid', false);
        final preimage = Tools.getValueAs<String>(json, 'preimage', '');
        return (paid, preimage);
      },
    );
  }
}
