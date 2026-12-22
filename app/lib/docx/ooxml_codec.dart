import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../model/document.dart';
import '../model/recording_marks.dart';

class DocxFile {
  const DocxFile({
    required this.blocks,
    required this.images,
    required this.restricted,
    required this.reasons,
    required this.preview,
    this.corrupt = false,
    this.headers = const [],
    this.footers = const [],
    this.fonts = const [],
    this.defaultFont,
  });

  final List<Block> blocks;
  final Map<String, Uint8List> images;
  final bool restricted;
  final List<String> reasons;
  final String preview;

  /// True only when the DOCX container cannot be unpacked or lacks
  /// `word/document.xml`. Valid DOCX files—even with headers, footers, merged
  /// cells, or rich formatting—have `corrupt == false` and are parsed into full
  /// editable rich blocks with package-preserving round-trip saving.
  final bool corrupt;
  final List<String> headers;
  final List<String> footers;
  final List<String> fonts;
  final String? defaultFont;
}

DocxFile readDocx(Uint8List bytes) {
  Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Object {
    return const DocxFile(
      blocks: [],
      images: {},
      restricted: true,
      corrupt: true,
      reasons: ["File is not a valid DOCX (cannot unpack)"],
      preview: '',
    );
  }
  final files = <String, Uint8List>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    files[file.name.replaceAll('\\', '/')] = Uint8List.fromList(
      file.content as List<int>,
    );
  }
  final document = files['word/document.xml'];
  if (document == null) {
    return const DocxFile(
      blocks: [],
      images: {},
      restricted: true,
      corrupt: true,
      reasons: ["Missing word/document.xml"],
      preview: '',
    );
  }
  final xml = utf8.decode(document, allowMalformed: true);
  final reasons = _restrictionReasons(xml, files);
  final preview = _previewText(xml);
  final headers = _extractHeaderFooterTexts(files, prefix: 'word/header');
  final footers = _extractHeaderFooterTexts(files, prefix: 'word/footer');

  try {
    final parsed = _parseBody(xml, files);
    final effectiveBlocks = parsed.blocks.isNotEmpty
        ? parsed.blocks
        : _previewBlocks(preview);
    return DocxFile(
      blocks: effectiveBlocks,
      images: parsed.images,
      restricted: reasons.isNotEmpty,
      corrupt: false,
      reasons: reasons,
      preview: preview,
      headers: headers,
      footers: footers,
      fonts: parsed.fonts,
      defaultFont: parsed.defaultFont,
    );
  } on Object catch (error) {
    return DocxFile(
      blocks: _previewBlocks(preview),
      images: const {},
      restricted: true,
      corrupt: false,
      reasons: [
        ...reasons,
        "Document structure cannot be safely parsed: $error",
      ],
      preview: preview,
      headers: headers,
      footers: footers,
    );
  }
}

Map<String, String> _linkTokens = const {};

