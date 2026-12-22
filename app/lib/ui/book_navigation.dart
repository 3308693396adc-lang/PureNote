import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import '../vault/vault_repository.dart';
import 'components.dart';
import 'page_backdrop.dart';

List<String> bookAncestors(String path) {
  final parts = path.isEmpty ? <String>[] : path.split('/');
  return ['', for (var i = 1; i <= parts.length; i++) parts.take(i).join('/')];
}

class BookPathTitle extends StatelessWidget {
  const BookPathTitle({
    super.key,
    required this.path,
    required this.onNavigate,
    this.showParentOnly = false,
  });
  final String path;
  final ValueChanged<String> onNavigate;
  final bool showParentOnly;

  @override
  Widget build(BuildContext context) {
    final full = path.isEmpty
        ? uiLabel(context, 'Books')
        : path.replaceAll('/', ' › ');
    final paper = PaperPalette.of(context);

    return Tooltip(
      message: full,
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () => showModalBottomSheet<void>(
          context: context,
          useSafeArea: true,
          backgroundColor: Colors.transparent,
          elevation: 0,
          builder: (sheet) {
            final sheetPaper = PaperPalette.of(sheet);
            final sheetScheme = Theme.of(sheet).colorScheme;
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 500),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: GlassSurface(
                  radius: 22,
                  elevation: 1.3,
                  crispSurface: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: sheetPaper.hairlineStrong,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: UiText(
                          'Bookshelf Hierarchy',
                          style: EditorialStyle.eyebrow(sheet),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final ancestor in bookAncestors(path))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Material(
                                  color: ancestor == path
                                      ? sheetPaper.accentSoft
                                      : Colors.transparent,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(11),
                                    side: ancestor == path
                                        ? BorderSide(
                                            color: sheetScheme.primary
                                                .withValues(alpha: 0.32),
                                          )
                                        : BorderSide.none,
                                  ),
                                  child: ListTile(
                                    dense: true,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    leading: Icon(
                                      ancestor.isEmpty
                                          ? Icons.home_outlined
                                          : Icons.menu_book_outlined,
                                      color: ancestor == path
                                          ? sheetScheme.primary
                                          : sheetPaper.inkMuted,
                                    ),
                                    title: Text(
                                      ancestor.isEmpty
                                          ? uiLabel(context, 'Books')
                                          : ancestor.replaceAll('/', ' › '),
                                      style: TextStyle(
                                        fontWeight: ancestor == path
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: ancestor == path
                                            ? sheetScheme.primary
                                            : sheetPaper.ink,
                                      ),
                                    ),
                                    trailing: ancestor == path
                                        ? Icon(
                                            Icons.check_rounded,
                                            size: 18,
                                            color: sheetScheme.primary,
                                          )
                                        : null,
                                    selected: ancestor == path,
                                    onTap: () {
                                      Navigator.pop(sheet);
                                      onNavigate(ancestor);
                                    },
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        child: SizedBox(
          height: 40,
          child: Align(
            alignment: Alignment.centerLeft,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final style = Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600);
                final parent = libraryParent(path);
                final label = path.isEmpty
                    ? uiLabel(context, 'Books')
                    : !showParentOnly
                    ? libraryName(path)
                    : parent.isEmpty
                    ? uiLabel(context, 'Books')
                    : '… › ${libraryName(parent)}';
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
                      if (path.isNotEmpty) ...[
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 17,
                          color: paper.inkMuted,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

Future<String?> pickBook(
  BuildContext context, {
  required VaultRepository repo,
  String initial = '',
  String? movingBook,
  String title = AppText.moveTo,
}) async {
  final books = await repo.allNotebooks();
  if (!context.mounted) return null;
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => BookPickerPage(
        repo: repo,
        books: books,
        initial: initial,
        excluded: movingBook,
        title: title,
      ),
    ),
  );
}

class BookPickerPage extends StatefulWidget {
  const BookPickerPage({
    super.key,
    required this.repo,
    required this.books,
    this.initial = '',
    this.excluded,
    this.title = AppText.moveTo,
  });
  final VaultRepository repo;
  final List<NotebookInfo> books;
  final String initial, title;
  final String? excluded;

  @override
  State<BookPickerPage> createState() => _BookPickerPageState();
}

class _BookPickerPageState extends State<BookPickerPage> {
  late List<NotebookInfo> _books;
  late String current;
  bool _creating = false;

  bool valid(String path) =>
      widget.excluded == null ||
      (path != widget.excluded && !path.startsWith('${widget.excluded}/'));

  @override
  void initState() {
    super.initState();
    _books = List<NotebookInfo>.from(widget.books);
    current = widget.initial;
    while (!valid(current) && current.isNotEmpty) {
      current = libraryParent(current);
    }
  }

  int _nestedCountOf(String parentPath) =>
      _books.where((b) => b.parent == parentPath && valid(b.name)).length;

  Future<void> _promptCreateBook() async {
    if (_creating) return;
    final entered = await showDialog<String>(
      context: context,
      builder: (_) => const _BookPickerCreateDialog(),
    );
    final trimmed = entered?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await widget.repo.createNotebook(
        trimmed,
        parent: current,
      );
      final refreshed = await widget.repo.allNotebooks();
      if (!mounted) return;
      setState(() {
        _books = refreshed;
        if (valid(created.name)) {
          current = created.name;
        }
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: UiText('$error'.replaceFirst('Bad state: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final children =
        _books.where((b) => b.parent == current && valid(b.name)).toList()
          ..sort((a, b) => a.title.compareTo(b.title));
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ancestors = bookAncestors(current);
    final compact = MediaQuery.sizeOf(context).width < 420;

    return PopScope(
      canPop: current.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => current = libraryParent(current));
      },
      child: PageBackdrop(
        slot: 'records',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            leading: IconButton(
              tooltip: uiLabel(context, AppText.cancel),
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context),
            ),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                UiText(
                  'Bookshelf Destination',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: EditorialStyle.eyebrow(context),
                ),
                UiText(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: EditorialStyle.bookCoverTitle(context, size: 16.5),
                ),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Center(
                  child: compact
                      ? IconButton(
                          key: const ValueKey('book-picker-new-book'),
                          tooltip: uiLabel(context, AppText.newBook),
                          onPressed: _creating ? null : _promptCreateBook,
                          icon: Icon(
                            Icons.create_new_folder_outlined,
                            color: scheme.primary,
                          ),
                        )
                      : OutlinedButton.icon(
                          key: const ValueKey('book-picker-new-book'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onPressed: _creating ? null : _promptCreateBook,
                          icon: Icon(
                            Icons.create_new_folder_outlined,
                            size: 16,
                            color: scheme.primary,
                          ),
                          label: const UiText(AppText.newBook),
                        ),
                ),
              ),
              const DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                    child: LiquidCard(
                      key: const ValueKey('book-picker-breadcrumbs'),
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (var i = 0; i < ancestors.length; i++) ...[
                                  if (i > 0)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      child: Icon(
                                        Icons.chevron_right_rounded,
                                        size: 15,
                                        color: paper.inkSubtle,
                                      ),
                                    ),
                                  _BreadcrumbPill(
                                    label: ancestors[i].isEmpty
                                        ? uiLabel(context, 'Books')
                                        : libraryName(ancestors[i]),
                                    isRoot: ancestors[i].isEmpty,
                                    active: ancestors[i] == current,
                                    onTap: () =>
                                        setState(() => current = ancestors[i]),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (current.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(7),
                                onTap: () => setState(
                                  () => current = libraryParent(current),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.arrow_upward_rounded,
                                        size: 14,
                                        color: scheme.primary,
                                      ),
                                      const SizedBox(width: 5),
                                      UiText(
                                        'Parent Book',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: scheme.primary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: children.isEmpty
                        ? PaperEmptyState(
                            icon: Icons.menu_book_outlined,
                            title: 'No nested Books',
                            subtitle:
                                'You can confirm the current location below or create a new Book here.',
                            action: OutlinedButton.icon(
                              onPressed: _creating ? null : _promptCreateBook,
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const UiText(AppText.newBook),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                            itemCount: children.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final book = children[i];
                              final subCount = _nestedCountOf(book.name);

                              return LiquidCard(
                                key: ValueKey('book-picker-item-${book.name}'),
                                radius: 14,
                                onTap: () =>
                                    setState(() => current = book.name),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Text(
                                              book.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style:
                                                  EditorialStyle.bookCoverTitle(
                                                    context,
                                                    size: 15,
                                                  ),
                                            ),
                                            const SizedBox(height: 3),
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 4,
                                              children: [
                                                UiText(
                                                  'Notes: ${book.count}',
                                                  style: theme
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(
                                                        color: paper.inkMuted,
                                                      ),
                                                ),
                                                if (subCount > 0)
                                                  UiText(
                                                    'Sub-books: $subCount',
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: scheme.primary,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      Icon(
                                        Icons.chevron_right_rounded,
                                        size: 18,
                                        color: paper.inkSubtle,
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                      child: LiquidCard(
                        key: const ValueKey('book-picker-confirm-dock'),
                        radius: 20,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  current.isEmpty
                                      ? Icons.inventory_2_outlined
                                      : Icons.menu_book_rounded,
                                  size: 15,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: UiText(
                                    'Selected Destination',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: paper.inkMuted,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    current.isEmpty
                                        ? uiLabel(context, 'Books (Vault Root)')
                                        : current.replaceAll('/', ' › '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: paper.ink,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 44),
                              ),
                              onPressed: valid(current)
                                  ? () => Navigator.pop(context, current)
                                  : null,
                              icon: const Icon(Icons.check_rounded, size: 18),
                              label: UiText(
                                current.isEmpty
                                    ? 'Choose Vault Root'
                                    : AppText.chooseThisBook,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BreadcrumbPill extends StatelessWidget {
  const _BreadcrumbPill({
    required this.label,
    required this.isRoot,
    required this.active,
    required this.onTap,
  });
  final String label;
  final bool isRoot;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: active ? paper.accentSoft : paper.subtleFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: active
              ? scheme.primary.withValues(alpha: 0.35)
              : paper.hairline,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isRoot ? Icons.home_outlined : Icons.bookmark_border_rounded,
                size: 14,
                color: active ? scheme.primary : paper.inkMuted,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? scheme.primary : paper.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BookPickerCreateDialog extends StatefulWidget {
  const _BookPickerCreateDialog();

  @override
  State<_BookPickerCreateDialog> createState() =>
      _BookPickerCreateDialogState();
}

class _BookPickerCreateDialogState extends State<_BookPickerCreateDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const UiText(AppText.newBook),
      content: SizedBox(
        width: 360,
        child: TextField(
          key: const ValueKey('book-picker-new-book-input'),
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(context, value),
          decoration: InputDecoration(
            hintText: uiLabel(context, 'Book Name'),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText(AppText.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const UiText(AppText.create),
        ),
      ],
    );
  }
}
