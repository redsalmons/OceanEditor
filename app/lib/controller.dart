import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, rootBundle;
import 'package:oceandiary_core/oceandiary_core.dart';
import 'package:path_provider/path_provider.dart';

import 'l10n.dart';
import 'license_server.dart' as license_server;
import 'mail_accounts.dart';
import 'mail_oauth.dart';
import 'mail_presets.dart';
import 'secure_store.dart';

/// Local save state (distinct from the remote sync state): Idle -> Dirty -> Saving -> Saved.
enum SaveState { saved, dirty, saving }

enum ListFilter { all, pinned, todos, calendar, trash }

enum SortMode { updated, created, title }

const String _storeKey = 'oceandiary.storage.v1';
// Legacy per-item keys, read once for migration into [_storeKey].
const String _identityKey = 'oceandiary.identity.v1';
const String _mailConfigKey = 'oceandiary.mail.config.v1';
const String _mailSecretKey = 'oceandiary.mail.secret.v1';
/// SQLCipher key for the local database: 32 random bytes (hex), generated on first launch and kept only in the
/// platform secure store (Keychain on Apple, Keystore on Android, DPAPI-protected credentials on Windows).
const String _dbKeyKey = 'oceandiary.db.key.v1';
/// Test builds can replace the compiled-in license verify key (base64 Ed25519 public key)
/// with `--dart-define=OD_LICENSE_PUB=...` so a local license server can issue codes.
const String _licensePubOverride = String.fromEnvironment('OD_LICENSE_PUB');
const Duration kAutoSync = Duration(seconds: 30);
const Duration kDebounce = Duration(milliseconds: 350);
const double kDefaultTextWidth = 720;
const double kMinTextWidth = 480;

class AppController extends ChangeNotifier {
  OceanCore? _core;
  Timer? _debounce;
  Timer? _autoSync;
  AppController({SecretStore? secrets, Future<Directory> Function()? dataDir})
      : _secrets = secrets ?? SecretStore.platform(),
        _dataDir = dataDir ?? getApplicationSupportDirectory;
  final SecretStore _secrets;
  final Future<Directory> Function() _dataDir;

  /// Max width of the note text column; 720 keeps a readable line length.
  final ValueNotifier<double> textWidth = ValueNotifier<double>(kDefaultTextWidth);

  bool ready = false;
  String? fatalError;
  String? notice;

  List<Map<String, dynamic>> notes = <Map<String, dynamic>>[];
  Map<String, dynamic>? current;
  String? selectedId;
  String query = '';
  ListFilter filter = ListFilter.all;
  String? folderFilter;
  String? tagFilter;
  SortMode sortMode = SortMode.updated;
  DateTime? selectedDay;
  List<Map<String, dynamic>> allNotes = <Map<String, dynamic>>[];
  int trashCount = 0;
  SaveState saveState = SaveState.saved;
  bool syncing = false;
  List<Map<String, dynamic>> devices = <Map<String, dynamic>>[];
  Map<String, dynamic> status = <String, dynamic>{};
  /// Pro unlock state: the stored license record or {"pro": false}; refreshed together with [status].
  Map<String, dynamic> license = const <String, dynamic>{'pro': false};
  bool get pro => license['pro'] == true;
  ThemeMode themeMode = ThemeMode.system;

  /// Saved mail account (non-secret part), or null while the in-memory demo mailbox is used.
  Map<String, dynamic>? mailConfig;
  final Map<String, Map<String, dynamic>> _configs = {};
  Iterable<Map<String, dynamic>> get mailConfigs => _configs.values;
  Map<String, dynamic>? savedMailAccount(String address) => _configs[mailKey(address)];

  Future<void> _mailWrite = Future.value();
  Future<void> _updateAccounts(void Function(MailAccounts) change) {
    final next = _mailWrite.then((_) async {
      final store = await _readStore();
      change(MailAccounts(store));
      await _writeStore(store);
    });
    _mailWrite = next.catchError((Object _) {});
    return next;
  }

  /// OAuth2 access token for the mail account — memory only, never persisted or logged. The
  /// long-lived refresh token sits in the secure store's mailSecret slot; [_transportSecret]
  /// exchanges it for a fresh access token whenever the cached one is expired or missing.
  String? _oauthAccess;
  DateTime? _oauthAccessUntil;

  /// Path of the extracted Mozilla CA bundle; merged into every mail config as `caBundle`.
  static String caBundlePath = '';

  /// Debug log inside the app data dir; a relative path is unwritable on iOS and silently froze sync there.
  static String _logPath = 'od_sync_debug.log';

  static void _logSync(String line) {
    debugPrint(line);
    try {
      File(_logPath).writeAsStringSync('${DateTime.now()} $line\n', mode: FileMode.append);
    } on FileSystemException { /* debug log is best-effort */ }
  }

  /// One-shot alert for the UI (quota / rejection / auth); the UI shows it once and calls [clearAlert].
  /// Junk-folder findings use the banner under the search field instead, signalled by [junkGeneration].
  SyncAlert? pendingAlert;
  final Set<String> _shownAlerts = <String>{};

  /// Stray-protocol-mail detection: a new [junkGeneration] is raised every time a folder scan finds
  /// diary mail outside INBOX (each scan re-alerts). [junkActive] is the last scan's outcome, so the
  /// banner disappears automatically once a later scan reports the folders clean.
  int junkGeneration = 0;
  bool junkActive = false;
  int junkCount = 0;
  int _lastJunkAt = 0;

  OceanCore get core => _core!;

