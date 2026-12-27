import 'dart:ui' show Locale;

/// App strings, table-driven: every key maps a language tag to its text.
/// Adding a language means adding one entry per key — missing entries fall
/// back to English, and call sites (`S.xxx`) never change.
/// `lang` is the active tag; today 'zh' (Simplified Chinese) or 'en'.
class S {
  S._();

  static String lang = 'en';

  /// Convenience for the current two-language call sites.
  static bool get zh => lang == 'zh';
  static set zh(bool v) => lang = v ? 'zh' : 'en';

  /// Resolves a system locale to a language tag. Only Simplified Chinese maps
  /// to 'zh'; Traditional Chinese (script Hant or TW/HK/MO regions) and
  /// everything else falls back to 'en'.
  static String resolveLang(Locale? locale) {
    if (locale == null || locale.languageCode != 'zh') return 'en';
    if (locale.scriptCode == 'Hant') return 'en';
    const traditionalRegions = <String>{'TW', 'HK', 'MO'};
    return traditionalRegions.contains(locale.countryCode) ? 'en' : 'zh';
  }

  static bool useZh(Locale? locale) => resolveLang(locale) == 'zh';

  // ---- lookup helpers ------------------------------------------------------------------------------------------------
  static String _s(String key) => _t[key]?[lang] ?? _t[key]!['en']!;

  static String _f(String key, Map<String, Object> params) {
    String out = _s(key);
    params.forEach((String k, Object v) => out = out.replaceAll('{$k}', '$v'));
    return out;
  }

  static List<String> _l(String key) =>
      _lists[key]?[lang] ?? _lists[key]!['en']!;

  static String _two(int v) => v.toString().padLeft(2, '0');

