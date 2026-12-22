import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../vault/vault_repository.dart';
import 'components.dart';
import 'page_backdrop.dart';

class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.library});

  final LibraryController library;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashItem> _items = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _items = await widget.library.repo.trash();
      _error = null;
    } catch (error) {
      _error = '$error';
    } finally {
      _loading = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _restore(TrashItem item) async {
    try {
      await widget.library.repo.restoreTrash(item.id);
      await widget.library.refresh();
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error')),
        );
      }
    }
  }

  Future<void> _delete(TrashItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText("Delete Permanently"),
        content: const UiText(
          "PureNote cannot restore this after permanent deletion.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText("Delete Permanently"),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.library.repo.deleteTrash(item.id);
    await _load();
  }

  IconData _iconForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_outlined;
    if (lower.endsWith('.md') || lower.endsWith('.txt')) {
      return Icons.description_outlined;
    }
    if (lower.endsWith('.docx')) return Icons.article_outlined;
    if (lower.endsWith('.wav') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.mp3')) {
      return Icons.graphic_eq_rounded;
    }
    if (lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp')) {
      return Icons.image_outlined;
    }
    if (!lower.contains('.')) return Icons.folder_outlined;
    return Icons.history_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;

    return PageBackdrop(
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: const UiText(AppText.trash),
          actions: const [
            DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: PureCenteredBody(
          maxWidth: RecordingStyle.innerPageMaxWidth,
          child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text(_error!))
                : _items.isEmpty
                ? const PaperEmptyState(
                    icon: Icons.delete_outline_rounded,
                    title: "Trash is empty",
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                    itemCount: _items.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: UiText(
                                  'Archive & Recovery',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: EditorialStyle.eyebrow(context),
                                ),
                              ),
                              const SizedBox(width: 8),
                              PaperStatusBadge(
                                label: '${_items.length}',
                                color: paper.inkMuted,
                              ),
                            ],
                          ),
                        );
                      }
                      final item = _items[index - 1];
                      return LiquidCard(
                        margin: const EdgeInsets.only(bottom: 10),
                        radius: 14,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final compactRow = constraints.maxWidth < 420;
                            final actions = Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                FilledButton.tonal(
                                  onPressed: () => _restore(item),
                                  child: const UiText(AppText.restore),
                                ),
                                TextButton(
                                  onPressed: () => _delete(item),
                                  style: TextButton.styleFrom(
                                    foregroundColor: scheme.error,
                                  ),
                                  child: const UiText(AppText.delete),
                                ),
                              ],
                            );
                            final metaInfo = Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                IconBadge(
                                  _iconForPath(item.originalPath),
                                  size: 38,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.originalPath,
                                        style: EditorialStyle.bookCoverTitle(
                                          context,
                                        ).copyWith(fontSize: 15),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        formatWhen(
                                          item.deletedAt,
                                          chinese:
                                              Localizations.localeOf(
                                                context,
                                              ).languageCode ==
                                              'zh',
                                        ),
                                        style: EditorialStyle.tabular(
                                          Theme.of(
                                            context,
                                          ).textTheme.bodySmall?.copyWith(
                                            color: paper.inkMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                            if (compactRow) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  metaInfo,
                                  const SizedBox(height: 10),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: actions,
                                  ),
                                ],
                              );
                            }
                            return Row(
                              children: [
                                Expanded(child: metaInfo),
                                const SizedBox(width: 12),
                                actions,
                              ],
                            );
                          },
                        ),
                      );
                    },
                  ),
        ),
      ),
    );
  }
}
