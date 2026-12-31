import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/cashu/business/nostr/cashu_nostr_functions.dart';
import 'package:nostr_core_enhanced/cashu/business/wallet/cashu_manager.dart';
import 'package:nostr_core_enhanced/cashu/business/wallet/nutzap_helper.dart';
import 'package:nostr_core_enhanced/cashu/business/wallet/payment_helper.dart';
import 'package:nostr_core_enhanced/cashu/core/nuts/nut_00.dart';
import 'package:nostr_core_enhanced/cashu/models/cashu_pending.dart';
import 'package:nostr_core_enhanced/cashu/models/invoice_listener.dart';
import 'package:nostr_core_enhanced/cashu/models/mint_model.dart';
import 'package:nostr_core_enhanced/cashu/models/token_model.dart';
import 'package:nostr_core_enhanced/cashu/utils/network/response.dart';
import 'package:nostr_core_enhanced/core/nostr_core_repository.dart';
import 'package:nostr_core_enhanced/db/drift_database.dart';
import 'package:nostr_core_enhanced/db/nostr_cache_manager.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/utils/utils.dart';

import 'support/fake_mint.dart';

class _Relay extends NostrCore {
  _Relay({required super.db}) : super(loadRemoteCache: false);

  bool isAccepting = true;
  final sent = <Event>[];
  Iterable<Event> kind(int kind) => sent.where((e) => e.kind == kind);

  @override
  Future<bool> sendEventAsync({
    required Event event,
    required bool setProgress,
    List<String>? relays,
    int? timeout,
  }) async {
    if (isAccepting) sent.add(event);
    return isAccepting;
  }
}

class _RefusingSigner extends Bip340EventSigner {
  _RefusingSigner(super.privateKey, super.publicKey);

  bool isRefusing = false;

  @override
  Future<String?> encrypt44(String msg, String destPubKey, {String? id}) async {
    if (isRefusing) throw Exception('refused');
    return super.encrypt44(msg, destPubKey, id: id);
  }
}

class _Listener with CashuListener {
  final paid = <String>[];
  final failed = <String>[];

  @override
  void handlePaymentCompleted(String paymentKey) => paid.add(paymentKey);
  @override
  void handlePaymentFailed(String paymentKey) => failed.add(paymentKey);
}