  // ---- string table --------------------------------------------------------------------------------------------------
  static const Map<String, Map<String, String>>
  _t = <String, Map<String, String>>{
    // app shell
    'appName': {'zh': '洛书', 'en': 'Adamant'},
    'fatalTitle': {'zh': '无法启动洛书', 'en': 'Unable to start Adamant'},
    'fatalSetAside': {
      'zh': '移开旧数据库，以新设备身份开始',
      'en': 'Set aside the old database and start as a new device',
    },

    // sidebar
    'mailConfig': {'zh': '邮箱配置', 'en': 'Mail Settings'},
    'newNote': {'zh': '新建笔记', 'en': 'New Note'},
    'allNotes': {'zh': '全部笔记', 'en': 'All Notes'},
    'pinned': {'zh': '收藏夹', 'en': 'Pinned'},
    'todos': {'zh': '待办汇总', 'en': 'Todos'},
    'calendar': {'zh': '日历', 'en': 'Calendar'},
    'graph': {'zh': '关系图谱', 'en': 'Graph'},
    'devices': {'zh': '设备管理', 'en': 'Devices'},
    'pendingApproval': {'zh': '{n} 待批准', 'en': '{n} pending'},
    'notebooks': {'zh': '笔记本', 'en': 'Notebooks'},
    'unfiled': {'zh': '未分类', 'en': 'Unfiled'},
    'tags': {'zh': '标签', 'en': 'Tags'},
    'themeLight': {'zh': '浅色模式', 'en': 'Light'},
    'themeDark': {'zh': '深色模式', 'en': 'Dark'},
    'themeSystem': {'zh': '跟随系统', 'en': 'System'},
    'trash': {'zh': '回收站', 'en': 'Trash'},
    // home page
    'expandNav': {'zh': '展开导航栏', 'en': 'Show sidebar'},
    'collapseNav': {'zh': '折叠导航栏', 'en': 'Hide sidebar'},
    'selectOrCreate': {'zh': '选择或新建一篇笔记', 'en': 'Select or create a note'},
    // note list
    'dateLabel': {'zh': '{y}年{m}月{d}日', 'en': '{y}-{mm}-{dd}'},
    'monthLabel': {'zh': '{y}年{m}月', 'en': '{y}-{mm}'},
    'earlier': {'zh': '更早', 'en': 'Earlier'},
    'today': {'zh': '今天', 'en': 'Today'},
    'yesterday': {'zh': '昨天', 'en': 'Yesterday'},
    'thisWeek': {'zh': '本周', 'en': 'This week'},
    'thisMonth': {'zh': '本月', 'en': 'This month'},
    'timeline': {'zh': '时间流', 'en': 'Timeline'},
    'sort': {'zh': '排序', 'en': 'Sort'},
    'sortUpdated': {'zh': '按修改时间', 'en': 'By modified'},
    'sortCreated': {'zh': '按创建时间', 'en': 'By created'},
    'sortTitle': {'zh': '按标题', 'en': 'By title'},
    'syncNow': {'zh': '立即同步', 'en': 'Sync now'},
    'searchHintMobile': {'zh': '搜索标题或正文内容…', 'en': 'Search title or body…'},
    'searchHintDesktop': {'zh': '搜索', 'en': 'Search'},
    'gotIt': {'zh': '知道了', 'en': 'Got it'},
    'emptyTrash': {'zh': '清空回收站', 'en': 'Empty Trash'},
    'emptyTrashConfirm': {
      'zh': '回收站中的笔记将被永久删除，无法恢复。',
      'en':
          'Notes in Trash will be permanently deleted. This cannot be undone.',
    },
    'cancel': {'zh': '取消', 'en': 'Cancel'},
    'deleteForever': {'zh': '永久删除', 'en': 'Delete Forever'},
    'noNotes': {'zh': '还没有笔记', 'en': 'No notes yet'},
    'noMatches': {'zh': '没有匹配的笔记', 'en': 'No matching notes'},
    'menu': {'zh': '菜单', 'en': 'Menu'},
    'contentIncomplete': {'zh': '内容尚未完整', 'en': 'Content incomplete'},
    'untitled': {'zh': '无标题', 'en': 'Untitled'},
    'restore': {'zh': '恢复', 'en': 'Restore'},
    'purge': {'zh': '彻底删除', 'en': 'Delete Forever'},
    'pin': {'zh': '置顶', 'en': 'Pin'},
    'unpin': {'zh': '取消置顶', 'en': 'Unpin'},
    'delete': {'zh': '删除', 'en': 'Delete'},
    'conflict': {'zh': '冲突', 'en': 'Conflict'},
    'waitingKey': {'zh': '等待密钥', 'en': 'Waiting for key'},
    'chunksMissing': {'zh': '分块未齐', 'en': 'Chunks missing'},
    'noKey': {'zh': '缺少密钥', 'en': 'Missing key'},
    'corrupted': {'zh': '校验失败', 'en': 'Corrupted'},
    'syncing': {'zh': '同步中', 'en': 'Syncing'},
    'pendingSync': {'zh': '待同步', 'en': 'Pending'},
    'partialSync': {'zh': '部分已同步，可重试', 'en': 'Partially synced, retry'},
    'synced': {'zh': '已同步', 'en': 'Synced'},
    'prevMonth': {'zh': '上个月', 'en': 'Previous month'},
    'backToToday': {'zh': '回到今天', 'en': 'Today'},
    'nextMonth': {'zh': '下个月', 'en': 'Next month'},
    // editor pane
    'titleHint': {'zh': '标题', 'en': 'Title'},
    'folderHint': {'zh': '例如：产品研发', 'en': 'e.g. Product Dev'},
    'ok': {'zh': '确定', 'en': 'OK'},
    'removeFromNotebook': {'zh': '移出笔记本', 'en': 'Remove from notebook'},
    'addTag': {'zh': '添加标签', 'en': 'Add Tag'},
    'tagHint': {'zh': '标签名（不含 #）', 'en': 'Tag name (no #)'},
    'add': {'zh': '添加', 'en': 'Add'},
    'tag': {'zh': '标签', 'en': 'Tag'},
    'back': {'zh': '返回', 'en': 'Back'},
    'more': {'zh': '更多', 'en': 'More'},
    'export': {'zh': '导出', 'en': 'Export'},
    'exportPdfImage': {'zh': 'PDF 影像', 'en': 'PDF (image)'},
    'exportPdfFile': {'zh': 'PDF 文件', 'en': 'PDF (text)'},
    'moveToTrash': {'zh': '移到回收站', 'en': 'Move to Trash'},
    'charCount': {'zh': '{n} 字', 'en': '{n} chars'},
    'bannerWaitingEnvelope': {
      'zh': '内容尚未完整：正在等待密钥信封，不会显示不完整的正文。',
      'en':
          'Content incomplete: waiting for the key envelope; partial body is not shown.',
    },
    'bannerWaitingChunks': {
      'zh': '内容尚未完整：正文分块尚未全部到达，不会显示截断的正文。',
      'en':
          'Content incomplete: not all chunks arrived; truncated body is not shown.',
    },
    'bannerNoKey': {
      'zh': '本设备缺少该笔记的密钥。请先在已授权的设备上批准本设备，再请求历史密钥。',
      'en':
          'This device lacks the key for this note. Approve it on an authorized device first, then request history keys.',
    },
    'requestHistory': {'zh': '请求历史密钥', 'en': 'Request History Keys'},
    'bannerCorrupt': {
      'zh': '消息校验失败，已被隔离。',
      'en': 'Message verification failed and has been quarantined.',
    },
    'conflictMobile': {
      'zh': '该笔记存在并发冲突，请在桌面端处理。',
      'en': 'This note has concurrent conflicts. Please resolve on desktop.',
    },
    'conflictDesktop': {
      'zh': '该笔记存在多个并发修改的版本。',
      'en': 'This note has multiple concurrently modified versions.',
    },
    'resolveConflict': {'zh': '处理冲突', 'en': 'Resolve'},
    'bannerDeleted': {
      'zh': '该笔记在回收站中，恢复后才能编辑。',
      'en': 'This note is in Trash. Restore it to edit.',
    },
    'textWidth': {'zh': '正文宽度', 'en': 'Text width'},
    'resolveConflictTitle': {'zh': '解决冲突', 'en': 'Resolve Conflict'},
    'resolveConflictHint': {
      'zh': '对照两边修改后，确认采用其中一侧',
      'en': 'Compare both sides, edit, then confirm one',
    },
    'currentVisible': {'zh': '（当前显示）', 'en': ' (current)'},
    'adoptThisVersion': {'zh': '采用此版本', 'en': 'Adopt This Version'},
    'handleLater': {'zh': '稍后处理', 'en': 'Later'},
    'commonBase': {'zh': '共同基线', 'en': 'common base'},
    'links': {'zh': '关联', 'en': 'Links'},
    'linksTo': {'zh': '链接到', 'en': 'Links to'},
    'mentionedBy': {'zh': '被提及', 'en': 'Mentioned by'},
    'linksHint': {
      'zh': '在正文输入 [[日记ID|标题]] 建立关联',
      'en': 'Type [[noteID|title]] in the body to link notes',
    },
    // diary editor
    'wikilinkPlaceholder': {'zh': '双链', 'en': 'link'},
    'layout': {'zh': '排版', 'en': 'Style'},
    'codeBlock': {'zh': '代码块', 'en': 'Code Block'},
    'mindmap': {'zh': '脑图', 'en': 'Mindmap'},
    'flowchart': {'zh': '流程图', 'en': 'Flowchart'},
    'blocks': {'zh': '块', 'en': 'Blocks'},
    'callout': {'zh': '标注（Callout）', 'en': 'Callout'},
    'toRich': {'zh': '切换到所见即所得', 'en': 'Switch to rich text'},
    'toSource': {'zh': '切换到 Markdown 源码', 'en': 'Switch to Markdown source'},
    'collapseTools': {'zh': '收起工具栏', 'en': 'Collapse toolbar'},
    'expandTools': {'zh': '展开工具栏', 'en': 'Expand toolbar'},
    'todo': {'zh': '待办', 'en': 'Todo'},
    'insertWikilink': {'zh': '插入双链', 'en': 'Insert wikilink'},
    'bold': {'zh': '粗体', 'en': 'Bold'},
    'italic': {'zh': '斜体', 'en': 'Italic'},
    'indent': {'zh': '增加缩进', 'en': 'Indent'},
    'outdent': {'zh': '减少缩进', 'en': 'Outdent'},
    'sourceHint': {'zh': 'Markdown 源码', 'en': 'Markdown source'},
    'startTyping': {'zh': '开始记录…', 'en': 'Start writing…'},
    // devices page
    'thisDevice': {'zh': '本设备', 'en': 'This Device'},
    'name': {'zh': '名称', 'en': 'Name'},
    'serialNoLabel': {
      'zh': 'serial_no（设备 ID = 身份 CA 证书指纹）',
      'en': 'serial_no (device ID = identity CA cert fingerprint)',
    },
    'certFp': {'zh': '设备证书指纹', 'en': 'Device cert fingerprint'},
    'pairingFp': {'zh': '配对指纹', 'en': 'Pairing fingerprint'},
    'nearbyPeer': {'zh': '新发现的设备', 'en': 'Discovered device'},
    'awaitingIdentity': {
      'zh': '指纹已核对，等待设备证书',
      'en': 'Fingerprint checked, awaiting certificate',
    },
    'sync': {'zh': '同步', 'en': 'Sync'},
    'outboxUnsent': {'zh': '待发送邮件', 'en': 'Unsent messages'},
    'outboxAccepted': {
      'zh': '已发送 / 已在邮箱中确认',
      'en': 'Sent / Confirmed in mailbox',
    },
    'sendQueueShort': {'zh': '等待发送：{count}', 'en': 'Waiting to send: {count}'},
    'problem': {'zh': '问题', 'en': 'Problem'},
    'pendingMessages': {
      'zh': '待处理邮件（等待发送方/信任）',
      'en': 'Pending messages (awaiting sender/trust)',
    },
    'corruptMessages': {'zh': '被隔离的损坏邮件', 'en': 'Quarantined corrupt messages'},
    'retrySend': {'zh': '立即重试发送', 'en': 'Retry Send'},
    'trustTrusted': {'zh': '已信任', 'en': 'Trusted'},
    'trustPending': {'zh': '待批准', 'en': 'Pending'},
    'trustRevoked': {'zh': '已撤销', 'en': 'Revoked'},
    'thisMachine': {'zh': '（本机）', 'en': ' (this device)'},
    'approveAfterCheck': {'zh': '核对指纹后批准', 'en': 'Verify & Approve'},
    'revoke': {'zh': '撤销', 'en': 'Revoke'},
    'copy': {'zh': '复制', 'en': 'Copy'},
    // license / upgrade
    'upgradeTitle': {'zh': '升级 Pro', 'en': 'Upgrade to Pro'},
    'upgradeBlurb': {
      'zh': '一次购买，永久解锁多设备同步：笔记经你自己的邮箱端到端加密同步，不限设备数。免费版的所有本地功能不受影响。',
      'en':
          'A one-time purchase permanently unlocks multi-device sync: notes sync end-to-end encrypted through your own mailbox, on unlimited devices. All local features stay free.',
    },
    'redeemCode': {'zh': '激活码', 'en': 'Activation code'},
    'licenseCodeHint': {
      'zh': '输入激活码（ODL1.…）',
      'en': 'Enter activation code (ODL1.…)',
    },
    'redeem': {'zh': '激活', 'en': 'Activate'},
    'licenseActivated': {
      'zh': 'Adamant Pro 已激活',
      'en': 'Adamant Pro activated',
    },
    'licenseBad': {
      'zh': '激活码无效，请检查是否完整复制',
      'en': 'Invalid code — check that it was copied in full',
    },
    'licensedTitle': {
      'zh': '已激活，绑定同步邮箱',
      'en': 'Activated, bound sync mailboxes',
    },
    'licenseBindNote': {
      'zh': '同步邮箱绑定后不可修改或删除：笔记数据保存在该邮箱中，更换邮箱会导致数据丢失。',
      'en':
          'Bound sync mailboxes cannot be changed or removed: your notes are stored in that mailbox, so switching it would lose data.',
    },
    'addMailboxTitle': {'zh': '增加同步邮箱', 'en': 'Add a Sync Mailbox'},
    'addMailboxHint': {'zh': '新的同步邮箱地址', 'en': 'New sync mailbox address'},
    'addMailboxConfirm': {
      'zh': '将 {email} 绑定为同步邮箱？',
      'en': 'Bind {email} as a sync mailbox?',
    },
    'licenseCodeShare': {
      'zh': '此激活码可在其他设备上粘贴激活',
      'en': 'Paste this code on your other devices to activate',
    },
    'copied': {'zh': '已复制', 'en': 'Copied'},
    'licenseBadEmail': {'zh': '邮箱地址格式不正确', 'en': 'Not a valid email address'},
    'licenseUnknown': {
      'zh': '授权服务器上没有这条授权记录，请联系作者',
      'en':
          'The license server has no record of this license; contact the developer',
    },
    'licenseServerFailed': {
      'zh': '无法连接授权服务器：{reason}',
      'en': 'Could not reach the license server: {reason}',
    },
    'licenseUnavailable': {
      'zh': '此版本暂不支持激活码',
      'en': 'Activation codes are not supported in this build',
    },
    'rateLimited': {
      'zh': '操作太频繁，请稍后再试',
      'en': 'Too many requests — try again in a minute',
    },
    'licenseEmailDenied': {
      'zh': '该邮箱不在授权绑定的同步邮箱内，请先在「升级 Pro」页增加该邮箱',
      'en':
          "This mailbox is not among the license's bound sync mailboxes; add it on the Upgrade to Pro page first",
    },
    'proRequired': {
      'zh': '同步功能需要升级 Pro',
      'en': 'Sync requires the Pro upgrade',
    },
    'buyPro': {'zh': '购买 Adamant Pro', 'en': 'Buy Adamant Pro'},
    'buyProHint': {
      'zh': '在浏览器中完成付款，按页面提示填同步邮箱即可获得激活码。一次性买断，全平台通用。',
      'en':
          'Finish checkout in the browser, then enter a sync mailbox on the result page to get your activation code. One-time purchase, all platforms.',
    },
    'buyProStoreHint': {
      'zh': '通过应用商店一次性买断，全平台通用。购买后激活码绑定你填的同步邮箱。',
      'en':
          'One-time purchase through the store; unlocks Pro on all platforms. Your license binds to the sync mailbox you enter.',
    },
    'paidGetCode': {'zh': '已付款？领取激活码', 'en': 'Already paid? Claim code'},
    'restorePurchase': {'zh': '恢复购买', 'en': 'Restore purchase'},
    'buyBindEmailTitle': {
      'zh': '先绑定同步邮箱',
      'en': 'Bind your sync mailbox first',
    },
    'iapUnavailable': {
      'zh': '应用商店支付不可用，请检查商店登录状态后重试',
      'en': 'Store billing is unavailable — check your store sign-in and retry',
    },
    'iapPending': {
      'zh': '支付处理中：等商店扣款完成后点「恢复购买」领取激活码',
      'en':
          'Payment is processing — use "Restore purchase" once the store finishes',
    },
    'paymentBad': {
      'zh': '无法核实订单，请稍后重试或联系作者',
      'en':
          'Could not verify the order — try again later or contact the developer',
    },
    'paymentUnpaid': {
      'zh': '该订单尚未完成支付',
      'en': 'This order has not been paid yet',
    },
    'paymentUnconfigured': {
      'zh': '在线购买暂未开通',
      'en': 'Online checkout is not available yet',
    },
    // mail account
    'errEmailRequired': {
      'zh': '请填写邮箱地址',
      'en': 'Please enter the email address',
    },
    'errSecretRequired': {
      'zh': '请填写密码或授权码',
      'en': 'Please enter the password or app password',
    },
    'errServersRequired': {
      'zh': '请填写 SMTP 与 IMAP 服务器',
      'en': 'Please enter both SMTP and IMAP servers',
    },
    'errUserMustBeEmail': {
      'zh': '该服务商的登录用户名必须是完整邮箱地址（可留空，默认与邮箱地址相同）',
      'en':
          "This provider's login must be a full email address (leave empty to use the email address)",
    },
    'sideOk': {'zh': '{side} 正常', 'en': '{side} OK'},
    'sideFailed': {'zh': '{side} 失败：{reason}', 'en': '{side} failed: {reason}'},
    'errAuthFailed': {
      'zh': '用户名或密码（授权码）不正确',
      'en': 'Incorrect username or password (app password)',
    },
    'errTlsFailed': {
      'zh': 'TLS/证书校验失败',
      'en': 'TLS/certificate verification failed',
    },
    'errQuota': {
      'zh': '服务商发信配额已用尽，稍后自动重试',
      'en': 'Provider send quota exhausted; will retry automatically',
    },
    'errRejected': {'zh': '邮件被服务器拒收', 'en': 'Message rejected by the server'},
    'errTooLarge': {
      'zh': '邮件超过服务器大小限制',
      'en': 'Message exceeds the server size limit',
    },
    'errTemporary': {
      'zh': '服务器临时错误，稍后自动重试',
      'en': 'Temporary server error; will retry automatically',
    },
    'errBadConfig': {
      'zh': '配置无效（检查服务器地址与端口）',
      'en': 'Invalid configuration (check server address and port)',
    },
    'errUnsupported': {
      'zh': '当前构建不支持邮件收发',
      'en': 'Mail is not supported in this build',
    },
    'smtpSide': {'zh': '发送（SMTP）', 'en': 'Send (SMTP)'},
    'imapSide': {'zh': '收取（IMAP）', 'en': 'Receive (IMAP)'},
    'graphSendGranted': {
      'zh': '发送（Microsoft Graph）已授予发信权限',
      'en': 'Send (Microsoft Graph): send permission granted',
    },
    'imapAppendReady': {
      'zh': '发送（IMAP 直存）：同步目录已就绪',
      'en': 'Send (IMAP append): sync folder ready',
    },
    'reauthorize': {'zh': '重新授权', 'en': 'Re-authorize'},
    'plainTransport': {'zh': '明文（仅本机测试）', 'en': 'Plain (local testing only)'},
    'serverField': {'zh': '{title} 服务器', 'en': '{title} server'},
    'port': {'zh': '端口', 'en': 'Port'},
    'existingAccounts': {'zh': '已添加账号', 'en': 'Accounts'},
    'noAccounts': {'zh': '暂无账号', 'en': 'No accounts yet'},
    'removeAccount': {'zh': '移除账号', 'en': 'Remove account'},
    'removeAccountTitle': {
      'zh': '移除账号并抹掉数据？',
      'en': 'Remove account and erase data?',
    },
    'removeAccountBody': {
      'zh': '移除账号将删除本机上的全部日记、设备信任和同步历史，且无法恢复。只有仍保留在其他设备或邮箱中的数据可以重新同步回来。',
      'en':
          'Removing the account deletes all notes, device trust and sync history on this device. This cannot be undone; only data still present on other devices or in the mailbox can sync back.',
    },
    'removeAccountConfirm': {'zh': '全部删除', 'en': 'Erase everything'},
    'editAccount': {'zh': '修改账号', 'en': 'Edit Account'},
    'addAccount': {'zh': '添加账号', 'en': 'Add Account'},
    'mailExplanation': {
      'zh':
          '日记以加密邮件通过 SMTP 发送到这个邮箱，并通过 IMAP 读取（Outlook 改为直存到专用目录 TideNode，不经过发送管道）。邮件不会被移动或删除，处理后标记为已读。',
      'en':
          'Notes are sent to this mailbox as encrypted mail via SMTP and read via IMAP (for Outlook they are stored directly into the dedicated TideNode folder instead of being sent). Mail is never moved or deleted; it is marked as read after processing.',
    },
    'advancedSettings': {'zh': '高级设置', 'en': 'Advanced settings'},
    'emailAddress': {'zh': '邮箱地址', 'en': 'Email address'},
    'loginUser': {
      'zh': '登录用户名（默认同邮箱地址）',
      'en': 'Login username (defaults to email address)',
    },
    'passwordLabel': {'zh': '密码 / 授权码', 'en': 'Password / App password'},
    'reenterToSave': {'zh': '重新输入以保存', 'en': 'Re-enter to save'},
    'hidePassword': {'zh': '隐藏密码', 'en': 'Hide password'},
    'showPassword': {'zh': '显示密码', 'en': 'Show password'},
    'timeoutSeconds': {'zh': '超时（秒）', 'en': 'Timeout (s)'},
    'allowInsecure': {
      'zh': '允许不安全连接（仅本机测试）',
      'en': 'Allow insecure connections (local testing only)',
    },
    'newAccount': {'zh': '取消选择，新建账号', 'en': 'Deselect & create new'},
    'testConnection': {'zh': '测试连接', 'en': 'Test Connection'},
    'connecting': {'zh': '连接中…', 'en': 'Connecting…'},
    'authorizeAccount': {'zh': '连接邮箱账号…', 'en': 'Connect account…'},
    'authorizing': {'zh': '授权中…', 'en': 'Authorizing…'},
    'authorizeInBrowser': {
      'zh': '请在浏览器中完成授权',
      'en': 'Finish the authorization in the browser',
    },
    'reopenBrowser': {'zh': '重新打开浏览器', 'en': 'Reopen browser'},
    'authorizedReturn': {
      'zh': '授权完成，请返回应用继续。',
      'en': 'Authorization complete. Return to the app to continue.',
    },
    'connectedAs': {'zh': '已连接 {email}', 'en': 'Connected as {email}'},
    'errAuthorizeFirst': {
      'zh': '请先完成邮箱授权',
      'en': 'Authorize the mailbox first',
    },
    'errOAuthDenied': {
      'zh': '授权被拒绝或未完成',
      'en': 'Authorization was denied or not completed',
    },
    'errOAuthState': {
      'zh': '授权回调校验失败，请重试',
      'en': 'Authorization state check failed; please try again',
    },
    'errOAuthNoRefresh': {
      'zh': '服务商未返回长期凭据，请重试授权',
      'en': 'The provider did not return a refresh token; try again',
    },
    'errAddressMismatch': {
      'zh': '授权账号 {email} 与填写的地址不一致，请核对',
      'en': 'Authorized account {email} does not match the entered address',
    },
    'save': {'zh': '保存', 'en': 'Save'},
    'retryNow': {'zh': '立即重试', 'en': 'Retry Now'},
    // graph page
    'graphStats': {'zh': '{n} 个节点 · {e} 条关联', 'en': '{n} nodes · {e} links'},
    'graphLocalStats': {'zh': '局部视图 · {n} 个节点', 'en': 'Local view · {n} nodes'},
    'fitWindow': {'zh': '适应窗口', 'en': 'Fit to window'},
    'refresh': {'zh': '刷新', 'en': 'Refresh'},
    'onlyLinked': {'zh': '仅显示关联节点', 'en': 'Show linked nodes only'},
    'showAll': {'zh': '显示全部', 'en': 'Show all'},
    // embeds & blocks
    'editEmbed': {'zh': '编辑嵌入块', 'en': 'Edit Embed'},
    'done': {'zh': '完成', 'en': 'Done'},
    'editSeparately': {'zh': '单独编辑', 'en': 'Edit separately'},
    'doubleClickEdit': {
      'zh': '双击图形进入编辑模式',
      'en': 'Double-click the diagram to edit',
    },
    'emptyMark': {'zh': '（空）', 'en': '(empty)'},
    'mindmapTemplate': {
      'zh': 'mindmap\n  root((主题))\n    分支一\n      子项\n    分支二',
      'en': 'mindmap\n  root((Topic))\n    Branch 1\n      Item\n    Branch 2',
    },
    'flowchartTemplate': {
      'zh':
          'flowchart TD\n  A[开始] --> B{判断}\n  B -- 是 --> C[处理]\n  B -- 否 --> D[结束]',
      'en':
          'flowchart TD\n  A[Start] --> B{Decision}\n  B -- Yes --> C[Process]\n  B -- No --> D[End]',
    },
    // controller / sync alerts
    'fatalDbLocked': {
      'zh':
          '找到本地数据库 {path}，但平台安全存储中没有对应的设备密钥，旧数据无法解密。\n\n洛书不会自动创建新身份覆盖它。可以在原设备 / 原系统用户下恢复密钥，或将旧数据库移到一旁，以新设备身份开始，再通过设备加入流程从其他设备同步。',
      'en':
          'Found the local database {path}, but the platform secure store has no matching device key, so existing data cannot be decrypted.\n\nAdamant will not silently overwrite it with a new identity. Restore the key under the original device/system user, or set the old database aside and start as a new device, then sync via device pairing.',
    },
    'fatalStoreUnavailable': {
      'zh': '平台安全存储不可用，密钥不会降级为明文保存。\n\n{message}',
      'en':
          'Platform secure storage is unavailable; keys will not be stored in plaintext.\n\n{message}',
    },
    'syncFailed': {
      'zh': '同步失败：{code} {message}',
      'en': 'Sync failed: {code} {message}',
    },
    'affectedNote': {'zh': '\n受影响的日记：{id}', 'en': '\nAffected note: {id}'},
    'serverReply': {'zh': '\n服务器返回：', 'en': '\nServer replied: '},
    'alertQuotaTitle': {'zh': '发信配额已用尽', 'en': 'Send Quota Exhausted'},
    'alertQuotaShort': {'zh': '配额已用尽', 'en': 'Quota exhausted'},
    'alertQuotaMsg': {
      'zh': '邮件服务商拒绝继续发送，日记会保留在发送队列中，稍后自动重试（不会跳过）。',
      'en':
          'The mail provider refused to keep sending. Notes stay in the outbox and retry automatically (nothing is skipped).',
    },
    'alertRejectedTitle': {'zh': '同步邮件被拒收', 'en': 'Sync Mail Rejected'},
    'alertRejectedShort': {'zh': '邮件被拒收', 'en': 'Mail rejected'},
    'alertRejectedMsg': {
      'zh': '服务器拒收了同步邮件，队列会按原顺序继续重试，后面的邮件也在等待。',
      'en':
          'The server rejected the sync mail. The queue keeps retrying in order; later mail is also waiting.',
    },
    'alertAuthTitle': {'zh': '邮箱登录失败', 'en': 'Mailbox Login Failed'},
    'alertAuthMsg': {
      'zh': '用户名或密码（授权码）不正确，同步已暂停。请在「邮箱配置」中重新设置邮箱。',
      'en':
          'Incorrect username or password (app password); sync is paused. Reconfigure the mailbox in Mail Settings.',
    },
    'alertTlsTitle': {'zh': '安全连接失败', 'en': 'Secure Connection Failed'},
    'alertTlsMsg': {
      'zh': '无法与邮件服务器建立安全连接（证书无效或服务器不支持加密），同步已暂停。',
      'en':
          'Could not establish a secure connection to the mail server (invalid certificate or no encryption support); sync is paused.',
    },
    'alertTempTitle': {'zh': '发送暂时失败', 'en': 'Send Temporarily Failed'},
    'alertTempShort': {'zh': '待重试', 'en': 'Retry pending'},
    'alertTempMsg': {
      'zh': '网络或服务器暂时不可用，稍后自动重试。',
      'en':
          'Network or server temporarily unavailable; will retry automatically.',
    },
    'alertJunkTitle': {'zh': '同步邮件在垃圾邮件中', 'en': 'Sync Mail in Junk'},
    'alertJunkShort': {
      'zh': '有 {n} 封同步邮件在垃圾箱',
      'en': '{n} sync mails in junk folder',
    },
    'alertJunkMsg': {
      'zh':
          '有 {n} 封日记同步邮件被邮箱识别为垃圾邮件。请在邮箱中把它们标记为「非垃圾邮件」，否则对应日记无法同步。洛书不会读取垃圾邮件文件夹中的邮件。',
      'en':
          '{n} note sync mails were flagged as junk. Mark them "not junk" in your mailbox, or the corresponding notes cannot sync. Adamant never reads the junk folder.',
    },
    'alertFetchTitle': {'zh': '收取邮件失败', 'en': 'Failed to Fetch Mail'},
    'alertFetchShort': {'zh': '收取失败', 'en': 'Fetch failed'},
    // secure store
    'storePluginMissing': {
      'zh': '平台安全存储插件不可用（{op}）：{error}',
      'en': 'Platform secure-store plugin unavailable ({op}): {error}',
    },
    'storeOpFailed': {
      'zh': '{op} 平台安全存储失败：{error}',
      'en': 'Secure-store {op} failed: {error}',
    },
    'storeRead': {'zh': '读取', 'en': 'read'},
    'storeWrite': {'zh': '写入', 'en': 'write'},
    'storeDelete': {'zh': '删除', 'en': 'delete'},
    'dpapiCorrupt': {
      'zh': 'DPAPI 数据已损坏（{path}），文件已保留，未做任何修改。',
      'en': 'DPAPI data is corrupt ({path}); the file was kept untouched.',
    },
    'dpapiEncryptFailed': {
      'zh': 'DPAPI 加密失败{code}。',
      'en': 'DPAPI encryption failed{code}.',
    },
    'dpapiDecryptFailed': {
      'zh': 'DPAPI 解密失败{code}：密钥可能属于其他 Windows 用户或其他电脑，或文件已损坏。',
      'en':
          'DPAPI decryption failed{code}: the key may belong to another Windows user or machine, or the file is corrupt.',
    },
    'errorCode': {'zh': '（错误码 {n}）', 'en': ' (error {n})'},
    // markdown io
    'unnamedNote': {'zh': '未命名笔记', 'en': 'Untitled note'},
    'importMarkdownTitle': {
      'zh': '导入 Markdown 笔记',
      'en': 'Import Markdown Notes',
    },
    'importDone': {
      'zh': '导入完成：{ok} 篇{skipped}',
      'en': 'Imported {ok} notes{skipped}',
    },
    'importSkipped': {
      'zh': '，{n} 篇跳过（重名或无法解析）',
      'en': ', {n} skipped (duplicates or unparseable)',
    },
    'importSkippedVault': {'zh': '，{n} 篇跳过', 'en': ', {n} skipped'},
    'importObsidianTitle': {
      'zh': '导入 Obsidian 库（文件夹）',
      'en': 'Import Obsidian Vault (folder)',
    },
    'exportAllTitle': {
      'zh': '导出全部笔记为 Obsidian 库',
      'en': 'Export All Notes as Obsidian Vault',
    },
    'exportedTo': {'zh': '已导出到 {path}', 'en': 'Exported to {path}'},
    'exportedAll': {
      'zh': '已导出 {ok} 篇到 {path}{failed}',
      'en': 'Exported {ok} notes to {path}{failed}',
    },
    'exportFailed': {'zh': '，{n} 篇失败', 'en': ', {n} failed'},
    // demo data
  };

