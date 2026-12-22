import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'scan_service.dart';

/// Persistent Windows WinRT OCR worker process so consecutive scanned PDF
/// pages skip the ~800ms PowerShell cold-start overhead while automatically
/// shutting down after idle periods.
class _WindowsOcrWorker {
  Process? _process;
  Directory? _tempDir;
  StreamSubscription<String>? _stdoutSub;
  Completer<String>? _pendingLine;
  Future<void> _serialQueue = Future.value();
  Timer? _idleTimer;
  var _disposing = false;

  Future<OcrText> recognize(String imagePath) {
    final result = Completer<OcrText>();
    _serialQueue = _serialQueue.then((_) async {
      try {
        final value = await _recognizeInternal(imagePath);
        result.complete(value);
      } catch (e, st) {
        result.completeError(e, st);
      }
    });
    return result.future;
  }

  Future<OcrText> _recognizeInternal(String imagePath) async {
    _idleTimer?.cancel();
    try {
      await _ensureStarted();
      final completer = Completer<String>();
      _pendingLine = completer;
      final req = jsonEncode({'path': imagePath});
      _process!.stdin.writeln(req);
      await _process!.stdin.flush();
      final line = await completer.future.timeout(const Duration(seconds: 16));
      _pendingLine = null;
      if (line != '__RESULT__') {
        throw StateError('Windows OCR worker returned an invalid response.');
      }
      // The Windows child-process pipe only carries the acknowledgement.
      // Per-word OCR payloads can be larger than the pipe's buffering.
      final response = File('${_tempDir!.path}/response.json');
      final value = _parseWindowsOcrJson(await response.readAsString());
      await response.delete();
      _resetIdleTimer();
      return value;
    } on TimeoutException {
      await shutdown();
      throw StateError("Local OCR timed out. Crop the image and retry.");
    } catch (e) {
      await shutdown();
      rethrow;
    }
  }

  Future<void> _ensureStarted() async {
    if (_process != null && !_disposing) return;
    _disposing = false;
    final temp = await Directory.systemTemp.createTemp('recording-ocr-worker-');
    final script = File('${temp.path}/worker.ps1');
    await script.writeAsBytes([
      0xef,
      0xbb,
      0xbf,
      ...utf8.encode(_windowsPersistentOcrScript),
    ], flush: true);
    final proc = await Process.start('powershell.exe', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
    ]);
    _tempDir = temp;
    _process = proc;
    // Drain stderr silently so buffer never blocks.
    unawaited(proc.stderr.drain<void>().catchError((Object _) {}));
    final ready = Completer<void>();
    _stdoutSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            final trimmed = line.trim();
            if (trimmed.isEmpty) return;
            if (!ready.isCompleted) {
              if (trimmed == '__READY__') {
                ready.complete();
              } else if (trimmed.startsWith('__ERR__:')) {
                ready.completeError(StateError(trimmed.substring(8)));
              }
              return;
            }
            final pending = _pendingLine;
            if (pending != null && !pending.isCompleted) {
              pending.complete(trimmed);
            }
          },
          onError: (Object err, StackTrace st) {
            if (!ready.isCompleted) {
              ready.completeError(err, st);
            }
            final pending = _pendingLine;
            if (pending != null && !pending.isCompleted) {
              pending.completeError(err, st);
            }
          },
          onDone: () {
            if (!ready.isCompleted) {
              ready.completeError(
                StateError('Windows OCR worker exited prematurely.'),
              );
            }
            final pending = _pendingLine;
            if (pending != null && !pending.isCompleted) {
              pending.completeError(
                StateError('Windows OCR worker connection closed.'),
              );
            }
            _process = null;
          },
        );
    try {
      await ready.future.timeout(const Duration(seconds: 20));
    } catch (_) {
      await shutdown();
      rethrow;
    }
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(seconds: 90), () {
      unawaited(shutdown());
    });
  }

  Future<void> shutdown() async {
    _disposing = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    final pending = _pendingLine;
    _pendingLine = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('Windows OCR worker shut down.'));
    }
    await _stdoutSub?.cancel();
    _stdoutSub = null;
    final proc = _process;
    _process = null;
    if (proc != null) {
      try {
        proc.stdin.writeln('{"quit":true}');
        await proc.stdin.flush();
      } catch (_) {}
      try {
        proc.kill();
      } catch (_) {}
    }
    final temp = _tempDir;
    _tempDir = null;
    if (temp != null) {
      try {
        if (await temp.exists()) await temp.delete(recursive: true);
      } catch (_) {}
    }
    _disposing = false;
  }
}