  /// Set when a local database exists but its key is missing from the secure store (e.g. Android backup restored the
  /// files but not the Keystore, or the Windows profile moved). Startup stops instead of creating a new identity.
  File? orphanedDb;

  /// All secrets live in ONE secure-store item so macOS asks for access once, not per key.
  Future<Map<String, dynamic>> _readStore() async {
    String? raw = await _secrets.read(_storeKey);
    if (raw != null) return jsonDecode(raw) as Map<String, dynamic>;
    // One-time migration from the legacy per-item keys.
    final Map<String, dynamic> store = <String, dynamic>{};
    final String? id = await _secrets.read(_identityKey);
    final String? dbk = await _secrets.read(_dbKeyKey);
    final String? cfg = await _secrets.read(_mailConfigKey);
    final String? sec = await _secrets.read(_mailSecretKey);
    if (id != null) store['identity'] = id;
    if (dbk != null) store['dbKey'] = dbk;
    if (cfg != null) store['mailConfig'] = cfg;
    if (sec != null) store['mailSecret'] = sec;
    if (store.isNotEmpty) {
      await _writeStore(store);
      for (final String k in <String>[_identityKey, _dbKeyKey, _mailConfigKey, _mailSecretKey]) {
        await _secrets.delete(k);
      }
    }
    return store;
  }

  Future<void> _writeStore(Map<String, dynamic> store) => _secrets.write(_storeKey, jsonEncode(store));

  Future<void> init() async {
    _initDeepLinks();
    fatalError = null;
    orphanedDb = null;
    try {
      final Directory dir = await _dataDir();
      await dir.create(recursive: true);
      // Mobile OpenSSL has no CA store; ship the Mozilla bundle and hand its path to every transport config.
      final File caFile = File('${dir.path}${Platform.pathSeparator}cacert.pem');
      await caFile.writeAsBytes((await rootBundle.load('assets/cacert.pem')).buffer.asUint8List());
      caBundlePath = caFile.path;
      _logPath = '${dir.path}${Platform.pathSeparator}od_sync_debug.log';
      final File db = File('${dir.path}${Platform.pathSeparator}oceandiary.db');
      final Map<String, dynamic> store = await _readStore();
      String? blob = store['identity'] as String?;
      if (blob == null) {
        if (db.existsSync()) {
          orphanedDb = db;
          fatalError = S.fatalDbLocked(db.path);
          notifyListeners();
          return;
        }
        final OceanIdentity id = OceanCore.generateIdentity(
          accountId: 'acct_${_randomHex(8)}',
          deviceName: await _platformDeviceName(),
        );
        blob = id.secretBlob;
        store['identity'] = blob;
      }
      String? dbKey = store['dbKey'] as String?;
      if (dbKey == null) {
        dbKey = _randomHex(32);
        store['dbKey'] = dbKey;
      }
      final accounts = MailAccounts(store)..migrate();
      await _writeStore(store);
      _core = OceanCore.open(dbPath: db.path, secretBlob: blob, dbKey: dbKey,
          options: _licensePubOverride.isEmpty ? null : <String, Object?>{'license_pub': _licensePubOverride});
      for (final config in accounts.configs) {
        _configs[mailKey(config['address'] as String)] = <String, dynamic>{...presetConfigFor(config)};
      }
      mailConfig = _configs[accounts.active];
      if (mailConfig != null) {
        final secret = accounts.secret(accounts.active!)!;
        mailConfig!['caBundle'] = caBundlePath;
        try {
          _core!.useMailTransport(mailConfig!, await _transportSecret(mailConfig!, secret, accounts: accounts));
          _startAutoSync();
          _logSync('INIT transport bound ${mailConfig!['send']}/${mailConfig!['folder'] ?? 'INBOX'}');
        } on OceanCoreException catch (e) {
          // An OAuth refresh can fail when the grant was revoked; offer the one-tap re-auth dialog.
          _logSync('INIT_ERR ${e.code} ${e.message}');
          if (e.code == 'PRO_REQUIRED' || e.code == 'LICENSE_EMAIL') {
            // No license (or bound to another mailbox): keep the saved account record but stay unbound.
            mailConfig = null;
          } else {
          notice = S.syncFailed(e.code, e.message);
          if (e.code == 'AUTH_FAILED' && mailConfig!['oauthProvider'] != null) {
            pendingAlert = SyncAlert(key: 'fetch:AUTH_FAILED', title: S.alertAuthTitle,
                short: S.alertAuthTitle, message: '${S.alertAuthMsg}\n${e.message}');
          }
          }
        } catch (e) {
          _logSync('INIT_ERR $e');
          rethrow;
        }
      }
      ready = true;
      refresh();
      final String? pending = _pendingLinkCode;
      _pendingLinkCode = null;
      if (pending != null) unawaited(_redeemLinked(pending));
    } on SecretStoreException catch (e) {
      fatalError = S.fatalStoreUnavailable(e.message);
      notifyListeners();
    } on Object catch (e) {
      fatalError = '$e';
      notifyListeners();
    }
  }

  /// Recovery for [orphanedDb]: renames (never deletes) the database and its WAL files, then starts a new identity.
  Future<void> setAsideOrphanedDb() async {
    final File? db = orphanedDb;
    if (db == null) return;
    final String suffix = '.unreadable-${DateTime.now().millisecondsSinceEpoch}';
    for (final String ext in <String>['', '-wal', '-shm']) {
      final File f = File('${db.path}$ext');
      if (f.existsSync()) await f.rename('${db.path}$suffix$ext');
    }
    await init();
  }

