import 'dart:convert';

import 'package:archive/archive.dart';

/// 极简 .xlsx 写出（共享字符串、自动换行、冻结首行、列宽）。够导出对比表用，不依赖第三方表格库。

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');

String _col(int i) {
  var n = i + 1;
  var s = '';
  while (n > 0) {
    final r = (n - 1) % 26;
    s = String.fromCharCode(65 + r) + s;
    n = (n - 1) ~/ 26;
  }
  return s;
}

class Sheet {
  Sheet(this.name, this.header, this.rows, {this.widths = const {}});

  final String name;
  final List<String> header;
  final List<List<Object?>> rows;
  final Map<int, double> widths;
}

List<int> buildXlsx(List<Sheet> sheets) {
  final strings = <String>[];
  final index = <String, int>{};
  int si(String s) => index.putIfAbsent(s, () {
    strings.add(s);
    return strings.length - 1;
  });

  final arc = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    arc.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  final names = <String>[];
  for (var k = 0; k < sheets.length; k++) {
    final sh = sheets[k];
    var name = sh.name.replaceAll(RegExp(r'[\[\]:*?/\\]'), ' ');
    if (name.length > 31) name = name.substring(0, 31);
    names.add(name.isEmpty ? 'Sheet${k + 1}' : name);
    final rows = StringBuffer();
    final all = [sh.header.cast<Object?>(), ...sh.rows];
    for (var r = 0; r < all.length; r++) {
      rows.write('<row r="${r + 1}">');
      for (var c = 0; c < all[r].length; c++) {
        final v = all[r][c];
        final ref = '${_col(c)}${r + 1}';
        final style = r == 0 ? ' s="1"' : ' s="2"';
        if (v == null || (v is String && v.isEmpty)) continue;
        if (v is num) {
          rows.write('<c r="$ref"$style><v>$v</v></c>');
        } else {
          final s = '$v';
          rows.write('<c r="$ref" t="s"$style><v>${si(s.length > 32000 ? s.substring(0, 32000) : s)}</v></c>');
        }
      }
      rows.write('</row>');
    }
    final cols = StringBuffer('<cols>');
    for (var c = 0; c < sh.header.length; c++) {
      final w = sh.widths[c] ?? 24;
      cols.write('<col min="${c + 1}" max="${c + 1}" width="$w" customWidth="1"/>');
    }
    cols.write('</cols>');
    add(
      'xl/worksheets/sheet${k + 1}.xml',
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
          '$cols<sheetData>$rows</sheetData></worksheet>',
    );
  }
  add(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>'
        '${[for (var k = 0; k < sheets.length; k++) '<Override PartName="/xl/worksheets/sheet${k + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'].join()}'
        '</Types>',
  );
  add(
    '_rels/.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>',
  );
  add(
    'xl/workbook.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets>${[for (var k = 0; k < sheets.length; k++) '<sheet name="${_esc(names[k])}" sheetId="${k + 1}" r:id="rId${k + 1}"/>'].join()}</sheets></workbook>',
  );
  add(
    'xl/_rels/workbook.xml.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '${[for (var k = 0; k < sheets.length; k++) '<Relationship Id="rId${k + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${k + 1}.xml"/>'].join()}'
        '<Relationship Id="rId${sheets.length + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '<Relationship Id="rId${sheets.length + 2}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>'
        '</Relationships>',
  );
  add(
    'xl/styles.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<fonts count="2"><font><sz val="10.5"/><name val="Microsoft YaHei"/></font><font><b/><sz val="10.5"/><name val="Microsoft YaHei"/></font></fonts>'
        '<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>'
        '<fill><patternFill patternType="solid"><fgColor rgb="FFDCE7F8"/><bgColor indexed="64"/></patternFill></fill></fills>'
        '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
        '<cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
        '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>'
        '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf></cellXfs>'
        '</styleSheet>',
  );
  add(
    'xl/sharedStrings.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="${strings.length}" uniqueCount="${strings.length}">'
        '${[for (final s in strings) '<si><t xml:space="preserve">${_esc(s)}</t></si>'].join()}</sst>',
  );
  return ZipEncoder().encode(arc);
}
