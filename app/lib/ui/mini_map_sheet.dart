import 'package:flutter/material.dart';

class _Branch {
  _Branch(this.depth, this.title);
  final int depth;
  String title;
}

class MiniMapSheet extends StatefulWidget {
  const MiniMapSheet({super.key, required this.outline});
  final String outline;

  @override
  State<MiniMapSheet> createState() => _MiniMapSheetState();
}

class _MiniMapSheetState extends State<MiniMapSheet> {
  late final List<_Branch> _rows;
  final _form = GlobalKey<FormState>();
  _Branch? _focus;

  @override
  void initState() {
    super.initState();
    _rows = widget.outline.isEmpty
        ? [_Branch(0, ''), _Branch(1, '')]
        : [
            for (final line in widget.outline.split('\n'))
              _Branch(line.indexOf('- ') ~/ 2, line.trimLeft().substring(2)),
          ];
    if (widget.outline.isEmpty) _focus = _rows.first;
  }

  int _afterSubtree(int index) {
    var next = index + 1;
    while (next < _rows.length && _rows[next].depth > _rows[index].depth) {
      next++;
    }
    return next;
  }

  void _insert(int index, int depth) {
    final branch = _Branch(depth, '');
    setState(() {
      _rows.insert(_afterSubtree(index), branch);
      _focus = branch;
    });
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      [for (final row in _rows) "${'  ' * row.depth}- ${row.title.trim()}"]
          .join('\n'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: (media.size.height - media.viewInsets.bottom) * .85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const CloseButton(),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        zh ? '小脑图' : 'Mini map',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    FilledButton(
                      onPressed: _save,
                      child: Text(zh ? '完成' : 'Done'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 4, 10, 24),
                  child: Form(
                    key: _form,
                    child: Column(
                      children: [
                        for (var i = 0; i < _rows.length; i++) _field(i, zh),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _field(int index, bool zh) {
    final row = _rows[index];
    final root = index == 0;
    final leaf = _afterSubtree(index) == index + 1;
    return Padding(
      key: ObjectKey(row),
      padding: EdgeInsets.only(left: 10.0 * row.depth, bottom: 10),
      child: Row(
        children: [
          if (!root)
            const Icon(Icons.subdirectory_arrow_right_rounded, size: 16),
          Expanded(
            child: TextFormField(
              initialValue: row.title,
              autofocus: row == _focus,
              maxLength: 160,
              decoration: InputDecoration(
                hintText: root
                    ? (zh ? '中心主题' : 'Topic')
                    : (zh ? '分支' : 'Branch'),
                counterText: '',
                isDense: true,
              ),
              onChanged: (value) => row.title = value,
              validator: (value) => (value ?? '').trim().isEmpty
                  ? (zh ? '请输入内容' : 'Enter a title')
                  : null,
            ),
          ),
          if (_rows.length < 64 && row.depth < 6)
            IconButton(
              tooltip: zh ? '添加子节点' : 'Add child',
              onPressed: () => _insert(index, row.depth + 1),
              icon: const Icon(Icons.account_tree_outlined, size: 19),
            ),
          if (!root && _rows.length < 64)
            IconButton(
              tooltip: zh ? '添加同级节点' : 'Add sibling',
              onPressed: () => _insert(index, row.depth),
              icon: const Icon(Icons.add_rounded),
            ),
          if (!root && leaf)
            IconButton(
              tooltip: zh ? '删除节点' : 'Remove branch',
              onPressed: () => setState(() => _rows.removeAt(index)),
              icon: const Icon(Icons.remove_circle_outline, size: 19),
            ),
        ],
      ),
    );
  }
}
