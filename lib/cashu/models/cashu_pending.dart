import 'dart:convert';

import 'package:nostr_core_enhanced/cashu/core/nuts/dhke.dart';
import 'package:nostr_core_enhanced/cashu/core/nuts/nut_00.dart';
import 'package:nostr_core_enhanced/cashu/models/proof.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';

enum CashuPendingType { payment, event }

class CashuPendingRow {
  const CashuPendingRow({
    required this.id,
    required this.pubkey,
    required this.type,
    required this.createdAt,
    required this.data,
  });

  factory CashuPendingRow.fromEvent(Event event) => CashuPendingRow(
    id: event.id,
    pubkey: event.pubkey,
    type: CashuPendingType.event,
    createdAt: event.createdAt,
    data: jsonEncode(event.toJson()),
  );

  final String id;
  final String pubkey;
  final CashuPendingType type;
  final int createdAt;
  final String data;

  Event toEvent() => Event.fromJson(jsonDecode(data));
}

class CashuClaim {
  const CashuClaim({
    required this.mintURL,
    required this.quote,
    required this.amount,
    this.isRefund = false,
  });

  factory CashuClaim.fromMap(Map<String, dynamic> map) => CashuClaim(
    mintURL: map['mintURL'],
    quote: map['quote'],
    amount: map['amount'],
    isRefund: map['isRefund'] ?? false,
  );

  final String mintURL;
  final String quote;
  final int amount;
  final bool isRefund;

  Map<String, dynamic> toMap() => {
    'mintURL': mintURL,
    'quote': quote,
    'amount': amount,
    'isRefund': isRefund,
  };
}

class CashuPendingPayment {
  const CashuPendingPayment({
    required this.id,
    required this.pubkey,
    required this.mintURL,
    required this.quote,
    required this.invoice,
    required this.unit,
    required this.amount,
    required this.fee,
    required this.inputs,
    required this.keysetId,
    required this.secrets,
    required this.blindingFactors,
    required this.createdAt,
    this.isPaid = false,
    this.isChangeSaved = false,
    this.claim,
  });

  factory CashuPendingPayment.fromRow(CashuPendingRow row) {
    final map = jsonDecode(row.data) as Map<String, dynamic>;
    final claim = map['claim'];
    return CashuPendingPayment(
      id: row.id,
      pubkey: row.pubkey,
      createdAt: row.createdAt,
      mintURL: map['mintURL'],
      quote: map['quote'],
      invoice: map['invoice'],
      unit: map['unit'],
      amount: map['amount'],
      fee: map['fee'],
      inputs: [
        for (final proof in map['inputs'] as List)
          Proof.fromServerJson(Map<String, Object?>.from(proof), fromDb: true),
      ],
      keysetId: map['keysetId'],
      secrets: List<String>.from(map['secrets']),
      blindingFactors: [
        for (final r in map['blindingFactors'] as List) BigInt.parse(r),
      ],
      isPaid: map['isPaid'],
      isChangeSaved: map['isChangeSaved'],
      claim: claim == null ? null : CashuClaim.fromMap(claim),
    );
  }

  final String id;
  final String pubkey;
  final String mintURL;
  final String quote;
  final String invoice;
  final String unit;
  final int amount;
  final int fee;
  final List<Proof> inputs;
  final String keysetId;
  final List<String> secrets;
  final List<BigInt> blindingFactors;
  final int createdAt;
  final bool isPaid;
  final bool isChangeSaved;
  final CashuClaim? claim;

  bool get isFinished => isPaid && isChangeSaved && claim == null;

  List<BlindedMessage> get outputs => [
    for (var i = 0; i < secrets.length; i++)
      BlindedMessage(
        id: keysetId,
        amount: 0,
        B_: Dhke.blindMessage(secrets[i], blindingFactors[i]).$1,
      ),
  ];

  CashuPendingPayment paid({required bool isChangeSaved}) =>
      _copy(isChangeSaved: isChangeSaved, claim: claim);

  CashuPendingPayment claimed() =>
      _copy(isChangeSaved: isChangeSaved, claim: null);

  CashuPendingPayment _copy({
    required bool isChangeSaved,
    required CashuClaim? claim,
  }) => CashuPendingPayment(
    id: id,
    pubkey: pubkey,
    mintURL: mintURL,
    quote: quote,
    invoice: invoice,
    unit: unit,
    amount: amount,
    fee: fee,
    inputs: inputs,
    keysetId: keysetId,
    secrets: secrets,
    blindingFactors: blindingFactors,
    createdAt: createdAt,
    isPaid: true,
    isChangeSaved: isChangeSaved,
    claim: claim,
  );

  CashuPendingRow toRow() => CashuPendingRow(
    id: id,
    pubkey: pubkey,
    type: CashuPendingType.payment,
    createdAt: createdAt,
    data: jsonEncode({
      'mintURL': mintURL,
      'quote': quote,
      'invoice': invoice,
      'unit': unit,
      'amount': amount,
      'fee': fee,
      'inputs': inputs.map((e) => e.toJson()).toList(),
      'keysetId': keysetId,
      'secrets': secrets,
      'blindingFactors': blindingFactors.map((e) => '$e').toList(),
      'isPaid': isPaid,
      'isChangeSaved': isChangeSaved,
      'claim': claim?.toMap(),
    }),
  );
}

class CashuPaymentQuote {
  const CashuPaymentQuote({
    required this.quote,
    required this.amount,
    required this.reserve,
    this.inputFee = 0,
  });

  final String quote;
  final int amount;
  final int reserve;
  final int inputFee;

  int get fee => reserve + inputFee;
  int get total => amount + fee;

  CashuPaymentQuote withInputFee(int inputFee) => CashuPaymentQuote(
    quote: quote,
    amount: amount,
    reserve: reserve,
    inputFee: inputFee,
  );
}