  // ---- list tables ----------------------------------------------------------------------------------------------------
  static const Map<String, Map<String, List<String>>> _lists =
      <String, Map<String, List<String>>>{
        'weekdays': {
          'zh': <String>['一', '二', '三', '四', '五', '六', '日'],
          'en': <String>['M', 'T', 'W', 'T', 'F', 'S', 'S'],
        },
        'blockStyles': {
          'zh': <String>['正文', '一级标题', '二级标题', '三级标题', '四级标题', '五级标题', '六级标题'],
          'en': <String>[
            'Body',
            'Heading 1',
            'Heading 2',
            'Heading 3',
            'Heading 4',
            'Heading 5',
            'Heading 6',
          ],
        },
        'calloutLabels': {
          'zh': <String>[
            '笔记',
            '摘要',
            '信息',
            '待办',
            '提示',
            '成功',
            '问题',
            '警告',
            '失败',
            '危险',
            '缺陷',
            '示例',
            '引用',
          ],
          'en': <String>[
            'Note',
            'Abstract',
            'Info',
            'Todo',
            'Tip',
            'Success',
            'Question',
            'Warning',
            'Failure',
            'Danger',
            'Bug',
            'Example',
            'Quote',
          ],
        },
      };

  // ---- typed tables (lists of records / maps) -------------------------------------------------------------------------
  /// (label, setup hint) per preset — ordering matches kMailPresets in mail_presets.dart,
  /// Order matches kMailPresets in mail_presets.dart.
  static const Map<String, List<(String, String)>>
  _mailPresets = <String, List<(String, String)>>{
    'zh': <(String, String)>[
      ('QQ 邮箱', '在 QQ 邮箱网页「设置 → 账户」开启 IMAP 并生成授权码'),
      ('163 邮箱', '在 163 邮箱网页「设置 → POP3/SMTP/IMAP」开启 IMAP 服务并获取授权码'),
      ('126 邮箱', '在 126 邮箱网页「设置 → POP3/SMTP/IMAP」开启 IMAP 服务并获取授权码'),
      ('新浪邮箱', '在新浪邮箱网页「设置 → 客户端授权码」开启 IMAP 并获取授权码'),
      ('Gmail', '点「连接邮箱账号…」在弹出页面完成 Google 授权'),
      ('Outlook', '点「连接邮箱账号…」完成微软账号授权（微软已不再支持密码登录）'),
    ],
    'en': <(String, String)>[
      (
        'QQ Mail',
        'Enable IMAP and generate an app password in QQ Mail web settings',
      ),
      (
        '163 Mail',
        'Enable IMAP and get an app password in 163 Mail web settings',
      ),
      (
        '126 Mail',
        'Enable IMAP and get an app password in 126 Mail web settings',
      ),
      (
        'Sina Mail',
        'Enable IMAP and get an app password in Sina Mail web settings',
      ),
      ('Gmail', 'Tap "Connect account…" and sign in with Google in the popup'),
      (
        'Outlook',
        'Tap "Connect account…" and sign in with Microsoft (password sign-in is no longer supported)',
      ),
    ],
  };

