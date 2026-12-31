import 'dart:convert';

import 'package:nostr_core_enhanced/cashu/business/nostr/cashu_nostr_functions.dart';
import 'package:nostr_core_enhanced/cashu/core/dhke_helper.dart';
import 'package:nostr_core_enhanced/cashu/core/mint_actions.dart';
import 'package:nostr_core_enhanced/cashu/core/nuts/nut_00.dart';
import 'package:nostr_core_enhanced/cashu/core/nuts/v1/nut_11.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_pending.dart';
import 'package:nostr_core_enhanced/cashu/models/mint_model.dart';
import 'package:nostr_core_enhanced/cashu/models/proof.dart';
import 'package:nostr_core_enhanced/cashu/models/unblinding_data.dart';
import 'package:nostr_core_enhanced/cashu/utils/network/response.dart';
import 'package:nostr_core_enhanced/nostr/event.dart';
import 'package:nostr_core_enhanced/utils/utils.dart';

import '../proof/keyset_helper.dart';
import '../transaction/transaction_helper.dart';
import 'cashu_manager.dart';
import 'payment_helper.dart';
import 'proof_blinding_manager.dart';

class NutzapHelper {
  static Future<CashuResponse<String>> sendNutzapSameMint({
    required String pubkey,
    required int amount,
    required String mintUrl,
    required String p2pkPubkey,
    required String unit,
    required String memo,
    void Function(CashuActionsStatus status)? onStatusUpdate,
  }) async {
    final manager = CashuManager.shared;
    final mint = await manager.getMint(mintUrl);
    if (mint == null) {
      return CashuResponse.fromErrorMsg(
          'Selected mint $mintUrl is not available locally');
    }

    onStatusUpdate?.call(CashuActionsStatus.selectingTokens);

    // Keyset info
    final keysetInfo = await KeysetHelper.tryGetMintKeysetInfo(mint, unit);
    if (keysetInfo == null) {
      return CashuResponse.fromErrorMsg('Keyset not found for unit $unit');
    }

    // Select Inputs
    final owner = manager.pubkey;
    final selection = await PaymentHelper.selectProofs(
      mintURL: mintUrl,
      unit: unit,
      needed: (count) =>
          amount + PaymentHelper.inputFee(count, keysetInfo.inputFeePPK),
    );
    if (!selection.isSuccess) return selection.cast();

    final proofsToSpend = selection.data;
    final changeAmount = proofsToSpend.totalAmount -
        amount -
        PaymentHelper.inputFee(proofsToSpend.length, keysetInfo.inputFeePPK);

    // Prepare Outputs
    final blindedMessages = <BlindedMessage>[];
    final secrets = <String>[];
    final rs = <BigInt>[];
    final unblindingOptions = <UnblindingOption>[];

    // Target Outputs (P2PK)
    final targetPubkey = p2pkPubkey.length == 64 ? '02$p2pkPubkey' : p2pkPubkey;

    String p2pkCreator(int a) {
      final s = P2PKSecret.fromOptions(
        receivePubKeys: [targetPubkey],
        sigFlag: P2PKSecretSigFlag.inputs,
      );
      s?.refreshNonce();
      return s?.toSecretString() ?? '';
    }

    final ($1, $2, $3, _) = DhkeHelper.createBlindedMessages(
      keysetId: keysetInfo.id,
      amount: amount,
      secretCreator: p2pkCreator,
    );

    blindedMessages.addAll($1);
    secrets.addAll($2);
    rs.addAll($3);
    // Target outputs are NOT saved to local wallet (sent away)
    unblindingOptions.addAll(List.generate(
        $1.length, (_) => const UnblindingOption(isSaveToLocal: false)));

    final targetCount = $1.length;

    // Change Outputs (Regular - Random)
    if (changeAmount > 0) {
      final (c1, c2, c3, _) = DhkeHelper.createBlindedMessages(
        keysetId: keysetInfo.id,
        amount: changeAmount,
      );
      blindedMessages.addAll(c1);
      secrets.addAll(c2);
      rs.addAll(c3);
      unblindingOptions.addAll(List.generate(
          c1.length, (_) => const UnblindingOption(isSaveToLocal: true)));
    }

    // 4. Perform Swap
    onStatusUpdate?.call(CashuActionsStatus.minting);
    final swapResponse = await mint.swapAction(
      mintURL: mint.mintURL,
      proofs: proofsToSpend,
      outputs: blindedMessages,
    );

    if (!swapResponse.isSuccess) return swapResponse.cast();

    // 5. Unblind & Store Change
    final unblindingResponse =
        await ProofBlindingManager.shared.unblindingBlindedSignature((
      mint,
      unit,
      swapResponse.data,
      secrets,
      rs,
      unblindingOptions,
      ProofBlindingAction.multiMintSwap,
      '',
    ));

    if (!unblindingResponse.isSuccess) return unblindingResponse.cast();

    final allNewProofs = unblindingResponse.data;
    final targetProofs = allNewProofs.sublist(0, targetCount);
    final changeProofs = allNewProofs.sublist(targetCount);

    // 6. Delete Input Proofs & Broadcast Change
    final saved = await PaymentHelper.saveSpend(
      owner: owner,
      mintURL: mintUrl,
      unit: unit,
      spent: proofsToSpend,
      created: changeProofs,
    );
    final tokenStates = await PaymentHelper.publishSpend(saved.token);

    // 7. Send Target Token (Nutzap)
    onStatusUpdate?.call(CashuActionsStatus.broadcastingNew);
    final eventId = await NostrCashuFunctions.shared.sendNutzapEvent(
      recipientPubkey: pubkey,
      mintUrl: mintUrl,
      unit: unit,
      proofs: targetProofs,
      content: memo,
    );

    if (eventId != null) {
      tokenStates[eventId] = CashuTokenStatus.created;
    }

    if (eventId == null) {
      return CashuResponse.fromErrorMsg(
          'Failed to broadcast token. Token created.');
    }

    onStatusUpdate?.call(CashuActionsStatus.finalizing);

    // Record spending history
    await NostrCashuFunctions.shared.sendSpendingEvent(
      amount: amount,
      unit: unit,
      tokenStates: tokenStates,
      direction: CashuSpendingDirection.outgoing,
    );

    // Update balance
    await manager.updateMintBalance(mint);

    return CashuResponse.fromSuccessData(eventId);
  }

