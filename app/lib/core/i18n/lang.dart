import 'dart:io' show Platform;
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

/// Lingue dell'interfaccia.
enum AppLanguage {
  it('it', 'Italiano'),
  en('en', 'English');

  const AppLanguage(this.key, this.label);

  /// Valore salvato nelle impostazioni.
  final String key;

  /// Nome della lingua scritto nella lingua stessa (menu di scelta).
  final String label;

  static AppLanguage? fromKey(String? k) =>
      values.where((l) => l.key == k).firstOrNull;
}

/// Lingua dell'app: italiano o inglese.
///
/// - All'avvio (main) si legge la scelta salvata ([settingKey]); senza
///   scelta vale la lingua del sistema: italiano se il sistema è in
///   italiano, inglese altrimenti.
/// - Si cambia nella prima schermata della configurazione iniziale (insieme
///   a tema e grandezza del testo) e in Impostazioni → Aspetto.
/// - Fuori dall'app (test) resta l'italiano: la lingua si decide solo in
///   main, così le prove vedono sempre l'interfaccia italiana.
///
/// I testi dell'interfaccia passano da [tr]: l'italiano resta scritto nel
/// codice com'era, l'inglese accanto.
class AppLang {
  AppLang._();

  /// Chiave delle impostazioni: `it`, `en` o assente (lingua del sistema).
  static const settingKey = 'lingua_app';

  /// Lingua in uso (l'app si ridisegna quando cambia).
  static final ValueNotifier<AppLanguage> current = ValueNotifier(
    AppLanguage.it,
  );

  static bool get isEnglish => current.value == AppLanguage.en;

  /// Solo per le prove (screenshot in inglese): coppie italiano → inglese
  /// dei testi disegnati, per trovare un pulsante dal suo testo italiano.
  /// Null nell'app.
  @visibleForTesting
  static Map<String, String>? recordPairs;

  /// Codice per i formati di date e numeri (intl).
  static String get intlLocale => isEnglish ? 'en_US' : 'it_IT';

  /// Lingua di MaterialApp (testi dei componenti di Flutter).
  static Locale get locale =>
      isEnglish ? const Locale('en') : const Locale('it', 'IT');

  /// Lingua del sistema: italiano solo se il sistema è in italiano.
  static AppLanguage system([List<Locale>? locales]) {
    final ls = locales ?? PlatformDispatcher.instance.locales;
    final first = ls.isEmpty ? null : ls.first;
    return first?.languageCode == 'it' ? AppLanguage.it : AppLanguage.en;
  }

  /// Lingua da usare con la scelta salvata [saved] (null = sistema).
  static AppLanguage resolve(String? saved, [List<Locale>? locales]) =>
      AppLanguage.fromKey(saved) ?? system(locales);

  /// Android: lingua dell'app per il sistema (widget e notifiche native),
  /// vedi MainActivity.kt.
  static const _native = MethodChannel(
    'io.github.simomagnus.universitynotes/lingua',
  );

  /// Scelta fatta dallo studente: diventa anche la lingua delle parti native
  /// (Android 13+, il sistema la ricorda). Senza scelta resta quella del
  /// telefono, che l'app segue a ogni avvio.
  static Future<void> setNative(AppLanguage l) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _native.invokeMethod<void>('set', l.key);
    } catch (_) {}
  }

  /// Applica [l]: formati di date e numeri, poi ridisegna l'app.
  static Future<void> apply(AppLanguage l) async {
    final tag = l == AppLanguage.en ? 'en_US' : 'it_IT';
    await initializeDateFormatting(tag);
    Intl.defaultLocale = tag;
    if (current.value == l) return;
    current.value = l;
    // testi già disegnati (anche dentro widget costanti): tutto di nuovo
    final binding = WidgetsBinding.instance;
    final root = binding.rootElement;
    if (root != null) {
      void mark(Element e) {
        e.markNeedsBuild();
        e.visitChildren(mark);
      }

      mark(root);
    }
  }
}

/// Testo dell'interfaccia nella lingua dell'app: [it] in italiano (com'era),
/// [en] in inglese.
String tr(String it, String en) {
  AppLang.recordPairs?[it] = en;
  return AppLang.isEnglish ? en : it;
}
