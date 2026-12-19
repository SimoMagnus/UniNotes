import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:in_app_review/in_app_review.dart';

import '../../models/exam.dart';
import '../../utils/dates.dart' show daysBetween;
import '../constants/build_flags.dart';
import '../constants/enums.dart';
import 'app_services.dart';
import 'nudges.dart';

/// Richiesta di recensione con la finestra ufficiale dello store (decisione
/// dell'utente del 17/12/2026, confermata il 19/12/2026), al posto della
/// notifica e del riquadro nella Home delle versioni fino alla 2026.12.5:
///
/// - Google Play (Android, `STORE=play`) e App Store (iPhone, iPad e Mac,
///   `STORE=appstore`): `requestReview` di Google o di Apple. Se e quante
///   volte la finestra compare lo decidono loro (Apple: al massimo tre volte
///   l'anno; linea guida 5.6.1: niente richieste personalizzate);
/// - le altre build (sito e GitHub, Microsoft Store): nessuna richiesta
///   automatica. Il pacchetto non ha la finestra del Microsoft Store.
///
/// Si chiede solo dopo un fatto positivo, cioè un esame appena registrato
/// come superato ([afterExamPassed]), e da almeno [kStoreReviewMinDays]
/// giorni dal primo avvio. Mai dietro un pulsante, mai con una domanda
/// prima. Ogni errore resta muto: la richiesta è facoltativa.
class StoreReview {
  StoreReview(
    this._s, {
    String? platform,
    this.store = kStoreChannel,
    InAppReview? api,
  }) : platform = platform ?? Platform.operatingSystem,
       _api = api ?? InAppReview.instance;

  final AppServices _s;

  /// android, ios, macos, windows… (nei test si passa a mano).
  final String platform;

  /// Canale della build (play, appstore, microsoft, github).
  final String store;

  final InAppReview _api;

  /// Dopo il salvataggio di un esame: chiede la recensione solo se è un
  /// esame finale appena superato ([freshPass]), dopo [delay] (si chiudono
  /// prima il menù dell'esito e il suono del traguardo).
  Future<void> afterExamSaved(
    Exam before,
    Exam after, {
    DateTime? now,
    Duration delay = const Duration(seconds: 1),
  }) async {
    if (!freshPass(before, after)) return;
    if (!storeReviewSupported(platform: platform, store: store)) return;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    await afterExamPassed(now: now);
  }

  /// Un esame finale è stato appena registrato come superato.
  Future<void> afterExamPassed({DateTime? now}) async {
    try {
      if (!storeReviewSupported(platform: platform, store: store)) return;
      final first = DateTime.tryParse(
        await _s.settings.get(Nudges.firstOpenKey) ?? '',
      );
      if (!storeReviewDue(now: now ?? DateTime.now(), firstOpen: first)) {
        return;
      }
      if (!await _api.isAvailable()) return;
      await _api.requestReview();
    } catch (e) {
      debugPrint('Richiesta di recensione non fatta: $e');
    }
  }
}

/// Giorni dal primo avvio prima della prima richiesta.
const int kStoreReviewMinDays = 7;

/// La build ha la finestra ufficiale dello store da cui è stata scaricata.
bool storeReviewSupported({required String platform, required String store}) =>
    switch (platform) {
      'android' => store == 'play',
      'ios' || 'macos' => store == 'appstore',
      _ => false,
    };

/// Almeno [kStoreReviewMinDays] giorni di calendario dal primo avvio.
bool storeReviewDue({required DateTime now, required DateTime? firstOpen}) =>
    firstOpen != null && daysBetween(firstOpen, now) >= kStoreReviewMinDays;

/// Esame finale che passa ora a «Superato»: il momento positivo per la
/// richiesta. Non contano le prove in itinere, il cambio di voto di un esame
/// già superato e gli esami degli anni precedenti da completare (arretrato
/// segnato in blocco, non un successo di oggi).
bool freshPass(Exam before, Exam after) =>
    after.kind == ExamKind.finalExam &&
    after.status == ExamStatus.passed &&
    before.status != ExamStatus.passed &&
    !before.status.isToComplete;

/// Pagina dello store per scrivere una recensione, dalla voce «Valuta
/// UniNotes» delle impostazioni (scelta dell'utente: il gesto è suo, quindi
/// qui un pulsante va bene; la finestra automatica resta [StoreReview]).
/// Su Windows è l'unico modo di recensire: il Microsoft Store non ha la
/// finestra dentro l'app. Null per le build del sito e di GitHub, e quando
/// manca l'ID dello store (allora la voce non compare).
({String url, String? fallback})? storeReviewPage({
  required String platform,
  String store = kStoreChannel,
  String appStoreId = kAppStoreId,
  String msStoreId = kMsStoreProductId,
}) {
  const playId = 'io.github.simomagnus.universitynotes';
  final apple = appStoreId.isEmpty
      ? null
      : (
          url:
              'itms-apps://itunes.apple.com/app/id$appStoreId?action=write-review',
          fallback:
              'https://apps.apple.com/app/id$appStoreId?action=write-review',
        );
  return switch (platform) {
    'android' when store == 'play' => (
      url: 'market://details?id=$playId',
      fallback: 'https://play.google.com/store/apps/details?id=$playId',
    ),
    'ios' when store == 'appstore' => apple,
    // sul Mac itms-apps aprirebbe Musica: la pagina web porta all'App Store
    'macos' when store == 'appstore' && apple != null => (
      url: apple.fallback,
      fallback: null,
    ),
    'windows' when store == 'microsoft' && msStoreId.isNotEmpty => (
      url: 'ms-windows-store://review/?ProductId=$msStoreId',
      fallback: null,
    ),
    _ => null,
  };
}
