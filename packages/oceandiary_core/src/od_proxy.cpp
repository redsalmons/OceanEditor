#include "od_proxy.hpp"

#include <cstdlib>
#include <map>
#include <string>

#if defined(_WIN32)
#include <windows.h>
#elif defined(__APPLE__)
#include <CFNetwork/CFNetwork.h>
#endif

namespace od::mail {

namespace {

// URL pieces without pulling in a real URL parser: we only need the host for the loopback bypass.
std::string url_host(const std::string& url) {
  const size_t scheme = url.find("://");
  const size_t begin = scheme == std::string::npos ? 0 : scheme + 3;
  const size_t end = url.find_first_of(":/", begin);
  return url.substr(begin, end == std::string::npos ? end : end - begin);
}

bool loopback_host(const std::string& host) {
  return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]";
}

// Explicit environment override, checked first on every platform: same keys libcurl honours, so this
// can never disagree with what curl would have picked up itself.
std::string env_proxy() {
  for (const char* key : {"all_proxy", "ALL_PROXY", "https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY"}) {
    const char* v = std::getenv(key);
    if (v && *v) return v;
  }
  return "";
}

#if defined(_WIN32)

// HKCU\...\Internet Settings: ProxyEnable + ProxyServer ("h:p" or "http=h:p;https=h:p;socks=h:p").
std::string win_proxy() {
  DWORD enable = 0, size = sizeof(enable);
  const char* key = "Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings";
  if (RegGetValueA(HKEY_CURRENT_USER, key, "ProxyEnable", RRF_RT_REG_DWORD, nullptr, &enable, &size) != ERROR_SUCCESS ||
      !enable)
    return "";
  char raw[512] = {};
  DWORD raw_size = sizeof(raw) - 1;
  if (RegGetValueA(HKEY_CURRENT_USER, key, "ProxyServer", RRF_RT_REG_SZ, nullptr, raw, &raw_size) != ERROR_SUCCESS ||
      raw[0] == 0)
    return "";
  std::map<std::string, std::string> by_scheme;
  std::string fallback;
  size_t pos = 0;
  const std::string list(raw);
  while (pos <= list.size()) {
    const size_t sep = list.find(';', pos);
    std::string entry = list.substr(pos, sep == std::string::npos ? sep : sep - pos);
    const size_t eq = entry.find('=');
    if (eq == std::string::npos)
      fallback = entry;  // bare "h:p" applies to every scheme
    else
      by_scheme[entry.substr(0, eq)] = entry.substr(eq + 1);
    if (sep == std::string::npos) break;
    pos = sep + 1;
  }
  // HTTPS-capable entry first, then SOCKS, then the catch-all. Mail schemes ride the HTTP CONNECT
  // tunnel, which is what the https entry describes.
  std::string proxy;
  std::string scheme = "http://";
  if (!by_scheme["https"].empty())
    proxy = by_scheme["https"];
  else if (!by_scheme["socks"].empty()) {
    proxy = by_scheme["socks"];
    scheme = "socks5://";
  } else if (!by_scheme["http"].empty())
    proxy = by_scheme["http"];
  else
    proxy = fallback;
  if (proxy.empty()) return "";
  return proxy.find("://") == std::string::npos ? scheme + proxy : proxy;
}

#elif defined(__APPLE__)

CFTypeRef cf_value(CFDictionaryRef dict, const std::string& key) {
  CFStringRef k = CFStringCreateWithCString(kCFAllocatorDefault, key.c_str(), kCFStringEncodingUTF8);
  CFTypeRef v = CFDictionaryGetValue(dict, k);
  CFRelease(k);
  return v;
}

int cf_int(CFDictionaryRef dict, const std::string& key) {
  CFTypeRef v = cf_value(dict, key);
  int n = 0;
  if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
  return n;
}

// "<prefix>Enable/Proxy/Port" entry of the system proxy dictionary as "host:port".
std::string cf_entry(CFDictionaryRef dict, const std::string& prefix) {
  CFTypeRef host = cf_value(dict, prefix + "Proxy");
  const int port = cf_int(dict, prefix + "Port");
  char buf[256] = {};
  if (!cf_int(dict, prefix + "Enable") || !port || !host || CFGetTypeID(host) != CFStringGetTypeID() ||
      !CFStringGetCString((CFStringRef)host, buf, sizeof(buf), kCFStringEncodingUTF8) || !buf[0])
    return "";
  return std::string(buf) + ":" + std::to_string(port);
}

// macOS network settings / iOS Wi-Fi proxy. HTTPS entry first so a CONNECT-capable proxy is
// preferred over a plain HTTP one, SOCKS (macOS only) as the last resort.
std::string apple_proxy() {
  CFDictionaryRef dict = CFNetworkCopySystemProxySettings();
  if (!dict) return "";
  std::string proxy;
  if (const std::string https = cf_entry(dict, "HTTPS"); !https.empty())
    proxy = "http://" + https;
  else if (const std::string http = cf_entry(dict, "HTTP"); !http.empty())
    proxy = "http://" + http;
  else if (const std::string socks = cf_entry(dict, "SOCKS"); !socks.empty())
    proxy = "socks5://" + socks;
  CFRelease(dict);
  return proxy;
}

#endif

}  // namespace

std::string system_proxy_for(const std::string& url) {
  const std::string host = url_host(url);
  if (host.empty() || loopback_host(host)) return "";
  if (const std::string env = env_proxy(); !env.empty()) return env;
#if defined(_WIN32)
  return win_proxy();
#elif defined(__APPLE__)
  return apple_proxy();
#else
  // Linux has no single system-proxy store; env vars (checked above) are the convention. Android
  // proxy apps run as a VPN, so direct connections already go through them.
  return "";
#endif
}

}  // namespace od::mail