  // ---- app shell ---------------------------------------------------------------------------------------------------
  static String get appName => _s('appName');
  static String get fatalTitle => _s('fatalTitle');
  static String get fatalSetAside => _s('fatalSetAside');

  // ---- sidebar ------------------------------------------------------------------------------------------------------
  static String get mailConfig => _s('mailConfig');
  static String get newNote => _s('newNote');
  static String get allNotes => _s('allNotes');
  static String get pinned => _s('pinned');
  static String get todos => _s('todos');
  static String get calendar => _s('calendar');
  static String get graph => _s('graph');
  static String get devices => _s('devices');
  static String pendingApproval(int n) => _f('pendingApproval', {'n': n});
  static String get notebooks => _s('notebooks');
  static String get unfiled => _s('unfiled');
  static String get tags => _s('tags');
  static String get themeLight => _s('themeLight');
  static String get themeDark => _s('themeDark');
  static String get themeSystem => _s('themeSystem');
  static String get trash => _s('trash');

  // ---- home page -----------------------------------------------------------------------------------------------------
  static String get expandNav => _s('expandNav');
  static String get collapseNav => _s('collapseNav');
  static String get selectOrCreate => _s('selectOrCreate');

  // ---- note list ------------------------------------------------------------------------------------------------------
  static String dateLabel(int y, int m, int d) =>
      _f('dateLabel', {'y': y, 'm': m, 'mm': _two(m), 'd': d, 'dd': _two(d)});
  static String monthLabel(int y, int m) =>
      _f('monthLabel', {'y': y, 'm': m, 'mm': _two(m)});
  static String get earlier => _s('earlier');
  static String get today => _s('today');
  static String get yesterday => _s('yesterday');
  static String get thisWeek => _s('thisWeek');
  static String get thisMonth => _s('thisMonth');
  static String get timeline => _s('timeline');
  static String get sort => _s('sort');
  static String get sortUpdated => _s('sortUpdated');
  static String get sortCreated => _s('sortCreated');
  static String get sortTitle => _s('sortTitle');
  static String get syncNow => _s('syncNow');
  static String get searchHintMobile => _s('searchHintMobile');
  static String get searchHintDesktop => _s('searchHintDesktop');
  static String get gotIt => _s('gotIt');
  static String get emptyTrash => _s('emptyTrash');
  static String get emptyTrashConfirm => _s('emptyTrashConfirm');
  static String switchSyncMailbox(String address) => zh
      ? '保存后将使用 $address 同步。原邮箱配置会保留，已发送的日记可能重新投递到新邮箱。'
      : 'Saving switches sync to $address. The previous account is kept. Previously sent entries may be sent to the new mailbox.';
  static String get cancel => _s('cancel');
  static String get deleteForever => _s('deleteForever');
  static String get noNotes => _s('noNotes');
  static String get noMatches => _s('noMatches');
  static String get menu => _s('menu');
  static String get contentIncomplete => _s('contentIncomplete');
  static String get untitled => _s('untitled');
  static String get restore => _s('restore');
  static String get purge => _s('purge');
  static String get pin => _s('pin');
  static String get unpin => _s('unpin');
  static String get delete => _s('delete');
  static String get conflict => _s('conflict');
  static String get waitingKey => _s('waitingKey');
  static String get chunksMissing => _s('chunksMissing');
  static String get noKey => _s('noKey');
  static String get corrupted => _s('corrupted');
  static String get syncing => _s('syncing');
  static String get pendingSync => _s('pendingSync');
  static String get partialSync => _s('partialSync');
  static String get synced => _s('synced');
  static List<String> get weekdays => _l('weekdays');
  static String get prevMonth => _s('prevMonth');
  static String get backToToday => _s('backToToday');
  static String get nextMonth => _s('nextMonth');

