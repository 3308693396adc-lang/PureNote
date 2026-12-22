import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../pdf/pdf_import.dart';
import '../state/library_controller.dart';
import '../transfer/transfer_models.dart';
import '../transfer/transfer_service.dart';
import '../vault/library_tree.dart';
import '../vault/vault_repository.dart';
import 'book_navigation.dart';
import 'components.dart';

/// Shared import/export entry points for Home, Settings, Books and AI projects.
///
/// ZIPs are produced by [TransferService] and carry a versioned manifest with
/// a SHA-256 checksum per file. Plain vault ZIPs made by older versions are
/// still accepted and imported as a complete record library.
class LibraryTransfer {
  const LibraryTransfer(this.library);
  final LibraryController library;

  TransferService get _service => TransferService(library.repo.fs);

  Future<void> importFiles(BuildContext context) async {
    final book = await pickBook(
      context,
      repo: library.repo,
      initial: library.notebook ?? '',
      title: uiLabel(context, "Import Location"),
    );
    if (book == null || !context.mounted) return;
    try {
      final picked = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: false,
        withReadStream: true,
        type: FileType.custom,
        allowedExtensions: [
          'md',
          'markdown',
          'txt',
          'docx',
          'pdf',
          'png',
          'jpg',
          'jpeg',
          'gif',
          'webp',
        ],
      );
      if (picked == null || picked.files.isEmpty) return;
      final repo = library.repo;
      var count = 0;
      var pdfCount = 0;
      final failures = <String>[];
      if (context.mounted) _toast(context, "Importing. Please wait...");
      for (final file in picked.files) {
        try {
          if (file.name.toLowerCase().endsWith('.pdf')) {
            if (file.size > maxImportedPdfBytes) {
              throw const FormatException("PDF exceeds 512 MB");
            }
            final source = await streamForPickedPdf(
              path: file.path,
              readStream: file.readStream,
              bytes: file.bytes,
            );
            await importPdfStream(
              repo: repo,
              book: book,
              fileName: file.name,
              source: source,
            );
            pdfCount++;
          } else {
            final bytes =
                file.bytes ??
                (file.path == null
                    ? null
                    : await File(file.path!).readAsBytes());
            if (bytes == null) throw StateError("Unable to read file");
            await repo.importBytes(
              notebook: book,
              fileName: file.name,
              bytes: bytes,
            );
          }
          count++;
        } catch (error) {
          final message = error is FormatException
              ? error.message
              : error is PlatformException
              ? error.message ?? "File access failed"
              : '$error';
          failures.add('${file.name}：$message');
        }
      }
      if (identical(library.repo, repo)) await library.refresh();
      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        final targetLabel = book.isEmpty
            ? (pdfCount == count && count > 0
                  ? (zh ? '书本（根目录）' : 'Books (Vault Root)')
                  : (zh ? '根目录' : 'Vault Root'))
            : book;
        final msg = failures.isEmpty
            ? (zh
                  ? '已导入 $count 个文件到「$targetLabel」'
                  : 'Imported $count files into "$targetLabel"')
            : (zh
                  ? '已导入 $count 个文件；${failures.join('；')}'
                  : 'Imported $count files; ${failures.join('；')}');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            action: count > 0 && book.isNotEmpty && library.notebook != book
                ? SnackBarAction(
                    label: zh ? '打开书本' : 'Open Book',
                    onPressed: () {
                      library.openBook(book);
                    },
                  )
                : null,
          ),
        );
      }
    } catch (error) {
      if (context.mounted) {
        _toast(
          context,
          "Unable to choose or import files: ${error is PlatformException ? error.message ?? 'Check file access permissions' : error}",
        );
      }
    }
  }

  Future<void> export(BuildContext context, {bool entireVault = false}) async {
    String? book;
    if (!entireVault) {
      final choice = await showRecordingActions<String>(
        context,
        title: "Export Content",
        subtitle: "Versioned ZIP archives include checksums and work on Windows and Android",
        actions: [
          const RecordingAction(
            'vault',
            Icons.inventory_2_outlined,
            "Entire Vault",
            description: "All Books, Notes, PDFs, attachments, projects and learning records",
            localizeTitle: true,
            localizeDescription: true,
          ),
          for (final item in library.allBooks)
            RecordingAction(
              'book:${item.name}',
              Icons.menu_book_outlined,
              item.name,
              description: "This Book's Notes, attachments and knowledge base",
              localizeDescription: true,
            ),
        ],
        localizeTitle: true,
        localizeSubtitle: true,
      );
      if (choice == null || !context.mounted) return;
      if (choice != 'vault') book = choice.substring(5);
    }
    if (book == null) {
      await exportVault(context);
    } else {
      await exportBook(context, book);
    }
  }

  Future<void> exportVault(BuildContext context) async {
    final bytes = await _service.exportVault();
    if (!context.mounted) return;
    await _save(
      context,
      bytes,
      "PureNote-Backup-${_stamp()}.zip",
      "Entire vault exported as ZIP",
    );
  }

  Future<void> exportBook(BuildContext context, String bookPath) async {
    final bytes = await _service.exportBook(bookPath);
    if (!context.mounted) return;
    await _save(
      context,
      bytes,
      '${_safeName(libraryName(bookPath))}-${_stamp()}.zip',
      "Exported \"${libraryName(bookPath)}\"",
    );
  }

  Future<void> exportBookMarkdown(BuildContext context, String bookPath) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final untitledLabel = uiLabel(context, AppText.untitled);
    final repo = library.repo;
    final allBooks = await repo.allNotebooks();
    final targetBooks = <String>[
      bookPath,
      for (final b in allBooks)
        if (b.name.startsWith('$bookPath/')) b.name,
    ];
    final buf = StringBuffer('# ${libraryName(bookPath)}\n\n');
    var noteCount = 0;

    for (final currentBook in targetBooks) {
      final entries = await repo.entriesIn(currentBook);
      final textEntries = [
        for (final e in entries)
          if (e.kind == EntryKind.markdown || e.kind == EntryKind.text) e,
      ];
      if (textEntries.isEmpty) continue;
      if (currentBook != bookPath) {
        final subRel = currentBook.substring(bookPath.length + 1);
        buf.writeln('## ${subRel.replaceAll('/', ' / ')}\n');
      }
      for (final entry in textEntries) {
        late final String title;
        late final String body;
        if (entry.kind == EntryKind.markdown) {
          final snap = await repo.readNote(entry.relativePath);
          title = snap.title.trim().isEmpty
              ? untitledLabel
              : snap.title.trim();
          body = snap.markdown.trim();
        } else {
          title = entry.title.trim().isEmpty
              ? untitledLabel
              : entry.title.trim();
          body = (await repo.fs.readString(entry.relativePath)).trim();
        }
        final headingPrefix = currentBook == bookPath ? '##' : '###';
        buf.writeln('$headingPrefix $title\n');
        if (body.isNotEmpty) {
          buf.writeln('$body\n');
        }
        noteCount++;
      }
    }

    if (!context.mounted) return;
    if (noteCount == 0) {
      _toast(
        context,
        zh
            ? '当前书本暂无文本笔记可导出为 Markdown，可选择导出书本 ZIP 备份。'
            : 'No Markdown or text notes found in this Book. Try exporting as ZIP instead.',
      );
      return;
    }

    final bytes = Uint8List.fromList(utf8.encode(buf.toString()));
    final bookTitle = libraryName(bookPath);
    await _save(
      context,
      bytes,
      '${_safeName(bookTitle)}-${_stamp()}.md',
      zh ? '已导出「$bookTitle」为 Markdown' : 'Exported "$bookTitle" as Markdown',
      allowedExtensions: const ['md'],
    );
  }

  Future<void> exportNote(BuildContext context, String notePath) async {
    final bytes = await _service.exportNote(notePath);
    if (!context.mounted) return;
    await _save(
      context,
      bytes,
      '${_safeName(libraryName(notePath))}-${_stamp()}.zip',
      "Note exported as ZIP",
    );
  }

  Future<void> exportProject(
    BuildContext context,
    String projectId,
    String title,
  ) async {
    final bytes = await _service.exportProject(projectId);
    if (!context.mounted) return;
    await _save(
      context,
      bytes,
      "${_safeName(title)}-Project-${_stamp()}.zip",
      "Exported project \"$title\"",
    );
  }

  Future<void> restore(BuildContext context) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final bytes =
        file.bytes ??
        (file.path == null ? null : await File(file.path!).readAsBytes());
    if (bytes == null) throw StateError("Unable to read backup");
    final preview = await _service.inspect(bytes);
    if (!context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) {
        final kindText = uiLabel(context, preview.manifest.kindLabel);
        final subjectText =
            preview.manifest.subject == preview.manifest.kindLabel
            ? kindText
            : preview.manifest.subject;
        return AlertDialog(
          title: Text('$kindText · $subjectText'),
          content: SingleChildScrollView(
            child: Text(_previewText(context, preview)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const UiText("Continue Import"),
            ),
          ],
        );
      },
    );
    if (go != true || !context.mounted) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final mode = await showRecordingActions<TransferConflictMode>(
      context,
      title: preview.hasConflicts
          ? (zh
                ? '发现 ${preview.conflicts.length} 处重名冲突'
                : '${preview.conflicts.length} name conflicts')
          : "Choose Import Mode",
      subtitle: preview.hasConflicts
          ? "Choose how to handle name conflicts. Existing content will not be overwritten silently."
          : "No conflicts found. Choose any import mode.",
      actions: const [
        RecordingAction(
          TransferConflictMode.skip,
          Icons.skip_next_outlined,
          "Skip Existing",
          description:
              "Keep current content and restore only missing files and folders",
          localizeTitle: true,
          localizeDescription: true,
        ),
        RecordingAction(
          TransferConflictMode.copy,
          Icons.copy_all_outlined,
          "Keep Both",
          description: "Give conflicting Notes, Books or projects new names or IDs and keep both",
          localizeTitle: true,
          localizeDescription: true,
        ),
        RecordingAction(
          TransferConflictMode.merge,
          Icons.merge_type_rounded,
          "Merge",
          description: "Merge into existing Books or projects; keep conflicting files and merge chats and annotations",
          localizeTitle: true,
          localizeDescription: true,
        ),
        RecordingAction(
          TransferConflictMode.replace,
          Icons.find_replace_outlined,
          "Replace Conflicts",
          description: "Move existing content to Trash before restoring the backup version",
          destructive: true,
          localizeTitle: true,
          localizeDescription: true,
        ),
      ],
      localizeSubtitle: true,
    );
    if (mode == null || !context.mounted) return;
    if (mode == TransferConflictMode.replace) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const UiText("Replace Conflicting Content?"),
          content: const UiText(
            "Existing conflicting content will be moved to Trash before the ZIP version is restored. "
            "Export the current vault first for a backup.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const UiText("Replace"),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    final result = await _service.restore(bytes, mode: mode);
    library.repo.invalidate();
    await library.refresh();
    if (context.mounted) {
      _toast(
        context,
        result.warnings.isEmpty
            ? "Import complete: ${result.summary}"
            : "Import complete: ${result.summary}; ${result.warnings.first}",
      );
    }
  }

  String _previewText(BuildContext context, TransferPreview preview) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final manifest = preview.manifest;
    final platform = manifest.platform.isEmpty
        ? (zh ? '未知设备' : 'Unknown device')
        : _platformLabel(manifest.platform);
    final buffer = StringBuffer()
      ..writeln(
        zh
            ? '来源：$platform${manifest.appVersion.isEmpty ? '' : ' · 版本 ${manifest.appVersion}'}'
            : 'From $platform${manifest.appVersion.isEmpty ? '' : ' · App ${manifest.appVersion}'}',
      )
      ..writeln(
        zh
            ? '包含 ${preview.files} 个文件（${_size(preview.bytes)}）'
            : 'Contains ${preview.files} files (${_size(preview.bytes)})',
      );
    if (preview.notebooks.isNotEmpty) {
      buffer.writeln(
        zh
            ? '小册子 / 课本：${preview.notebooks.take(8).join('、')}'
            : 'Textbook / Book: ${preview.notebooks.take(8).join('、')}',
      );
    }
    if (preview.conflicts.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(
          zh
              ? '以下 ${preview.conflicts.length} 项与现有内容重名：'
              : '${preview.conflicts.length} names conflict with existing content:',
        )
        ..writeln(preview.conflicts.take(6).join('\n'));
      if (preview.conflicts.length > 6) {
        buffer.writeln(
          zh
              ? '……共 ${preview.conflicts.length} 项'
              : '... ${preview.conflicts.length} items in total',
        );
      }
    }
    if (preview.legacy) {
      buffer
        ..writeln()
        ..writeln(
          zh
              ? '此旧版备份不含清单文件，将按完整记录库导入。'
              : 'This legacy backup has no manifest and will be imported as a full vault.',
        );
    }
    for (final warning in preview.warnings.take(3)) {
      buffer.writeln(uiLabel(context, warning));
    }
    buffer
      ..writeln()
      ..writeln(
        zh
            ? '备份不包含 API 密钥、令牌与密码。导入会先在暂存区校验，中断失败不会留下残缺内容。'
            : 'API keys, tokens and passwords are excluded. Imports are staged first, so a failure does not leave incomplete content.',
      );
    return buffer.toString();
  }

  Future<void> _save(
    BuildContext context,
    Uint8List bytes,
    String name,
    String done, {
    List<String> allowedExtensions = const ['zip'],
  }) async {
    final path = await FilePicker.platform.saveFile(
      fileName: name,
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      bytes: bytes,
    );
    if (path == null) return;
    if (!Platform.isAndroid) {
      await File(path).writeAsBytes(bytes, flush: true);
    }
    if (context.mounted) _toast(context, done);
  }

  static String _stamp() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}';
  }

  static String _safeName(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'PureNote' : cleaned;
  }

  static String _platformLabel(String value) => switch (value) {
    'android' => 'Android',
    'windows' => 'Windows',
    'ios' => 'iOS',
    'macos' => 'macOS',
    'linux' => 'Linux',
    _ => value,
  };

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  static void _toast(BuildContext context, String text) =>
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: UiText(text)));
}