  void refresh() {
    _invalidateLinks();
    allNotes = core.noteList(<String, Object?>{});
    final List<Map<String, dynamic>> trash = core.noteList(<String, Object?>{'trash': true});
    trashCount = trash.length;
    Iterable<Map<String, dynamic>> base = filter == ListFilter.trash
        ? trash
        : (query.isEmpty ? allNotes : core.noteList(<String, Object?>{'query': query}));
    if (filter == ListFilter.trash && query.isNotEmpty) {
      final String q = query.toLowerCase();
      base = base.where((Map<String, dynamic> n) => (n['title'] as String).toLowerCase().contains(q) || (n['summary'] as String).toLowerCase().contains(q));
    }
    if (filter == ListFilter.pinned) base = base.where((Map<String, dynamic> n) => n['pinned'] == true);
    if (filter == ListFilter.todos) base = base.where((Map<String, dynamic> n) => (n['todo_total'] as int) > (n['todo_done'] as int));
    if (filter == ListFilter.calendar && selectedDay != null) {
      final DateTime d = selectedDay!;
      final int start = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 1000;
      final int end = DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch ~/ 1000;
      base = base.where((Map<String, dynamic> n) => ((n['created_at'] as int?) ?? 0) >= start && ((n['created_at'] as int?) ?? 0) < end);
    }
    if (folderFilter != null) {
      base = base.where((Map<String, dynamic> n) {
        final String f = n['folder'] as String;
        return folderFilter!.isEmpty ? f.isEmpty : (f == folderFilter || f.startsWith('$folderFilter/'));
      });
    }
    if (tagFilter != null) base = base.where((Map<String, dynamic> n) => (n['tags'] as List<dynamic>).contains(tagFilter));
    notes = base.toList()..sort(_comparator);
    devices = core.devices();
    status = core.status();
    license = (status['license'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{'pro': false};
    if (selectedId != null) {
      try {
        current = core.noteGet(selectedId!);
      } on OceanCoreException {
        current = null;
        selectedId = null;
      }
    }
    notifyListeners();
  }

  int _comparator(Map<String, dynamic> a, Map<String, dynamic> b) => switch (sortMode) {
        SortMode.updated => (b['updated_at'] as int).compareTo(a['updated_at'] as int),
        SortMode.created => ((b['created_at'] ?? 0) as int).compareTo((a['created_at'] ?? 0) as int),
        SortMode.title => (a['title'] as String).toLowerCase().compareTo((b['title'] as String).toLowerCase()),
      };

  void setSortMode(SortMode m) {
    sortMode = m;
    refresh();
  }

  // ---- derived data for the sidebar -----------------------------------------------------------------------------
  int get allCount => allNotes.length;
  int get pinnedCount => allNotes.where((Map<String, dynamic> n) => n['pinned'] == true).length;
  int get todoCount => allNotes.where((Map<String, dynamic> n) => (n['todo_total'] as int) > (n['todo_done'] as int)).length;
  int get unfiledCount => allNotes.where((Map<String, dynamic> n) => (n['folder'] as String).isEmpty).length;
  int folderCount(String path) => allNotes.where((Map<String, dynamic> n) {
        final String f = n['folder'] as String;
        return path.isEmpty ? f.isEmpty : (f == path || f.startsWith('$path/'));
      }).length;

  List<String> get folders => (allNotes.map((Map<String, dynamic> n) => n['folder'] as String).where((String f) => f.isNotEmpty).toSet().toList()..sort());
  List<String> get tags => (allNotes.expand((Map<String, dynamic> n) => (n['tags'] as List<dynamic>).cast<String>()).toSet().toList()..sort());
  int get pendingDevices => devices.where((Map<String, dynamic> d) => d['trust'] == 'pending').length;
  String get workspaceName => '${status['account_id'] ?? ''}';
  String get deviceName => '${status['device_name'] ?? ''}';

  // ---- navigation / filters --------------------------------------------------------------------------------------
  void setQuery(String q) {
    query = q;
    refresh();
  }

  void setFilter(ListFilter f, {String? folder, String? tag}) {
    filter = f;
    folderFilter = folder;
    tagFilter = tag;
    if (f == ListFilter.calendar && selectedDay == null) selectedDay = DateTime.now();
    refresh();
  }

  void setDay(DateTime? day) {
    selectedDay = day;
    refresh();
  }

  void select(String? id) {
    flushPending();
    selectedId = id;
    current = id == null ? null : core.noteGet(id);
    saveState = SaveState.saved;
    notifyListeners();
  }

  void setThemeMode(ThemeMode m) {
    themeMode = m;
    notifyListeners();
  }

  // ---- note editing (350ms debounce, content written straight to the encrypted local store) ----------------------
  String newNote() {
    flushPending();
    final Map<String, Object?> args = <String, Object?>{};
    if (folderFilter != null && folderFilter!.isNotEmpty) args['folder'] = folderFilter;
    if (tagFilter != null) args['tags'] = <String>[tagFilter!];
    if (filter == ListFilter.calendar && selectedDay != null) {
      final DateTime d = selectedDay!;
      args['created_at'] = DateTime(d.year, d.month, d.day, 12).millisecondsSinceEpoch ~/ 1000;
    }
    final Map<String, dynamic> n = core.noteCreate(args);
    _schedulePush();
    if (filter == ListFilter.trash || filter == ListFilter.pinned || filter == ListFilter.todos) filter = ListFilter.all;
    query = '';
    selectedId = n['dairy_id'] as String;
    current = n;
    refresh();
    return selectedId!;
  }

  void edit({String? title, String? body}) {
    if (selectedId == null) return;
    current = <String, dynamic>{...?current, 'title': ?title, 'body': ?body};
    _pendingPatch = <String, Object?>{..._pendingPatch, 'title': ?title, 'body': ?body};
    saveState = SaveState.dirty;
    _debounce?.cancel();
    _debounce = Timer(kDebounce, flushPending);
    notifyListeners();
  }

  Map<String, Object?> _pendingPatch = <String, Object?>{};

  void flushPending() {
    _debounce?.cancel();
    if (_pendingPatch.isEmpty || selectedId == null) {
      _pendingPatch = <String, Object?>{};
      return;
    }
    saveState = SaveState.saving;
    notifyListeners();
    final Map<String, Object?> patch = _pendingPatch;
    _pendingPatch = <String, Object?>{};
    core.noteUpdate(selectedId!, patch);
    core.commit();
    saveState = SaveState.saved;
    _schedulePush();
    refresh();
  }

  void toggleTodo(int lineIndex) {
    final List<String> lines = (current!['body'] as String).split('\n');
    final String l = lines[lineIndex];
    lines[lineIndex] = l.contains('[ ]') ? l.replaceFirst('[ ]', '[x]') : l.replaceFirstMapped(RegExp(r'\[[xX]\]'), (_) => '[ ]');
    edit(body: lines.join('\n'));
    flushPending();
  }

  void togglePin(String id) {
    final Map<String, dynamic> n = core.noteGet(id);
    core.noteUpdate(id, <String, Object?>{'pinned': !(n['pinned'] as bool)});
    _schedulePush();
    refresh();
  }

  void deleteNote(String id) {
    flushPending();
    core.noteDelete(id);
    _schedulePush();
    if (selectedId == id) {
      selectedId = null;
      current = null;
    }
    refresh();
  }

  void restoreNote(String id) {
    core.noteRestore(id);
    _schedulePush();
    refresh();
  }

  void purgeNote(String id) {
    core.notePurge(id);
    _schedulePush();
    if (selectedId == id) {
      selectedId = null;
      current = null;
    }
    refresh();
  }

  void emptyTrash() {
    for (final Map<String, dynamic> n in core.noteList(<String, Object?>{'trash': true})) {
      core.notePurge(n['dairy_id'] as String);
    }
    _schedulePush();
    selectedId = null;
    current = null;
    refresh();
  }

  void updateMeta({String? folder, List<String>? tags}) {
    if (selectedId == null) return;
    flushPending();
    core.noteUpdate(selectedId!, <String, Object?>{'folder': ?folder, 'tags': ?tags});
    _schedulePush();
    refresh();
  }

  /// Notes created and abandoned without any content are discarded (no empty entries).
  void leaveEditor() {
    flushPending();
    final Map<String, dynamic>? n = current;
    if (n != null && (n['title'] as String).isEmpty && (n['body'] as String).isEmpty && (n['rev'] as int) == 0) {
      core.noteDelete(n['dairy_id'] as String);
      _schedulePush();
    }
    selectedId = null;
    current = null;
    refresh();
  }

  // ---- [[wikilinks]] ----------------------------------------------------------------------------------------------
  String? _linksForId;
  List<Map<String, dynamic>> _outLinks = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _inLinks = <Map<String, dynamic>>[];

  void _invalidateLinks() => _linksForId = null;

  /// Outgoing [[links]] of [id] resolved by the core; cached until the next refresh().
  List<Map<String, dynamic>> linksFor(String id) {
    if (_linksForId != id) {
      _linksForId = id;
      _outLinks = core.noteLinks(id);
      _inLinks = core.noteBacklinks(id);
    }
    return _outLinks;
  }

  List<Map<String, dynamic>> backlinksFor(String id) {
    linksFor(id);
    return _inLinks;
  }

  // ---- conflicts -------------------------------------------------------------------------------------------------
  List<Map<String, dynamic>> versions(String id) => core.noteVersions(id);

  void resolveConflict(String id, {required String title, required String body}) {
    core.noteResolve(id, <String, Object?>{'title': title, 'body': body});
    _schedulePush();
    refresh();
  }

  // ---- license ---------------------------------------------------------------------------------------------------

  /// Applies a signed ODL1 code, then re-inits so a saved mail account binds transport immediately.
  /// Throws [OceanCoreException] (LICENSE_BAD / LICENSE_UNAVAILABLE) for the upgrade page to show.
  Future<void> redeemLicense(String code) async {
    license = core.licenseApply(code);
    notifyListeners();
    await init();
  }

  // ---- deep links --------------------------------------------------------------------------------------------------

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSub;

  /// A redeem link that arrived while the core was still opening.
  String? _pendingLinkCode;

  /// adamant://redeem?code=ODL1… comes from the web claim page after a Creem purchase.
  void _initDeepLinks() {
    if (_linkSub != null) return;
    try {
      _linkSub = _appLinks.uriLinkStream.listen(_onDeepLink, onError: (_) {});
      _appLinks.getInitialLink().then((Uri? u) {
        if (u != null) _onDeepLink(u);
      }, onError: (_) {});
    } catch (_) {}
    _registerScheme();
  }

  void _onDeepLink(Uri uri) {
    _logSync('DEEPLINK $uri');
    if (uri.scheme != 'adamant' || uri.host != 'redeem') return;
    final String code = uri.queryParameters['code'] ?? '';
    if (code.isEmpty) return;
    if (ready) {
      unawaited(_redeemLinked(code));
    } else {
      _pendingLinkCode = code;
    }
  }

  Future<void> _redeemLinked(String code) async {
    try {
      await redeemLicense(code);
      notice = S.licenseActivated;
    } on OceanCoreException catch (e) {
      notice = S.syncFailed(e.code, e.message);
    } catch (e) {
      notice = S.licenseServerFailed('$e');
    }
  }

  /// app_links dispatches links to us but does not install the protocol itself on
  /// desktop OSes; register `adamant:` under the current user (no admin needed).
  Future<void> _registerScheme() async {
    try {
      final String exe = Platform.resolvedExecutable;
      if (Platform.isWindows) {
        for (final List<String> args in <List<String>>[
          <String>[r'HKCU\Software\Classes\adamant', '/ve', '/d', 'URL:adamant Protocol', '/f'],
          <String>[r'HKCU\Software\Classes\adamant', '/v', 'URL Protocol', '/d', '', '/f'],
          <String>[r'HKCU\Software\Classes\adamant\shell\open\command', '/ve', '/d', '"$exe" "%1"', '/f'],
        ]) {
          await Process.run('reg', <String>['add', ...args]);
        }
      } else if (Platform.isLinux) {
        final String? home = Platform.environment['HOME'];
        if (home == null) return;
        final File desktop = File('$home/.local/share/applications/adamant.desktop');
        await desktop.parent.create(recursive: true);
        await desktop.writeAsString(
            '[Desktop Entry]\nType=Application\nName=Adamant\nExec=$exe %u\n'
            'MimeType=x-scheme-handler/adamant;\nNoDisplay=true\n');
        await Process.run('xdg-mime', <String>['default', 'adamant.desktop', 'x-scheme-handler/adamant']);
      }
    } catch (_) {}
  }

  /// Binds one more sync mailbox through the license server and stores the reissued code.
  /// Only a mailbox already configured on this device may be bound, and it is re-probed with a
  /// real SMTP/IMAP login first so a dead or mistyped address can never enter the license.
  /// Throws [license_server.LicenseServerException] / [OceanCoreException] for the upgrade page to show.
  Future<void> addLicenseMailbox(String email) async {
    final String addr = email.trim().toLowerCase();
    final String key = mailKey(addr);
    final Map<String, dynamic>? config = _configs[key];
    final String? secret = MailAccounts(await _readStore()).secret(key);
    if (config == null || secret == null) {
      throw const license_server.LicenseServerException(
          'MAILBOX_UNCONFIGURED', 'configure this mailbox on the mail page first');
    }
    final Map<String, dynamic> probe = await testMailAccount(config, secret);
    final Map<String, dynamic>? send = probe['send'] as Map<String, dynamic>?;
    final Map<String, dynamic>? recv = probe['receive'] as Map<String, dynamic>?;
    if (send?['ok'] != true || recv?['ok'] != true) {
      throw license_server.LicenseServerException('MAILBOX_UNUSABLE', 'mailbox test failed: $probe');
    }
    final String code = await license_server.addLicenseMailbox(license['code'] as String, addr);
    license = core.licenseApply(code);
    notifyListeners();
  }

  // ---- sync / devices --------------------------------------------------------------------------------------------

  String? get _mailOAuthProvider => mailConfig?['oauthProvider'] as String?;

  /// Credential handed to od_use_mail_transport: [stored] as-is for password accounts; for OAuth2
  /// accounts it is the refresh token, exchanged for a fresh access token (and rotated in the store
  /// when the endpoint issues a new one). Minted access tokens persist next to the account so an app
  /// restart can reuse one that is still valid. [force] bypasses the expiry caches (AUTH_FAILED recovery).
  Future<String> _transportSecret(Map<String, dynamic> config, String stored,
      {bool force = false, required MailAccounts accounts}) async {
    final String? provider = config['oauthProvider'] as String?;
    if (provider == null) return stored;
    final String key = mailKey(config['address'] as String);
    if (!force) {
      if (identical(config, mailConfig) && _oauthAccess != null && DateTime.now().isBefore(_oauthAccessUntil ?? DateTime.fromMillisecondsSinceEpoch(0))) {
        return _oauthAccess!;
      }
      final Map<String, dynamic>? a = accounts.access(key);
      final String? token = a?['token'] as String?;
      final int until = (a?['until'] as num?)?.toInt() ?? 0;
      if (token != null && DateTime.now().millisecondsSinceEpoch < until * 1000) return token;
    }
    final Map<String, dynamic> t = await Isolate.run(() => OceanCore.oauthRefresh(<String, Object?>{
          'provider': provider,
          'refresh_token': stored,
          'caBundle': caBundlePath,
        }));
    final access = t['access_token'] as String;
    final int until = DateTime.now().add(Duration(seconds: ((t['expires_in'] as num?)?.toInt() ?? 3600) - 60)).millisecondsSinceEpoch ~/ 1000;
    if (identical(config, mailConfig)) {
      _oauthAccess = access;
      _oauthAccessUntil = DateTime.fromMillisecondsSinceEpoch(until * 1000);
    }
    final rotated = t['refresh_token'] as String?;
    await _updateAccounts((a) {
      a.saveAccess(key, access, until);
      if (rotated != null && rotated != stored) a.rotate(key, stored, rotated);
    });
    return access;
  }

  /// Re-binds the transport when the OAuth2 access token needs a refresh; no-op otherwise.
  Future<void> _refreshTransportToken() async {
    if (_mailOAuthProvider == null) return;
    if (_oauthAccess != null && DateTime.now().isBefore(_oauthAccessUntil ?? DateTime.fromMillisecondsSinceEpoch(0))) return;
    await _bindActiveToken();
  }

  Future<void> _bindActiveToken({bool force = false}) async {
    final config = mailConfig!;
    final token = await mailAccessToken(config['address'] as String, force: force);
    if (identical(mailConfig, config)) core.useMailTransport(config, token);
  }

  Future<String> mailAccessToken(String address, {bool force = false}) async {
    final config = savedMailAccount(address)!;
    final accounts = MailAccounts(await _readStore());
    return _transportSecret(config, accounts.secret(mailKey(address))!, force: force, accounts: accounts);
  }

  /// OAuth2 recovery: when a sync reported AUTH_FAILED, force-mint a fresh access token and rebind
  /// the transport (clears send_paused). Returns true when the caller should retry the operation once;
  /// a revoked refresh token surfaces the usual auth alert instead of looping.
  Future<bool> _recoverAuth(Map<String, dynamic> status) async {
    if (_mailOAuthProvider == null) return false;
    final send = status['send_error'] as Map<String, dynamic>?;
    final fetch = status['fetch_error'] as Map<String, dynamic>?;
    if (send?['code'] != 'AUTH_FAILED' && fetch?['code'] != 'AUTH_FAILED') return false;
    try {
      await _bindActiveToken(force: true);
      return true;
    } on OceanCoreException {
      return false;
    }
  }

  Future<void> syncNow() async {
    if (syncing || _pushing || mailConfig == null) return;
    // Licensed-mailbox gate: the bound account must still be in the license's email list (a
    // re-applied code can drop it). The transport login inside sync() doubles as the per-send
    // usability probe — failures surface through send_error/fetch_error alerts.
    final String bound = (mailConfig!['address'] as String? ?? '').toLowerCase();
    final List<dynamic> licensed = license['emails'] as List<dynamic>? ?? const <dynamic>[];
    if (!licensed.any((Object? e) => '$e'.toLowerCase() == bound)) {
      _logSync('SYNC_SKIP mailbox $bound is not licensed');
      notice = S.syncFailed('LICENSE_EMAIL', bound);
      return;
    }
    flushPending();
    syncing = true;
    notice = null;
    notifyListeners();
    try {
      await _refreshTransportToken();
      // Network I/O blocks; run it on a worker isolate against the same (internally synchronised) native handle.
      final int address = core.address;
      Map<String, dynamic> r = await Isolate.run(() => OceanCore.attach(address).sync());
      Map<String, dynamic> st = core.status();
      // A server-side rejected token (revoked, skewed expiry) reports AUTH_FAILED: mint a fresh one and retry once.
      if (await _recoverAuth(st)) {
        r = await Isolate.run(() => OceanCore.attach(address).sync());
        st = core.status();
      }
      final Map<String, dynamic> flush = r['flush'] as Map<String, dynamic>? ?? const {};
      final Map<String, dynamic> pull = r['pull'] as Map<String, dynamic>? ?? const {};
      // A fully idle pull (no mail, no requests, no findings) is not worth a log line.
      final bool quiet = (flush['queued'] ?? 0) == 0 &&
          (flush['sent'] ?? 0) == 0 &&
          (pull['fetched'] ?? 0) == 0 &&
          (pull['junk'] ?? 0) == 0 &&
          (pull['requested'] ?? 0) == 0 &&
          (pull['inbox_all'] ?? 0) == 0 &&
          (pull['inbox_proto'] ?? 0) == 0 &&
          (pull['folders'] as Map?)?.isNotEmpty != true;
      if (!quiet) {
        final String line = 'SYNC $r | outbox p=${st['outbox_unsent']} a=${st['outbox_accepted']} v=${st['outbox_verified']} paused=${st['send_paused']} send_err=${st['send_error']} fetch_err=${st['fetch_error']}';
        _logSync(line);
      }
    } on OceanCoreException catch (e) {
      _logSync('SYNC_ERR ${e.code} ${e.message}');
      notice = S.syncFailed(e.code, e.message);
    } catch (e) {
      _logSync('SYNC_ERR $e');
      rethrow;
    } finally {
      syncing = false;
    }
    refresh();
    _raiseAlerts();
  }

  /// Local commits queue revision mails in the outbox at edit cadence; the fixed-period send tick
  /// batches them — one send per kSendTick instead of one per burst.
  static const Duration kSendTick = Duration(seconds: 8);
  Timer? _pushTimer;
  Timer? _sendTick;
  bool _pushing = false;
  bool _sendPending = false;

  void _schedulePush() {
    if (mailConfig == null) return;
    _sendPending = true;
    _sendTick ??= Timer.periodic(kSendTick, (_) => _pushTick());
  }

  void _pushTick() {
    if (!_sendPending || _pushing) return;
    _sendPending = false;
    unawaited(_pushNow());
  }

  Future<void> _pushNow() async {
    if (_pushing || mailConfig == null) return;
    if (syncing) {
      // A sync is on the wire; its own push half already picks up new commits, but retry once so a
      // revision committed after that half ran is still sent promptly.
      _sendPending = true;
      _pushTimer?.cancel();
      _pushTimer = Timer(const Duration(seconds: 2), _pushNow);
      return;
    }
    _pushing = true;
    try {
      await _refreshTransportToken();
      final int address = core.address;
      Map<String, dynamic> r = await Isolate.run(() => OceanCore.attach(address).push());
      if (await _recoverAuth(core.status())) {
        r = await Isolate.run(() => OceanCore.attach(address).push());
      }
      _logSync('PUSH $r');
    } catch (e) {
      _logSync('PUSH_ERR $e');
      _sendPending = true;  // retry on the next send tick; outbox backoff still applies
      if (e is OceanCoreException) notice = S.syncFailed(e.code, e.message);
    } finally {
      _pushing = false;
    }
  }

  void _startAutoSync() {
    _autoSync?.cancel();
    _autoSync = Timer.periodic(kAutoSync, (_) => syncNow());
  }

  /// Turns queue / mailbox problems from status() into a one-shot alert. Each distinct problem is shown once; the
  /// status bar keeps a persistent marker until it is resolved.
  void _raiseAlerts() {
    final Map<String, dynamic>? junk = status['junk'] as Map<String, dynamic>?;
    junkCount = (junk?['count'] as int?) ?? 0;
    junkActive = junkCount > 0;
    final int at = (junk?['at'] as int?) ?? 0;
    if (junkActive && at > _lastJunkAt) {
      _lastJunkAt = at;
      junkGeneration++;
    }
    final SyncAlert? alert = syncProblem(status);
    if (alert == null) {
      _shownAlerts.clear();
      return;
    }
    if (!alert.popup || !_shownAlerts.add(alert.key)) return;
    pendingAlert = alert;
    notifyListeners();
  }

  void clearAlert() => pendingAlert = null;

  /// Clears back-off / pause and syncs again. OAuth2 accounts force-refresh the access token first:
  /// an AUTH_FAILED pause usually means the old token expired or was revoked.
  Future<void> retrySendNow() async {
    if (_mailOAuthProvider != null) {
      try {
        await _bindActiveToken(force: true);
      } on OceanCoreException {
        // Let the auth alert surface a revoked grant.
      }
    }
    core.retryNow();
    _shownAlerts.clear();
    await syncNow();
  }

  /// Blocking login test, run on a worker isolate. The isolate sees statics fresh, so capture the path first.
  static Future<Map<String, dynamic>> testMailAccount(Map<String, Object?> config, String secret) async {
    final String ca = caBundlePath;
    final Map<String, dynamic> r =
        await Isolate.run(() => OceanCore.testMailAccount(<String, Object?>{...config, 'caBundle': ca}, secret));
    _logSync('TEST imap=${config['imap']} smtp=${config['smtp']} send=${config['send']} => $r');
    return r;
  }

  /// Stores the account in the platform secure store and switches the core to SMTP/IMAP.
  Future<void> saveMailAccount(Map<String, Object?> config, String secret) => _persistMailAccount(config, secret, secret);

  /// OAuth2 account: the secure store keeps the refresh token; the transport gets the short-lived
  /// access token, kept only in memory.
  Future<void> saveOAuthMailAccount(Map<String, Object?> config, OAuthResult tokens) =>
      _persistMailAccount(config, tokens.refreshToken, tokens.accessToken, expiresIn: tokens.expiresIn);

  Future<void> _persistMailAccount(Map<String, Object?> config, String storedSecret, String transportSecret, {int? expiresIn}) async {
    final saved = <String, dynamic>{...config, 'caBundle': caBundlePath};
    try {
      await _updateAccounts((a) {
        a.put(saved, storedSecret);
        if (expiresIn != null) {
          a.saveAccess(mailKey(saved['address'] as String), transportSecret,
              DateTime.now().add(Duration(seconds: expiresIn - 60)).millisecondsSinceEpoch ~/ 1000);
        }
      });
      core.useMailTransport(saved, transportSecret);
      _configs[mailKey(saved['address'] as String)] = saved;
      mailConfig = saved;
      _oauthAccess = expiresIn == null ? null : transportSecret;
      _oauthAccessUntil = expiresIn == null ? null : DateTime.now().add(Duration(seconds: expiresIn - 60));
      _shownAlerts.clear();
      _startAutoSync();
      _logSync('SAVE bound ${saved['address']} send=${saved['send']} folder=${saved['folder'] ?? 'INBOX'}');
      // The save path already proved connectivity via testMailAccount; let the first sync run
      // in the background — its outcome lands in od_sync_debug.log and the sync notice.
      unawaited(syncNow().catchError((_) {}));
    } catch (e) {
      _logSync('SAVE_ERR $e');
      rethrow;
    }
  }

  /// Removing a non-active account only drops that account's stored credentials. Removing the
  /// active account abandons the workspace: every synced note is encrypted for the account's
  /// device mesh, so without the account none of the local data is meaningful — wipe the database,
  /// the identity and all credentials, then start over with a fresh install state.
  Future<void> removeMailAccount(String address) async {
    final key = mailKey(address);
    await _updateAccounts((a) => a.remove(key));
    final removed = _configs.remove(key);
    if (!identical(removed, mailConfig)) {
      notifyListeners();
      return;
    }
    _autoSync?.cancel();
    _pushTimer?.cancel();
    _sendTick?.cancel();
    _sendTick = null;
    _sendPending = false;
    _debounce?.cancel();
    ready = false;
    _core?.close();
    _core = null;
    final Directory dir = await _dataDir();
    final String dbPath = '${dir.path}${Platform.pathSeparator}oceandiary.db';
    for (final String ext in <String>['', '-wal', '-shm']) {
      final File f = File('$dbPath$ext');
      if (f.existsSync()) await f.delete();
    }
    // The whole namespace goes: identity, dbKey and mail credentials are all workspace-scoped.
    await _secrets.delete(_storeKey);
    for (final String k in <String>[_identityKey, _dbKeyKey, _mailConfigKey, _mailSecretKey]) {
      await _secrets.delete(k);
    }
    // Reset workspace state; pure UI preferences (theme, text width, sort) survive.
    notes = <Map<String, dynamic>>[];
    allNotes = <Map<String, dynamic>>[];
    devices = <Map<String, dynamic>>[];
    status = <String, dynamic>{};
    current = null;
    selectedId = null;
    query = '';
    filter = ListFilter.all;
    folderFilter = null;
    tagFilter = null;
    selectedDay = null;
    trashCount = 0;
    saveState = SaveState.saved;
    syncing = false;
    mailConfig = null;
    _configs.clear();
    _oauthAccess = null;
    _oauthAccessUntil = null;
    pendingAlert = null;
    notice = null;
    _shownAlerts.clear();
    junkGeneration = 0;
    junkActive = false;
    junkCount = 0;
    _lastJunkAt = 0;
    await init();
  }

  void requestHistory() {
    core.requestHistory();
    syncNow();
  }

  void approveDevice(String serial) {
    core.deviceApprove(serial);
    refresh();
    syncNow();
  }

  void revokeDevice(String serial) {
    core.deviceRevoke(serial);
    refresh();
  }

  void dismissNotice() {
    notice = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _autoSync?.cancel();
    _pushTimer?.cancel();
    _sendTick?.cancel();
    _linkSub?.cancel();
    _core?.close();
    super.dispose();
  }

  static const MethodChannel _deviceChannel = MethodChannel('oceandiary/device');

  /// Mobile has no useful hostname (the iOS simulator even reports the Mac's), so ask the platform for the real device name/model; desktops keep `localHostname`.
  static Future<String> _platformDeviceName() async {
    if (Platform.isIOS || Platform.isAndroid) {
      try {
        final String? n = await _deviceChannel.invokeMethod<String>('deviceName');
        if (n != null && n.isNotEmpty) return n;
      } on MissingPluginException { /* fall back to hostname */ }
    }
    return Platform.localHostname;
  }

  static String _randomHex(int n) {
    final Random r = Random.secure();
    return List<String>.generate(n, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}

/// A sync problem worth telling the user about. [popup] problems get a one-shot dialog; all show in the status bar.
class SyncAlert {
  const SyncAlert({required this.key, required this.title, required this.message, required this.short, this.popup = true, this.retry = false});
  final String key;
  final String title;
  final String message;
  final String short;
  final bool popup;
  final bool retry;
}

SyncAlert? syncProblem(Map<String, dynamic> status) {
  final Map<String, dynamic>? err = status['send_error'] as Map<String, dynamic>?;
  if (err != null) {
    final String code = err['code'] as String;
    final String server = err['message'] as String? ?? '';
    final String note = (err['dairy_id'] as String?)?.isNotEmpty == true ? S.affectedNote(err['dairy_id'] as String) : '';
    final String key = 'send:$code';
    return switch (code) {
      'QUOTA' => SyncAlert(key: key, title: S.alertQuotaTitle, short: S.alertQuotaShort,
          message: '${S.alertQuotaMsg}${S.serverReply}$server$note', retry: true),
      'REJECTED' || 'TOO_LARGE' => SyncAlert(key: key, title: S.alertRejectedTitle, short: S.alertRejectedShort,
          message: '${S.alertRejectedMsg}${S.serverReply}$server$note', retry: true),
      'AUTH_FAILED' => SyncAlert(key: key, title: S.alertAuthTitle, short: S.alertAuthTitle,
          message: '${S.alertAuthMsg}\n$server'),
      'TLS_FAILED' => SyncAlert(key: key, title: S.alertTlsTitle, short: S.alertTlsTitle,
          message: '${S.alertTlsMsg}\n$server'),
      _ => SyncAlert(key: key, title: S.alertTempTitle, short: S.alertTempShort, popup: false,
          message: '${S.alertTempMsg}\n$server', retry: true),
    };
  }
  final Map<String, dynamic>? junk = status['junk'] as Map<String, dynamic>?;
  final int junkCount = (junk?['count'] as int?) ?? 0;
  if (junkCount > 0) {
    // Reported through the banner under the search field (junkGeneration), never a popup.
    return SyncAlert(key: 'junk:$junkCount', title: S.alertJunkTitle, short: S.alertJunkShort(junkCount),
        popup: false, message: S.alertJunkMsg(junkCount));
  }
  final Map<String, dynamic>? fetch = status['fetch_error'] as Map<String, dynamic>?;
  if (fetch != null) {
    final bool auth = fetch['code'] == 'AUTH_FAILED';
    return SyncAlert(key: 'fetch:${fetch['code']}', title: auth ? S.alertAuthTitle : S.alertFetchTitle, short: auth ? S.alertAuthTitle : S.alertFetchShort,
        popup: auth, message: '${fetch['message']}');
  }
  return null;
}

String formatTime(int unix) {
  if (unix == 0) return '';
  final DateTime t = DateTime.fromMillisecondsSinceEpoch(unix * 1000);
  final DateTime now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  if (t.year == now.year && t.month == now.month && t.day == now.day) return '${two(t.hour)}:${two(t.minute)}';
  if (t.year == now.year) return '${two(t.month)}-${two(t.day)}';
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

String prettyJson(Object? o) => const JsonEncoder.withIndent('  ').convert(o);