  // ---- editor pane ---------------------------------------------------------------------------------------------------
  static String get titleHint => _s('titleHint');
  static String get folderHint => _s('folderHint');
  static String get ok => _s('ok');
  static String get removeFromNotebook => _s('removeFromNotebook');
  static String get addTag => _s('addTag');
  static String get tagHint => _s('tagHint');
  static String get add => _s('add');
  static String get tag => _s('tag');
  static String get back => _s('back');
  static String get more => _s('more');
  static String get export => _s('export');
  static String get exportPdfImage => _s('exportPdfImage');
  static String get exportPdfFile => _s('exportPdfFile');
  static String get moveToTrash => _s('moveToTrash');
  static String charCount(int n) => _f('charCount', {'n': n});
  static String get bannerWaitingEnvelope => _s('bannerWaitingEnvelope');
  static String get bannerWaitingChunks => _s('bannerWaitingChunks');
  static String get bannerNoKey => _s('bannerNoKey');
  static String get requestHistory => _s('requestHistory');
  static String get bannerCorrupt => _s('bannerCorrupt');
  static String get conflictMobile => _s('conflictMobile');
  static String get conflictDesktop => _s('conflictDesktop');
  static String get resolveConflict => _s('resolveConflict');
  static String get bannerDeleted => _s('bannerDeleted');
  static String get textWidth => _s('textWidth');
  static String get resolveConflictTitle => _s('resolveConflictTitle');
  static String get resolveConflictHint => _s('resolveConflictHint');
  static String get commonBase => _s('commonBase');
  static String get currentVisible => _s('currentVisible');
  static String get adoptThisVersion => _s('adoptThisVersion');
  static String get handleLater => _s('handleLater');
  static String get links => _s('links');
  static String get linksTo => _s('linksTo');
  static String get mentionedBy => _s('mentionedBy');
  static String get linksHint => _s('linksHint');

