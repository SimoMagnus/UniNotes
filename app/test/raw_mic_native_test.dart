import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Compila ed esegue test/native/raw_mic_native_test.cpp: conversione del
/// microfono grezzo (formati, frequenze, durata esatta, nessun ripiegamento),
/// insieme al codice WASAPI, che così compila con gli stessi avvisi del runner.
/// Il microfono non si apre.
///
/// Con `UNINOTES_TEST_MIC=1` la stessa prova apre il microfono vero per circa
/// otto secondi e stampa formato, zeri e livello: solo a mano, sul PC che
/// interessa.
///
/// ```
/// $env:UNINOTES_TEST_MIC = '1'
/// D:\tools\flutter\bin\flutter test --no-pub test/raw_mic_native_test.dart -r expanded
/// ```
void main() {
  // GitHub Actions: un compilatore che manca è un errore, non una prova saltata
  final onCi = Platform.environment['CI'] == 'true';
  final vswhere = File(
    p.join(
      Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)',
      r'Microsoft Visual Studio\Installer\vswhere.exe',
    ),
  );

  test(
    'conversione e cattura nativa',
    () async {
      final installed = await Process.run(vswhere.path, [
        '-latest',
        '-products',
        '*',
        '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        '-property',
        'installationPath',
      ]);
      final vs = '${installed.stdout}'.trim();
      if (vs.isEmpty) {
        // sulla CI saltare in silenzio vorrebbe dire non provare niente
        if (onCi) fail('Visual Studio con gli strumenti C++ non trovato');
        markTestSkipped('Visual Studio con gli strumenti C++ non trovato');
        return;
      }
      final tmp = await Directory.systemTemp.createTemp('un_raw_mic_');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final runner = p.absolute('windows', 'runner');
      final source = p.absolute('test', 'native', 'raw_mic_native_test.cpp');
      final exe = p.join(tmp.path, 'raw_mic_native_test.exe');
      final bat = File(p.join(tmp.path, 'compila.bat'));
      // stessi avvisi e stesse definizioni del runner (windows/CMakeLists.txt)
      await bat.writeAsString(
        '@echo off\r\n'
        'call "${p.join(vs, r'VC\Auxiliary\Build\vcvars64.bat')}" >nul\r\n'
        'if errorlevel 1 exit /b 1\r\n'
        'cl /nologo /std:c++17 /utf-8 /O2 /W4 /WX /wd4100 /EHsc '
        '/D_HAS_EXCEPTIONS=0 /DNOMINMAX /DUNICODE /D_UNICODE '
        '/I"$runner" "$source" "${p.join(runner, 'raw_mic_capture.cpp')}" '
        '/Fe"$exe" /Fo"${tmp.path}\\\\" ole32.lib user32.lib\r\n',
      );
      final built = await Process.run('cmd', [
        '/c',
        bat.path,
      ], workingDirectory: tmp.path);
      expect(
        built.exitCode,
        0,
        reason: 'compilazione:\n${built.stdout}\n${built.stderr}',
      );
      final mic = Platform.environment['UNINOTES_TEST_MIC'] == '1';
      final run = await Process.run(
        exe,
        const [],
        environment: {'UNINOTES_TEST_MIC': mic ? '1' : '0'},
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      // ignore: avoid_print
      if (mic) print(run.stdout);
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      if (!mic) {
        expect('${run.stdout}', contains('microfono non aperto'));
        expect('${run.stdout}', isNot(contains('FAIL')));
        // quello che WASAPI dice su questo PC, senza aprire nessun flusso
        final property = RegExp(r'RawProcessingSupported da IMMDevice.*')
            .firstMatch('${run.stdout}');
        if (property != null) printOnFailure(property.group(0)!);
        if (Platform.environment['UNINOTES_NATIVE_VERBOSE'] == '1') {
          // ignore: avoid_print
          print(run.stdout);
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
    skip: !Platform.isWindows || (!vswhere.existsSync() && !onCi)
        ? 'serve Windows con Visual Studio'
        : false,
  );
}
