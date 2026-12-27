# The Flutter tooling requires CMake 3.10+; the core needs 3.14 for OBJECT library handling.
cmake_minimum_required(VERSION 3.14)

project(oceandiary_core_library VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

# ---- OpenSSL (>= 3.2 for HPKE) -------------------------------------------------------------------------------------
# Android / Linux: static libcrypto built by tools/build_openssl.sh into third_party/openssl/<target>.
# Other platforms: system / vcpkg / Homebrew OpenSSL.
set(_od_ossl_static_dir "")
if(ANDROID)
  if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(_od_ossl_static_dir android-arm64)
  elseif(ANDROID_ABI STREQUAL "armeabi-v7a")
    set(_od_ossl_static_dir android-arm)
  elseif(ANDROID_ABI STREQUAL "x86_64")
    set(_od_ossl_static_dir android-x86_64)
  else()
    message(FATAL_ERROR "Unsupported ANDROID_ABI ${ANDROID_ABI}")
  endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(_od_ossl_static_dir linux-arm64)
  elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
    set(_od_ossl_static_dir linux-x86_64)
  else()
    message(FATAL_ERROR "Unsupported Linux arch ${CMAKE_SYSTEM_PROCESSOR}")
  endif()
endif()
if(_od_ossl_static_dir)
  set(_od_ossl_root "${CMAKE_CURRENT_LIST_DIR}/../third_party/openssl/${_od_ossl_static_dir}")
  if(NOT EXISTS "${_od_ossl_root}/lib/libcrypto.a")
    message(FATAL_ERROR "Missing ${_od_ossl_root}/lib/libcrypto.a - run tools/build_openssl.sh first")
  endif()
  add_library(od_openssl STATIC IMPORTED)
  set_target_properties(od_openssl PROPERTIES
    IMPORTED_LOCATION "${_od_ossl_root}/lib/libcrypto.a"
    INTERFACE_INCLUDE_DIRECTORIES "${_od_ossl_root}/include")
  # libssl.a is only needed by libcurl (TLS); kept out of od_openssl so the core's own link stays minimal.
  add_library(od_openssl_ssl STATIC IMPORTED)
  set_target_properties(od_openssl_ssl PROPERTIES
    IMPORTED_LOCATION "${_od_ossl_root}/lib/libssl.a"
    INTERFACE_INCLUDE_DIRECTORIES "${_od_ossl_root}/include")
else()
  if(WIN32)
    # Windows links OpenSSL statically (vcpkg triplet {x64,arm64}-windows-static-md) so the plugin DLL is self-contained.
    # tools/setup_openssl_windows.ps1 installs it and prints the OPENSSL_ROOT_DIR to export.
    set(OPENSSL_USE_STATIC_LIBS ON)
    set(OPENSSL_MSVC_STATIC_RT OFF)
  endif()
  find_package(OpenSSL 3.2 REQUIRED COMPONENTS Crypto)
  add_library(od_openssl INTERFACE)
  target_link_libraries(od_openssl INTERFACE OpenSSL::Crypto)
endif()

# ---- sources -------------------------------------------------------------------------------------------------------
set(OD_CORE_SOURCES
  od_util.cpp od_crypto.cpp od_cert.cpp od_identity.cpp od_protocol.cpp od_wire.cpp od_pairing.cpp od_mail_keys.cpp od_db.cpp od_engine.cpp od_mail.cpp
  od_mail_auth.cpp od_mail_curl.cpp od_mail_recv.cpp od_mail_send.cpp od_oauth.cpp od_proxy.cpp od_license.cpp ocean_core_api.cpp)

add_library(od_sqlite OBJECT third_party/sqlite/sqlite3.c)
# SQLCipher amalgamation (whole-database AES-256 page encryption, OpenSSL crypto provider).
target_compile_definitions(od_sqlite PRIVATE SQLITE_THREADSAFE=1 SQLITE_DQS=0 SQLITE_OMIT_LOAD_EXTENSION SQLITE_OMIT_DEPRECATED
  SQLITE_HAS_CODEC SQLCIPHER_CRYPTO_OPENSSL SQLITE_TEMP_STORE=2)
target_link_libraries(od_sqlite PRIVATE od_openssl)
set_source_files_properties(third_party/sqlite/sqlite3.c PROPERTIES COMPILE_FLAGS "-w")
if(MSVC)
  set_source_files_properties(third_party/sqlite/sqlite3.c PROPERTIES COMPILE_FLAGS "/w")
endif()

add_library(od_objs OBJECT ${OD_CORE_SOURCES})
target_include_directories(od_objs PUBLIC ${CMAKE_CURRENT_LIST_DIR})
target_link_libraries(od_objs PUBLIC od_openssl)
target_compile_definitions(od_objs PRIVATE OD_BUILDING_CORE OD_SHARED)
# OAuth provider credentials are per-deployment configuration, not source constants: inject your own
# via CMake -DOD_GOOGLE_CLIENT_ID=... / env vars of the same name (CI secrets). The compiled-in
# defaults are placeholders.
foreach(_od_cred IN ITEMS OD_GOOGLE_CLIENT_ID OD_MS_CLIENT_ID OD_GOOGLE_CLIENT_SECRET)
  if(NOT DEFINED ${_od_cred} AND DEFINED ENV{${_od_cred}})
    set(${_od_cred} "$ENV{${_od_cred}}")
  endif()
  if(DEFINED ${_od_cred} AND NOT "${${_od_cred}}" STREQUAL "")
    target_compile_definitions(od_objs PRIVATE "${_od_cred}=${${_od_cred}}")
  endif()
endforeach()
if(MSVC)
  target_compile_options(od_objs PRIVATE /W3 /utf-8)
  target_compile_definitions(od_objs PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
else()
  target_compile_options(od_objs PRIVATE -Wall -Wextra)
endif()

# ---- zlib (payload compression) ---------------------------------------------------------------------------------------
if(ANDROID)
  # The NDK ships a static libz.
  add_library(od_zlib INTERFACE)
  target_link_libraries(od_zlib INTERFACE z)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  # Linux links everything except libc/dbus statically: take the libz.a built by tools/build_zlib.sh.
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(_od_zlib_dir linux-arm64)
  else()
    set(_od_zlib_dir linux-x86_64)
  endif()
  set(_od_zlib_root "${CMAKE_CURRENT_LIST_DIR}/../third_party/zlib/${_od_zlib_dir}")
  if(NOT EXISTS "${_od_zlib_root}/lib/libz.a")
    message(FATAL_ERROR "Missing ${_od_zlib_root}/lib/libz.a - run tools/build_zlib.sh ${_od_zlib_dir} first")
  endif()
  add_library(od_zlib STATIC IMPORTED)
  set_target_properties(od_zlib PROPERTIES
    IMPORTED_LOCATION "${_od_zlib_root}/lib/libz.a"
    INTERFACE_INCLUDE_DIRECTORIES "${_od_zlib_root}/include")
else()
  if(WIN32)
    # vcpkg *-windows-static-md ships the static import lib as zs.lib/zsd.lib, which FindZLIB's name list misses.
    set(_od_zlib_root "${ZLIB_ROOT}")
    if(NOT _od_zlib_root AND DEFINED ENV{ZLIB_ROOT})
      set(_od_zlib_root "$ENV{ZLIB_ROOT}")
    endif()
    if(_od_zlib_root)
      find_library(ZLIB_LIBRARY_RELEASE NAMES zs zlib PATHS "${_od_zlib_root}/lib" NO_DEFAULT_PATH)
      find_library(ZLIB_LIBRARY_DEBUG NAMES zsd zlibd PATHS "${_od_zlib_root}/debug/lib" NO_DEFAULT_PATH)
    endif()
  endif()
  find_package(ZLIB REQUIRED)
  add_library(od_zlib INTERFACE)
  target_link_libraries(od_zlib INTERFACE ZLIB::ZLIB)
endif()
target_link_libraries(od_objs PUBLIC od_zlib)

# ---- libcurl (SMTP / IMAP). Desktop uses the system / vcpkg build; Android and Linux the static build from
# tools/build_curl.sh; without it the mail transport reports UNSUPPORTED.
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(_od_curl_static_dir linux-arm64)
  else()
    set(_od_curl_static_dir linux-x86_64)
  endif()
endif()
if(ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
  if(ANDROID)
    set(_od_curl_dir "${CMAKE_CURRENT_LIST_DIR}/../third_party/curl/android-${ANDROID_ABI}")
  else()
    set(_od_curl_dir "${CMAKE_CURRENT_LIST_DIR}/../third_party/curl/${_od_curl_static_dir}")
  endif()
  if(EXISTS "${_od_curl_dir}/lib/libcurl.a")
    add_library(od_curl STATIC IMPORTED)
    set_target_properties(od_curl PROPERTIES
      IMPORTED_LOCATION "${_od_curl_dir}/lib/libcurl.a"
      INTERFACE_INCLUDE_DIRECTORIES "${_od_curl_dir}/include"
      INTERFACE_LINK_LIBRARIES "od_openssl_ssl;od_openssl")
    set(_od_curl_target od_curl)
    target_compile_definitions(od_objs PUBLIC OD_HAVE_CURL)
  else()
    message(STATUS "Missing ${_od_curl_dir}/lib/libcurl.a - run tools/build_curl.sh first; mail sync disabled")
  endif()
else()
  # Windows: prefer the vcpkg package config (CURL_ROOT / CMAKE_PREFIX_PATH) — its imported target carries
  # CURL_STATICLIB plus transitive deps (OpenSSL, zlib, secur32, iphlpapi). Elsewhere fall back to the module.
  find_package(CURL QUIET CONFIG)
  if(NOT CURL_FOUND)
    find_package(CURL QUIET)
  endif()
  if(CURL_FOUND)
    set(_od_curl_target CURL::libcurl)
    target_compile_definitions(od_objs PUBLIC OD_HAVE_CURL)
  endif()
endif()
if(_od_curl_target)
  target_link_libraries(od_objs PUBLIC ${_od_curl_target})
endif()

function(od_link_platform_libs target)
  find_package(Threads REQUIRED)
  target_link_libraries(${target} PRIVATE od_openssl od_zlib Threads::Threads ${CMAKE_DL_LIBS} ${_od_curl_target})
  if(WIN32)
    target_link_libraries(${target} PRIVATE ws2_32 crypt32 advapi32 user32)
  endif()
  if(APPLE)
    target_link_libraries(${target} PRIVATE "-framework CFNetwork" "-framework CoreFoundation")
  endif()
  if(ANDROID)
    # SQLCipher amalgamation calls __android_log_* (sqlcipher_log / sqlcipher_profile_callback).
    target_link_libraries(${target} PRIVATE log)
  endif()
endfunction()

add_library(oceandiary_core SHARED $<TARGET_OBJECTS:od_objs> $<TARGET_OBJECTS:od_sqlite>)
od_link_platform_libs(oceandiary_core)
target_include_directories(oceandiary_core PUBLIC ${CMAKE_CURRENT_LIST_DIR})
set_target_properties(oceandiary_core PROPERTIES OUTPUT_NAME "oceandiary_core" PUBLIC_HEADER ocean_core.h)
if(ANDROID)
  # Android 15 16k page size.
  target_link_options(oceandiary_core PRIVATE "-Wl,-z,max-page-size=16384")
endif()
if(ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
  # Keep the statically linked OpenSSL/curl/zlib symbols private (same as Android).
  target_link_options(oceandiary_core PRIVATE "-Wl,--exclude-libs,ALL")
endif()

# ---- tests (standalone builds only) ---------------------------------------------------------------------------------
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  enable_testing()
  add_library(od_core_static STATIC $<TARGET_OBJECTS:od_objs> $<TARGET_OBJECTS:od_sqlite>)
  od_link_platform_libs(od_core_static)
  target_include_directories(od_core_static PUBLIC ${CMAKE_CURRENT_LIST_DIR})
  add_executable(od_tests ../tests/test_main.cpp)
  target_link_libraries(od_tests PRIVATE od_core_static)
  if(_od_curl_target)
    target_compile_definitions(od_tests PRIVATE OD_HAVE_CURL)
    target_link_libraries(od_tests PRIVATE ${_od_curl_target})
  endif()
  if(MSVC)
    target_compile_options(od_tests PRIVATE /utf-8)
  endif()
  add_test(NAME od_tests COMMAND od_tests)
  if(CURL_FOUND)
    # Needs a running SMTP/IMAP server; see tools/mail_it.sh. Skips itself when the server ports are not set.
    add_executable(od_mail_it ../tests/mail_it.cpp)
    target_link_libraries(od_mail_it PRIVATE od_core_static CURL::libcurl)
    if(MSVC)
      target_compile_options(od_mail_it PRIVATE /utf-8)
      target_compile_definitions(od_mail_it PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
    endif()
  endif()
endif()