  // ---- diary editor --------------------------------------------------------------------------------------------------
  static String get wikilinkPlaceholder => _s('wikilinkPlaceholder');
  static List<String> get blockStyles => _l('blockStyles');
  static String get layout => _s('layout');
  static String get codeBlock => _s('codeBlock');
  static String get mindmap => _s('mindmap');
  static String get flowchart => _s('flowchart');
  static String get blocks => _s('blocks');
  static String get callout => _s('callout');
  static String get toRich => _s('toRich');
  static String get toSource => _s('toSource');
  static String get collapseTools => _s('collapseTools');
  static String get expandTools => _s('expandTools');
  static String get todo => _s('todo');
  static String get insertWikilink => _s('insertWikilink');
  static String get bold => _s('bold');
  static String get italic => _s('italic');
  static String get indent => _s('indent');
  static String get outdent => _s('outdent');
  static String get sourceHint => _s('sourceHint');
  static String get startTyping => _s('startTyping');

  // ---- devices page --------------------------------------------------------------------------------------------------
  static String get thisDevice => _s('thisDevice');
  static String get name => _s('name');
  static String get serialNoLabel => _s('serialNoLabel');
  static String get certFp => _s('certFp');
  static String get pairingFp => _s('pairingFp');
  static String get nearbyPeer => _s('nearbyPeer');
  static String get awaitingIdentity => _s('awaitingIdentity');
  static String get sync => _s('sync');
  static String get outboxUnsent => _s('outboxUnsent');
  static String get outboxAccepted => _s('outboxAccepted');
  static String sendQueueShort(int count) =>
      _f('sendQueueShort', {'count': count});
  static String get problem => _s('problem');
  static String get pendingMessages => _s('pendingMessages');
  static String get corruptMessages => _s('corruptMessages');
  static String get retrySend => _s('retrySend');
  static String get trustTrusted => _s('trustTrusted');
  static String get trustPending => _s('trustPending');
  static String get trustRevoked => _s('trustRevoked');
  static String get thisMachine => _s('thisMachine');
  static String get approveAfterCheck => _s('approveAfterCheck');
  static String get revoke => _s('revoke');
  static String get copy => _s('copy');

