import 'package:nostr_core_enhanced/cashu/models/proof.dart';

import '../../../utils/network/http_client.dart';
import '../../../utils/tools.dart';
import '../define.dart';
import '../nut_00.dart';
import 'nut_05.dart';

class Nut8 {
  static Future<CashuResponse<MeltResponse>> payingTheQuote({
    required String mintURL,
    required String quote,
    required List<Proof> inputs,
    required List<BlindedMessage> outputs,
    String method = 'bolt11',
  }) async {
    return HTTPClient.post(
      nutURLJoin(mintURL, 'melt/$method'),
      params: {
        'quote': quote,
        'inputs': inputs.map((e) {
          return {
            'id': e.keysetId,
            'amount': num.tryParse(e.amount) ?? 0,
            'secret': e.secret,
            'C': e.C,
          };
        }).toList(),
        'outputs': outputs.map((e) {
          return {
            'id': e.id,
            'amount': e.amount,
            'B_': e.B_,
          };
        }).toList(),
      },
      modelBuilder: (json) {
        if (json is! Map) return null;
        final preimage = Tools.getValueAs<String>(json, 'payment_preimage', '');
        return (
          meltStateOf(json) == MeltState.paid,
          preimage,
          meltChangeOf(json),
        );
      },
    );
  }
}
