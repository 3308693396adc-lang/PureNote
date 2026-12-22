import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../model/visual_identity.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/vault_repository.dart';
import 'book_navigation.dart';
import 'cover_crop.dart';
import 'desktop_window_controls.dart';
import 'page_backdrop.dart';

const identityIcons = <String, (String, IconData)>{
  'book': ("Book", Icons.menu_book_rounded),
  'note': ("Journal / Note", Icons.edit_note_rounded),
  'folder': ("Folder", Icons.folder_rounded),
  'star': ("Star", Icons.star_rounded),
  'tasks': ("List / Task", Icons.checklist_rounded),
  'study': ("Study", Icons.school_rounded),
  'health': ("Healthcare", Icons.medical_services_rounded),
  'work': ("Work", Icons.work_rounded),
  'travel': ("Travel", Icons.flight_rounded),
  'photo': ("Photo / Image", Icons.photo_library_rounded),
  'life': ("Mood / Life", Icons.favorite_rounded),
  'idea': ("Idea", Icons.lightbulb_rounded),
};

const identityColors = [
  0xff111111,
  0xff262626,
  0xff404040,
  0xff525252,
  0xff666666,
  0xff737373,
  0xff8a8a8a,
  0xff333333,
  0xff5c5c5c,
];

class IdentityAvatar extends StatefulWidget {
  const IdentityAvatar({
    super.key,
    required this.identity,
    required this.notebook,
    required this.repo,
    this.fallback = Icons.edit_note_rounded,
    this.size = 48,
    this.revision = 0,
    this.previewBytes,
  });
  final VisualIdentity identity;
  final String notebook;
  final VaultRepository repo;
  final IconData fallback;
  final double size;
  final int revision;
  final Uint8List? previewBytes;
  @override
  State<IdentityAvatar> createState() => _IdentityAvatarState();
}

class _IdentityAvatarState extends State<IdentityAvatar> {
  Future<Uint8List>? _cover;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(IdentityAvatar old) {
    super.didUpdateWidget(old);
    if (old.repo != widget.repo ||
        old.notebook != widget.notebook ||
        old.identity.cover != widget.identity.cover) {
      _load();
    }
  }

  void _load() {
    _cover = widget.identity.cover == null
        ? null
        : widget.repo.appearances.coverBytes(
            widget.notebook,
            widget.identity.cover!,
          );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final original = widget.identity.color == null
        ? theme.colorScheme.primary
        : Color(widget.identity.color!);
    final tint = theme.brightness == Brightness.dark
        ? Color.lerp(original, Colors.white, .20)!
        : original;
    final icon = identityIcons[widget.identity.icon]?.$2 ?? widget.fallback;
    Widget fallback({bool failed = false, bool loading = false}) => Tooltip(
      message: failed
          ? "Icon or cover unavailable. Choose another one."
          : loading
          ? "Loading cover"
          : identityIcons[widget.identity.icon]?.$1 ?? AppText.defaultIcon,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tint.withValues(
                  alpha: theme.brightness == Brightness.dark ? .16 : .10,
                ),
                borderRadius: BorderRadius.circular(widget.size * .28),
              ),
            ),
          ),
          Icon(icon, color: tint, size: widget.size * .48),
          if (failed)
            Positioned(
              right: 2,
              bottom: 2,
              child: Icon(
                Icons.broken_image_outlined,
                size: widget.size * .28,
                color: theme.colorScheme.error,
              ),
            ),
          if (loading)
            Positioned(
              right: 4,
              bottom: 4,
              child: SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(strokeWidth: 1.5, color: tint),
              ),
            ),
        ],
      ),
    );
    Widget picture(Uint8List bytes) => Image.memory(
      bytes,
      cacheWidth: (widget.size * MediaQuery.devicePixelRatioOf(context)).ceil(),
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => fallback(failed: true),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.size * .28),
          child: widget.previewBytes != null
              ? picture(widget.previewBytes!)
              : _cover == null
              ? fallback(failed: widget.identity.unavailable)
              : FutureBuilder<Uint8List>(
                  future: _cover,
                  builder: (context, state) {
                    if (state.connectionState != ConnectionState.done) {
                      return fallback(loading: true);
                    }
                    return state.hasError || !state.hasData
                        ? fallback(failed: true)
                        : picture(state.data!);
                  },
                ),
        ),
      ),
    );
  }
}