  // ---- license / upgrade ---------------------------------------------------------------------------------------------
  static String get upgradeTitle => _s('upgradeTitle');
  static String get upgradeBlurb => _s('upgradeBlurb');
  static String get redeemCode => _s('redeemCode');
  static String get licenseCodeHint => _s('licenseCodeHint');
  static String get redeem => _s('redeem');
  static String get licenseActivated => _s('licenseActivated');
  static String get buyPro => _s('buyPro');
  static String get buyProHint => _s('buyProHint');
  static String get buyProStoreHint => _s('buyProStoreHint');
  static String get paidGetCode => _s('paidGetCode');
  static String get restorePurchase => _s('restorePurchase');
  static String get buyBindEmailTitle => _s('buyBindEmailTitle');
  static String get iapUnavailable => _s('iapUnavailable');
  static String get iapPending => _s('iapPending');
  static String get licenseBad => _s('licenseBad');
  static String get licensedTitle => _s('licensedTitle');
  static String get licenseCodeShare => _s('licenseCodeShare');
  static String get copied => _s('copied');
  static String get licenseBindNote => _s('licenseBindNote');
  static String get addMailboxTitle => _s('addMailboxTitle');
  static String get addMailboxHint => _s('addMailboxHint');
  static String addMailboxConfirm(String email) =>
      _f('addMailboxConfirm', {'email': email});
  static String licenseServerFailed(String reason) =>
      _f('licenseServerFailed', {'reason': reason});

  /// Localized text for a license error code from the core or the license server; null for other codes.
  static String? licenseError(String code) => switch (code) {
    'LICENSE_BAD' => _s('licenseBad'),
    'BAD_EMAIL' => _s('licenseBadEmail'),
    'LICENSE_UNKNOWN' => _s('licenseUnknown'),
    'LICENSE_UNAVAILABLE' => _s('licenseUnavailable'),
    'RATE_LIMITED' => _s('rateLimited'),
    'LICENSE_EMAIL' => _s('licenseEmailDenied'),
    'PRO_REQUIRED' => _s('proRequired'),
    'PAYMENT_BAD' => _s('paymentBad'),
    'PAYMENT_UNPAID' => _s('paymentUnpaid'),
    'PAYMENT_UNCONFIGURED' => _s('paymentUnconfigured'),
    _ => null,
  };

