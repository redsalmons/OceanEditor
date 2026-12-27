import 'dart:async';
import 'dart:io';

import 'package:in_app_purchase/in_app_purchase.dart';

/// One-time non-consumable Pro product; identical product id on Play and App Store.
const String kProProductId = 'adamant.pro';

/// The store platform token the license server expects (`/v1/licenses/purchase`).
String get storePlatform => Platform.isAndroid ? 'play' : 'apple';

/// A store-side failure that is worth surfacing to the user (codes IAP_*).
class IAPException implements Exception {
  const IAPException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Queries the store for the Pro offer; null when the store or the product is unavailable.
Future<ProductDetails?> loadProOffer() async {
  if (!await InAppPurchase.instance.isAvailable()) return null;
  final ProductDetailsResponse res =
      await InAppPurchase.instance.queryProductDetails(const <String>{kProProductId});
  return res.productDetails.isEmpty ? null : res.productDetails.first;
}

/// Launches the Play/App Store billing flow for [offer] and resolves on a terminal
/// event: `purchased`/`restored` → details; cancelled → null; errors → IAPException.
Future<PurchaseDetails?> buyPro(ProductDetails offer) =>
    _waitPurchase(() => InAppPurchase.instance.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: offer)));

/// Re-fetches already-owned purchases (reinstall / new phone); resolves like [buyPro].
Future<PurchaseDetails?> restorePro() =>
    _waitPurchase(() => InAppPurchase.instance.restorePurchases());

/// Finishes a verified purchase (acknowledges it on the store side). Call this only
/// after the license server has accepted and the app redeemed the activation code.
Future<void> finishPurchase(PurchaseDetails details) {
  if (details.pendingCompletePurchase) {
    return InAppPurchase.instance.completePurchase(details);
  }
  return Future<void>.value();
}

Future<PurchaseDetails?> _waitPurchase(Future<Object?> Function() launch) async {
  final Completer<PurchaseDetails?> done = Completer<PurchaseDetails?>();
  late final StreamSubscription<List<PurchaseDetails>> sub;
  sub = InAppPurchase.instance.purchaseStream.listen((List<PurchaseDetails> batch) async {
    for (final PurchaseDetails d in batch) {
      if (done.isCompleted) return;
      switch (d.status) {
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          done.complete(d);
        case PurchaseStatus.canceled:
          done.complete(null);
        case PurchaseStatus.error:
          final String msg = d.error?.message ?? 'store error';
          if (d.error != null && d.error!.code.toLowerCase().contains('cancel')) {
            done.complete(null);
          } else if (d.error != null && d.error!.code == 'item_already_owned') {
            // Token for the previous purchase surfaces as a `restored` event.
            unawaited(InAppPurchase.instance.restorePurchases());
          } else {
            done.completeError(IAPException('IAP_FAILED', msg));
          }
        case PurchaseStatus.pending:
          break; // keep waiting
      }
    }
  }, onError: (Object e) {
    if (!done.isCompleted) done.completeError(e);
  });
  try {
    final Object? launched = await launch();
    if (launched == false) {
      throw const IAPException('IAP_UNAVAILABLE', 'store billing is unavailable');
    }
    return await done.future.timeout(const Duration(minutes: 5),
        onTimeout: () => throw const IAPException('IAP_PENDING', 'purchase timed out'));
  } finally {
    await sub.cancel();
  }
}
