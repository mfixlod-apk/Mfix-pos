import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:printing/printing.dart';
import 'package:z92_pos_printer_flutter_sdk/z92_pos_printer_flutter_sdk.dart';

const int bridgePort = 4010;
const int printerWidthDots = 384; // 58mm Z92 thermal head
const int maxPdfBytes = 12 * 1024 * 1024;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MfixPrintApp());
}

class MfixPrintApp extends StatefulWidget {
  const MfixPrintApp({super.key});
  @override
  State<MfixPrintApp> createState() => _MfixPrintAppState();
}

class _MfixPrintAppState extends State<MfixPrintApp> {
  HttpServer? _server;
  bool _starting = false;
  bool _printing = false;
  String _status = 'השירות עדיין לא הופעל';
  String _lastJob = 'אין עבודות הדפסה עדיין';
  final PrinterPosSystem _printer = PrinterPosSystem();

  @override
  void initState() {
    super.initState();
    _startServer();
  }

  @override
  void dispose() {
    _server?.close(force: true);
    super.dispose();
  }

  Future<void> _startServer() async {
    if (_server != null || _starting) return;
    setState(() {
      _starting = true;
      _status = 'מפעיל שירות מקומי…';
    });
    try {
      // Loopback only: other devices on Wi-Fi cannot access the print endpoint.
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, bridgePort,
          shared: true);
      _server!.listen(_handleRequest, onError: (Object e) {
        if (mounted) setState(() => _status = 'שגיאת שרת: $e');
      });
      if (mounted) setState(() => _status = 'מוכן לקבלת הדפסות ב-127.0.0.1:$bridgePort');
    } catch (e) {
      if (mounted) setState(() => _status = 'לא ניתן להפעיל שרת: $e');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    request.response.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Methods', 'POST, OPTIONS, GET')
      ..set('Access-Control-Allow-Headers', 'Content-Type')
      ..set('Cache-Control', 'no-store');
    if (request.method == 'OPTIONS') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }
    if (request.uri.path == '/health' && request.method == 'GET') {
      await _json(request.response, 200, {
        'ok': true,
        'service': 'MFIX Z92 Print Bridge',
        'printer': 'ZCS SmartPos',
        'paperWidthMm': 58,
        'port': bridgePort,
      });
      return;
    }
    if (request.uri.path != '/print' || request.method != 'POST') {
      await _json(request.response, 404, {'ok': false, 'error': 'כתובת לא קיימת'});
      return;
    }
    if (_printing) {
      await _json(request.response, 409, {'ok': false, 'error': 'המדפסת עסוקה. נסה שוב לאחר סיום ההדפסה.'});
      return;
    }
    _printing = true;
    if (mounted) setState(() => _status = 'מתקבלת חשבונית…');
    try {
      final bodyBytes = await request.fold<List<int>>(
          <int>[], (all, chunk) => all..addAll(chunk));
      if (bodyBytes.length > 18 * 1024 * 1024) {
        throw const FormatException('הבקשה גדולה מדי');
      }
      final body = jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
      final encoded = (body['pdfBase64'] ?? '').toString();
      if (encoded.isEmpty) throw const FormatException('לא התקבל PDF');
      final pdf = base64Decode(encoded);
      if (pdf.length < 100 || pdf.length > maxPdfBytes) {
        throw const FormatException('גודל קובץ PDF אינו נתמך (מקסימום 12MB)');
      }
      if (String.fromCharCodes(pdf.take(4)) != '%PDF') {
        throw const FormatException('הקובץ שהתקבל אינו PDF תקין');
      }
      if (mounted) setState(() => _status = 'ממיר את החשבונית לרוחב 58 מ״מ…');

      final commands = <PrintCommand>[];
      var pageCount = 0;
      await for (final raster in Printing.raster(Uint8List.fromList(pdf), dpi: 203)) {
        pageCount++;
        if (pageCount > 30) throw const FormatException('החשבונית ארוכה מדי: מעל 30 עמודים');
        final png = await raster.toPng();
        final decoded = img.decodeImage(png);
        if (decoded == null) throw const FormatException('לא ניתן לפענח עמוד PDF');
        final scaled = img.copyResize(decoded, width: printerWidthDots,
            interpolation: img.Interpolation.average);

        // Yesh Invoice often returns an A4-sized PDF with the actual receipt
        // content only near the top. Trim trailing white rows AFTER scaling.
        // Keep a small bottom margin so the final text/barcode is never clipped.
        final trimmed = _trimTrailingWhiteRows(scaled, bottomMarginDots: 20);
        final outPng = Uint8List.fromList(img.encodePng(trimmed));
        commands.add(PrintCommand.image(pathImage: outPng));
      }
      if (commands.isEmpty) throw const FormatException('לא נמצאו עמודים להדפסה');
      if (mounted) setState(() => _status = 'שולח $pageCount עמודים למדפסת המובנית…');

      final result = await _printer.printBatch(commands: commands);
      if (result != true) {
        throw StateError('ה-SDK לא אישר את ההדפסה. בדוק נייר, מכסה ומדפסת.');
      }
      _lastJob = '${DateTime.now()} · $pageCount עמודים';
      if (mounted) setState(() => _status = 'ה-SDK אישר שליחת $pageCount עמודים למדפסת');
      await _json(request.response, 200, {
        'ok': true,
        'pages': pageCount,
        'paperWidthMm': 58,
        'printerWidthDots': printerWidthDots,
        'message': 'ה-SDK אישר את פקודת ההדפסה',
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'ההדפסה נכשלה: $e');
      await _json(request.response, 500, {'ok': false, 'error': e.toString()});
    } finally {
      _printing = false;
    }
  }