  static Future<CashuResponse<String>> sendNutzapCrossMint({
    required String pubkey,
    required int amount,
    required String sourceMintUrl,
    required String targetMintUrl,
    required String p2pkPubkey,
    required String unit,
    required String memo,
    void Function(CashuActionsStatus status)? onStatusUpdate,
  }) async {
    final manager = CashuManager.shared;
    final owner = manager.pubkey;
    final fromMint = await manager.getMint(sourceMintUrl);

    if (fromMint == null) {
      return CashuResponse.fromErrorMsg(
          'Source Mint $sourceMintUrl not found locally');
    }

    // Attempt to get target mint (locally or ad-hoc if possible - currently relying on local presence for safety)
    var toMint = await manager.getMint(targetMintUrl);
    if (toMint == null) {
      // Since we don't have ad-hoc mint support easily, verify if we can proceed.
      return CashuResponse.fromErrorMsg(
          'Target Mint $targetMintUrl is not in your wallet. Please add it to perform cross-mint zaps.');
    }

    // 1. Create Invoice on Target
    onStatusUpdate?.call(CashuActionsStatus.requestingMintQuote);
    final invoiceReceipt = await TransactionHelper.requestCreateInvoice(
      mint: toMint,
      amount: amount,
    );
    if (invoiceReceipt == null) {
      return CashuResponse.fromErrorMsg(
          'Failed to create invoice at target mint');
    }

    // 2. Melting on Source
    onStatusUpdate?.call(CashuActionsStatus.requestingMeltQuote);
    final quoteResponse = await PaymentHelper.requestQuote(
      mintURL: fromMint.mintURL,
      invoice: invoiceReceipt.request,
      unit: unit,
      expectedAmount: amount,
    );
    if (!quoteResponse.isSuccess) return quoteResponse.cast();

    onStatusUpdate?.call(CashuActionsStatus.melting);
    final payment = await PaymentHelper.pay(
      mint: fromMint,
      quote: quoteResponse.data,
      invoice: invoiceReceipt.request,
      unit: unit,
      owner: owner,
      claim: CashuClaim(
        mintURL: toMint.mintURL,
        quote: invoiceReceipt.redemptionKey,
        amount: amount,
        isRefund: true,
      ),
    );
    if (!payment.isSuccess) return payment.cast();

    // 3. Mint on Target (P2PK)
    onStatusUpdate?.call(CashuActionsStatus.minting);
    final minted = await PaymentHelper.holdingClaim(
      quoteResponse.data.quote,
      owner,
      () => _mintForRecipient(
        toMint: toMint,
        quote: invoiceReceipt.redemptionKey,
        amount: amount,
        unit: unit,
        p2pkPubkey: p2pkPubkey,
      ),
    );
    if (!minted.isSuccess) return minted.cast();

    // 4. Send via Nostr (Nutzap)
    onStatusUpdate?.call(CashuActionsStatus.broadcastingNew);
    final eventId = await NostrCashuFunctions.shared.sendNutzapEvent(
      recipientPubkey: pubkey,
      mintUrl: targetMintUrl,
      unit: unit,
      proofs: minted.data,
      content: memo,
    );

    if (eventId == null) {
      return CashuResponse.fromErrorMsg(
          'Token minted but failed to broadcast.');
    }

    onStatusUpdate?.call(CashuActionsStatus.finalizing);
    await manager.updateMintBalance(fromMint);

    return CashuResponse.fromSuccessData(eventId);
  }

