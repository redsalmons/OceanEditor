#pragma once
#include <string>

namespace od::mail {

// libcurl-ready proxy URL ("http://host:port" / "socks5://host:port") taken from the system proxy
// settings, or "" when none is configured. Environment variables win over OS settings (the same
// precedence libcurl itself uses). Loopback targets always bypass. Re-read on every call so OS
// changes take effect without a restart.
std::string system_proxy_for(const std::string& url);

}  // namespace od::mail
