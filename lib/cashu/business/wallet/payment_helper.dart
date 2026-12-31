import 'dart:async';
import 'dart:math';

import 'package:bolt11_decoder/bolt11_decoder.dart';
import 'package:decimal/decimal.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nostr_core_enhanced/cashu/models/cashu_pending.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_token_data.dart';
import 'package:nostr_core_enhanced/cashu/models/mint_model.dart';
import 'package:nostr_core_enhanced/cashu/models/proof.dart';
import 'package:nostr_core_enhanced/cashu/models/unblinding_data.dart';
import 'package:nostr_core_enhanced/nostr/utils.dart';
import 'package:nostr_core_enhanced/utils/utils.dart';

import '../../core/dhke_helper.dart';
import '../../core/nuts/define.dart';
import '../../core/nuts/dhke.dart';
import '../../core/nuts/nut_00.dart';
import '../../core/nuts/v1/nut_05.dart';
import '../../core/nuts/v1/nut_07.dart';
import '../../core/nuts/v1/nut_08.dart';
import '../../core/nuts/v1/nut_09.dart';
import '../../utils/network/response.dart';
import '../nostr/cashu_nostr_functions.dart';
import '../proof/keyset_helper.dart';
import '../transaction/transaction_helper.dart';
import 'cashu_manager.dart';

class PaymentHelper {
  static const int minimumFeeLimit = 10;
  static const int feeLimitPercent = 3;

  static const Duration _unknownQuoteAge = Duration(days: 1);
  static const Duration _unfinishedAge = Duration(days: 30);
  static const List<int> _retrySeconds = [5, 10, 20, 30, 60, 120, 300];

  static final Set<String> _inProgress = {};
  static Future<void> _queue = Future.value();
  static Future<void>? _resolving;

  @visibleForTesting
  static Duration sendingTime = const Duration(seconds: 15);

  static Timer? _retry;

  static CashuManager get _manager => CashuManager.shared;
  static NostrCashuFunctions get _nostr => NostrCashuFunctions.shared;

  static int feeLimit(int amount) =>
      max(minimumFeeLimit, amount * feeLimitPercent ~/ 100);

  static Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  static String cleanInvoice(String invoice) {
    final value = invoice.trim().toLowerCase();
    return value.startsWith('lightning:') ? value.substring(10) : value;
  }