Future<VisualChoice?> chooseVisualIdentity(
  BuildContext context, {
  required VaultRepository repo,
  required String notebook,
  required VisualChoice initial,
  required bool isNotebook,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.push<VisualChoice>(
    context,
    MaterialPageRoute(
      builder: (_) => VisualIdentityPicker(
        repo: repo,
        notebook: notebook,
        initial: initial,
        isNotebook: isNotebook,
      ),
    ),
  );
}

class VisualIdentityPicker extends StatefulWidget {
  const VisualIdentityPicker({
    super.key,
    required this.repo,
    required this.notebook,
    required this.initial,
    required this.isNotebook,
  });
  final VaultRepository repo;
  final String notebook;
  final VisualChoice initial;
  final bool isNotebook;
  @override
  State<VisualIdentityPicker> createState() => _VisualIdentityPickerState();
}

class _VisualIdentityPickerState extends State<VisualIdentityPicker> {
  late VisualIdentity _identity;
  Uint8List? _bytes;
  var _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _identity = widget.initial.identity;
    _bytes = widget.initial.pngBytes;
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null) {
        throw const FormatException("Unable to read this image");
      }
      final png = await cropCover(Uint8List.fromList(bytes));
      if (!mounted) return;
      setState(() {
        _bytes = png;
        _identity = VisualIdentity(
          icon: _identity.icon,
          color: _identity.color,
        );
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              "Image import failed. Choose a PNG, JPEG, WebP or GIF under 25 MB. Your original image and current icon are unchanged.",
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final fallback = widget.isNotebook
        ? Icons.menu_book_rounded
        : Icons.edit_note_rounded;
    final selected = _identity.icon ?? (widget.isNotebook ? 'book' : 'note');
    final photo = _bytes != null || _identity.cover != null;

    const colorLabels = [
      'Amber Paper',
      AppText.blue,
      AppText.purple,
      AppText.green,
      "Cyan",
      AppText.orange,
      AppText.red,
      AppText.pink,
      AppText.gray,
    ];

    return PopScope(
      canPop: !_busy,
      child: PageBackdrop(
        slot: 'records',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: const UiText(AppText.iconAndCover),
            actions: [
              IconButton(
                tooltip: uiLabel(context, 'Restore Default'),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _identity = const VisualIdentity();
                        _bytes = null;
                        _error = null;
                      }),
                icon: const Icon(Icons.restart_alt_rounded),
              ),
              const DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  LiquidCard(
                    radius: 18,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        UiText(
                          widget.isNotebook
                              ? 'HARDCOVER EDITION PREVIEW'
                              : 'STATIONERY NOTE PREVIEW',
                          style: EditorialStyle.eyebrow(context),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          width: widget.isNotebook ? 172 : 220,
                          decoration: BoxDecoration(
                            color: paper.sheet,
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(
                                widget.isNotebook ? 6 : 14,
                              ),
                              bottomLeft: Radius.circular(
                                widget.isNotebook ? 6 : 14,
                              ),
                              topRight: const Radius.circular(14),
                              bottomRight: const Radius.circular(14),
                            ),
                            border: Border.all(
                              color: paper.specularTopColor.withValues(
                                alpha: 0.72,
                              ),
                            ),
                            boxShadow: paper.waterDropCardShadows,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(
                                widget.isNotebook ? 5 : 13,
                              ),
                              bottomLeft: Radius.circular(
                                widget.isNotebook ? 5 : 13,
                              ),
                              topRight: const Radius.circular(13),
                              bottomRight: const Radius.circular(13),
                            ),
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    color: Color(
                                      _identity.color ?? identityColors.first,
                                    ),
                                    width: widget.isNotebook ? 8 : 4,
                                  ),
                                ),
                              ),
                              child: Column(
                                children: [
                                  IdentityAvatar(
                                    identity: _identity,
                                    notebook: widget.notebook,
                                    repo: widget.repo,
                                    fallback: fallback,
                                    size: 68,
                                    previewBytes: _bytes,
                                  ),
                                  const SizedBox(height: 10),
                                  UiText(
                                    photo ? "Image Cover" : "Icon Preview",
                                    style: EditorialStyle.bookCoverTitle(
                                      context,
                                    ).copyWith(fontSize: 15),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        UiText(
                          "Lists use square covers; a round preview is also shown",
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: paper.inkMuted,
                          ),
                        ),
                        if (photo) ...[
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              ClipOval(
                                child: IdentityAvatar(
                                  identity: _identity,
                                  notebook: widget.notebook,
                                  repo: widget.repo,
                                  fallback: fallback,
                                  size: 44,
                                  previewBytes: _bytes,
                                ),
                              ),
                              const SizedBox(width: 12),
                              TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                        _bytes = null;
                                        _identity = VisualIdentity(
                                          icon: _identity.icon,
                                          color: _identity.color,
                                        );
                                      }),
                                icon: const Icon(
                                  Icons.hide_image_outlined,
                                  size: 16,
                                ),
                                label: Text(
                                  Localizations.localeOf(
                                            context,
                                          ).languageCode ==
                                          'zh'
                                      ? '移除图片封面'
                                      : 'Remove Cover Image',
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  UiText("Built-in Icons", style: theme.textTheme.titleSmall),
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, constraints) => GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount:
                          (constraints.maxWidth /
                                  (70 *
                                      (MediaQuery.textScalerOf(context)
                                              .scale(12) /
                                          12)))
                              .floor()
                              .clamp(2, constraints.maxWidth >= 560 ? 6 : 4),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: .92,
                      children: [
                        for (final option in identityIcons.entries)
                          Tooltip(
                            message: option.value.$1,
                            excludeFromSemantics: true,
                            child: Semantics(
                              selected: !photo && selected == option.key,
                              child: Material(
                                color: !photo && selected == option.key
                                    ? paper.accentSoft
                                    : paper.elevated,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(
                                    color: !photo && selected == option.key
                                        ? theme.colorScheme.primary
                                        : paper.listDividerSoft,
                                  ),
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: _busy
                                      ? null
                                      : () => setState(() {
                                          _identity = VisualIdentity(
                                            icon: option.key,
                                            color: _identity.color,
                                          );
                                          _bytes = null;
                                        }),
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          option.value.$2,
                                          size: 23,
                                          color:
                                              !photo && selected == option.key
                                              ? theme.colorScheme.primary
                                              : theme.colorScheme.onSurface,
                                        ),
                                        const SizedBox(height: 6),
                                        Flexible(
                                          child: Text(
                                            option.value.$1.split(' / ').first,
                                            style: theme.textTheme.bodySmall,
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  UiText("Icon Color", style: theme.textTheme.titleSmall),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (
                        var index = 0;
                        index < identityColors.length;
                        index++
                      )
                        Tooltip(
                          excludeFromSemantics: true,
                          message: uiLabel(context, colorLabels[index]),
                          child: Semantics(
                            button: true,
                            selected:
                                (_identity.color ?? identityColors.first) ==
                                identityColors[index],
                            label: uiLabel(context, colorLabels[index]),
                            child: InkResponse(
                              onTap: _busy
                                  ? null
                                  : () => setState(
                                      () => _identity = VisualIdentity(
                                        icon: _identity.icon,
                                        color: identityColors[index],
                                        cover: _identity.cover,
                                      ),
                                    ),
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: CircleAvatar(
                                    radius: 17,
                                    backgroundColor: Color(
                                      identityColors[index],
                                    ),
                                    child:
                                        (_identity.color ??
                                                identityColors.first) ==
                                            identityColors[index]
                                        ? const Icon(
                                            Icons.check_rounded,
                                            color: Colors.white,
                                            size: 19,
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _import,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: UiText(
                      _busy ? "Processing image..." : "Import Local Image",
                    ),
                  ),
                  const SizedBox(height: 8),
                  UiText(
                    "A centered square copy is saved without changing the original. PNG, JPEG, WebP and GIF are supported. Animated images use the first frame.",
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: paper.inkMuted,
                    ),
                  ),
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: FilledButton(
                onPressed: _busy
                    ? null
                    : () => Navigator.pop(
                        context,
                        VisualChoice(_identity, pngBytes: _bytes),
                      ),
                child: const UiText("Use This Icon"),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class EntityDetails {
  const EntityDetails(this.name, this.visual, this.parent);
  final String parent;
  final String name;
  final VisualChoice visual;
}

Future<EntityDetails?> editEntityDetails(
  BuildContext context, {
  required VaultRepository repo,
  required bool isNotebook,
  String name = '',
  String? notebook,
  VisualIdentity initial = const VisualIdentity(),
  bool creating = true,
}) => showDialog<EntityDetails>(
  context: context,
  builder: (_) => _EntityDetailsDialog(
    repo: repo,
    isNotebook: isNotebook,
    name: name,
    notebook: notebook ?? '',
    initial: initial,
    creating: creating,
  ),
);

class _EntityDetailsDialog extends StatefulWidget {
  const _EntityDetailsDialog({
    required this.repo,
    required this.isNotebook,
    required this.name,
    required this.notebook,
    required this.initial,
    required this.creating,
  });
  final VaultRepository repo;
  final bool isNotebook;
  final String name;
  final String notebook;
  final VisualIdentity initial;
  final bool creating;
  @override
  State<_EntityDetailsDialog> createState() => _EntityDetailsDialogState();
}

class _EntityDetailsDialogState extends State<_EntityDetailsDialog> {
  late final TextEditingController _name;
  late VisualChoice _visual;
  late String _parent;
  String? _error;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.name);
    _visual = VisualChoice(widget.initial);
    _parent = widget.notebook;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.isNotebook && _name.text.trim().isEmpty) {
      setState(() => _error = uiLabel(context, "Enter a Book name."));
      return;
    }
    Navigator.pop(context, EntityDetails(_name.text.trim(), _visual, _parent));
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return AlertDialog(
      title: UiText(
        widget.creating
            ? (widget.isNotebook ? 'New Book' : 'New Note')
            : (widget.isNotebook ? "Edit Book" : "Edit Note"),
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 368,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                autofocus: false,
                decoration: InputDecoration(
                  labelText: uiLabel(
                    context,
                    widget.isNotebook ? AppText.name : "Title (optional)",
                  ),
                  errorText: _error,
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 12),
              if (widget.creating) ...[
                Material(
                  color: paper.subtleFill,
                  borderRadius: BorderRadius.circular(11),
                  child: ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                    leading: const Icon(Icons.folder_outlined, size: 20),
                    title: const UiText("Destination"),
                    subtitle: Text(
                      _parent.isEmpty
                          ? uiLabel(context, "Books (Vault Root)")
                          : _parent.replaceAll('/', ' › '),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                    onTap: () async {
                      final p = await pickBook(
                        context,
                        repo: widget.repo,
                        initial: _parent,
                        title: "Create In",
                      );
                      if (p != null && mounted) setState(() => _parent = p);
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText(AppText.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: UiText(widget.creating ? AppText.create : AppText.save),
        ),
      ],
    );
  }
}
