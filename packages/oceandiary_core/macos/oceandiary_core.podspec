#
# Builds the OceanDiary C++ core (src/) plus a statically linked OpenSSL (Frameworks/OpenSSLCrypto.xcframework,
# produced by tools/build_openssl.sh) into the plugin framework.
#
Pod::Spec.new do |s|
  s.name             = 'oceandiary_core'
  s.version          = '0.1.0'
  s.summary          = 'OceanDiary C++ core: encrypted notes synced over mail.'
  s.description      = 'Cross-platform core (certificates, HPKE/XChaCha20 crypto, SQLite store, sync engine) exposed through a C API.'
  s.homepage         = 'https://oceandiary.local'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'OceanDiary' => 'dev@oceandiary.local' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.vendored_frameworks = 'Frameworks/OpenSSLCrypto.xcframework'
  s.libraries = 'z', 'curl'
  s.frameworks = 'CFNetwork', 'CoreFoundation'
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '11.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) OD_BUILDING_CORE=1 OD_SHARED=1 OD_HAVE_CURL=1 SQLITE_THREADSAFE=1 SQLITE_DQS=0 SQLITE_OMIT_LOAD_EXTENSION=1 SQLITE_OMIT_DEPRECATED=1 SQLITE_HAS_CODEC=1 SQLCIPHER_CRYPTO_OPENSSL=1 SQLITE_TEMP_STORE=2',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'YES'
  }
  s.swift_version = '5.0'
end
