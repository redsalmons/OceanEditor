#include "od_identity.hpp"

#include "od_cert.hpp"
#include "od_crypto.hpp"

namespace od {

std::string Identity::serial_no() const { return cert::fingerprint(ca_cert); }
std::string Identity::cert_fp() const { return cert::fingerprint(dev_cert); }

Identity Identity::generate(const std::string& account_id, const std::string& device_name) {
  Identity id;
  id.account_id = account_id;
  id.device_name = device_name;
  auto ca = crypto::ed25519_generate();
  auto dev = crypto::ed25519_generate();
  auto enc = crypto::x25519_generate();
  id.ca_secret = ca.secret;
  id.ca_cert = cert::make_identity_ca(ca.secret, "OceanDiary Device CA");
  id.dev_secret = dev.secret;
  id.dev_cert = cert::make_device_cert(ca.secret, id.ca_cert, dev.pub, "OceanDiary Device");
  id.enc_secret = enc.secret;
  id.enc_pub = enc.pub;
  id.local_key = random_bytes(32);
  return id;
}

Bytes Identity::to_secret_blob() const {
  json j = {{"v", 1},
            {"account_id", account_id},
            {"device_name", device_name},
            {"ca_cert", b64_encode(ca_cert)},
            {"ca_secret", b64_encode(ca_secret)},
            {"dev_cert", b64_encode(dev_cert)},
            {"dev_secret", b64_encode(dev_secret)},
            {"enc_secret", b64_encode(enc_secret)},
            {"enc_pub", b64_encode(enc_pub)},
            {"local_key", b64_encode(local_key)}};
  return to_bytes(j.dump());
}

Identity Identity::from_secret_blob(const Bytes& blob) {
  json j = json::parse(to_str(blob));
  if (j.at("v").get<int>() != 1) throw Error("IDENTITY_VERSION", "unsupported identity blob version");
  Identity id;
  id.account_id = j.at("account_id");
  id.device_name = j.at("device_name");
  id.ca_cert = b64_decode(j.at("ca_cert"));
  id.ca_secret = b64_decode(j.at("ca_secret"));
  id.dev_cert = b64_decode(j.at("dev_cert"));
  id.dev_secret = b64_decode(j.at("dev_secret"));
  id.enc_secret = b64_decode(j.at("enc_secret"));
  id.enc_pub = b64_decode(j.at("enc_pub"));
  id.local_key = b64_decode(j.at("local_key"));
  return id;
}

}  // namespace od