final _windowsOcrWorker = _WindowsOcrWorker();

OcrText _parseWindowsOcrJson(String rawJson) {
  final value = jsonDecode(rawJson.trim()) as Map<String, dynamic>;
  if (value['error'] is String && (value['error'] as String).isNotEmpty) {
    throw StateError(
      "Windows local OCR is unavailable. Install Chinese or English optical character recognition in system Language and Region settings, then retry.",
    );
  }
  final rawLines = value['lines'];
  final lines = <OcrLineBox>[
    if (rawLines is List)
      for (final item in rawLines) ?OcrLineBox.fromJson(item),
  ];
  return OcrText(
    value['text'] as String? ?? '',
    "Windows Local OCR",
    notice: value['notice'] as String? ?? '',
    lines: lines,
  );
}

/// Windows inbox OCR. Uses installed language packs; never downloads or uploads images.
/// Prefers the persistent WinRT session for fast multi-page PDF OCR, falling back
/// to a one-shot process if needed.
Future<OcrText> recognizeWindows(String imagePath) async {
  try {
    return await _windowsOcrWorker.recognize(imagePath);
  } catch (_) {
    // Fallback to one-shot process for resilience.
  }
  final temp = await Directory.systemTemp.createTemp('recording-ocr-');
  Process? process;
  try {
    final script = File('${temp.path}/recognize.ps1');
    await script.writeAsBytes([
      0xef,
      0xbb,
      0xbf,
      ...utf8.encode(windowsOcrScript),
    ], flush: true);
    process = await Process.start('powershell.exe', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      '-ImagePath',
      imagePath,
    ]);
    final output = utf8.decoder.bind(process.stdout).join();
    final error = utf8.decoder.bind(process.stderr).join();
    final code = await process.exitCode.timeout(const Duration(seconds: 45));
    final text = await output;
    await error; // Drain diagnostics without exposing local file paths in UI/logs.
    if (code != 0) {
      throw StateError(
        "Windows local OCR is unavailable. Install Chinese or English optical character recognition in system Language and Region settings, then retry.",
      );
    }
    return _parseWindowsOcrJson(text);
  } on TimeoutException {
    process?.kill(); // Only the helper created by this operation.
    throw StateError("Local OCR timed out. Crop the image and retry.");
  } finally {
    if (await temp.exists()) await temp.delete(recursive: true);
  }
}

/// Batch offline OCR on Windows inside a single WinRT session so 20–60 video
/// keyframes finish in ~1–3 seconds instead of spawning PowerShell per frame.
/// Automatically prefers the English recognizer on Latin-only frames so spaces
/// between English words (e.g. BBC vocabulary cards) are cleanly preserved.
Future<Map<String, String>> recognizeWindowsBatch(
  List<String> imagePaths, {
  bool Function()? isCancelled,
}) async {
  if (imagePaths.isEmpty) return const {};
  final temp = await Directory.systemTemp.createTemp('recording-ocr-batch-');
  Process? process;
  try {
    final manifest = File('${temp.path}/paths.json');
    await manifest.writeAsString(
      jsonEncode({'paths': imagePaths}),
      flush: true,
    );
    final script = File('${temp.path}/recognize_batch.ps1');
    await script.writeAsBytes([
      0xef,
      0xbb,
      0xbf,
      ...utf8.encode(_windowsBatchOcrScript),
    ], flush: true);
    process = await Process.start('powershell.exe', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      '-ManifestPath',
      manifest.path,
    ]);
    final output = utf8.decoder.bind(process.stdout).join();
    final error = utf8.decoder.bind(process.stderr).join();
    final watch = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (isCancelled?.call() == true) {
        process?.kill();
      }
    });
    int code;
    try {
      code = await process.exitCode.timeout(const Duration(seconds: 120));
    } finally {
      watch.cancel();
    }
    final text = await output;
    await error;
    if (isCancelled?.call() == true) return const {};
    if (code != 0 || text.trim().isEmpty) return const {};
    final decoded = jsonDecode(text.trim());
    final out = <String, String>{};
    final items = decoded is Map ? decoded['items'] : decoded;
    if (items is List) {
      for (final item in items) {
        if (item is Map && item['path'] is String && item['text'] is String) {
          out[item['path'] as String] = item['text'] as String;
        }
      }
    } else if (items is Map &&
        items['path'] is String &&
        items['text'] is String) {
      out[items['path'] as String] = items['text'] as String;
    }
    return out;
  } on TimeoutException {
    process?.kill();
    return const {};
  } finally {
    if (await temp.exists()) await temp.delete(recursive: true);
  }
}