  static int? invoiceSats(String invoice) {
    try {
      final amount = Bolt11PaymentRequest(invoice.trim()).amount;
      final sats = (amount * Decimal.fromInt(100000000)).ceil().toBigInt();
      return sats > BigInt.zero ? sats.toInt() : null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<CashuPendingPayment>> pendingPayments([
    String? owner,
  ]) async {
    final rows = await _manager.db.getCashuPending(
      owner ?? _manager.pubkey,
      CashuPendingType.payment,
    );
    return rows.map(CashuPendingPayment.fromRow).toList();
  }

  static Future<Set<String>> reservedSecrets(String owner) async => {
    for (final payment in await pendingPayments(owner))
      if (!payment.isPaid) ...payment.inputs.map((e) => e.secret),
  };

  static Future<CashuResponse<List<Proof>>> selectProofs({
    required String mintURL,
    required String unit,
    required int Function(int count) needed,
    Set<String>? allowedSecrets,
  }) async {
    final owner = _manager.pubkey;
    final reserved = await reservedSecrets(owner);
    final tokens = await _manager.db.getCashuTokensByFilter(
      mintURL: mintURL,
      pubkey: owner,
    );
    final seen = <String>{};
    final proofs = [
      for (final token in tokens.where((e) => e.unit == unit))
        for (final proof in token.proofs)
          if (!reserved.contains(proof.secret) &&
              (allowedSecrets?.contains(proof.secret) ?? true) &&
              seen.add(proof.secret))
            proof,
    ];

    final selected = <Proof>[];
    var gathered = 0;
    for (final proof in proofs) {
      if (gathered >= needed(selected.length)) break;
      selected.add(proof);
      gathered += proof.amountNum;
    }

    if (gathered < needed(selected.length)) {
      return CashuResponse.fromErrorMsg('Insufficient balance');
    }
    return CashuResponse.fromSuccessData(selected);
  }

  static Future<({CashuTokenData? token, bool wasOwned})> saveSpend({
    required String owner,
    required String mintURL,
    required String unit,
    required List<Proof> spent,
    required List<Proof> created,
    CashuPendingPayment? payment,
  }) => _exclusive(() async {
    final tokens = await _manager.db.getCashuTokensByFilter(
      mintURL: mintURL,
      pubkey: owner,
    );
    final spentSecrets = spent.map((e) => e.secret).toSet();
    final touched = tokens
        .where((e) => e.proofs.any((p) => spentSecrets.contains(p.secret)))
        .toList();
    final knownSecrets = {
      for (final token in tokens)
        for (final proof in token.proofs) proof.secret,
    };
    final proofs = [
      ...created.where((e) => !knownSecrets.contains(e.secret)),
      for (final token in touched)
        ...token.proofs.where((e) => !spentSecrets.contains(e.secret)),
    ];

    final pending = [
      if (payment != null && !payment.isFinished) payment.toRow(),
    ];
    final finished = [if (payment != null && payment.isFinished) payment.id];

    if (touched.isEmpty && proofs.isEmpty) {
      await _manager.db.replaceCashuTokens(
        pending: pending,
        finishedPendingIds: finished,
      );
      return (token: null, wasOwned: false);
    }

    final token = await _nostr.saveToken(
      mintUrl: mintURL,
      unit: unit,
      proofs: proofs,
      deletedTokenIds: touched.map((e) => e.id).toList(),
      pending: pending,
      finishedPendingIds: finished,
      owner: owner,
    );
    return (token: token, wasOwned: touched.isNotEmpty);
  });

  static Future<Map<String, CashuTokenStatus>> publishSpend(
    CashuTokenData? token,
  ) async {
    if (token == null) return {};
    final id = await _nostr.publishToken(token);
    return {
      for (final deleted in token.deletedTokensIds)
        deleted: CashuTokenStatus.destroyed,
      if (token.proofs.isNotEmpty) id: CashuTokenStatus.created,
    };
  }

  static Future<CashuResponse<CashuPaymentQuote>> requestQuote({
    required String mintURL,
    required String invoice,
    required String unit,
    int? expectedAmount,
  }) async {
    final amount = invoiceSats(invoice);
    if (amount == null ||
        (expectedAmount != null && expectedAmount != amount)) {
      return CashuResponse.fromErrorMsg('Invalid invoice');
    }

    final response = await Nut5.requestMeltQuote(
      mintURL: mintURL,
      request: invoice,
      unit: unit,
    );
    if (!response.isSuccess) return response.cast();

    final quote = response.data;
    if (int.parse(quote.amount) > amount) {
      return CashuResponse.fromErrorMsg(
        'The mint asked for a different amount than the invoice',
      );
    }

    return _checkedQuote(
      CashuPaymentQuote(
        quote: quote.quote,
        amount: amount,
        reserve: int.parse(quote.fee),
      ),
    );
  }

  static CashuResponse<CashuPaymentQuote> _checkedQuote(
    CashuPaymentQuote quote,
  ) {
    final limit = feeLimit(quote.amount);
    if (quote.fee <= limit) return CashuResponse.fromSuccessData(quote);
    return CashuResponse(
      code: ResponseCode.mintFeeTooHigh,
      errorMsg:
          'The mint asks for a fee of ${quote.fee} sats. '
          'The limit for this payment is $limit sats',
      data: quote,
    );
  }

  static int inputFee(int count, int inputFeePPK) =>
      (count * max(0, inputFeePPK) + 999) ~/ 1000;

  static Future<CashuResponse<CashuPaymentQuote>> fullQuote({
    required IMint mint,
    required CashuPaymentQuote quote,
    required String unit,
  }) async {
    final keyset = await KeysetHelper.tryGetMintKeysetInfo(mint, unit);
    if (keyset == null) return CashuResponse.fromErrorMsg('Keyset is empty');

    final selection = await selectProofs(
      mintURL: mint.mintURL,
      unit: unit,
      needed: (count) =>
          quote.withInputFee(inputFee(count, keyset.inputFeePPK)).total,
    );
    if (!selection.isSuccess) return selection.cast();

    return _checkedQuote(
      quote.withInputFee(inputFee(selection.data.length, keyset.inputFeePPK)),
    );
  }

  static Future<CashuResponse<void>> pay({
    required IMint mint,
    required CashuPaymentQuote quote,
    required String invoice,
    required String unit,
    required String owner,
    int? shownFee,
    List<Proof>? proofs,
    CashuClaim? claim,
  }) async {
    final keyset = await KeysetHelper.tryGetMintKeysetInfo(mint, unit);
    if (keyset == null || keyset.keyset.isEmpty) {
      return CashuResponse.fromErrorMsg('Keyset is empty');
    }

    final recorded = await _exclusive<CashuResponse<CashuPendingPayment>>(
      () async {
        if (_manager.pubkey != owner) {
          return CashuResponse.fromErrorMsg('The account has changed');
        }

        final waiting = await pendingPayments(owner);
        if (waiting.any(
          (e) => e.quote == quote.quote || (!e.isPaid && e.invoice == invoice),
        )) {
          return CashuResponse(
            code: ResponseCode.paymentPending,
            errorMsg: 'The payment is pending',
          );
        }

        final selection = proofs != null
            ? CashuResponse.fromSuccessData(proofs)
            : await selectProofs(
                mintURL: mint.mintURL,
                unit: unit,
                needed: (count) => quote
                    .withInputFee(inputFee(count, keyset.inputFeePPK))
                    .total,
              );
        if (!selection.isSuccess) return selection.cast();

        final inputs = selection.data;
        final full = quote.withInputFee(
          inputFee(inputs.length, keyset.inputFeePPK),
        );
        if (inputs.totalAmount < full.total) {
          return CashuResponse.fromErrorMsg('Insufficient balance');
        }

        final checked = _checkedQuote(full);
        if (!checked.isSuccess) return checked.cast();
        if (shownFee != null && full.fee > shownFee) {
          return CashuResponse(
            code: ResponseCode.mintFeeTooHigh,
            errorMsg: 'The fee of the mint has changed. Please try again',
          );
        }

        final (_, secrets, blindingFactors, _) = DhkeHelper.createBlankOutputs(
          keysetId: keyset.id,
          amount: inputs.totalAmount - full.amount - full.inputFee,
        );

        final payment = CashuPendingPayment(
          id: uuid.v4(),
          pubkey: owner,
          mintURL: mint.mintURL,
          quote: quote.quote,
          invoice: invoice,
          unit: unit,
          amount: quote.amount,
          fee: full.fee,
          inputs: inputs,
          keysetId: keyset.id,
          secrets: secrets,
          blindingFactors: blindingFactors,
          createdAt: currentUnixTimestampSeconds(),
          claim: claim,
        );

        _inProgress.add(payment.id);
        await _manager.db.replaceCashuTokens(pending: [payment.toRow()]);
        return CashuResponse.fromSuccessData(payment);
      },
    );
    if (!recorded.isSuccess) return recorded.cast();

    final payment = recorded.data;
    var isClaimHeld = false;
    var isPaid = false;
    try {
      final response = await Nut8.payingTheQuote(
        mintURL: payment.mintURL,
        quote: payment.quote,
        inputs: payment.inputs,
        outputs: payment.outputs,
      );

      if (response.isSuccess && response.data.$1) {
        isPaid = true;
        await _settle(payment, response.data.$3, isFinalAnswer: true);
        isClaimHeld = claim != null;
        return CashuResponse.fromSuccessData(null);
      }

      switch (await _resolve(payment, hasAnswer: response.hasAnswer)) {
        case MeltState.paid:
          isClaimHeld = claim != null;
          return CashuResponse.fromSuccessData(null);
        case MeltState.unpaid:
          return CashuResponse.fromErrorMsg(
            response.isSuccess || response.errorMsg.isEmpty
                ? 'The payment failed'
                : response.errorMsg,
          );
        case MeltState.pending:
          return CashuResponse(
            code: ResponseCode.paymentPending,
            errorMsg: 'The payment is pending',
          );
      }
    } catch (e) {
      logger.e(() => '[Cashu - pay] ${e.runtimeType}');
      if (isPaid) return CashuResponse.fromSuccessData(null);
      return CashuResponse(
        code: ResponseCode.paymentPending,
        errorMsg: 'The payment is pending',
      );
    } finally {
      if (!isClaimHeld) _inProgress.remove(payment.id);
      await _manager.updateMintBalance(mint);
      watch();
    }
  }

  static Future<MeltState> _resolve(
    CashuPendingPayment payment, {
    bool hasAnswer = false,
  }) async {
    if (payment.isPaid) {
      await _finish(payment);
      return MeltState.paid;
    }

    var quote = await _readQuote(payment);
    if (quote?.state == MeltState.paid) {
      await _settle(payment, quote!.change);
      return MeltState.paid;
    }
    if (quote?.state == MeltState.pending) return MeltState.pending;

    final states = await Nut7.requestTokenState(
      mintURL: payment.mintURL,
      proofs: payment.inputs,
    );
    if (!states.isSuccess) return MeltState.pending;

    if (quote == null) {
      if (_age(payment) < _unknownQuoteAge) return MeltState.pending;
      if (states.data.every((e) => e == TokenState.burned)) {
        await _settle(payment, const []);
        return MeltState.paid;
      }
    }

    if (states.data.contains(TokenState.inFlight)) return MeltState.pending;

    if (states.data.contains(TokenState.burned) && quote != null) {
      quote = await _readQuote(payment);
      if (quote?.state == MeltState.paid) {
        await _settle(payment, quote!.change);
        return MeltState.paid;
      }
      if (quote?.state != MeltState.unpaid) return MeltState.pending;
    }

    if (!hasAnswer && _age(payment) < sendingTime) return MeltState.pending;

    await _manager.db.replaceCashuTokens(finishedPendingIds: [payment.id]);
    return MeltState.unpaid;
  }

  static Duration _age(CashuPendingPayment payment) =>
      Duration(seconds: currentUnixTimestampSeconds() - payment.createdAt);

  static Future<MeltQuotePayload?> _readQuote(
    CashuPendingPayment payment,
  ) async {
    final response = await Nut5.checkMeltQuoteState(
      mintURL: payment.mintURL,
      quoteID: payment.quote,
    );
    return response.isSuccess && response.data.quote == payment.quote
        ? response.data
        : null;
  }

  static Future<void> _settle(
    CashuPendingPayment payment,
    List<BlindedSignature> signatures, {
    bool isFinalAnswer = false,
  }) async {
    final change = signatures.isEmpty && isFinalAnswer
        ? const <Proof>[]
        : await _readChange(payment, signatures);

    final updated = payment.paid(isChangeSaved: change != null);
    final (:token, :wasOwned) = await saveSpend(
      owner: payment.pubkey,
      mintURL: payment.mintURL,
      unit: payment.unit,
      spent: payment.inputs,
      created: change ?? const [],
      payment: updated,
    );

    final tokenStates = await publishSpend(token);
    if (!wasOwned) return;
    await _nostr.sendSpendingEvent(
      amount: change == null
          ? payment.amount + payment.fee
          : payment.inputs.totalAmount - change.totalAmount,
      unit: payment.unit,
      tokenStates: tokenStates,
      direction: CashuSpendingDirection.outgoing,
      owner: payment.pubkey,
    );
  }

  static Future<List<Proof>?> _readChange(
    CashuPendingPayment payment,
    List<BlindedSignature> signatures,
  ) async {
    try {
      final signed = <(int, BlindedSignature)>[];

      if (signatures.isNotEmpty) {
        if (signatures.length > payment.secrets.length) return null;
        signed.addAll(signatures.indexed);
      } else {
        final outputs = payment.outputs;
        final restored = await Nut9.requestRestoreSignatures(
          mintURL: payment.mintURL,
          blindedMessages: outputs,
        );
        if (!restored.isSuccess) return null;
        for (final (message, signature) in restored.data) {
          final index = outputs.indexWhere((e) => e.B_ == message.B_);
          if (index == -1) return null;
          signed.add((index, signature));
        }
      }

      return await Dhke.constructProofs(
        data: [
          for (final (index, signature) in signed)
            UnblindingData.fromSignature(
              signature: signature,
              mintURL: payment.mintURL,
              action: ProofBlindingAction.melt,
              actionValue: '',
              unit: payment.unit,
              r: '${payment.blindingFactors[index]}',
              secret: payment.secrets[index],
            ),
        ],
        keysFetcher: KeysetHelper.keysetFetcher,
      );
    } catch (e) {
      logger.e(() => '[Cashu - readChange] ${e.runtimeType}');
      return null;
    }
  }

  static Future<void> _finish(CashuPendingPayment payment) async {
    var current = payment;

    if (!current.isChangeSaved) {
      final change = await _readChange(current, const []);
      if (change != null) {
        current = current.paid(isChangeSaved: true);
        final saved = await saveSpend(
          owner: current.pubkey,
          mintURL: current.mintURL,
          unit: current.unit,
          spent: const [],
          created: change,
          payment: current,
        );
        await publishSpend(saved.token);
      }
    }

    if (current.claim != null) {
      final response = await _claimTokens(current);
      if (response.isSuccess) current = current.claimed();
    }

    if (!current.isFinished && _age(current) > _unfinishedAge) {
      await _manager.db.replaceCashuTokens(finishedPendingIds: [current.id]);
    }
  }

  static Future<CashuPendingPayment?> _readPayment(
    String quote,
    String owner,
  ) async =>
      (await pendingPayments(owner)).where((e) => e.quote == quote).firstOrNull;

  static Future<CashuResponse<void>> claimQuote(
    String quote,
    String owner,
  ) async {
    final payment = await _readPayment(quote, owner);
    if (payment?.claim == null) return CashuResponse.fromSuccessData(null);
    try {
      return await _claimTokens(payment!);
    } finally {
      _inProgress.remove(payment!.id);
    }
  }

  static Future<CashuResponse<T>> holdingClaim<T>(
    String quote,
    String owner,
    Future<CashuResponse<T>> Function() mintTokens,
  ) async {
    final payment = await _readPayment(quote, owner);
    try {
      final response = await mintTokens();
      if (response.isSuccess && payment != null) {
        await saveSpend(
          owner: payment.pubkey,
          mintURL: payment.mintURL,
          unit: payment.unit,
          spent: const [],
          created: const [],
          payment: payment.claimed(),
        );
      }
      return response;
    } finally {
      if (payment != null) _inProgress.remove(payment.id);
    }
  }

  static Future<CashuResponse<void>> _claimTokens(
    CashuPendingPayment payment,
  ) async {
    final claim = payment.claim!;
    final mint = await _manager.getMint(claim.mintURL);
    if (mint == null) return CashuResponse.fromErrorMsg('Mint not found');

    final response = await TransactionHelper.requestTokensFromMint(
      mint: mint,
      quoteID: claim.quote,
      amount: claim.amount,
      unit: payment.unit,
    );
    if (!response.isSuccess) return response.cast();

    final saved = await saveSpend(
      owner: payment.pubkey,
      mintURL: mint.mintURL,
      unit: payment.unit,
      spent: const [],
      created: response.data,
      payment: payment.claimed(),
    );
    final tokenStates = await publishSpend(saved.token);
    if (tokenStates.isNotEmpty) {
      await _nostr.sendSpendingEvent(
        amount: claim.amount,
        unit: payment.unit,
        tokenStates: tokenStates,
        direction: CashuSpendingDirection.incoming,
        owner: payment.pubkey,
      );
    }
    await _manager.updateMintBalance(mint);
    return CashuResponse.fromSuccessData(null);
  }

  static Future<void> resolvePending() =>
      _resolving ??= _resolvePending().whenComplete(() => _resolving = null);

  static Future<void> _resolvePending() async {
    final owner = _manager.pubkey;
    for (final payment in await pendingPayments(owner)) {
      if (_manager.pubkey != owner) return;
      if (!_inProgress.add(payment.id)) continue;

      try {
        final state = await _resolve(payment);
        final mint = _manager.mints[payment.mintURL];
        if (mint != null) await _manager.updateMintBalance(mint);
        if (state == MeltState.pending) continue;

        final claim = payment.claim;
        if (state == MeltState.paid && claim == null) {
          if (!payment.isPaid) {
            _manager.notifyListenerForPaymentCompleted(payment.invoice);
          }
          continue;
        }

        if (state == MeltState.paid) {
          final claimed = payment.isPaid
              ? (await _readPayment(payment.quote, owner))?.claim == null
              : (await claimQuote(payment.quote, owner)).isSuccess;
          if (!claimed) continue;
        }

        if (state == MeltState.unpaid || claim!.isRefund) {
          _manager.notifyListenerForPaymentFailed(payment.invoice);
        } else {
          _manager.notifyListenerForPaymentCompleted(payment.invoice);
        }
      } catch (e) {
        logger.e(() => '[Cashu - resolvePending] ${e.runtimeType}');
      } finally {
        _inProgress.remove(payment.id);
      }
    }
  }

  static void stopWatching() {
    _retry?.cancel();
    _retry = null;
  }

  static void watch() => _schedule(0);

  static void _schedule(int attempt) {
    stopWatching();
    final owner = _manager.pubkey;
    _retry = Timer(
      Duration(seconds: _retrySeconds[min(attempt, _retrySeconds.length - 1)]),
      () async {
        try {
          if (_manager.pubkey != owner) return;
          await resolvePending();
          final isPublished = await _nostr.publishPending();
          if (_manager.pubkey != owner) return;
          if (!isPublished || (await pendingPayments(owner)).isNotEmpty) {
            _schedule(attempt + 1);
          }
        } catch (e) {
          logger.e(() => '[Cashu - watch] ${e.runtimeType}');
          _schedule(attempt + 1);
        }
      },
    );
  }
}