  static Future<CashuResponse<List<Proof>>> _mintForRecipient({
    required IMint toMint,
    required String quote,
    required int amount,
    required String unit,
    required String p2pkPubkey,
  }) async {
    final targetPubkey = p2pkPubkey.length == 64 ? '02$p2pkPubkey' : p2pkPubkey;

    final keysetInfo = await KeysetHelper.tryGetMintKeysetInfo(toMint, unit);
    if (keysetInfo == null) {
      return CashuResponse.fromErrorMsg('Target keyset not found');
    }

    // Create P2PK blinded messages
    String p2pkCreator(int a) {
      final s = P2PKSecret.fromOptions(
        receivePubKeys: [targetPubkey],
        sigFlag: P2PKSecretSigFlag.inputs,
      );
      s?.refreshNonce();
      return s?.toSecretString() ?? '';
    }

    final (blindedMessages, secrets, rs, _) = DhkeHelper.createBlindedMessages(
      keysetId: keysetInfo.id,
      amount: amount,
      secretCreator: p2pkCreator,
    );

    final mintResponse = await toMint.requestTokensAction(
      mintURL: toMint.mintURL,
      quote: quote,
      blindedMessages: blindedMessages,
    );

    if (!mintResponse.isSuccess) return mintResponse.cast();

    // Unblind (No Save)
    return ProofBlindingManager.shared.unblindingBlindedSignature((
      toMint,
      unit,
      mintResponse.data,
      secrets,
      rs,
      List.generate(blindedMessages.length,
          (_) => const UnblindingOption(isSaveToLocal: false)),
      ProofBlindingAction.minting,
      '',
    ));
  }

  static (String? mintUrl, String? unit, List<Proof> proofs) parseNutzapEvent(
      Event event) {
    String? mintUrl;
    String? unit;
    final proofs = <Proof>[];
    for (final tag in event.tags) {
      if (tag.isEmpty) continue;
      final key = tag[0];
      if (key == 'u' && tag.length > 1) {
        mintUrl = tag[1];
      } else if (key == 'unit' && tag.length > 1) {
        unit = tag[1];
      } else if (key == 'proof' && tag.length > 1) {
        try {
          final proofMap = jsonDecode(tag[1]);
          proofs.add(Proof.fromServerJson(proofMap));
        } catch (e) {
          logger.e('Failed to parse nutzap proof: $e');
        }
      }
    }
    return (mintUrl, unit, proofs);
  }
}