const _windowsBatchOcrScript = r'''
param([Parameter(Mandatory=$true)][string]$ManifestPath)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null=[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null=[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null=[Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
$taskMethod=[System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Await($Operation,[Type]$Type) {
  $task=$taskMethod.MakeGenericMethod($Type).Invoke($null,@($Operation));$task.Wait();$task.Result
}
$langs=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
$zhLang=$langs | Where-Object { $_.LanguageTag -like 'zh*' } | Select-Object -First 1
$enLang=$langs | Where-Object { $_.LanguageTag -like 'en*' } | Select-Object -First 1
if (!$zhLang -and !$enLang) { throw 'No supported OCR language' }
$zhEngine=if ($zhLang) { [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($zhLang) } else { $null }
$enEngine=if ($enLang) { [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($enLang) } else { $null }
function GetCleanOcrText($ocrRes,[double]$imgW,[double]$imgH) {
  if (!$ocrRes) { return '' }
  $isLandscape = ($imgW -ge ($imgH * 1.25))
  $kept = @()
  foreach ($ln in $ocrRes.Lines) {
    $txt = ('' + $ln.Text).Trim()
    if ([string]::IsNullOrWhiteSpace($txt)) { continue }
    $words = @($ln.Words)
    if ($isLandscape -and $words.Count -gt 0 -and $imgW -gt 0 -and $imgH -gt 0) {
      $minY = ($words | ForEach-Object { [double]$_.BoundingRect.Y } | Measure-Object -Minimum).Minimum
      $maxY = ($words | ForEach-Object { [double]($_.BoundingRect.Y + $_.BoundingRect.Height) } | Measure-Object -Maximum).Maximum
      $maxX = ($words | ForEach-Object { [double]($_.BoundingRect.X + $_.BoundingRect.Width) } | Measure-Object -Maximum).Maximum
      if (($minY / $imgH) -lt 0.095 -and ($maxY / $imgH) -lt 0.125 -and ($maxX / $imgW) -lt 0.42) {
        continue
      }
    }
    $kept += $txt
  }
  return ($kept -join "`n").Trim()
}
$doc=Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$paths=@($doc.paths)
$results=@()
foreach ($p in $paths) {
  if ([string]::IsNullOrWhiteSpace($p) -or ![System.IO.File]::Exists($p)) { continue }
  $file=Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($p)) ([Windows.Storage.StorageFile])
  $stream=Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  try {
    $decoder=Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bitmap=Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $imgW=[Math]::Max(1.0,[double]$bitmap.PixelWidth)
    $imgH=[Math]::Max(1.0,[double]$bitmap.PixelHeight)
    $converted=[Windows.Graphics.Imaging.SoftwareBitmap]::Convert($bitmap,[Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,[Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)
    try {
      $finalText=''
      $enText=''
      if ($enEngine) {
        $enRes=Await ($enEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
        $enText=GetCleanOcrText $enRes $imgW $imgH
      }
      if ($zhEngine) {
        $zhRes=Await ($zhEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
        $zhText=GetCleanOcrText $zhRes $imgW $imgH
        $strippedStrokeNoise = $zhText -replace '[丨丿丶乙亅十厂匚刂卜冂亻八人入儿几凵刀力又匕二三口〇日曰目田由甲申电巾川州丰井工土士干王畦召]',''
        $realCjk = ([regex]::Matches($strippedStrokeNoise, '[\u4e00-\u9fff]')).Count
        if ($realCjk -ge 2) {
          $finalText=$zhText
        } elseif ($enEngine) {
          $finalText=$enText
        } else {
          $finalText=if ($realCjk -gt 0) { $zhText } else { '' }
        }
      } else {
        $finalText=$enText
      }
      $results += @{ path=$p; text=$finalText }
    } finally {
      $converted.Dispose()
      $bitmap.Dispose()
    }
  } finally {
    $stream.Dispose()
  }
}
@{ items = @($results) } | ConvertTo-Json -Compress -Depth 5
''';