/// Writes [blocks] and [images] to a valid `.docx` archive.
///
/// When [baseBytes] is supplied (an existing `.docx` package), all non-body
/// package parts—such as `word/header*.xml`, `word/footer*.xml`,
/// `word/theme/*`, `word/styles.xml`, `word/fontTable.xml`, `word/settings.xml`,
/// `word/footnotes.xml`, `word/comments.xml`, `docProps/*`, and the original
/// `<w:sectPr>`—are preserved verbatim so editing never destroys headers,
/// footers, page margins, themes, or document metadata.
Uint8List writeDocx(
  List<Block> blocks,
  Map<String, Uint8List> images, {
  List<int>? baseBytes,
}) {
  final links = _linksIn(blocks).toList();
  _linkTokens = {for (var i = 0; i < links.length; i++) links[i]: 'LNK$i'};

  final baseFiles = <String, Uint8List>{};
  if (baseBytes != null && baseBytes.isNotEmpty) {
    try {
      final decoded = ZipDecoder().decodeBytes(baseBytes);
      for (final file in decoded.files) {
        if (!file.isFile) continue;
        baseFiles[file.name.replaceAll('\\', '/')] = Uint8List.fromList(
          file.content as List<int>,
        );
      }
    } on Object {
      baseFiles.clear();
    }
  }
  final hasBase = baseFiles.containsKey('word/document.xml');

  final used = <String, String>{};
  var nextImage = 1;
  while (baseFiles.containsKey('word/media/image_rec_$nextImage.png') ||
      baseFiles.containsKey('word/media/image_rec_$nextImage.jpeg') ||
      baseFiles.containsKey('word/media/image_rec_$nextImage.gif') ||
      baseFiles.containsKey('word/media/image_rec_$nextImage.webp')) {
    nextImage++;
  }
  String claim(String src) {
    if (used.containsKey(src)) return used[src]!;
    final bytes = images[src];
    if (bytes == null) {
      throw StateError(
        "Image file is unavailable. Word export stopped to avoid losing images.",
      );
    }
    if (!_supportedImage(bytes)) {
      throw UnsupportedError(
        "Word images support PNG, JPEG, GIF, and WebP. Convert the image first.",
      );
    }
    final prefix = hasBase ? 'media/image_rec_' : 'media/image';
    final name = '$prefix${nextImage++}.${_imageExt(bytes)}';
    used[src] = name;
    return name;
  }

  final numberingMerge = hasBase
      ? _mergeNumberingXml(baseFiles['word/numbering.xml'])
      : _NumberingWrite(xml: _numberingXml(), numIdOffset: 0);
  final numBase = numberingMerge.numIdOffset;

  final body = StringBuffer();
  var orderedNum = numBase - 1;
  var bulletNum = numBase;
  int? openNum;
  ListKind? openKind;
  var hasList = false;

  for (final block in blocks) {
    if (block is ListItemBlock && block.kind != ListKind.task) {
      hasList = true;
      if (openNum == null || openKind != block.kind) {
        if (block.kind == ListKind.ordered) {
          orderedNum += 2;
          openNum = orderedNum;
        } else {
          bulletNum += 2;
          openNum = bulletNum;
        }
        openKind = block.kind;
      }
      body.write(_listParagraph(block, openNum));
      continue;
    }
    openNum = null;
    openKind = null;
    if (block is ListItemBlock && block.kind == ListKind.task) {
      final mark = block.checked ? '☑ ' : '☐ ';
      body.write(
        _paragraphXml(
          ParagraphBlock(inlines: [TextRun(mark), ...block.inlines]),
          indent: block.indent,
        ),
      );
    } else if (block is ParagraphBlock) {
      body.write(_paragraphXml(block));
    } else if (block is QuoteBlock) {
      body.write(_paragraphXml(ParagraphBlock(inlines: block.inlines), quote: true));
    } else if (block is CodeBlock) {
      body.write(
        _paragraphXml(
          ParagraphBlock(inlines: [TextRun(block.code)]),
          code: true,
        ),
      );
    } else if (block is DividerBlock) {
      body.write(
        '<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="CCCCCC"/></w:pBdr></w:pPr></w:p>',
      );
    } else if (block is ImageBlock) {
      final target = claim(block.src);
      if (target.isNotEmpty) {
        body.write(
          _imageParagraph(target, images[block.src]!, widthPx: block.widthPx),
        );
      }
    } else if (block is TableBlock) {
      body.write(_tableXml(block));
    }
  }

  if (hasBase) {
    return _writeMergedDocx(
      baseFiles: baseFiles,
      bodyXml: body.toString(),
      usedImages: used,
      images: images,
      numberingXml: numberingMerge.xml,
      needNumbering: hasList || baseFiles.containsKey('word/numbering.xml'),
    );
  }

  final rels = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    ..write(
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
    )
    ..write(
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>',
    )
    ..write(
      '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>',
    );
  var rel = 3;
  final relIds = <String, String>{};
  for (final target in used.values) {
    final id = 'rId$rel';
    relIds[target] = id;
    rel++;
    rels.write(
      '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="$target"/>',
    );
  }
  for (final entry in _linkTokens.entries) {
    final id = 'rId$rel';
    relIds['__${entry.value}__'] = id;
    rel++;
    rels.write(
      '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="${_xml(entry.key)}" TargetMode="External"/>',
    );
  }
  rels.write('</Relationships>');

  final document =
      '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
<w:body>
${_materialize(body.toString(), relIds)}
<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>
</w:body></w:document>
''';

  final archiveOut = Archive();
  void addText(String name, String text) {
    final data = utf8.encode(text);
    archiveOut.addFile(ArchiveFile(name, data.length, data));
  }

  addText('[Content_Types].xml', _contentTypes(used.values));
  addText('_rels/.rels', _rootRels);
  addText('docProps/core.xml', _coreXml);
  addText('docProps/app.xml', _appXml);
  addText('word/document.xml', document);
  addText('word/styles.xml', _stylesXml);
  addText('word/numbering.xml', numberingMerge.xml);
  addText('word/_rels/document.xml.rels', rels.toString());
  for (final entry in used.entries) {
    final bytes = images[entry.key]!;
    archiveOut.addFile(ArchiveFile('word/${entry.value}', bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archiveOut));
}

Uint8List _writeMergedDocx({
  required Map<String, Uint8List> baseFiles,
  required String bodyXml,
  required Map<String, String> usedImages,
  required Map<String, Uint8List> images,
  required String numberingXml,
  required bool needNumbering,
}) {
  final outFiles = Map<String, Uint8List>.from(baseFiles);

  // 1. Merge word/_rels/document.xml.rels preserving headers, footers, styles,
  // theme, settings, fontTable, footnotes, comments, etc.
  final existingRelsBytes = baseFiles['word/_rels/document.xml.rels'];
  final preservedRels = <String>[];
  var maxRelId = 0;
  var hasNumberingRel = false;
  var hasStylesRel = false;

  if (existingRelsBytes != null) {
    try {
      final doc = XmlDocument.parse(
        utf8.decode(existingRelsBytes, allowMalformed: true),
      );
      for (final rel in doc.descendantElements.where(
        (e) => e.localName == 'Relationship',
      )) {
        final id = _attr(rel, 'Id') ?? '';
        final type = _attr(rel, 'Type') ?? '';
        final m = RegExp(r'^rId(\d+)$').firstMatch(id);
        if (m != null) {
          final n = int.parse(m.group(1)!);
          if (n > maxRelId) maxRelId = n;
        }
        if (type.endsWith('/numbering')) hasNumberingRel = true;
        if (type.endsWith('/styles')) hasStylesRel = true;
        // Drop old external hyperlinks since new body hyperlinks get fresh rIds.
        if (type.endsWith('/hyperlink')) continue;
        preservedRels.add(rel.toXmlString());
      }
    } on Object {
      // Fall through with empty preserved rels.
    }
  }

  String nextRelId() => 'rId${++maxRelId}';

  if (!hasStylesRel && !outFiles.containsKey('word/styles.xml')) {
    outFiles['word/styles.xml'] = Uint8List.fromList(utf8.encode(_stylesXml));
    preservedRels.add(
      '<Relationship Id="${nextRelId()}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>',
    );
  }
  if (needNumbering) {
    outFiles['word/numbering.xml'] = Uint8List.fromList(
      utf8.encode(numberingXml),
    );
    if (!hasNumberingRel) {
      preservedRels.add(
        '<Relationship Id="${nextRelId()}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>',
      );
    }
  }

  final relIds = <String, String>{};
  for (final target in usedImages.values) {
    final id = nextRelId();
    relIds[target] = id;
    preservedRels.add(
      '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="$target"/>',
    );
  }
  for (final entry in _linkTokens.entries) {
    final id = nextRelId();
    relIds['__${entry.value}__'] = id;
    preservedRels.add(
      '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="${_xml(entry.key)}" TargetMode="External"/>',
    );
  }

  final mergedRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '${preservedRels.join()}'
      '</Relationships>';
  outFiles['word/_rels/document.xml.rels'] = Uint8List.fromList(
    utf8.encode(mergedRelsXml),
  );

  // 2. Preserve original <w:document ...> namespaces and <w:sectPr> (which
  // binds headerReference / footerReference / page geometry).
  final origDocXml = utf8.decode(
    baseFiles['word/document.xml']!,
    allowMalformed: true,
  );
  var sectPrXml =
      '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>';
  final requiredNs = <String, String>{
    'xmlns:w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
    'xmlns:r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    'xmlns:wp': 'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing',
    'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
    'xmlns:pic': 'http://schemas.openxmlformats.org/drawingml/2006/picture',
  };
  final rootAttrs = <String, String>{};
  try {
    final parsedDoc = XmlDocument.parse(origDocXml);
    final root = parsedDoc.rootElement;
    for (final attr in root.attributes) {
      rootAttrs[attr.qualifiedName] = attr.value;
    }
    final origBody = root.descendantElements
        .where((e) => e.localName == 'body')
        .firstOrNull;
    final origSect = origBody?.childElements
        .where((e) => e.localName == 'sectPr')
        .lastOrNull;
    if (origSect != null) {
      sectPrXml = origSect.toXmlString();
    }
  } on Object {
    // Fallback to default sectPr and required namespaces.
  }
  for (final entry in requiredNs.entries) {
    rootAttrs.putIfAbsent(entry.key, () => entry.value);
  }
  final nsText = rootAttrs.entries
      .map((e) => '${e.key}="${_xml(e.value)}"')
      .join(' ');
  final mergedDocumentXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
      '<w:document $nsText>\n'
      '<w:body>\n'
      '${_materialize(bodyXml, relIds)}\n'
      '$sectPrXml\n'
      '</w:body></w:document>\n';
  outFiles['word/document.xml'] = Uint8List.fromList(
    utf8.encode(mergedDocumentXml),
  );

  // 3. Add newly embedded media files.
  for (final entry in usedImages.entries) {
    final data = images[entry.key]!;
    outFiles['word/${entry.value}'] = data;
  }

  // 4. Merge [Content_Types].xml ensuring all new image extensions & numbering.
  outFiles['[Content_Types].xml'] = Uint8List.fromList(
    utf8.encode(
      _mergeContentTypes(
        baseFiles['[Content_Types].xml'],
        usedImages.values,
        needNumbering: needNumbering,
      ),
    ),
  );

  final archiveOut = Archive();
  for (final entry in outFiles.entries) {
    archiveOut.addFile(
      ArchiveFile(entry.key, entry.value.length, entry.value),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archiveOut));
}

String _mergeContentTypes(
  Uint8List? existingBytes,
  Iterable<String> newImages, {
  required bool needNumbering,
}) {
  if (existingBytes == null) return _contentTypes(newImages);
  try {
    final doc = XmlDocument.parse(
      utf8.decode(existingBytes, allowMalformed: true),
    );
    final types = doc.rootElement;
    final existingExts = <String>{};
    final existingOverrides = <String>{};
    for (final child in types.childElements) {
      if (child.localName == 'Default') {
        final ext = (_attr(child, 'Extension') ?? '').toLowerCase();
        if (ext.isNotEmpty) existingExts.add(ext);
      } else if (child.localName == 'Override') {
        final part = (_attr(child, 'PartName') ?? '').toLowerCase();
        if (part.isNotEmpty) existingOverrides.add(part);
      }
    }
    final additions = StringBuffer();
    for (final img in newImages) {
      final ext = img.split('.').last.toLowerCase();
      if (existingExts.add(ext)) {
        additions.write(
          '<Default Extension="$ext" ContentType="${_imageMime(ext)}"/>',
        );
      }
    }
    if (needNumbering && !existingOverrides.contains('/word/numbering.xml')) {
      additions.write(
        '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>',
      );
    }
    if (!existingOverrides.contains('/word/styles.xml')) {
      additions.write(
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>',
      );
    }
    final raw = utf8.decode(existingBytes, allowMalformed: true);
    if (additions.isEmpty) return raw;
    final closeIdx = raw.lastIndexOf('</Types>');
    if (closeIdx < 0) return _contentTypes(newImages);
    return '${raw.substring(0, closeIdx)}$additions${raw.substring(closeIdx)}';
  } on Object {
    return _contentTypes(newImages);
  }
}

class _NumberingWrite {
  const _NumberingWrite({required this.xml, required this.numIdOffset});
  final String xml;
  final int numIdOffset;
}

_NumberingWrite _mergeNumberingXml(Uint8List? existingBytes) {
  if (existingBytes == null) {
    return _NumberingWrite(xml: _numberingXml(), numIdOffset: 0);
  }
  try {
    final raw = utf8.decode(existingBytes, allowMalformed: true);
    final doc = XmlDocument.parse(raw);
    var maxAbs = -1;
    var maxNum = 0;
    for (final el in doc.descendantElements) {
      if (el.localName == 'abstractNum') {
        final id = int.tryParse(_attr(el, 'abstractNumId') ?? '');
        if (id != null && id > maxAbs) maxAbs = id;
      } else if (el.localName == 'num') {
        final id = int.tryParse(_attr(el, 'numId') ?? '');
        if (id != null && id > maxNum) maxNum = id;
      }
    }
    final decAbs = maxAbs + 1;
    final bulAbs = maxAbs + 2;
    final offset = maxNum % 2 == 0 ? maxNum : maxNum + 1;

    String level(int index, String format, String text) {
      final left = 720 * (index + 1);
      return '<w:lvl w:ilvl="$index"><w:start w:val="1"/><w:numFmt w:val="$format"/><w:lvlText w:val="$text"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="$left" w:hanging="360"/></w:pPr></w:lvl>';
    }

    final dec = StringBuffer();
    final bul = StringBuffer();
    for (var i = 0; i < 6; i++) {
      dec.write(level(i, 'decimal', '%${i + 1}.'));
      bul.write(level(i, 'bullet', '•'));
    }
    final addedAbs =
        '<w:abstractNum w:abstractNumId="$decAbs"><w:multiLevelType w:val="hybridMultilevel"/>$dec</w:abstractNum>'
        '<w:abstractNum w:abstractNumId="$bulAbs"><w:multiLevelType w:val="hybridMultilevel"/>$bul</w:abstractNum>';
    final addedNums = StringBuffer();
    for (var i = 1; i <= 64; i++) {
      final id = offset + i;
      final abs = i.isOdd ? decAbs : bulAbs;
      addedNums.write('<w:num w:numId="$id"><w:abstractNumId w:val="$abs"/></w:num>');
    }
    final firstNum = raw.indexOf('<w:num ');
    final closeTag = raw.lastIndexOf('</w:numbering>');
    if (closeTag < 0) {
      return _NumberingWrite(xml: _numberingXml(), numIdOffset: 0);
    }
    String merged;
    if (firstNum >= 0) {
      merged =
          '${raw.substring(0, firstNum)}$addedAbs${raw.substring(firstNum, closeTag)}$addedNums${raw.substring(closeTag)}';
    } else {
      merged =
          '${raw.substring(0, closeTag)}$addedAbs$addedNums${raw.substring(closeTag)}';
    }
    return _NumberingWrite(xml: merged, numIdOffset: offset);
  } on Object {
    return _NumberingWrite(xml: _numberingXml(), numIdOffset: 0);
  }
}

const _rootRels = '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
</Relationships>
''';

const _coreXml = '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>PureNote</dc:title><dc:creator>PureNote</dc:creator></cp:coreProperties>
''';

const _appXml = '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>PureNote</Application></Properties>
''';

String _imageMime(String ext) => switch (ext.toLowerCase()) {
  'png' => 'image/png',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  'bmp' => 'image/bmp',
  _ => 'image/jpeg',
};

String _contentTypes(Iterable<String> images) {
  final extra = StringBuffer();
  final seen = <String>{};
  for (final image in images) {
    final ext = image.split('.').last.toLowerCase();
    if (!seen.add(ext)) continue;
    extra.write('<Default Extension="$ext" ContentType="${_imageMime(ext)}"/>');
  }
  return '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
$extra
<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
<Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
</Types>
''';
}

List<String> _restrictionReasons(
  String documentXml,
  Map<String, Uint8List> files,
) {
  final reasons = <String>[];
  void hit(bool when, String reason) {
    if (when) reasons.add(reason);
  }

  hit(
    documentXml.contains('<m:oMath'),
    "Contains equations. Opened read-only to preserve content.",
  );
  hit(
    documentXml.contains('<w:txbxContent'),
    "Contains text boxes. Opened read-only to preserve content.",
  );
  hit(
    documentXml.contains('wp:anchor'),
    "Contains floating objects. Opened read-only to preserve content.",
  );
  hit(
    documentXml.contains('<w:fldChar'),
    "Contains field codes. Opened read-only to preserve content.",
  );
  hit(
    documentXml.contains('<w:sdt'),
    "Contains content controls. Opened read-only to preserve content.",
  );
  hit(documentXml.contains('w:vMerge'), "Contains merged cells. Opened read-only.");
  hit(documentXml.contains('w:gridSpan'), "Contains merged cells. Opened read-only.");
  hit(
    RegExp(r'<w:ins[\s>]').hasMatch(documentXml) ||
        RegExp(r'<w:del[\s>]').hasMatch(documentXml),
    "Contains tracked changes. Opened read-only to preserve content.",
  );
  for (final entry in files.entries) {
    final name = entry.key;
    if (!name.startsWith('word/header') && !name.startsWith('word/footer')) {
      continue;
    }
    final text = utf8.decode(entry.value, allowMalformed: true);
    var hasContent = true;
    try {
      final header = XmlDocument.parse(text);
      hasContent = header.descendantElements.any(
        (element) =>
            (element.localName == 't' && element.innerText.trim().isNotEmpty) ||
            {
              'drawing',
              'pict',
              'object',
              'fldChar',
              'fldSimple',
              'sdt',
            }.contains(element.localName),
      );
    } on Object {
      // An unreadable header/footer cannot safely be dropped on rewrite.
    }
    if (hasContent) {
      reasons.add(
        "Contains headers or footers. Opened read-only to preserve content.",
      );
      break;
    }
  }
  try {
    final doc = XmlDocument.parse(documentXml);
    final elements = doc.descendantElements.toList();
    final names = elements.map((element) => element.localName).toSet();
    hit(
      elements
          .where((e) => e.localName == 'p')
          .any(
            (p) => p.childElements.any(
              (e) => !{
                'pPr',
                'r',
                'hyperlink',
                'bookmarkStart',
                'bookmarkEnd',
                'proofErr',
                'permStart',
                'permEnd',
              }.contains(e.localName),
            ),
          ),
      "Paragraph contains an unsupported structure. Opened read-only to preserve the original.",
    );
    hit(
      elements
          .where((e) => e.localName == 'r')
          .any(
            (r) => r.childElements.any(
              (e) => !{
                'rPr',
                't',
                'tab',
                'br',
                'cr',
                'drawing',
              }.contains(e.localName),
            ),
          ),
      "Text contains unsupported inline objects. Opened read-only to preserve the original.",
    );
    hit(
      elements
          .where((e) => e.localName == 'drawing')
          .any(
            (drawing) =>
                !drawing.descendantElements.any((e) => e.localName == 'blip') ||
                drawing.descendantElements
                    .where((e) => e.localName == 'graphicData')
                    .any(
                      (e) =>
                          (_attr(e, 'uri') ?? '') !=
                          'http://schemas.openxmlformats.org/drawingml/2006/picture',
                    ),
          ),
      "Contains drawing objects other than images. Opened read-only to preserve the original.",
    );
    const unsafe = {
      'oMath',
      'oMathPara',
      'txbxContent',
      'anchor',
      'fldChar',
      'fldSimple',
      'instrText',
      'sdt',
      'vMerge',
      'gridSpan',
      'ins',
      'del',
      'pict',
      'object',
      'altChunk',
      'footnoteReference',
      'endnoteReference',
      'commentReference',
      'commentRangeStart',
      'sym',
      'smartTag',
    };
    hit(
      names.intersection(unsafe).isNotEmpty,
      "Contains a Word structure that cannot be safely rewritten. Opened read-only.",
    );
    hit(
      elements
          .where((e) => e.localName == 'p')
          .any(
            (p) =>
                p.descendantElements
                    .where((e) => e.localName == 'blip')
                    .length >
                1,
          ),
      "Multiple images in one paragraph cannot be safely rewritten. Opened read-only.",
    );
    hit(
      elements
          .where((e) => e.localName == 'tbl')
          .any(
            (table) => table.descendantElements.any(
              (e) => {'tbl', 'drawing', 'hyperlink'}.contains(e.localName),
            ),
          ),
      "Table contains nested tables, images, or links. Opened read-only to preserve the original.",
    );
    final body = elements.where((e) => e.localName == 'body').firstOrNull;
    hit(
      body != null &&
          body.childElements.any(
            (e) => !{'p', 'tbl', 'sectPr'}.contains(e.localName),
          ),
      "Body contains unsupported objects. Opened read-only.",
    );
    final rels = _readRels(files['word/_rels/document.xml.rels']);
    for (final blip in elements.where((e) => e.localName == 'blip')) {
      final rel = rels[_attr(blip, 'embed')];
      var target = rel?.target.replaceAll('\\', '/') ?? '';
      if (target.startsWith('/')) target = target.substring(1);
      final bytes = files[target.startsWith('word/') ? target : 'word/$target'];
      hit(
        bytes == null || !_supportedImage(bytes),
        "Image is missing or is not PNG/JPEG. Opened read-only to preserve the original.",
      );
    }
  } on Object {
    reasons.add(
      "Document structure is incomplete and cannot be safely rewritten",
    );
  }
  return reasons;
}

bool _supportedImage(Uint8List bytes) {
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50) return true; // PNG
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) return true; // JPEG
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    return true; // GIF
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45) {
    return true; // WEBP
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) return true; // BMP
  return false;
}

List<String> _extractHeaderFooterTexts(
  Map<String, Uint8List> files, {
  required String prefix,
}) {
  final out = <String>[];
  final names = files.keys.where((k) => k.startsWith(prefix) && k.endsWith('.xml')).toList()
    ..sort();
  for (final name in names) {
    try {
      final doc = XmlDocument.parse(
        utf8.decode(files[name]!, allowMalformed: true),
      );
      final lines = <String>[];
      for (final p in doc.descendantElements.where((e) => e.localName == 'p')) {
        final buf = StringBuffer();
        var inInstr = false;
        for (final node in p.descendantElements) {
          if (node.localName == 'fldChar') {
            final t = _attr(node, 'fldCharType');
            if (t == 'begin') inInstr = true;
            if (t == 'separate' || t == 'end') inInstr = false;
          } else if (node.localName == 't' && !inInstr) {
            buf.write(node.innerText);
          }
        }
        final line = buf.toString().trim();
        if (line.isNotEmpty) lines.add(line);
      }
      final joined = lines.join(' · ').trim();
      if (joined.isNotEmpty && !out.contains(joined)) out.add(joined);
    } on Object {
      // Ignore unreadable header/footer preview.
    }
  }
  return out;
}

String _previewText(String xml) {
  try {
    final doc = XmlDocument.parse(xml);
    final lines = <String>[];
    for (final paragraph in doc.descendantElements.where(
      (e) => e.localName == 'p',
    )) {
      final text = paragraph.descendantElements
          .where((e) => e.localName == 't')
          .map((e) => e.innerText)
          .join();
      if (text.trim().isNotEmpty) lines.add(text);
    }
    return lines.join('\n');
  } on Object {
    return '';
  }
}

List<Block> _previewBlocks(String preview) {
  if (preview.trim().isEmpty) return const [];
  return preview
      .split('\n')
      .map((line) => ParagraphBlock(inlines: [TextRun(line)]))
      .toList();
}

// ---------------------------------------------------------------------------
// OOXML Theme & Styles Engine
// ---------------------------------------------------------------------------

class _DocxTheme {
  const _DocxTheme({
    this.majorLatin,
    this.majorEastAsia,
    this.minorLatin,
    this.minorEastAsia,
    this.colors = const {},
  });

  final String? majorLatin;
  final String? majorEastAsia;
  final String? minorLatin;
  final String? minorEastAsia;
  final Map<String, String> colors;

  String? resolveThemeFont(String? themeRef) {
    if (themeRef == null || themeRef.isEmpty) return null;
    final lower = themeRef.toLowerCase();
    if (lower.contains('majoreastasia')) return majorEastAsia ?? majorLatin;
    if (lower.contains('minoreastasia')) return minorEastAsia ?? minorLatin;
    if (lower.contains('major')) return majorLatin ?? majorEastAsia;
    if (lower.contains('minor')) return minorLatin ?? minorEastAsia;
    return null;
  }

  String? resolveThemeColor(
    String? themeColor, {
    String? tintHex,
    String? shadeHex,
  }) {
    if (themeColor == null || themeColor.isEmpty) return null;
    final key = _themeColorAlias(themeColor);
    final base = colors[key];
    if (base == null) return null;
    return _applyTintShade(base, tintHex: tintHex, shadeHex: shadeHex);
  }
}

String _themeColorAlias(String name) => switch (name) {
  'dark1' || 'text1' => 'dk1',
  'light1' || 'background1' => 'lt1',
  'dark2' || 'text2' => 'dk2',
  'light2' || 'background2' => 'lt2',
  'hyperlink' => 'hlink',
  'followedHyperlink' => 'folHlink',
  _ => name,
};

String _applyTintShade(String hex, {String? tintHex, String? shadeHex}) {
  final clean = hex.replaceFirst('#', '');
  if (clean.length != 6) return '#$clean';
  var r = int.parse(clean.substring(0, 2), radix: 16);
  var g = int.parse(clean.substring(2, 4), radix: 16);
  var b = int.parse(clean.substring(4, 6), radix: 16);
  if (tintHex != null && tintHex.isNotEmpty) {
    final t = int.tryParse(tintHex, radix: 16);
    if (t != null) {
      final f = t / 255.0;
      r = (r * f + 255 * (1 - f)).round().clamp(0, 255);
      g = (g * f + 255 * (1 - f)).round().clamp(0, 255);
      b = (b * f + 255 * (1 - f)).round().clamp(0, 255);
    }
  }
  if (shadeHex != null && shadeHex.isNotEmpty) {
    final s = int.tryParse(shadeHex, radix: 16);
    if (s != null) {
      final f = s / 255.0;
      r = (r * f).round().clamp(0, 255);
      g = (g * f).round().clamp(0, 255);
      b = (b * f).round().clamp(0, 255);
    }
  }
  return '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();
}

_DocxTheme _readTheme(Map<String, Uint8List> files) {
  final themeEntry = files.entries
      .where(
        (e) =>
            e.key == 'word/theme/theme1.xml' ||
            (e.key.startsWith('word/theme/') && e.key.endsWith('.xml')),
      )
      .firstOrNull;
  if (themeEntry == null) return const _DocxTheme();
  try {
    final doc = XmlDocument.parse(
      utf8.decode(themeEntry.value, allowMalformed: true),
    );
    String? readFontGroup(XmlElement? group, {required bool ea}) {
      if (group == null) return null;
      if (ea) {
        for (final el in group.childElements) {
          if (el.localName == 'font' &&
              (_attr(el, 'script') == 'Hans' || _attr(el, 'script') == 'Hant')) {
            final tf = _attr(el, 'typeface')?.trim();
            if (tf != null && tf.isNotEmpty) return tf;
          }
        }
        final eaEl = group.childElements
            .where((e) => e.localName == 'ea')
            .firstOrNull;
        final eaTf = _attr(eaEl, 'typeface')?.trim();
        if (eaTf != null && eaTf.isNotEmpty) return eaTf;
      } else {
        final latinEl = group.childElements
            .where((e) => e.localName == 'latin')
            .firstOrNull;
        final latinTf = _attr(latinEl, 'typeface')?.trim();
        if (latinTf != null && latinTf.isNotEmpty) return latinTf;
      }
      return null;
    }

    final major = doc.descendantElements
        .where((e) => e.localName == 'majorFont')
        .firstOrNull;
    final minor = doc.descendantElements
        .where((e) => e.localName == 'minorFont')
        .firstOrNull;

    final colors = <String, String>{};
    final clrScheme = doc.descendantElements
        .where((e) => e.localName == 'clrScheme')
        .firstOrNull;
    if (clrScheme != null) {
      for (final slot in clrScheme.childElements) {
        final srgb = slot.childElements
            .where((e) => e.localName == 'srgbClr')
            .firstOrNull;
        final sys = slot.childElements
            .where((e) => e.localName == 'sysClr')
            .firstOrNull;
        final raw = _attr(srgb, 'val') ?? _attr(sys, 'lastClr');
        final hex = normalizeHexColor(raw);
        if (hex != null) colors[slot.localName] = hex;
      }
    }

    return _DocxTheme(
      majorLatin: readFontGroup(major, ea: false),
      majorEastAsia: readFontGroup(major, ea: true),
      minorLatin: readFontGroup(minor, ea: false),
      minorEastAsia: readFontGroup(minor, ea: true),
      colors: colors,
    );
  } on Object {
    return const _DocxTheme();
  }
}

class _RunStyleProps {
  const _RunStyleProps({
    this.bold,
    this.italic,
    this.underline,
    this.strike,
    this.latinFont,
    this.eastAsiaFont,
    this.fontSizePt,
    this.colorHex,
    this.bgHex,
  });

  final bool? bold;
  final bool? italic;
  final bool? underline;
  final bool? strike;
  final String? latinFont;
  final String? eastAsiaFont;
  final double? fontSizePt;
  final String? colorHex;
  final String? bgHex;

  _RunStyleProps merge(_RunStyleProps other) => _RunStyleProps(
    bold: other.bold ?? bold,
    italic: other.italic ?? italic,
    underline: other.underline ?? underline,
    strike: other.strike ?? strike,
    latinFont: other.latinFont ?? latinFont,
    eastAsiaFont: other.eastAsiaFont ?? eastAsiaFont,
    fontSizePt: other.fontSizePt ?? fontSizePt,
    colorHex: other.colorHex ?? colorHex,
    bgHex: other.bgHex ?? bgHex,
  );

  String? get combinedFontFamily {
    final ea = eastAsiaFont?.trim();
    final lat = latinFont?.trim();
    if (ea != null && ea.isNotEmpty && lat != null && lat.isNotEmpty) {
      if (ea.toLowerCase() == lat.toLowerCase()) return ea;
      return '$lat, $ea';
    }
    if (ea != null && ea.isNotEmpty) return ea;
    if (lat != null && lat.isNotEmpty) return lat;
    return null;
  }
}

class _ParaStyleProps {
  const _ParaStyleProps({
    this.align,
    this.bgHex,
    this.borderHex,
    this.borderLeftOnly = false,
    this.borderBottomOnly = false,
    this.spaceBeforePt,
    this.spaceAfterPt,
    this.firstLineIndentEm,
    this.outlineLvl,
    this.numId,
    this.ilvl,
  });

  final String? align;
  final String? bgHex;
  final String? borderHex;
  final bool borderLeftOnly;
  final bool borderBottomOnly;
  final double? spaceBeforePt;
  final double? spaceAfterPt;
  final double? firstLineIndentEm;
  final int? outlineLvl;
  final int? numId;
  final int? ilvl;

  _ParaStyleProps merge(_ParaStyleProps other) => _ParaStyleProps(
    align: other.align ?? align,
    bgHex: other.bgHex ?? bgHex,
    borderHex: other.borderHex ?? borderHex,
    borderLeftOnly: other.borderHex != null ? other.borderLeftOnly : borderLeftOnly,
    borderBottomOnly: other.borderBottomOnly || borderBottomOnly,
    spaceBeforePt: other.spaceBeforePt ?? spaceBeforePt,
    spaceAfterPt: other.spaceAfterPt ?? spaceAfterPt,
    firstLineIndentEm: other.firstLineIndentEm ?? firstLineIndentEm,
    outlineLvl: other.outlineLvl ?? outlineLvl,
    numId: other.numId ?? numId,
    ilvl: other.ilvl ?? ilvl,
  );
}

class _StyleDef {
  const _StyleDef({
    required this.id,
    required this.type,
    this.name,
    this.basedOn,
    this.isDefault = false,
    this.runProps = const _RunStyleProps(),
    this.paraProps = const _ParaStyleProps(),
    this.tblBorderHex,
    this.tblBorderless = false,
  });

  final String id;
  final String type;
  final String? name;
  final String? basedOn;
  final bool isDefault;
  final _RunStyleProps runProps;
  final _ParaStyleProps paraProps;
  final String? tblBorderHex;
  final bool tblBorderless;
}

class _DocxStyles {
  const _DocxStyles({
    required this.theme,
    this.defaultRun = const _RunStyleProps(),
    this.defaultPara = const _ParaStyleProps(),
    this.styles = const {},
    this.defaultParaStyleId,
  });

  final _DocxTheme theme;
  final _RunStyleProps defaultRun;
  final _ParaStyleProps defaultPara;
  final Map<String, _StyleDef> styles;
  final String? defaultParaStyleId;

  _RunStyleProps resolveParagraphRun(String? pStyleId) {
    var acc = defaultRun;
    final id = pStyleId ?? defaultParaStyleId;
    if (id != null) acc = acc.merge(_chainRun(id, <String>{}));
    return acc;
  }

  _RunStyleProps resolveRun({
    String? pStyleId,
    String? rStyleId,
    XmlElement? pRPr,
    XmlElement? rPr,
  }) {
    var acc = resolveParagraphRun(pStyleId);
    if (pRPr != null) acc = acc.merge(_parseRPr(pRPr, theme));
    if (rStyleId != null) acc = acc.merge(_chainRun(rStyleId, <String>{}));
    if (rPr != null) acc = acc.merge(_parseRPr(rPr, theme));
    return acc;
  }

  _ParaStyleProps resolveParagraph(String? pStyleId, XmlElement? pPr) {
    var acc = defaultPara;
    final id = pStyleId ?? defaultParaStyleId;
    if (id != null) acc = acc.merge(_chainPara(id, <String>{}));
    if (pPr != null) acc = acc.merge(_parsePPr(pPr, theme));
    return acc;
  }

  String? styleDisplayName(String? styleId) {
    if (styleId == null) return null;
    return styles[styleId]?.name ?? styleId;
  }

  _RunStyleProps _chainRun(String id, Set<String> seen) {
    if (!seen.add(id)) return const _RunStyleProps();
    final def = styles[id];
    if (def == null) return const _RunStyleProps();
    final base = def.basedOn != null
        ? _chainRun(def.basedOn!, seen)
        : const _RunStyleProps();
    return base.merge(def.runProps);
  }

  _ParaStyleProps _chainPara(String id, Set<String> seen) {
    if (!seen.add(id)) return const _ParaStyleProps();
    final def = styles[id];
    if (def == null) return const _ParaStyleProps();
    final base = def.basedOn != null
        ? _chainPara(def.basedOn!, seen)
        : const _ParaStyleProps();
    return base.merge(def.paraProps);
  }
}

_DocxStyles _readStyles(Uint8List? bytes, _DocxTheme theme) {
  if (bytes == null) return _DocxStyles(theme: theme);
  try {
    final doc = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
    var defaultRun = const _RunStyleProps();
    var defaultPara = const _ParaStyleProps();
    final docDefaults = doc.descendantElements
        .where((e) => e.localName == 'docDefaults')
        .firstOrNull;
    if (docDefaults != null) {
      final rPrDef = docDefaults.descendantElements
          .where((e) => e.localName == 'rPr')
          .firstOrNull;
      if (rPrDef != null) defaultRun = _parseRPr(rPrDef, theme);
      final pPrDef = docDefaults.descendantElements
          .where((e) => e.localName == 'pPr')
          .firstOrNull;
      if (pPrDef != null) defaultPara = _parsePPr(pPrDef, theme);
    }

    final map = <String, _StyleDef>{};
    String? defaultParaId;
    for (final style in doc.rootElement.childElements.where(
      (e) => e.localName == 'style',
    )) {
      final id = _attr(style, 'styleId');
      if (id == null || id.isEmpty) continue;
      final type = _attr(style, 'type') ?? 'paragraph';
      final isDefault = _attr(style, 'default') == '1' || _attr(style, 'default') == 'true';
      if (type == 'paragraph' && isDefault) defaultParaId = id;
      final nameEl = style.childElements
          .where((e) => e.localName == 'name')
          .firstOrNull;
      final basedEl = style.childElements
          .where((e) => e.localName == 'basedOn')
          .firstOrNull;
      final pPr = style.childElements
          .where((e) => e.localName == 'pPr')
          .firstOrNull;
      final rPr = style.childElements
          .where((e) => e.localName == 'rPr')
          .firstOrNull;
      final tblPr = style.childElements
          .where((e) => e.localName == 'tblPr')
          .firstOrNull;
      final tblBorder = _parseTableBorderInfo(tblPr, theme);

      map[id] = _StyleDef(
        id: id,
        type: type,
        name: _attr(nameEl, 'val'),
        basedOn: _attr(basedEl, 'val'),
        isDefault: isDefault,
        runProps: rPr != null ? _parseRPr(rPr, theme) : const _RunStyleProps(),
        paraProps: pPr != null ? _parsePPr(pPr, theme) : const _ParaStyleProps(),
        tblBorderHex: tblBorder.$1,
        tblBorderless: tblBorder.$2,
      );
    }
    return _DocxStyles(
      theme: theme,
      defaultRun: defaultRun,
      defaultPara: defaultPara,
      styles: map,
      defaultParaStyleId: defaultParaId ?? (map.containsKey('Normal') ? 'Normal' : null),
    );
  } on Object {
    return _DocxStyles(theme: theme);
  }
}

_RunStyleProps _parseRPr(XmlElement rPr, _DocxTheme theme) {
  bool? triToggle(String name) {
    final el = rPr.childElements.where((e) => e.localName == name).firstOrNull;
    if (el == null) return null;
    final val = _attr(el, 'val');
    if (val == '0' || val == 'false' || val == 'off' || val == 'none') {
      return false;
    }
    return true;
  }

  final bold = triToggle('b') ?? triToggle('bCs');
  final italic = triToggle('i') ?? triToggle('iCs');
  final underline = triToggle('u');
  final strike = triToggle('strike') ?? triToggle('dstrike');

  String? latinFont;
  String? eastAsiaFont;
  final rFonts = rPr.childElements
      .where((e) => e.localName == 'rFonts')
      .firstOrNull;
  if (rFonts != null) {
    latinFont =
        _attr(rFonts, 'ascii')?.trim() ??
        _attr(rFonts, 'hAnsi')?.trim() ??
        theme.resolveThemeFont(_attr(rFonts, 'asciiTheme') ?? _attr(rFonts, 'hAnsiTheme'));
    eastAsiaFont =
        _attr(rFonts, 'eastAsia')?.trim() ??
        theme.resolveThemeFont(_attr(rFonts, 'eastAsiaTheme'));
    if (latinFont != null && latinFont.isEmpty) latinFont = null;
    if (eastAsiaFont != null && eastAsiaFont.isEmpty) eastAsiaFont = null;
  }

  double? fontSizePt;
  final szEl =
      rPr.childElements.where((e) => e.localName == 'sz').firstOrNull ??
      rPr.childElements.where((e) => e.localName == 'szCs').firstOrNull;
  if (szEl != null) {
    final halfPt = double.tryParse(_attr(szEl, 'val') ?? '');
    if (halfPt != null && halfPt > 0) fontSizePt = halfPt / 2.0;
  }

  String? colorHex;
  final colorEl = rPr.childElements
      .where((e) => e.localName == 'color')
      .firstOrNull;
  if (colorEl != null) {
    final themeColor = _attr(colorEl, 'themeColor');
    if (themeColor != null && themeColor.isNotEmpty) {
      colorHex = theme.resolveThemeColor(
        themeColor,
        tintHex: _attr(colorEl, 'themeTint'),
        shadeHex: _attr(colorEl, 'themeShade'),
      );
    }
    colorHex ??= normalizeHexColor(_attr(colorEl, 'val'));
  }

  String? bgHex;
  final hlEl = rPr.childElements
      .where((e) => e.localName == 'highlight')
      .firstOrNull;
  if (hlEl != null) {
    bgHex = _ooxmlHighlightHex(_attr(hlEl, 'val'));
  }
  if (bgHex == null) {
    final shdEl = rPr.childElements
        .where((e) => e.localName == 'shd')
        .firstOrNull;
    if (shdEl != null) {
      bgHex = _parseShadingHex(shdEl, theme);
    }
  }

  return _RunStyleProps(
    bold: bold,
    italic: italic,
    underline: underline,
    strike: strike,
    latinFont: latinFont,
    eastAsiaFont: eastAsiaFont,
    fontSizePt: fontSizePt,
    colorHex: colorHex,
    bgHex: bgHex,
  );
}

_ParaStyleProps _parsePPr(XmlElement pPr, _DocxTheme theme) {
  String? align;
  final jcEl = pPr.childElements.where((e) => e.localName == 'jc').firstOrNull;
  final jc = _attr(jcEl, 'val')?.toLowerCase();
  if (jc != null) {
    align = switch (jc) {
      'center' => 'center',
      'right' || 'end' => 'right',
      'both' || 'distribute' => 'justify',
      'left' || 'start' => 'left',
      _ => null,
    };
  }

  final shdEl = pPr.childElements.where((e) => e.localName == 'shd').firstOrNull;
  final bgHex = shdEl != null ? _parseShadingHex(shdEl, theme) : null;

  String? borderHex;
  var borderLeftOnly = false;
  var borderBottomOnly = false;
  final pBdr = pPr.childElements.where((e) => e.localName == 'pBdr').firstOrNull;
  if (pBdr != null) {
    String? sideColor(String name) {
      final el = pBdr.childElements.where((e) => e.localName == name).firstOrNull;
      if (el == null) return null;
      final val = (_attr(el, 'val') ?? '').toLowerCase();
      if (val == 'none' || val == 'nil' || val.isEmpty) return null;
      return _parseBorderColor(el, theme) ?? '#D6CEBE';
    }

    final top = sideColor('top');
    final bottom = sideColor('bottom');
    final left = sideColor('left') ?? sideColor('start');
    final right = sideColor('right') ?? sideColor('end');
    final activeCount = [top, bottom, left, right].whereType<String>().length;
    if (left != null && top == null && bottom == null && right == null) {
      borderHex = left;
      borderLeftOnly = true;
    } else if (bottom != null && top == null && left == null && right == null) {
      borderBottomOnly = true;
    } else if (activeCount >= 2) {
      borderHex = left ?? top ?? bottom ?? right;
    }
  }

  double? spaceBeforePt;
  double? spaceAfterPt;
  final spacing = pPr.childElements
      .where((e) => e.localName == 'spacing')
      .firstOrNull;
  if (spacing != null) {
    final before = double.tryParse(_attr(spacing, 'before') ?? '');
    if (before != null && before > 0) spaceBeforePt = before / 20.0;
    final after = double.tryParse(_attr(spacing, 'after') ?? '');
    if (after != null && after >= 0) spaceAfterPt = after / 20.0;
  }

  double? firstLineEm;
  final ind = pPr.childElements.where((e) => e.localName == 'ind').firstOrNull;
  if (ind != null) {
    final flChars = double.tryParse(_attr(ind, 'firstLineChars') ?? '');
    final fl = double.tryParse(_attr(ind, 'firstLine') ?? '');
    if (flChars != null && flChars > 0) {
      firstLineEm = flChars / 100.0;
    } else if (fl != null && fl > 0) {
      firstLineEm = fl / 240.0;
    }
  }

  final outlineEl = pPr.childElements
      .where((e) => e.localName == 'outlineLvl')
      .firstOrNull;
  final outlineLvl = int.tryParse(_attr(outlineEl, 'val') ?? '');

  final numPr = pPr.childElements
      .where((e) => e.localName == 'numPr')
      .firstOrNull;
  final numId = int.tryParse(
    _attr(
          numPr?.childElements.where((e) => e.localName == 'numId').firstOrNull,
          'val',
        ) ??
        '',
  );
  final ilvl = int.tryParse(
    _attr(
          numPr?.childElements.where((e) => e.localName == 'ilvl').firstOrNull,
          'val',
        ) ??
        '',
  );

  return _ParaStyleProps(
    align: align,
    bgHex: bgHex,
    borderHex: borderHex,
    borderLeftOnly: borderLeftOnly,
    borderBottomOnly: borderBottomOnly,
    spaceBeforePt: spaceBeforePt,
    spaceAfterPt: spaceAfterPt,
    firstLineIndentEm: firstLineEm,
    outlineLvl: outlineLvl,
    numId: numId,
    ilvl: ilvl,
  );
}

String? _parseShadingHex(XmlElement shdEl, _DocxTheme theme) {
  final val = (_attr(shdEl, 'val') ?? '').toLowerCase();
  if (val == 'nil') return null;
  String? hex;
  final themeFill = _attr(shdEl, 'themeFill');
  if (themeFill != null && themeFill.isNotEmpty) {
    hex = theme.resolveThemeColor(
      themeFill,
      tintHex: _attr(shdEl, 'themeFillTint'),
      shadeHex: _attr(shdEl, 'themeFillShade'),
    );
  }
  hex ??= normalizeHexColor(_attr(shdEl, 'fill'));
  if (hex == null || hex == '#FFFFFF') return null;
  return hex;
}

String? _parseBorderColor(XmlElement el, _DocxTheme theme) {
  final themeColor = _attr(el, 'themeColor');
  if (themeColor != null && themeColor.isNotEmpty) {
    final resolved = theme.resolveThemeColor(
      themeColor,
      tintHex: _attr(el, 'themeTint'),
      shadeHex: _attr(el, 'themeShade'),
    );
    if (resolved != null) return resolved;
  }
  return normalizeHexColor(_attr(el, 'color'));
}

(String?, bool) _parseTableBorderInfo(XmlElement? tblPr, _DocxTheme theme) {
  if (tblPr == null) return (null, false);
  final borders = tblPr.childElements
      .where((e) => e.localName == 'tblBorders')
      .firstOrNull;
  if (borders == null) return (null, false);
  var anyDefined = false;
  var anyVisible = false;
  String? firstColor;
  for (final side in borders.childElements) {
    anyDefined = true;
    final val = (_attr(side, 'val') ?? '').toLowerCase();
    if (val.isNotEmpty && val != 'none' && val != 'nil') {
      anyVisible = true;
      firstColor ??= _parseBorderColor(side, theme);
    }
  }
  return (firstColor, anyDefined && !anyVisible);
}

String? _ooxmlHighlightHex(String? name) => switch (name?.toLowerCase()) {
  'yellow' => '#FEF08A',
  'green' => '#BBF7D0',
  'cyan' => '#CFFAFE',
  'magenta' => '#FBCFE8',
  'blue' => '#BFDBFE',
  'red' => '#FECACA',
  'darkblue' => '#93C5FD',
  'darkcyan' => '#A5F3FC',
  'darkgreen' => '#86EFAC',
  'darkmagenta' => '#F5D0FE',
  'darkred' => '#FCA5A5',
  'darkyellow' => '#FDE047',
  'darkgray' => '#CBD5E1',
  'lightgray' => '#E5E7EB',
  _ => null,
};

// ---------------------------------------------------------------------------
// Rich Body Parser
// ---------------------------------------------------------------------------

class _Parsed {
  const _Parsed(
    this.blocks,
    this.images, {
    this.fonts = const [],
    this.defaultFont,
  });
  final List<Block> blocks;
  final Map<String, Uint8List> images;
  final List<String> fonts;
  final String? defaultFont;
}

class _ParseCtx {
  _ParseCtx({
    required this.rels,
    required this.numbering,
    required this.files,
    required this.images,
    required this.styles,
  });

  final Map<String, _Rel> rels;
  final Map<int, Map<int, String>> numbering;
  final Map<String, Uint8List> files;
  final Map<String, Uint8List> images;
  final _DocxStyles styles;
  final Map<String, int> fontWeights = {};

  void trackFont(String? font, int chars) {
    final clean = font?.trim();
    if (clean == null || clean.isEmpty || chars <= 0) return;
    fontWeights[clean] = (fontWeights[clean] ?? 0) + chars;
  }

  List<String> rankedFonts() {
    final entries = fontWeights.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => e.key).toList();
  }
}

_Parsed _parseBody(String xml, Map<String, Uint8List> files) {
  final doc = XmlDocument.parse(xml);
  final rels = _readRels(files['word/_rels/document.xml.rels']);
  final numbering = _readNumbering(files['word/numbering.xml']);
  final theme = _readTheme(files);
  final styles = _readStyles(files['word/styles.xml'], theme);
  final images = <String, Uint8List>{};
  final ctx = _ParseCtx(
    rels: rels,
    numbering: numbering,
    files: files,
    images: images,
    styles: styles,
  );
  final blocks = <Block>[];
  final body = doc.descendantElements.firstWhere((e) => e.localName == 'body');
  _readContainerChildren(body, ctx, blocks);

  final defaultFont =
      styles.resolveParagraphRun(null).combinedFontFamily ??
      (ctx.rankedFonts().isNotEmpty ? ctx.rankedFonts().first : null);
  return _Parsed(
    blocks,
    images,
    fonts: ctx.rankedFonts(),
    defaultFont: defaultFont,
  );
}

void _readContainerChildren(
  XmlElement container,
  _ParseCtx ctx,
  List<Block> out,
) {
  for (final child in container.childElements) {
    final name = child.localName;
    if (name == 'p') {
      out.addAll(_readParagraph(child, ctx));
    } else if (name == 'tbl') {
      out.addAll(_readTable(child, ctx));
    } else if (name == 'sdt') {
      final content = child.childElements
          .where((e) => e.localName == 'sdtContent')
          .firstOrNull;
      if (content != null) _readContainerChildren(content, ctx, out);
    } else if (name == 'ins' || name == 'customXml' || name == 'smartTag') {
      _readContainerChildren(child, ctx, out);
    }
  }
}

Map<String, _Rel> _readRels(Uint8List? bytes) {
  if (bytes == null) return {};
  final doc = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  final map = <String, _Rel>{};
  for (final rel in doc.descendantElements.where(
    (e) => e.localName == 'Relationship',
  )) {
    final id = _attr(rel, 'Id');
    final type = _attr(rel, 'Type') ?? '';
    final target = _attr(rel, 'Target') ?? '';
    if (id != null) map[id] = _Rel(type, target);
  }
  return map;
}

Map<int, Map<int, String>> _readNumbering(Uint8List? bytes) {
  if (bytes == null) return {};
  try {
    final doc = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
    final abstractFmt = <int, Map<int, String>>{};
    for (final abs in doc.descendantElements.where(
      (e) => e.localName == 'abstractNum',
    )) {
      final id = int.tryParse(_attr(abs, 'abstractNumId') ?? '');
      if (id == null) continue;
      final levels = <int, String>{};
      for (final level in abs.childElements.where((e) => e.localName == 'lvl')) {
        final ilvl = int.tryParse(_attr(level, 'ilvl') ?? '0') ?? 0;
        final fmt = level.childElements
            .where((e) => e.localName == 'numFmt')
            .firstOrNull;
        final val = (_attr(fmt, 'val') ?? 'decimal').toLowerCase();
        levels[ilvl] = val == 'bullet' || val == 'none' ? 'bullet' : 'decimal';
      }
      abstractFmt[id] = levels;
    }
    final out = <int, Map<int, String>>{};
    for (final num in doc.descendantElements.where((e) => e.localName == 'num')) {
      final id = int.tryParse(_attr(num, 'numId') ?? '');
      final abs = num.childElements
          .where((e) => e.localName == 'abstractNumId')
          .firstOrNull;
      final absId = int.tryParse(_attr(abs, 'val') ?? '');
      if (id != null) out[id] = abstractFmt[absId] ?? const {0: 'decimal'};
    }
    return out;
  } on Object {
    return {};
  }
}

class _FieldState {
  var depth = 0;
  var collectingInstr = false;
  final instr = StringBuffer();
  String? activeHref;
}

List<Block> _readParagraph(XmlElement paragraph, _ParseCtx ctx) {
  final pPr = paragraph.childElements
      .where((e) => e.localName == 'pPr')
      .firstOrNull;
  final styleId = _attr(
    pPr?.childElements.where((e) => e.localName == 'pStyle').firstOrNull,
    'val',
  );
  final pRPr = pPr?.childElements
      .where((e) => e.localName == 'rPr')
      .firstOrNull;
  final paraProps = ctx.styles.resolveParagraph(styleId, pPr);

  final numId = paraProps.numId;
  final ilvl = (paraProps.ilvl ?? 0).clamp(0, 8);

  final inlines = <Inline>[];
  final paraImages = <ImageBlock>[];
  final textBoxBlocks = <Block>[];
  final fieldState = _FieldState();

  void visitChildren(XmlElement parent, {String? linkHref}) {
    for (final child in parent.childElements) {
      final name = child.localName;
      if (name == 'r') {
        _readRunInto(
          child,
          ctx: ctx,
          pStyleId: styleId,
          pRPr: pRPr,
          linkHref: linkHref ?? fieldState.activeHref,
          fieldState: fieldState,
          inlines: inlines,
          images: paraImages,
          textBoxBlocks: textBoxBlocks,
        );
      } else if (name == 'hyperlink') {
        final rel = ctx.rels[_attr(child, 'id')];
        final href = rel?.target;
        visitChildren(child, linkHref: href);
      } else if (name == 'fldSimple') {
        final instr = _attr(child, 'instr') ?? '';
        final href = _extractHyperlinkFromInstr(instr);
        visitChildren(child, linkHref: href ?? linkHref);
      } else if (name == 'ins' || name == 'smartTag' || name == 'customXml') {
        visitChildren(child, linkHref: linkHref);
      } else if (name == 'sdt') {
        final content = child.childElements
            .where((e) => e.localName == 'sdtContent')
            .firstOrNull;
        if (content != null) visitChildren(content, linkHref: linkHref);
      } else if (name == 'oMath' || name == 'oMathPara') {
        final mathText = child.descendantElements
            .where((e) => e.localName == 't')
            .map((e) => e.innerText)
            .join()
            .trim();
        if (mathText.isNotEmpty) {
          inlines.add(TextRun(mathText, marks: const {Mark.italic}));
        }
      }
      // Skip <w:del>, <w:bookmarkStart>, <w:proofErr>, etc.
    }
  }

  visitChildren(paragraph);

  final merged = mergeRuns(inlines);
  final plain = plainInlines(merged);

  // Horizontal rule paragraph (bottom border only, no text)
  if (paraProps.borderBottomOnly &&
      plain.trim().isEmpty &&
      paraImages.isEmpty &&
      textBoxBlocks.isEmpty) {
    return const [DividerBlock()];
  }

  if (RegExp(r'^[☐☑□✓]\s').hasMatch(plain)) {
    final checked = plain.startsWith('☑') || plain.startsWith('✓');
    final stripped = _stripLeadingCheckbox(merged);
    return [
      ListItemBlock(
        kind: ListKind.task,
        indent: ilvl,
        checked: checked,
        inlines: stripped,
      ),
      ...paraImages,
      ...textBoxBlocks,
    ];
  }
  if (numId != null && numId != 0) {
    final levelFmt = ctx.numbering[numId]?[ilvl] ?? ctx.numbering[numId]?[0];
    final kind = levelFmt == 'bullet' ? ListKind.bullet : ListKind.ordered;
    return [
      ListItemBlock(kind: kind, indent: ilvl, inlines: merged),
      ...paraImages,
      ...textBoxBlocks,
    ];
  }
  final styleName = (ctx.styles.styleDisplayName(styleId) ?? '')
      .toLowerCase()
      .replaceAll(' ', '');
  final styleKey = (styleId ?? '').toLowerCase().replaceAll(' ', '');
  if (styleKey.contains('listnumber') ||
      styleKey.contains('listbullet') ||
      styleName.contains('listnumber') ||
      styleName.contains('listbullet')) {
    final kind =
        (styleKey.contains('bullet') || styleName.contains('bullet'))
            ? ListKind.bullet
            : ListKind.ordered;
    return [
      ListItemBlock(kind: kind, indent: ilvl, inlines: merged),
      ...paraImages,
      ...textBoxBlocks,
    ];
  }
  if (paraImages.isNotEmpty && plain.trim().isEmpty && textBoxBlocks.isEmpty) {
    return paraImages;
  }
  if (plain.trim().isEmpty && paraImages.isEmpty && textBoxBlocks.isEmpty) {
    return const [];
  }

  var level = _detectHeadingLevel(styleId, styleName, paraProps.outlineLvl);
  final blocks = <Block>[];
  if (plain.trim().isNotEmpty) {
    blocks.add(
      ParagraphBlock(
        level: level > 3 ? 3 : level,
        inlines: merged,
        align: paraProps.align,
        backgroundColorHex: paraProps.bgHex,
        borderColorHex: paraProps.borderHex,
        borderLeftOnly: paraProps.borderLeftOnly,
        spaceBeforePt: paraProps.spaceBeforePt,
        spaceAfterPt: paraProps.spaceAfterPt,
        firstLineIndentEm: paraProps.firstLineIndentEm,
        styleId: styleId,
      ),
    );
  }
  blocks.addAll(paraImages);
  blocks.addAll(textBoxBlocks);
  return blocks;
}

int _detectHeadingLevel(String? styleId, String styleName, int? outlineLvl) {
  final target = '${styleId ?? ''} $styleName';
  final heading =
      RegExp(r'[Hh]eading\s*([1-9])').firstMatch(target) ??
      RegExp(r'标题\s*([1-9])').firstMatch(target);
  if (heading != null) return int.parse(heading.group(1)!).clamp(1, 3);
  final lower = (styleId ?? '').toLowerCase();
  if (lower == 'title' || styleName == 'title') return 1;
  if (lower == 'subtitle' || styleName == 'subtitle') return 2;
  if (outlineLvl != null && outlineLvl >= 0 && outlineLvl <= 2) {
    return outlineLvl + 1;
  }
  return 0;
}

List<Inline> _stripLeadingCheckbox(List<Inline> inlines) {
  final out = <Inline>[];
  var stripped = false;
  for (final inline in inlines) {
    if (!stripped && inline is TextRun) {
      final cleaned = inline.text.replaceFirst(RegExp(r'^[☐☑□✓]\s*'), '');
      stripped = true;
      if (cleaned.isNotEmpty) out.add(inline.copyWith(text: cleaned));
      continue;
    }
    out.add(inline);
  }
  return out;
}

String? _extractHyperlinkFromInstr(String instr) {
  final m = RegExp(r'HYPERLINK\s+"([^"]+)"', caseSensitive: false).firstMatch(instr);
  return m?.group(1);
}

void _readRunInto(
  XmlElement run, {
  required _ParseCtx ctx,
  required String? pStyleId,
  required XmlElement? pRPr,
  required String? linkHref,
  required _FieldState fieldState,
  required List<Inline> inlines,
  required List<ImageBlock> images,
  required List<Block> textBoxBlocks,
}) {
  final rPr = run.childElements.where((e) => e.localName == 'rPr').firstOrNull;
  final rStyleId = _attr(
    rPr?.childElements.where((e) => e.localName == 'rStyle').firstOrNull,
    'val',
  );
  final resolved = ctx.styles.resolveRun(
    pStyleId: pStyleId,
    rStyleId: rStyleId,
    pRPr: pRPr,
    rPr: rPr,
  );
  final marks = <Mark>{};
  if (resolved.bold == true) marks.add(Mark.bold);
  if (resolved.italic == true) marks.add(Mark.italic);
  if (resolved.underline == true) marks.add(Mark.underline);
  if (resolved.strike == true) marks.add(Mark.strike);

  final fontFamily = resolved.combinedFontFamily;
  final fontSize = resolved.fontSizePt;
  // Avoid stamping generic black `#000000` on normal runs so theme adapts nicely,
  // while preserving explicit colors including white `#FFFFFF` and brand hues.
  final colorHex =
      resolved.colorHex != null && resolved.colorHex != '#000000'
          ? resolved.colorHex
          : null;
  final bgHex = resolved.bgHex;

  for (final child in run.childElements) {
    final name = child.localName;
    if (name == 'fldChar') {
      final type = _attr(child, 'fldCharType');
      if (type == 'begin') {
        fieldState.depth++;
        fieldState.collectingInstr = true;
        fieldState.instr.clear();
      } else if (type == 'separate') {
        fieldState.collectingInstr = false;
        final href = _extractHyperlinkFromInstr(fieldState.instr.toString());
        if (href != null) fieldState.activeHref = href;
      } else if (type == 'end') {
        fieldState.depth = math.max(0, fieldState.depth - 1);
        fieldState.collectingInstr = false;
        if (fieldState.depth == 0) {
          fieldState.activeHref = null;
          fieldState.instr.clear();
        }
      }
      continue;
    }
    if (name == 'instrText') {
      if (fieldState.collectingInstr) fieldState.instr.write(child.innerText);
      continue;
    }
    if (fieldState.collectingInstr) continue;

    if (name == 't') {
      final text = child.innerText;
      if (text.isNotEmpty) {
        ctx.trackFont(fontFamily, text.trim().length);
        inlines.add(
          TextRun(
            text,
            marks: marks,
            link: linkHref,
            fontFamily: fontFamily,
            fontSize: fontSize,
            textColorHex: colorHex,
            backgroundColorHex: bgHex,
          ),
        );
      }
    } else if (name == 'tab') {
      inlines.add(
        TextRun(
          '\t',
          marks: marks,
          link: linkHref,
          fontFamily: fontFamily,
          fontSize: fontSize,
          textColorHex: colorHex,
          backgroundColorHex: bgHex,
        ),
      );
    } else if (name == 'br' || name == 'cr') {
      inlines.add(const HardBreak());
    } else if (name == 'sym') {
      final ch = _attr(child, 'char');
      final code = ch != null ? int.tryParse(ch, radix: 16) : null;
      if (code != null) {
        inlines.add(TextRun(String.fromCharCode(code), marks: marks));
      }
    } else if (name == 'drawing' || name == 'pict') {
      // Extract any text boxes inside drawings/shapes first
      for (final txbx in child.descendantElements.where(
        (e) => e.localName == 'txbxContent',
      )) {
        final boxBlocks = <Block>[];
        _readContainerChildren(txbx, ctx, boxBlocks);
        for (final b in boxBlocks) {
          if (b is ParagraphBlock) {
            textBoxBlocks.add(
              ParagraphBlock(
                level: b.level,
                inlines: b.inlines,
                align: b.align,
                backgroundColorHex: b.backgroundColorHex ?? '#F7F3EA',
                borderColorHex: b.borderColorHex ?? '#D8CEBC',
                borderLeftOnly: b.borderLeftOnly,
                spaceBeforePt: b.spaceBeforePt,
                spaceAfterPt: b.spaceAfterPt,
                firstLineIndentEm: b.firstLineIndentEm,
                styleId: b.styleId,
              ),
            );
          } else {
            textBoxBlocks.add(b);
          }
        }
      }
      // Extract embedded images (both wp:inline and wp:anchor)
      final img = _readDrawingElement(child, ctx.rels, ctx.files, ctx.images);
      if (img != null) images.add(img);
    } else if (name == 'AlternateContent') {
      // Prefer Choice, fall back to Fallback
      final choice = child.childElements
          .where((e) => e.localName == 'Choice')
          .firstOrNull;
      final branch =
          choice ??
          child.childElements
              .where((e) => e.localName == 'Fallback')
              .firstOrNull;
      if (branch != null) {
        for (final drawing in branch.descendantElements.where(
          (e) => e.localName == 'drawing' || e.localName == 'pict',
        )) {
          final img = _readDrawingElement(
            drawing,
            ctx.rels,
            ctx.files,
            ctx.images,
          );
          if (img != null) images.add(img);
        }
        for (final txbx in branch.descendantElements.where(
          (e) => e.localName == 'txbxContent',
        )) {
          _readContainerChildren(txbx, ctx, textBoxBlocks);
        }
      }
    }
  }
}

ImageBlock? _readDrawingElement(
  XmlElement drawing,
  Map<String, _Rel> rels,
  Map<String, Uint8List> files,
  Map<String, Uint8List> images,
) {
  final blip = drawing.descendantElements
      .where((e) => e.localName == 'blip' || e.localName == 'imagedata')
      .firstOrNull;
  if (blip == null) return null;
  final relId = _attr(blip, 'embed') ?? _attr(blip, 'id');
  final rel = rels[relId];
  if (rel == null) return null;
  var target = rel.target.replaceAll('\\', '/');
  if (target.startsWith('/')) target = target.substring(1);
  if (target.startsWith('../')) target = target.substring(3);
  final zipPath = target.startsWith('word/') ? target : 'word/$target';
  final bytes = files[zipPath];
  if (bytes == null || !_supportedImage(bytes)) return null;
  final src = 'media/${zipPath.split('/').last}';
  images[src] = bytes;

  double? widthPx;
  final extent = drawing.descendantElements
      .where((e) => e.localName == 'extent')
      .firstOrNull;
  if (extent != null) {
    final cx = double.tryParse(_attr(extent, 'cx') ?? '');
    if (cx != null && cx > 0) {
      widthPx = (cx / 9525.0).clamp(48.0, 960.0);
    }
  }
  return ImageBlock(src: src, alt: '', widthPx: widthPx);
}

List<Block> _readTable(XmlElement table, _ParseCtx ctx) {
  final tblPr = table.childElements
      .where((e) => e.localName == 'tblPr')
      .firstOrNull;
  final tblStyleId = _attr(
    tblPr?.childElements.where((e) => e.localName == 'tblStyle').firstOrNull,
    'val',
  );
  final styleDef = tblStyleId != null ? ctx.styles.styles[tblStyleId] : null;
  final directBorder = _parseTableBorderInfo(tblPr, ctx.styles.theme);
  final borderColor = directBorder.$1 ?? styleDef?.tblBorderHex;
  final borderless = directBorder.$2 || (directBorder.$1 == null && (styleDef?.tblBorderless ?? false));

  final tblShd = tblPr?.childElements
      .where((e) => e.localName == 'shd')
      .firstOrNull;
  final defaultTableBg = tblShd != null
      ? _parseShadingHex(tblShd, ctx.styles.theme)
      : null;

  // Read grid columns for proportional widths
  final colWidths = <double>[];
  final tblGrid = table.childElements
      .where((e) => e.localName == 'tblGrid')
      .firstOrNull;
  if (tblGrid != null) {
    for (final col in tblGrid.childElements.where(
      (e) => e.localName == 'gridCol',
    )) {
      final w = double.tryParse(_attr(col, 'w') ?? '');
      if (w != null && w > 0) colWidths.add(w);
    }
  }

  final rows = <List<TableCell>>[];
  final extraImages = <ImageBlock>[];
  var header = false;

  // Track active vMerge anchors by grid column index: col -> (rowIndex, cellIndexInRow)
  final vMergeAnchors = <int, (int, int)>{};

  for (final row in table.childElements.where((e) => e.localName == 'tr')) {
    final rowIndex = rows.length;
    final trPr = row.childElements
        .where((e) => e.localName == 'trPr')
        .firstOrNull;
    final isTblHeader =
        trPr?.childElements.any((e) => e.localName == 'tblHeader') ?? false;
    if (rowIndex == 0 && isTblHeader) header = true;

    final cells = <TableCell>[];
    var gridCol = 0;

    for (final cell in row.childElements.where((e) => e.localName == 'tc')) {
      final tcPr = cell.childElements
          .where((e) => e.localName == 'tcPr')
          .firstOrNull;
      final gridSpan =
          int.tryParse(
            _attr(
                  tcPr?.childElements
                      .where((e) => e.localName == 'gridSpan')
                      .firstOrNull,
                  'val',
                ) ??
                '1',
          )?.clamp(1, 50) ??
          1;
      final vMergeEl = tcPr?.childElements
          .where((e) => e.localName == 'vMerge')
          .firstOrNull;

      if (vMergeEl != null) {
        final vVal = (_attr(vMergeEl, 'val') ?? 'continue').toLowerCase();
        if (vVal != 'restart') {
          // Vertical merge continuation: increment anchor rowspan & omit cell
          final anchor = vMergeAnchors[gridCol];
          if (anchor != null) {
            final (aRow, aCellIdx) = anchor;
            final prev = rows[aRow][aCellIdx];
            rows[aRow][aCellIdx] = TableCell(
              inlines: prev.inlines,
              colspan: prev.colspan,
              rowspan: prev.rowspan + 1,
              backgroundColorHex: prev.backgroundColorHex,
              borderColorHex: prev.borderColorHex,
              align: prev.align,
              headerCell: prev.headerCell,
              paragraphs: prev.paragraphs,
            );
          }
          gridCol += gridSpan;
          continue;
        }
      }

      final shdEl = tcPr?.childElements
          .where((e) => e.localName == 'shd')
          .firstOrNull;
      final cellBg =
          (shdEl != null ? _parseShadingHex(shdEl, ctx.styles.theme) : null) ??
          defaultTableBg;

      String? cellBorder;
      final tcBorders = tcPr?.childElements
          .where((e) => e.localName == 'tcBorders')
          .firstOrNull;
      if (tcBorders != null) {
        for (final side in tcBorders.childElements) {
          final val = (_attr(side, 'val') ?? '').toLowerCase();
          if (val.isNotEmpty && val != 'none' && val != 'nil') {
            cellBorder ??= _parseBorderColor(side, ctx.styles.theme);
          }
        }
      }

      // Parse all content inside the cell (paragraphs, nested tables, lists, images)
      final cellBlocks = <Block>[];
      _readContainerChildren(cell, ctx, cellBlocks);

      final cellParagraphs = <ParagraphBlock>[];
      for (final b in cellBlocks) {
        if (b is ParagraphBlock) {
          cellParagraphs.add(b);
        } else if (b is ListItemBlock) {
          final prefix = b.kind == ListKind.ordered ? '• ' : '• ';
          cellParagraphs.add(
            ParagraphBlock(inlines: [TextRun(prefix), ...b.inlines]),
          );
        } else if (b is QuoteBlock) {
          cellParagraphs.add(ParagraphBlock(inlines: b.inlines));
        } else if (b is CodeBlock) {
          cellParagraphs.add(
            ParagraphBlock(inlines: [TextRun(b.code, marks: const {Mark.code})]),
          );
        } else if (b is ImageBlock) {
          extraImages.add(b);
        } else if (b is TableBlock) {
          for (final nr in b.rows) {
            final rowInlines = <Inline>[];
            for (var i = 0; i < nr.length; i++) {
              if (i > 0) rowInlines.add(const TextRun(' | '));
              rowInlines.addAll(nr[i].inlines);
            }
            cellParagraphs.add(ParagraphBlock(inlines: mergeRuns(rowInlines)));
          }
        }
      }

      final flatInlines = <Inline>[];
      for (var i = 0; i < cellParagraphs.length; i++) {
        if (i > 0) flatInlines.add(const HardBreak());
        flatInlines.addAll(cellParagraphs[i].inlines);
      }

      final cellAlign = cellParagraphs.length == 1
          ? cellParagraphs.first.align
          : null;
      final cellIndex = cells.length;
      cells.add(
        TableCell(
          inlines: mergeRuns(flatInlines),
          colspan: gridSpan,
          rowspan: 1,
          backgroundColorHex: cellBg,
          borderColorHex: cellBorder,
          align: cellAlign,
          headerCell: isTblHeader,
          paragraphs: cellParagraphs.isEmpty ? null : cellParagraphs,
        ),
      );

      if (vMergeEl != null &&
          (_attr(vMergeEl, 'val') ?? '').toLowerCase() == 'restart') {
        for (var c = 0; c < gridSpan; c++) {
          vMergeAnchors[gridCol + c] = (rowIndex, cellIndex);
        }
      } else {
        for (var c = 0; c < gridSpan; c++) {
          vMergeAnchors.remove(gridCol + c);
        }
      }
      gridCol += gridSpan;
    }

    if (cells.isNotEmpty) rows.add(cells);
  }

  return [
    TableBlock(
      rows: rows,
      header: header,
      columnWidths: colWidths.isNotEmpty ? colWidths : null,
      borderColorHex: borderColor,
      borderless: borderless,
    ),
    ...extraImages,
  ];
}

// ---------------------------------------------------------------------------
// Rich OOXML Writer Helpers
// ---------------------------------------------------------------------------

String _paragraphXml(
  ParagraphBlock block, {
  bool quote = false,
  bool code = false,
  int indent = 0,
}) {
  final pPr = StringBuffer('<w:pPr>');
  if (block.level > 0) {
    pPr.write('<w:pStyle w:val="Heading${block.level.clamp(1, 3)}"/>');
  } else if (block.styleId != null && block.styleId!.trim().isNotEmpty) {
    pPr.write('<w:pStyle w:val="${_xml(block.styleId!.trim())}"/>');
  }
  if (block.align != null) {
    final jc = switch (block.align) {
      'center' => 'center',
      'right' => 'right',
      'justify' => 'both',
      'left' => 'left',
      _ => null,
    };
    if (jc != null) pPr.write('<w:jc w:val="$jc"/>');
  }
  if (block.spaceBeforePt != null || block.spaceAfterPt != null) {
    final attrs = <String>[];
    if (block.spaceBeforePt != null && block.spaceBeforePt! > 0) {
      attrs.add('w:before="${(block.spaceBeforePt! * 20).round()}"');
    }
    if (block.spaceAfterPt != null && block.spaceAfterPt! >= 0) {
      attrs.add('w:after="${(block.spaceAfterPt! * 20).round()}"');
    }
    if (attrs.isNotEmpty) pPr.write('<w:spacing ${attrs.join(' ')}/>');
  }
  if (quote || indent > 0 || (block.firstLineIndentEm != null && block.firstLineIndentEm! > 0)) {
    final indAttrs = <String>[];
    if (quote || indent > 0) {
      final left = 720 * ((quote ? 1 : 0) + indent);
      indAttrs.add('w:left="$left"');
    }
    if (block.firstLineIndentEm != null && block.firstLineIndentEm! > 0) {
      indAttrs.add('w:firstLine="${(block.firstLineIndentEm! * 240).round()}"');
    }
    pPr.write('<w:ind ${indAttrs.join(' ')}/>');
  }
  final borderHex = normalizeHexColor(block.borderColorHex)?.substring(1);
  if (borderHex != null) {
    pPr.write('<w:pBdr>');
    if (block.borderLeftOnly) {
      pPr.write(
        '<w:left w:val="single" w:sz="18" w:space="6" w:color="$borderHex"/>',
      );
    } else {
      for (final edge in ['top', 'left', 'bottom', 'right']) {
        pPr.write(
          '<w:$edge w:val="single" w:sz="6" w:space="4" w:color="$borderHex"/>',
        );
      }
    }
    pPr.write('</w:pBdr>');
  }
  final bgHex = normalizeHexColor(block.backgroundColorHex)?.substring(1);
  if (bgHex != null) {
    pPr.write('<w:shd w:val="clear" w:color="auto" w:fill="$bgHex"/>');
  } else if (code) {
    pPr.write('<w:shd w:val="clear" w:color="auto" w:fill="F4F5F7"/>');
  }
  pPr.write('</w:pPr>');
  return '<w:p>$pPr${_runsXml(block.inlines, code: code)}</w:p>';
}

String _listParagraph(ListItemBlock item, int numId) {
  final left = 720 * (item.indent + 1);
  const hanging = 360;
  return '<w:p><w:pPr><w:numPr><w:ilvl w:val="${item.indent}"/><w:numId w:val="$numId"/></w:numPr><w:ind w:left="$left" w:hanging="$hanging"/></w:pPr>${_runsXml(item.inlines)}</w:p>';
}

String _runsXml(List<Inline> inlines, {bool code = false}) {
  final out = StringBuffer();
  for (final inline in mergeRuns(inlines)) {
    if (inline is HardBreak) {
      out.write('<w:r><w:br/></w:r>');
      continue;
    }
    final run = inline as TextRun;
    if (run.link != null && run.link!.isNotEmpty) {
      final token = _linkTokens[run.link!] ?? 'LNK0';
      out.write(
        '<w:hyperlink r:id="__${token}__">${_runBody(run, code: code, link: true)}</w:hyperlink>',
      );
    } else {
      out.write(_runBody(run, code: code));
    }
  }
  return out.toString();
}

(String, String) _splitFontNames(String fontFamily) {
  final parts = fontFamily
      .split(',')
      .map((s) => s.trim().replaceAll('"', '').replaceAll("'", ''))
      .where((s) => s.isNotEmpty)
      .toList();
  if (parts.isEmpty) return ('Calibri', '微软雅黑');
  if (parts.length == 1) return (parts.first, parts.first);
  String? latin;
  String? eastAsia;
  final cjk = RegExp(r'[\u4e00-\u9fff]');
  for (final p in parts) {
    if (cjk.hasMatch(p)) {
      eastAsia ??= p;
    } else {
      latin ??= p;
    }
  }
  return (latin ?? parts.first, eastAsia ?? parts.last);
}

String? _semanticTextHex(String? name) => switch (name) {
  'red' => 'E11D48',
  'orange' => 'D97706',
  'green' => '059669',
  'blue' => '2563EB',
  'purple' => '7C3AED',
  'gray' => '64748B',
  _ => null,
};

String? _semanticHighlightHex(String? name) => switch (name) {
  'yellow' => 'FEF08A',
  'green' => 'BBF7D0',
  'blue' => 'BAE6FD',
  'pink' => 'FBCFE8',
  _ => null,
};

String _runBody(TextRun run, {bool code = false, bool link = false}) {
  final rPr = StringBuffer('<w:rPr>');
  if (code || run.marks.contains(Mark.code)) {
    rPr.write(
      '<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:eastAsia="微软雅黑" w:cs="Consolas"/>',
    );
  } else if (run.fontFamily != null && run.fontFamily!.trim().isNotEmpty) {
    final (latin, eastAsia) = _splitFontNames(run.fontFamily!);
    rPr.write(
      '<w:rFonts w:ascii="${_xml(latin)}" w:hAnsi="${_xml(latin)}" w:eastAsia="${_xml(eastAsia)}" w:cs="${_xml(latin)}"/>',
    );
  }
  if (run.marks.contains(Mark.bold)) rPr.write('<w:b/><w:bCs/>');
  if (run.marks.contains(Mark.italic)) rPr.write('<w:i/><w:iCs/>');
  if (run.marks.contains(Mark.underline) || link) {
    rPr.write('<w:u w:val="single"/>');
  }
  if (run.marks.contains(Mark.strike)) rPr.write('<w:strike/>');

  final colorHex =
      normalizeHexColor(run.textColorHex)?.substring(1) ??
      _semanticTextHex(run.color) ??
      (link ? '0563C1' : null);
  if (colorHex != null) {
    rPr.write('<w:color w:val="$colorHex"/>');
  }

  final bgHex =
      normalizeHexColor(run.backgroundColorHex)?.substring(1) ??
      _semanticHighlightHex(run.highlight);
  if (bgHex != null) {
    rPr.write('<w:shd w:val="clear" w:color="auto" w:fill="$bgHex"/>');
  }

  if (run.fontSize != null && run.fontSize! >= 6 && run.fontSize! <= 120) {
    final halfPt = (run.fontSize! * 2).round();
    rPr.write('<w:sz w:val="$halfPt"/><w:szCs w:val="$halfPt"/>');
  }
  rPr.write('</w:rPr>');
  return '<w:r>$rPr<w:t xml:space="preserve">${_xml(run.text)}</w:t></w:r>';
}

String _imageParagraph(String target, Uint8List bytes, {double? widthPx}) {
  final size = _imageSize(bytes);
  final naturalW = size.$1 <= 0 ? 400 : size.$1;
  final naturalH = size.$2 <= 0 ? 300 : size.$2;
  final targetW = widthPx != null && widthPx > 24
      ? widthPx.round().clamp(48, 560)
      : (naturalW > 540 ? 540 : naturalW);
  final targetH = (naturalH * (targetW / naturalW)).round().clamp(24, 1400);
  final cx = targetW * 9525;
  final cy = targetH * 9525;
  return '''
<w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">
<wp:extent cx="$cx" cy="$cy"/><wp:effectExtent l="0" t="0" r="0" b="0"/>
<wp:docPr id="1" name="$target"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>
<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>
<pic:nvPicPr><pic:cNvPr id="0" name="$target"/><pic:cNvPicPr/></pic:nvPicPr>
<pic:blipFill><a:blip r:embed="__IMG__$target"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
''';
}

String _materialize(String xml, Map<String, String> relIds) {
  return xml
      .replaceAllMapped(RegExp(r'__IMG__(media/[^"<]+)'), (match) {
        return relIds[match.group(1)] ?? 'rId1';
      })
      .replaceAllMapped(
        RegExp(r'__LNK\d+__'),
        (match) => relIds[match.group(0)!] ?? 'rId1',
      );
}

String _tableXml(TableBlock table) {
  if (table.rows.isEmpty) return '';

  // Compute logical grid column count taking colspan & rowspan into account.
  final occupied = <int, Set<int>>{};
  var maxCols = 0;
  for (var r = 0; r < table.rows.length; r++) {
    var c = 0;
    for (final cell in table.rows[r]) {
      while (occupied[r]?.contains(c) == true) {
        c++;
      }
      final cs = cell.colspan.clamp(1, 50);
      final rs = cell.rowspan.clamp(1, 200);
      for (var dr = 0; dr < rs; dr++) {
        for (var dc = 0; dc < cs; dc++) {
          (occupied[r + dr] ??= <int>{}).add(c + dc);
        }
      }
      c += cs;
      if (c > maxCols) maxCols = c;
    }
    if ((occupied[r]?.length ?? 0) > maxCols) {
      maxCols = occupied[r]!.length;
    }
  }
  final totalCols = maxCols == 0 ? 1 : maxCols;
  const totalWidth = 9000;
  final colDxa = <int>[];
  if (table.columnWidths != null && table.columnWidths!.length == totalCols) {
    final sum = table.columnWidths!.fold<double>(0, (a, b) => a + b);
    if (sum > 0) {
      for (final w in table.columnWidths!) {
        colDxa.add((w / sum * totalWidth).round().clamp(360, totalWidth));
      }
    }
  }
  while (colDxa.length < totalCols) {
    colDxa.add((totalWidth / totalCols).floor());
  }

  final borderColor = normalizeHexColor(table.borderColorHex)?.substring(1) ?? 'D0D4DE';
  final out = StringBuffer(
    '<w:tbl><w:tblPr><w:tblW w:w="$totalWidth" w:type="dxa"/><w:tblBorders>',
  );
  for (final edge in ['top', 'left', 'bottom', 'right', 'insideH', 'insideV']) {
    if (table.borderless) {
      out.write('<w:$edge w:val="none" w:sz="0" w:space="0" w:color="auto"/>');
    } else {
      out.write(
        '<w:$edge w:val="single" w:sz="4" w:space="0" w:color="$borderColor"/>',
      );
    }
  }
  out.write('</w:tblBorders></w:tblPr><w:tblGrid>');
  for (var i = 0; i < totalCols; i++) {
    out.write('<w:gridCol w:w="${colDxa[i]}"/>');
  }
  out.write('</w:tblGrid>');

  // Track active vMerge continuations: col -> (remainingRows, colspan, bgHex, borderHex)
  final vCarry = <int, (int, int, String?, String?)>{};

  for (var r = 0; r < table.rows.length; r++) {
    out.write('<w:tr>');
    final row = table.rows[r];
    if ((table.header && r == 0) || (row.isNotEmpty && row.every((c) => c.headerCell))) {
      out.write('<w:trPr><w:tblHeader/></w:trPr>');
    }

    var cellCursor = 0;
    var gridCol = 0;
    while (gridCol < totalCols) {
      final carry = vCarry[gridCol];
      if (carry != null && carry.$1 > 0) {
        final (rem, span, bg, bdr) = carry;
        final wSum = _sumCols(colDxa, gridCol, span);
        out.write('<w:tc><w:tcPr><w:tcW w:w="$wSum" w:type="dxa"/>');
        if (span > 1) out.write('<w:gridSpan w:val="$span"/>');
        out.write('<w:vMerge/>');
        if (bg != null) {
          out.write('<w:shd w:val="clear" w:color="auto" w:fill="$bg"/>');
        }
        if (bdr != null && !table.borderless) {
          out.write(_tcBordersXml(bdr));
        }
        out.write('</w:tcPr><w:p/></w:tc>');
        if (rem - 1 > 0) {
          vCarry[gridCol] = (rem - 1, span, bg, bdr);
        } else {
          vCarry.remove(gridCol);
        }
        gridCol += span;
        continue;
      }

      final cell = cellCursor < row.length ? row[cellCursor++] : const TableCell();
      final span = cell.colspan.clamp(1, totalCols - gridCol);
      final wSum = _sumCols(colDxa, gridCol, span);
      final bgHex = normalizeHexColor(cell.backgroundColorHex)?.substring(1);
      final bdrHex = normalizeHexColor(cell.borderColorHex)?.substring(1);

      out.write('<w:tc><w:tcPr><w:tcW w:w="$wSum" w:type="dxa"/>');
      if (span > 1) out.write('<w:gridSpan w:val="$span"/>');
      if (cell.rowspan > 1) {
        out.write('<w:vMerge w:val="restart"/>');
        vCarry[gridCol] = (cell.rowspan - 1, span, bgHex, bdrHex);
      }
      if (bgHex != null) {
        out.write('<w:shd w:val="clear" w:color="auto" w:fill="$bgHex"/>');
      }
      if (bdrHex != null && !table.borderless) {
        out.write(_tcBordersXml(bdrHex));
      }
      out.write('</w:tcPr>');

      final paragraphs = cell.effectiveParagraphs;
      for (final p in paragraphs) {
        out.write(_paragraphXml(p));
      }
      out.write('</w:tc>');
      gridCol += span;
    }
    out.write('</w:tr>');
  }
  out.write('</w:tbl>');
  return out.toString();
}

int _sumCols(List<int> colDxa, int start, int span) {
  var sum = 0;
  for (var i = start; i < start + span && i < colDxa.length; i++) {
    sum += colDxa[i];
  }
  return sum > 0 ? sum : 1800;
}

String _tcBordersXml(String hex) {
  final out = StringBuffer('<w:tcBorders>');
  for (final edge in ['top', 'left', 'bottom', 'right']) {
    out.write('<w:$edge w:val="single" w:sz="4" w:space="0" w:color="$hex"/>');
  }
  out.write('</w:tcBorders>');
  return out.toString();
}

Set<String> _linksIn(List<Block> blocks) {
  final links = <String>{};
  void take(List<Inline> inlines) {
    for (final inline in inlines) {
      if (inline is TextRun && inline.link != null && inline.link!.isNotEmpty) {
        links.add(inline.link!);
      }
    }
  }

  for (final block in blocks) {
    if (block is ParagraphBlock) take(block.inlines);
    if (block is ListItemBlock) take(block.inlines);
    if (block is QuoteBlock) take(block.inlines);
    if (block is TableBlock) {
      for (final row in block.rows) {
        for (final cell in row) {
          for (final p in cell.effectiveParagraphs) {
            take(p.inlines);
          }
        }
      }
    }
  }
  return links;
}

String _numberingXml() {
  String level(int index, String format, String text) {
    final left = 720 * (index + 1);
    return '''
<w:lvl w:ilvl="$index"><w:start w:val="1"/><w:numFmt w:val="$format"/><w:lvlText w:val="$text"/><w:lvlJc w:val="left"/>
<w:pPr><w:ind w:left="$left" w:hanging="360"/></w:pPr></w:lvl>
''';
  }

  final decimal = StringBuffer();
  final bullet = StringBuffer();
  for (var i = 0; i < 6; i++) {
    decimal.write(level(i, 'decimal', '%${i + 1}.'));
    bullet.write(level(i, 'bullet', '•'));
  }
  final nums = StringBuffer();
  for (var id = 1; id <= 64; id++) {
    final abs = id.isOdd ? 0 : 1;
    nums.write('<w:num w:numId="$id"><w:abstractNumId w:val="$abs"/></w:num>');
  }
  return '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
<w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>$decimal</w:abstractNum>
<w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/>$bullet</w:abstractNum>
$nums
</w:numbering>
''';
}

const _stylesXml = '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/>
<w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="微软雅黑"/><w:sz w:val="24"/><w:szCs w:val="24"/><w:lang w:eastAsia="zh-CN"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/>
<w:pPr><w:outlineLvl w:val="0"/><w:spacing w:before="360" w:after="120"/></w:pPr><w:rPr><w:b/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/>
<w:pPr><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/><w:szCs w:val="32"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/>
<w:pPr><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:sz w:val="28"/><w:szCs w:val="28"/></w:rPr></w:style>
<w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
</w:styles>
''';

class _Rel {
  const _Rel(this.type, this.target);
  final String type;
  final String target;
}

String? _attr(XmlElement? element, String name) {
  if (element == null) return null;
  for (final attribute in element.attributes) {
    if (attribute.localName == name) return attribute.value;
  }
  return null;
}

String _xml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _imageExt(Uint8List bytes) {
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50) return 'png';
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) return 'jpeg';
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    return 'gif';
  }
  if (bytes.length >= 12 && bytes[8] == 0x57 && bytes[9] == 0x45) return 'webp';
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) return 'bmp';
  return 'png';
}

(int, int) _imageSize(Uint8List bytes) {
  if (bytes.length > 24 && bytes[0] == 0x89) {
    final data = ByteData.sublistView(bytes);
    return (data.getUint32(16), data.getUint32(20));
  }
  if (bytes.length > 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var offset = 2;
    while (offset + 8 < bytes.length) {
      if (bytes[offset] != 0xFF) break;
      final marker = bytes[offset + 1];
      final length = (bytes[offset + 2] << 8) + bytes[offset + 3];
      if (marker == 0xC0 || marker == 0xC2) {
        final height = (bytes[offset + 5] << 8) + bytes[offset + 6];
        final width = (bytes[offset + 7] << 8) + bytes[offset + 8];
        return (width, height);
      }
      offset += 2 + length;
    }
  }
  if (bytes.length > 10 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    final w = bytes[6] | (bytes[7] << 8);
    final h = bytes[8] | (bytes[9] << 8);
    if (w > 0 && h > 0) return (w, h);
  }
  return (400, 300);
}
