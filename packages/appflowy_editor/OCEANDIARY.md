Runtime sources, assets and licence from `appflowy_editor` 6.2.0 (pub.dev).
Local compatibility changes: implement the Flutter 3.44 text input focus callback,
omit the optional local-file image upload tab and the unused Android SDK version
probe. This keeps OceanDiary on iOS 13, flutter_secure_storage 11 and win32 6. Recheck
these changes when replacing this directory with a newer upstream release.
The task checkbox also respects the editor's read-only state.
