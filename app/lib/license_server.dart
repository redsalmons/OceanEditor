import 'dart:convert';
import 'dart:io';

/// License server (OceanDiaryLcServer) base URL; override at build time with
/// `--dart-define=OD_LICENSE_SERVER=...` (e.g. for local testing against 127.0.0.1).
const String kLicenseServer =
    String.fromEnvironment('OD_LICENSE_SERVER', defaultValue: 'http://localhost:8080');

/// An error reported by the license server: BAD_EMAIL, LICENSE_BAD, LICENSE_UNKNOWN, RATE_LIMITED,
/// PAYMENT_BAD, PAYMENT_UNPAID, PAYMENT_UNCONFIGURED.
class LicenseServerException implements Exception {
  const LicenseServerException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

/// Binds one more sync mailbox to the license behind [code] and returns the reissued code,
/// which carries the full bound list.
Future<String> addLicenseMailbox(String code, String email) async {
  final HttpClient http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final HttpClientRequest req = await http.postUrl(Uri.parse('$kLicenseServer/v1/licenses/emails'));
    req.headers.contentType = ContentType.json;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $code');
    req.write(jsonEncode(<String, String>{'email': email}));
    final HttpClientResponse res = await req.close();
    final Map<String, dynamic> body = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    if (res.statusCode != HttpStatus.ok) {
      final Map<String, dynamic> detail = body['detail'] as Map<String, dynamic>;
      throw LicenseServerException(detail['code'] as String, detail['message'] as String);
    }
    return body['code'] as String;
  } finally {
    http.close();
  }
}

/// Verifies a store purchase on the license server and returns the activation code.
/// [platform] is `play` or `apple`; [orderId] is the Play purchase token or the App
/// Store receipt (from `PurchaseDetails.verificationData.serverVerificationData`).
Future<String> redeemPurchase({
  required String platform,
  required String orderId,
  required String email,
}) async {
  final HttpClient http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final HttpClientRequest req = await http.postUrl(Uri.parse('$kLicenseServer/v1/licenses/purchase'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(<String, String>{'platform': platform, 'order_id': orderId, 'email': email}));
    final HttpClientResponse res = await req.close();
    final Map<String, dynamic> body = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    if (res.statusCode != HttpStatus.ok) {
      final Map<String, dynamic> detail = body['detail'] as Map<String, dynamic>;
      throw LicenseServerException(detail['code'] as String, detail['message'] as String);
    }
    return body['code'] as String;
  } finally {
    http.close();
  }
}
