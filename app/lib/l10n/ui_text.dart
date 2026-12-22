import 'package:flutter/material.dart';

import 'ui_translations.dart';

/// Localizes application-owned labels only. User names and document content
/// must continue to use Text/SelectableText directly.
String uiLabel(BuildContext context, String value) {
  final chinese = Localizations.localeOf(context).languageCode == 'zh';
  final translations = chinese ? englishToChinese : chineseToEnglish;
  final exact = translations[value];
  if (exact != null) return exact;
  final cacheKey = '${chinese ? 'zh' : 'en'}\u0000$value';
  final cached = _labelCache[cacheKey];
  if (cached != null) return cached;
  String remember(String text) {
    if (_labelCache.length >= 512) _labelCache.clear();
    _labelCache[cacheKey] = text;
    return text;
  }

  final templates = chinese ? _englishTemplates : _chineseTemplates;
  for (final template in templates) {
    if (!value.startsWith(template.prefix)) continue;
    final match = template.pattern.firstMatch(value);
    if (match == null) continue;
    return remember(
      template.result.replaceAllMapped(_placeholder, (item) {
        final group = template.parameters.indexOf(int.parse(item[1]!));
        return group < 0 ? item[0]! : match[group + 1]!;
      }),
    );
  }
  return remember(value);
}

final _labelCache = <String, String>{};
final _placeholder = RegExp(r'\{(\d+)\}');
final _englishTemplates = _makeTemplates(englishToChinese);
final _chineseTemplates = _makeTemplates(chineseToEnglish);

class _LabelTemplate {
  const _LabelTemplate(this.prefix, this.pattern, this.parameters, this.result);
  final String prefix;
  final RegExp pattern;
  final List<int> parameters;
  final String result;
}

List<_LabelTemplate> _makeTemplates(Map<String, String> translations) {
  final templates = <_LabelTemplate>[];
  for (final entry in translations.entries) {
    final matches = _placeholder.allMatches(entry.key).toList();
    if (matches.isEmpty || matches.first.start < 3) continue;
    final expression = StringBuffer('^');
    final parameters = <int>[];
    var position = 0;
    for (final match in matches) {
      expression.write(
        RegExp.escape(entry.key.substring(position, match.start)),
      );
      expression.write('(.+?)');
      parameters.add(int.parse(match[1]!));
      position = match.end;
    }
    expression.write(RegExp.escape(entry.key.substring(position)));
    expression.write(r'$');
    templates.add(
      _LabelTemplate(
        entry.key.substring(0, matches.first.start),
        RegExp(expression.toString(), dotAll: true),
        parameters,
        entry.value,
      ),
    );
  }
  return templates;
}

class UiText extends StatelessWidget {
  const UiText(
    this.data, {
    super.key,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.locale,
    this.softWrap,
    this.overflow,
    this.textScaleFactor,
    this.textScaler,
    this.maxLines,
    this.semanticsLabel,
    this.semanticsIdentifier,
    this.textWidthBasis,
    this.textHeightBehavior,
    this.selectionColor,
  });

  final String data;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final Locale? locale;
  final bool? softWrap;
  final TextOverflow? overflow;
  final double? textScaleFactor;
  final TextScaler? textScaler;
  final int? maxLines;
  final String? semanticsLabel;
  final String? semanticsIdentifier;
  final TextWidthBasis? textWidthBasis;
  final TextHeightBehavior? textHeightBehavior;
  final Color? selectionColor;

  @override
  Widget build(BuildContext context) => Text(
    uiLabel(context, data),
    style: style,
    strutStyle: strutStyle,
    textAlign: textAlign,
    textDirection: textDirection,
    locale: locale,
    softWrap: softWrap,
    overflow: overflow,
    // ignore: deprecated_member_use
    textScaleFactor: textScaleFactor,
    textScaler: textScaler,
    maxLines: maxLines,
    semanticsLabel: semanticsLabel,
    semanticsIdentifier: semanticsIdentifier,
    textWidthBasis: textWidthBasis,
    textHeightBehavior: textHeightBehavior,
    selectionColor: selectionColor,
  );
}