  // ---- mail account --------------------------------------------------------------------------------------------------
  static String get errEmailRequired => _s('errEmailRequired');
  static String get errSecretRequired => _s('errSecretRequired');
  static String get errServersRequired => _s('errServersRequired');
  static String get errUserMustBeEmail => _s('errUserMustBeEmail');
  static String sideOk(String side) => _f('sideOk', {'side': side});
  static String sideFailed(String side, String reason) =>
      _f('sideFailed', {'side': side, 'reason': reason});
  static String get errAuthFailed => _s('errAuthFailed');
  static String get errTlsFailed => _s('errTlsFailed');
  static String get errQuota => _s('errQuota');
  static String get errRejected => _s('errRejected');
  static String get errTooLarge => _s('errTooLarge');
  static String get errTemporary => _s('errTemporary');
  static String get errBadConfig => _s('errBadConfig');
  static String get errUnsupported => _s('errUnsupported');
  static String get smtpSide => _s('smtpSide');
  static String get imapSide => _s('imapSide');
  static String get graphSendGranted => _s('graphSendGranted');
  static String get imapAppendReady => _s('imapAppendReady');
  static String get plainTransport => _s('plainTransport');
  static String serverField(String title) =>
      _f('serverField', {'title': title});
  static String get port => _s('port');
  static String get existingAccounts => _s('existingAccounts');
  static String get noAccounts => _s('noAccounts');
  static String get removeAccount => _s('removeAccount');
  static String get removeAccountTitle => _s('removeAccountTitle');
  static String get removeAccountBody => _s('removeAccountBody');
  static String get removeAccountConfirm => _s('removeAccountConfirm');
  static String get editAccount => _s('editAccount');
  static String get addAccount => _s('addAccount');
  static String get mailExplanation => _s('mailExplanation');
  static String get advancedSettings => _s('advancedSettings');
  static String get emailAddress => _s('emailAddress');
  static String get loginUser => _s('loginUser');
  static String get passwordLabel => _s('passwordLabel');
  static String get reenterToSave => _s('reenterToSave');
  static String get hidePassword => _s('hidePassword');
  static String get showPassword => _s('showPassword');
  static String get timeoutSeconds => _s('timeoutSeconds');
  static String get allowInsecure => _s('allowInsecure');
  static String get newAccount => _s('newAccount');
  static String get testConnection => _s('testConnection');
  static String get connecting => _s('connecting');
  static String get authorizeAccount => _s('authorizeAccount');
  static String get authorizing => _s('authorizing');
  static String get authorizeInBrowser => _s('authorizeInBrowser');
  static String get reopenBrowser => _s('reopenBrowser');
  static String get authorizedReturn => _s('authorizedReturn');
  static String connectedAs(String email) =>
      _f('connectedAs', {'email': email});
  static String get errAuthorizeFirst => _s('errAuthorizeFirst');
  static String get errOAuthDenied => _s('errOAuthDenied');
  static String get errOAuthState => _s('errOAuthState');
  static String get errOAuthNoRefresh => _s('errOAuthNoRefresh');
  static String errAddressMismatch(String email) =>
      _f('errAddressMismatch', {'email': email});
  static String get save => _s('save');
  static String get retryNow => _s('retryNow');
  static String get reauthorize => _s('reauthorize');

  // ---- mail presets --------------------------------------------------------------------------------------------------
  static List<(String, String)> get mailPresets =>
      _mailPresets[lang] ?? _mailPresets['en']!;

  // ---- graph page ----------------------------------------------------------------------------------------------------
  static String graphStats(int nodes, int edges) =>
      _f('graphStats', {'n': nodes, 'e': edges});
  static String graphLocalStats(int nodes) =>
      _f('graphLocalStats', {'n': nodes});
  static String get fitWindow => _s('fitWindow');
  static String get refresh => _s('refresh');
  static String get onlyLinked => _s('onlyLinked');
  static String get showAll => _s('showAll');

  // ---- embeds & blocks -----------------------------------------------------------------------------------------------
  static String get editEmbed => _s('editEmbed');
  static String get done => _s('done');
  static String get editSeparately => _s('editSeparately');
  static String get doubleClickEdit => _s('doubleClickEdit');
  static String get emptyMark => _s('emptyMark');
  static String get mindmapTemplate => _s('mindmapTemplate');
  static String get flowchartTemplate => _s('flowchartTemplate');
  static List<String> get calloutLabels => _l('calloutLabels');

  // ---- controller / sync alerts ----------------------------------------------------------------------------------------
  static String fatalDbLocked(String path) =>
      _f('fatalDbLocked', {'path': path});
  static String fatalStoreUnavailable(String message) =>
      _f('fatalStoreUnavailable', {'message': message});
  static String syncFailed(String code, String message) =>
      _f('syncFailed', {'code': code, 'message': message});
  static String affectedNote(String id) => _f('affectedNote', {'id': id});
  static String get serverReply => _s('serverReply');
  static String get alertQuotaTitle => _s('alertQuotaTitle');
  static String get alertQuotaShort => _s('alertQuotaShort');
  static String get alertQuotaMsg => _s('alertQuotaMsg');
  static String get alertRejectedTitle => _s('alertRejectedTitle');
  static String get alertRejectedShort => _s('alertRejectedShort');
  static String get alertRejectedMsg => _s('alertRejectedMsg');
  static String get alertAuthTitle => _s('alertAuthTitle');
  static String get alertAuthMsg => _s('alertAuthMsg');
  static String get alertTlsTitle => _s('alertTlsTitle');
  static String get alertTlsMsg => _s('alertTlsMsg');
  static String get alertTempTitle => _s('alertTempTitle');
  static String get alertTempShort => _s('alertTempShort');
  static String get alertTempMsg => _s('alertTempMsg');
  static String get alertJunkTitle => _s('alertJunkTitle');
  static String alertJunkShort(int n) => _f('alertJunkShort', {'n': n});
  static String alertJunkMsg(int n) => _f('alertJunkMsg', {'n': n});
  static String get alertFetchTitle => _s('alertFetchTitle');
  static String get alertFetchShort => _s('alertFetchShort');

  // ---- secure store ----------------------------------------------------------------------------------------------------
  static String storePluginMissing(String op, String error) =>
      _f('storePluginMissing', {'op': op, 'error': error});
  static String storeOpFailed(String op, String error) =>
      _f('storeOpFailed', {'op': op, 'error': error});
  static String get storeRead => _s('storeRead');
  static String get storeWrite => _s('storeWrite');
  static String get storeDelete => _s('storeDelete');
  static String dpapiCorrupt(String path) => _f('dpapiCorrupt', {'path': path});
  static String dpapiEncryptFailed(int code) => _f('dpapiEncryptFailed', {
    'code': code == 0 ? '' : _f('errorCode', {'n': code}),
  });
  static String dpapiDecryptFailed(int code) => _f('dpapiDecryptFailed', {
    'code': code == 0 ? '' : _f('errorCode', {'n': code}),
  });

  // ---- markdown io -----------------------------------------------------------------------------------------------------
  static String get unnamedNote => _s('unnamedNote');
  static String get importMarkdownTitle => _s('importMarkdownTitle');
  static String importDone(int ok, int skipped) => _f('importDone', {
    'ok': ok,
    'skipped': skipped > 0 ? _f('importSkipped', {'n': skipped}) : '',
  });
  static String importDoneVault(int ok, int skipped) => _f('importDone', {
    'ok': ok,
    'skipped': skipped > 0 ? _f('importSkippedVault', {'n': skipped}) : '',
  });
  static String get importObsidianTitle => _s('importObsidianTitle');
  static String get exportAllTitle => _s('exportAllTitle');
  static String exportedTo(String path) => _f('exportedTo', {'path': path});
  static String exportedAll(int ok, String path, int failed) =>
      _f('exportedAll', {
        'ok': ok,
        'path': path,
        'failed': failed > 0 ? _f('exportFailed', {'n': failed}) : '',
      });
}