void main() {
  final manager = CashuManager.shared;
  final keys = Keychain.generate();
  late Directory folder;
  late NostrDatabase database;
  late NostrDB db;
  late _Relay relay;
  late _RefusingSigner signer;
  late _Listener listener;
  late FakeMint mint;
  late FakeMint other;

  Future<void> openApp() async {
    database = NostrDatabase.forTesting(
      NativeDatabase(File('${folder.path}/wallet.sqlite')),
    );
    db = NostrDB()..setDatabaseForTesting(database);
    relay = _Relay(db: db)..currentSigner = signer;
    manager
      ..nostrCore = relay
      ..pubkey = keys.public;
    NostrCashuFunctions.shared.setup(relay, keys.public);
    manager.mints.clear();
    for (final url in [mint.url, other.url]) {
      manager.mints[url] = IMint(
        pubkey: keys.public,
        mintURL: url,
        maxNutsVersion: 1,
      );
    }
    await manager.setupBalance();
  }

  Future<void> restartApp() async {
    PaymentHelper.stopWatching();
    await database.close();
    await openApp();
  }

  Future<void> fund(List<int> amounts) async {
    await NostrCashuFunctions.shared.sendTokenEvent(
      mintUrl: mint.url,
      unit: 'sat',
      proofs: mint.proofs(amounts),
    );
    await manager.setupBalance();
    relay.sent.clear();
  }

  int balance([FakeMint? of]) => manager.mints[(of ?? mint).url]!.balance;
  Future<int> stored([FakeMint? of]) async => (await db.getCashuTokensByFilter(
    mintURL: (of ?? mint).url,
    pubkey: keys.public,
  )).fold<int>(0, (sum, token) => sum + token.total);
  Future<CashuResponse<void>> pay(String invoice) =>
      manager.payInvoice(mintURL: mint.url, invoice: invoice);
  Future<List<CashuPendingRow>> unsent() =>
      db.getCashuPending(keys.public, CashuPendingType.event);

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('cashu_payment');
    signer = _RefusingSigner(keys.private, keys.public);
    mint = FakeMint();
    other = FakeMint();
    PaymentHelper.sendingTime = Duration.zero;
    await mint.start();
    await other.start();
    await openApp();
    listener = _Listener();
    manager.addListener(listener);
  });

  tearDown(() async {
    PaymentHelper.stopWatching();
    manager.removeListener(listener);
    await mint.stop();
    await other.stop();
    await database.close();
    await folder.delete(recursive: true);
  });

  group('a paid invoice', () {
    test(
      'costs the amount and the real fee, and the rest comes back',
      () async {
        mint
          ..reserve = 10
          ..realFee = 1;
        await fund([64, 32, 14 - 6, 4, 2]);
        final before = balance();

        final response = await pay(fakeInvoice(100));

        expect(response.isSuccess, isTrue);
        expect(balance(), before - 101);
        expect(await PaymentHelper.pendingPayments(), isEmpty);
        final history = await db.getCashuSpendingsByPubkey(keys.public);
        expect(history.single.amount, '101');
      },
    );

    test('gets every coin back when the reserve was not used', () async {
      mint.reserve = 10;
      await fund([64, 32, 8, 4, 2]);

      expect((await pay(fakeInvoice(100))).isSuccess, isTrue);

      expect(balance(), 10);
    });

    test(
      'keeps the change when no relay answers, and sends it later',
      () async {
        await fund([64]);
        relay.isAccepting = false;

        final response = await pay(fakeInvoice(20));

        expect(response.isSuccess, isTrue);
        expect(balance(), 44);
        final waiting = (await unsent()).map((e) => e.id).toSet();
        expect(waiting, isNotEmpty);

        await restartApp();
        expect(balance(), 44);
        expect(await NostrCashuFunctions.shared.publishPending(), isTrue);
        expect(relay.sent.map((e) => e.id).toSet(), waiting);
        expect(await unsent(), isEmpty);
      },
    );

    test(
      'keeps the change when the signer refuses, and signs it later',
      () async {
        await fund([64]);
        final spentToken = (await db.getCashuTokensByFilter(
          pubkey: keys.public,
        )).single.id;
        signer.isRefusing = true;

        expect((await pay(fakeInvoice(20))).isSuccess, isTrue);
        expect(balance(), 44);
        expect(relay.sent, isEmpty);

        expect((await pay(fakeInvoice(4, seed: 9))).isSuccess, isTrue);
        expect(balance(), 40);

        signer.isRefusing = false;
        await restartApp();
        expect(balance(), 40);
        await NostrCashuFunctions.shared.publishPending(signTokens: true);

        final token = (await db.getCashuTokensByFilter(
          pubkey: keys.public,
        )).single;
        expect(token.total, 40);
        expect(token.id, relay.kind(EventKind.CASHU_TOKEN).single.id);
        expect(token.deletedTokensIds, [spentToken]);
        final deletion = relay.kind(EventKind.EVENT_DELETION).single;
        expect(deletion.tags.single, ['e', spentToken]);
      },
    );

    test('saves the change later when the mint cannot return it yet', () async {
      mint
        ..answer = MeltAnswer.hangUpPaid
        ..canRestore = false;
      await fund([64]);

      expect((await pay(fakeInvoice(20))).isSuccess, isTrue);
      expect(balance(), 0);
      expect(await PaymentHelper.pendingPayments(), hasLength(1));

      mint.canRestore = true;
      await restartApp();
      await PaymentHelper.resolvePending();
      await PaymentHelper.resolvePending();

      expect(balance(), 44);
      expect(await stored(), 44);
      expect(await PaymentHelper.pendingPayments(), isEmpty);
    });

    test('is found again when the connection drops', () async {
      mint.answer = MeltAnswer.hangUpPaid;
      await fund([64]);

      expect((await pay(fakeInvoice(20))).isSuccess, isTrue);

      expect(balance(), 44);
      expect(mint.melts, 1);
    });
  });

  group('a pending invoice', () {
    test('is not paid, cannot be sent twice, and holds its money', () async {
      mint.answer = MeltAnswer.pending;
      await fund([64, 8]);
      final invoice = fakeInvoice(20);

      final first = await pay(invoice);
      final second = await pay(invoice);

      expect(first.isSuccess, isFalse);
      expect(first.code, ResponseCode.paymentPending);
      expect(second.code, ResponseCode.paymentPending);
      expect(mint.melts, 1);
      expect(balance(), 8);
      expect(await db.getCashuSpendingsByPubkey(keys.public), isEmpty);

      mint.answer = MeltAnswer.paid;
      expect((await pay(fakeInvoice(30, seed: 5))).isSuccess, isFalse);
      expect((await pay(fakeInvoice(8, seed: 6))).isSuccess, isTrue);
      expect(balance(), 0);

      mint.payPending();
      await PaymentHelper.resolvePending();
      expect(balance(), 44);
      expect(await stored(), 44);
    });

    test('is finished after the app was closed, with its change', () async {
      mint.answer = MeltAnswer.pending;
      await fund([64]);
      final invoice = fakeInvoice(20);
      await pay(invoice);

      await restartApp();
      expect(balance(), 0);
      await PaymentHelper.resolvePending();
      expect(listener.paid, isEmpty);

      mint.payPending();
      await PaymentHelper.resolvePending();

      expect(listener.paid, [invoice]);
      expect(balance(), 44);
      expect(await PaymentHelper.pendingPayments(), isEmpty);
    });

    test('gives the money back when it fails', () async {
      mint.answer = MeltAnswer.pending;
      await fund([64]);
      final invoice = fakeInvoice(20);
      await pay(invoice);

      mint.failPending();
      await PaymentHelper.resolvePending();

      expect(listener.failed, [invoice]);
      expect(balance(), 64);
      expect(await PaymentHelper.pendingPayments(), isEmpty);
    });

    test('is not called failed right after the connection dropped', () async {
      PaymentHelper.sendingTime = const Duration(minutes: 1);
      mint.answer = MeltAnswer.hangUp;
      await fund([64]);

      expect((await pay(fakeInvoice(20))).code, ResponseCode.paymentPending);
      await PaymentHelper.resolvePending();
      expect(balance(), 0);

      PaymentHelper.sendingTime = Duration.zero;
      await PaymentHelper.resolvePending();
      expect(balance(), 64);
    });

    test('is sent once when it is started twice at once', () async {
      await fund([64]);
      await fund([32]);
      final invoice = fakeInvoice(20);
      final quote = (await manager.getPaymentQuote(
        mintURL: mint.url,
        invoice: invoice,
      )).data;

      final results = await Future.wait([
        for (var i = 0; i < 2; i++)
          manager.payInvoice(mintURL: mint.url, invoice: invoice, quote: quote),
      ]);

      expect(results.where((e) => e.isSuccess), hasLength(1));
      expect(mint.melts, 1);
      expect(balance(), 76);
      expect(await stored(), 76);
    });

    test('settles during a sync without counting coins twice', () async {
      mint.answer = MeltAnswer.pending;
      await NostrCashuFunctions.shared.sendTokenEvent(
        mintUrl: mint.url,
        unit: 'sat',
        proofs: mint.proofs([64, 8]),
      );
      await pay(fakeInvoice(20));
      mint
        ..onCheckState = () async {
          mint
            ..onCheckState = null
            ..payPending();
          await PaymentHelper.resolvePending();
        }
        ..canCheckQuote = false;

      final syncing = manager.resyncMint(mintURL: mint.url);
      mint.canCheckQuote = true;
      await syncing;
      await PaymentHelper.resolvePending();

      expect(await stored(), 52);
      expect(balance(), 52);
    });

    test('of another account is not finished by this one', () async {
      await fund([64]);
      mint.answer = MeltAnswer.pending;
      final moving = manager.swapMintFunds(
        fromMintURL: mint.url,
        toMintURL: other.url,
        amount: 20,
      );
      manager.pubkey = 'b' * 64;
      final response = await moving;
      manager.pubkey = keys.public;

      expect(response.isSuccess, isFalse);
      expect(mint.melts, 0);
      expect(await stored(), 64);
    });

    test('stays pending while the mint cannot be asked', () async {
      mint
        ..answer = MeltAnswer.hangUp
        ..canCheckQuote = false;
      await fund([64]);

      expect((await pay(fakeInvoice(20))).code, ResponseCode.paymentPending);
      expect(balance(), 0);

      mint.canCheckQuote = true;
      await PaymentHelper.resolvePending();
      expect(balance(), 64);
    });

    test('is seen on mints that only say paid or not', () async {
      mint
        ..reportsState = false
        ..answer = MeltAnswer.pending;
      await fund([64]);

      expect((await pay(fakeInvoice(20))).code, ResponseCode.paymentPending);

      mint.payPending();
      await PaymentHelper.resolvePending();
      expect(balance(), 44);
    });
  });

  group('an invoice that was not paid', () {
    for (final reportsState in [true, false]) {
      test('fails without cost (state: $reportsState)', () async {
        mint
          ..reportsState = reportsState
          ..answer = MeltAnswer.unpaid;
        await fund([64]);

        final response = await pay(fakeInvoice(20));

        expect(response.isSuccess, isFalse);
        expect(response.code, ResponseCode.failed);
        expect(balance(), 64);
        expect(await PaymentHelper.pendingPayments(), isEmpty);
        expect(await db.getCashuSpendingsByPubkey(keys.public), isEmpty);
      });
    }

    test('says why the mint refused it', () async {
      mint.answer = MeltAnswer.refused;
      await fund([64]);

      final response = await pay(fakeInvoice(20));

      expect(response.errorMsg, 'no route');
      expect(balance(), 64);
    });
  });

  group('the fee of the mint', () {
    test('is limited to 3%, or 10 sats for small payments', () {
      expect(PaymentHelper.feeLimit(1), 10);
      expect(PaymentHelper.feeLimit(333), 10);
      expect(PaymentHelper.feeLimit(1000), 30);
    });

    test('is shown before paying and refused above the limit', () async {
      await fund([64, 32]);
      final invoice = fakeInvoice(20);

      mint.reserve = 10;
      final quote = await manager.getPaymentQuote(
        mintURL: mint.url,
        invoice: invoice,
      );
      expect(quote.data.fee, 10);
      expect(quote.data.total, 30);

      mint.reserve = 11;
      final response = await pay(invoice);
      expect(response.code, ResponseCode.mintFeeTooHigh);
      expect(mint.melts, 0);
      expect(balance(), 96);
    });

    test('counts what the mint takes for the coins', () async {
      mint
        ..reserve = 8
        ..inputFeePPK = 1000;
      await fund([32, 1]);

      final quote = await manager.getPaymentQuote(
        mintURL: mint.url,
        invoice: fakeInvoice(20),
      );
      expect(quote.data.fee, 9);
      expect((await pay(fakeInvoice(20))).isSuccess, isTrue);
      expect(balance(), 12);

      mint.inputFeePPK = 5000;
      await fund([64]);
      expect(
        (await pay(fakeInvoice(20, seed: 3))).code,
        ResponseCode.mintFeeTooHigh,
      );
      expect(mint.melts, 1);
    });

    test('cannot grow after it was shown', () async {
      await fund([64]);
      final invoice = fakeInvoice(20);
      final quote = await manager.getPaymentQuote(
        mintURL: mint.url,
        invoice: invoice,
      );
      mint.inputFeePPK = 2000;

      final response = await manager.payInvoice(
        mintURL: mint.url,
        invoice: invoice,
        quote: quote.data,
      );

      expect(response.code, ResponseCode.mintFeeTooHigh);
      expect(mint.melts, 0);
    });

    test('cannot hide in the amount', () async {
      await fund([64, 32]);
      mint.quotedAmount = 50;

      expect((await pay(fakeInvoice(20))).isSuccess, isFalse);
      expect(mint.melts, 0);
    });
  });

  group('moving money between mints', () {
    Future<CashuResponse<void>> move() => manager.swapMintFunds(
      fromMintURL: mint.url,
      toMintURL: other.url,
      amount: 20,
    );

    test('arrives at the other mint', () async {
      await fund([64]);

      expect((await move()).isSuccess, isTrue);

      expect(balance(), 44);
      expect(balance(other), 20);
      expect(await PaymentHelper.pendingPayments(), isEmpty);
    });

    test('is finished later when the other mint is busy', () async {
      await fund([64]);
      other.canMint = false;

      expect((await move()).isSuccess, isFalse);
      expect(balance(), 44);
      expect(balance(other), 0);

      other.canMint = true;
      await restartApp();
      await PaymentHelper.resolvePending();

      expect(balance(other), 20);
      expect(await PaymentHelper.pendingPayments(), isEmpty);
    });

    test('is finished later when the payment was pending', () async {
      await fund([64]);
      mint.answer = MeltAnswer.pending;

      expect((await move()).code, ResponseCode.paymentPending);

      mint.payPending();
      await PaymentHelper.resolvePending();
      expect(balance(), 44);
      expect(balance(other), 20);
    });

    test('takes a token of another mint', () async {
      other.reserve = 2;
      final token = Nut0.encodedToken(
        Token(
          entries: [
            TokenEntry(mint: other.url, proofs: other.proofs([32])),
          ],
          unit: 'sat',
        ),
      );

      final response = await manager.depositWithToken(
        ecashString: token,
        targetMintURL: mint.url,
      );

      expect(response.errorMsg, '');
      expect(balance(), 30);
      expect(balance(other), 2);
    });

    test('a zap to another mint comes back when it cannot be made', () async {
      await fund([64]);
      other.canMint = false;

      final response = await NutzapHelper.sendNutzapCrossMint(
        pubkey: keys.public,
        amount: 20,
        sourceMintUrl: mint.url,
        targetMintUrl: other.url,
        p2pkPubkey: keys.public,
        unit: 'sat',
        memo: '',
      );
      expect(response.isSuccess, isFalse);

      other.canMint = true;
      await PaymentHelper.resolvePending();
      expect(balance(), 44);
      expect(balance(other), 20);
      expect(listener.failed, hasLength(1));
      expect(listener.paid, isEmpty);
    });
  });

  group('sending tokens', () {
    test('keeps the change when no relay answers', () async {
      await fund([64]);
      relay.isAccepting = false;

      final response = await manager.createCashuToken(
        mintURL: mint.url,
        amount: 20,
      );

      expect(response.isSuccess, isTrue);
      expect(balance(), 44);
      expect(
        Nut0.decodedToken(response.data)!.entries.single.proofs.totalAmount,
        20,
      );
    });

    test('forgets the spent coins when no relay answers', () async {
      await fund([16, 4]);
      relay.isAccepting = false;

      await manager.createCashuToken(mintURL: mint.url, amount: 20);

      expect(balance(), 0);
      expect(await stored(), 0);
    });

    test('a nutzap waits for a relay instead of being lost', () async {
      await fund([64]);
      relay.isAccepting = false;

      final response = await NutzapHelper.sendNutzapSameMint(
        pubkey: keys.public,
        amount: 20,
        mintUrl: mint.url,
        p2pkPubkey: keys.public,
        unit: 'sat',
        memo: '',
      );
      expect(response.isSuccess, isTrue);
      expect(balance(), 44);

      relay.isAccepting = true;
      await NostrCashuFunctions.shared.publishPending();
      expect(relay.kind(EventKind.CASHU_NUTZAP), hasLength(1));
    });
  });
}