const _windowsPersistentOcrScript = r'''
$ErrorActionPreference='Stop'
[Console]::InputEncoding=[System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
try {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $null=[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
  $null=[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
  $null=[Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
  $taskMethod=[System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
  function Await($Operation,[Type]$Type) {
    $task=$taskMethod.MakeGenericMethod($Type).Invoke($null,@($Operation));$task.Wait();$task.Result
  }
  $langs=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
  $zhLang=$langs | Where-Object { $_.LanguageTag -like 'zh*' } | Select-Object -First 1
  $enLang=$langs | Where-Object { $_.LanguageTag -like 'en*' } | Select-Object -First 1
  $notice=''
  if (!$zhLang -and !$enLang) { throw 'No supported language' }
  if (!$zhLang) { $notice='Chinese OCR is not installed. Recognition currently uses English only. Add Chinese optical character recognition in Windows language settings.' }
  $zhEngine=if ($zhLang) { [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($zhLang) } else { $null }
  $enEngine=if ($enLang) { [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($enLang) } else { $null }
  function BuildOcrPayload($ocrRes,[double]$imgW,[double]$imgH,[string]$langTag,[string]$noticeText) {
    $lineObjs=@()
    foreach ($ln in $ocrRes.Lines) {
      $words=@($ln.Words)
      if ($words.Count -gt 0 -and ![string]::IsNullOrWhiteSpace($ln.Text)) {
        $minX=[double]::MaxValue;$minY=[double]::MaxValue;$maxX=0.0;$maxY=0.0
        $wObjs=@()
        foreach ($wd in $words) {
          $r=$wd.BoundingRect
          $x1=[double]$r.X;$y1=[double]$r.Y;$x2=[double]($r.X+$r.Width);$y2=[double]($r.Y+$r.Height)
          if ($x1 -lt $minX) { $minX=$x1 }
          if ($y1 -lt $minY) { $minY=$y1 }
          if ($x2 -gt $maxX) { $maxX=$x2 }
          if ($y2 -gt $maxY) { $maxY=$y2 }
          if ($x2 -gt $x1 -and $y2 -gt $y1 -and ![string]::IsNullOrWhiteSpace($wd.Text)) {
            $wObjs += @{
              x=$wd.Text
              l=[Math]::Round($x1 / $imgW, 5)
              t=[Math]::Round($y1 / $imgH, 5)
              r=[Math]::Round($x2 / $imgW, 5)
              b=[Math]::Round($y2 / $imgH, 5)
            }
          }
        }
        if ($maxX -gt $minX -and $maxY -gt $minY) {
          $lineObjs += @{
            text=$ln.Text
            l=[Math]::Round($minX / $imgW, 5)
            t=[Math]::Round($minY / $imgH, 5)
            r=[Math]::Round($maxX / $imgW, 5)
            b=[Math]::Round($maxY / $imgH, 5)
            w=$wObjs
          }
        }
      }
    }
    $text=($ocrRes.Lines | ForEach-Object { $_.Text }) -join "`n"
    return @{text=$text;notice=$noticeText;language=$langTag;lines=$lineObjs}
  }
  $responsePath=Join-Path $PSScriptRoot 'response.json'
  $responseEncoding=[System.Text.UTF8Encoding]::new($false)
  function WriteOcrResponse($payload) {
    $json=$payload | ConvertTo-Json -Compress -Depth 6
    [IO.File]::WriteAllText($responsePath,$json,$responseEncoding)
    [Console]::Out.WriteLine('__RESULT__')
    [Console]::Out.Flush()
  }
  [Console]::Out.WriteLine('__READY__')
  [Console]::Out.Flush()
  while ($true) {
    $reqLine=[Console]::In.ReadLine()
    if ($null -eq $reqLine) { break }
    $reqLine=$reqLine.Trim()
    if ([string]::IsNullOrWhiteSpace($reqLine)) { continue }
    try {
      $req=$reqLine | ConvertFrom-Json
      if ($req.quit) { break }
      $imgPath=[string]$req.path
      $file=Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($imgPath)) ([Windows.Storage.StorageFile])
      $stream=Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
      try {
        $decoder=Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bitmap=Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $imgW=[Math]::Max(1.0,[double]$bitmap.PixelWidth)
        $imgH=[Math]::Max(1.0,[double]$bitmap.PixelHeight)
        $converted=[Windows.Graphics.Imaging.SoftwareBitmap]::Convert($bitmap,[Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,[Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)
        try {
          $chosen=$null
          $chosenLang=''
          if ($zhEngine) {
            $zhRes=Await ($zhEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
            $zhRaw=($zhRes.Lines | ForEach-Object { $_.Text }) -join "`n"
            $cjkCount=([regex]::Matches($zhRaw,'[\u4e00-\u9fff]')).Count
            $latinCount=([regex]::Matches($zhRaw,'[A-Za-z]')).Count
            if ($enEngine -and $cjkCount -lt 3 -and $latinCount -ge 12) {
              $enRes=Await ($enEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
              $chosen=$enRes
              $chosenLang=$enLang.LanguageTag
            } else {
              $chosen=$zhRes
              $chosenLang=$zhLang.LanguageTag
            }
          } else {
            $chosen=Await ($enEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
            $chosenLang=$enLang.LanguageTag
          }
          $payload=BuildOcrPayload $chosen $imgW $imgH $chosenLang $notice
          WriteOcrResponse $payload
        } finally { $converted.Dispose();$bitmap.Dispose() }
      } finally { $stream.Dispose() }
    } catch {
      $errObj=@{error=$_.Exception.Message}
      WriteOcrResponse $errObj
    }
  }
} catch {
  [Console]::Out.WriteLine('__ERR__:' + $_.Exception.Message)
  [Console]::Out.Flush()
  exit 1
}
''';