  /// Removes only the blank area at the BOTTOM of a rendered PDF page.
  /// Scans all columns so barcodes, logos and content near either edge remain.
  /// Pixels darker than near-white (RGB channel below 245) count as content.
  /// A 20-dot safety margin is retained after the last content row.
  img.Image _trimTrailingWhiteRows(img.Image source, {int bottomMarginDots = 20}) {
    var lastContentRow = -1;
    for (var y = source.height - 1; y >= 0; y--) {
      var rowHasContent = false;
      for (var x = 0; x < source.width; x++) {
        final pixel = source.getPixel(x, y);
        if (pixel.r.toInt() < 245 ||
            pixel.g.toInt() < 245 ||
            pixel.b.toInt() < 245) {
          rowHasContent = true;
          break;
        }
      }
      if (rowHasContent) {
        lastContentRow = y;
        break;
      }
    }

    // If the page is genuinely blank or the scan finds no content, preserve it.
    if (lastContentRow < 0) return source;

    final targetHeight = (lastContentRow + 1 + bottomMarginDots)
        .clamp(1, source.height)
        .toInt();
    if (targetHeight >= source.height) return source;

    return img.copyCrop(
      source,
      x: 0,
      y: 0,
      width: source.width,
      height: targetHeight,
    );
  }

  Future<void> _json(HttpResponse response, int status, Map<String, Object?> data) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(data));
    await response.close();
  }

  Future<void> _testPrint() async {
    if (_printing) return;
    setState(() {
      _printing = true;
      _status = 'מדפיס בדיקת Z92…';
    });
    try {
      final result = await _printer.printBatch(commands: [
        PrintCommand.text(text: 'MFIX Z92 TEST', isBold: true, fontSize: 26),
        PrintCommand.text(text: 'BUILT-IN 58mm PRINTER', fontSize: 18),
        PrintCommand.line(fontSize: 12),
        PrintCommand.text(text: 'Printer SDK connection OK', fontSize: 16),
        PrintCommand.space(space: 3),
      ]);
      setState(() => _status = result == true
          ? 'בדיקת ההדפסה נשלחה בהצלחה'
          : 'בדיקת ההדפסה נכשלה. בדוק את המדפסת.');
    } catch (e) {
      setState(() => _status = 'שגיאת SDK: $e');
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'MFIX Z92 Print Bridge',
      theme: ThemeData(colorSchemeSeed: const Color(0xff075bdf), useMaterial3: true),
      home: Scaffold(
        appBar: AppBar(title: const Text('MFIX Z92 Print Bridge')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.print, size: 64),
              const SizedBox(height: 12),
              const Text('מדפסת מובנית · ZCS Z92 · 58 מ״מ',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 20),
              Card(child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('מצב השירות', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text(_status),
                  const SizedBox(height: 8),
                  const Text('כתובת מקומית: http://127.0.0.1:4010/print'),
                  const Text('השרת נגיש רק מהמכשיר עצמו.'),
                ]),
              )),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _printing ? null : _testPrint,
                icon: const Icon(Icons.receipt_long),
                label: const Text('הדפס קבלת בדיקה'),
              ),
              const SizedBox(height: 16),
              Text('אחרון: $_lastJob'),
              const Spacer(),
              const Text(
                'השאר את האפליקציה פתוחה בזמן בדיקת התוסף. '
                'בשלב זה השירות פועל כל עוד האפליקציה פעילה.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