const windowsOcrScript = r'''
param([Parameter(Mandatory=$true)][string]$ImagePath)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null=[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null=[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null=[Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
$taskMethod=[System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Await($Operation,[Type]$Type) {
  $task=$taskMethod.MakeGenericMethod($Type).Invoke($null,@($Operation));$task.Wait();$task.Result
}
$file=Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($ImagePath)) ([Windows.Storage.StorageFile])
$stream=Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
try {
  $decoder=Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $bitmap=Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
  $converted=[Windows.Graphics.Imaging.SoftwareBitmap]::Convert($bitmap,[Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,[Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)
  try {
    $langs=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
    $zhLang=$langs | Where-Object { $_.LanguageTag -like 'zh*' } | Select-Object -First 1
    $enLang=$langs | Where-Object { $_.LanguageTag -like 'en*' } | Select-Object -First 1
    $notice=''
    if (!$zhLang -and !$enLang) { throw 'No supported language' }
    if (!$zhLang) { $notice='Chinese OCR is not installed. Recognition currently uses English only. Add Chinese optical character recognition in Windows language settings.' }
    $language=if ($zhLang) { $zhLang } else { $enLang }
    $engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
    $result=Await ($engine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
    if ($zhLang -and $enLang) {
      $zhRaw=($result.Lines | ForEach-Object { $_.Text }) -join "`n"
      $cjkCount=([regex]::Matches($zhRaw,'[\u4e00-\u9fff]')).Count
      $latinCount=([regex]::Matches($zhRaw,'[A-Za-z]')).Count
      if ($cjkCount -lt 3 -and $latinCount -ge 12) {
        $enEngine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($enLang)
        $result=Await ($enEngine.RecognizeAsync($converted)) ([Windows.Media.Ocr.OcrResult])
        $language=$enLang
      }
    }
    $imgW=[Math]::Max(1.0,[double]$bitmap.PixelWidth)
    $imgH=[Math]::Max(1.0,[double]$bitmap.PixelHeight)
    $lineObjs=@()
    foreach ($ln in $result.Lines) {
      $words=@($ln.Words)
      if ($words.Count -gt 0 -and ![string]::IsNullOrWhiteSpace($ln.Text)) {
        $minX=[double]::MaxValue;$minY=[double]::MaxValue;$maxX=0.0;$maxY=0.0
        $wObjs=@()
        foreach ($wd in $words) {
          $r=$wd.BoundingRect
          $x1=[double]$r.X;$y1=[double]$r.Y;$x2=[double]($r.X+$r.Width);$y2=[double]($r.Y+$r.Height)
          if ($x1 -lt $minX) { $minX=$x1 }
          if ($y1 -lt $minY) { $minY=$y1 }
          if ($x2 -gt $maxX) { $maxX=$x2 }
          if ($y2 -gt $maxY) { $maxY=$y2 }
          if ($x2 -gt $x1 -and $y2 -gt $y1 -and ![string]::IsNullOrWhiteSpace($wd.Text)) {
            $wObjs += @{
              x=$wd.Text
              l=[Math]::Round($x1 / $imgW, 5)
              t=[Math]::Round($y1 / $imgH, 5)
              r=[Math]::Round($x2 / $imgW, 5)
              b=[Math]::Round($y2 / $imgH, 5)
            }
          }
        }
        if ($maxX -gt $minX -and $maxY -gt $minY) {
          $lineObjs += @{
            text=$ln.Text
            l=[Math]::Round($minX / $imgW, 5)
            t=[Math]::Round($minY / $imgH, 5)
            r=[Math]::Round($maxX / $imgW, 5)
            b=[Math]::Round($maxY / $imgH, 5)
            w=$wObjs
          }
        }
      }
    }
    $text=($result.Lines | ForEach-Object { $_.Text }) -join "`n"
    @{text=$text;notice=$notice;language=$language.LanguageTag;lines=$lineObjs} | ConvertTo-Json -Compress -Depth 6
  } finally { $converted.Dispose();$bitmap.Dispose() }
} finally { $stream.Dispose() }
''';
