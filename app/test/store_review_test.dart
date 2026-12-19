import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/nudges.dart';
import 'package:university_notes/core/services/external_launcher.dart';
import 'package:university_notes/core/services/store_review.dart';
import 'package:university_notes/models/exam.dart';

/// Finestra ufficiale finta: conta le richieste.
class _FakeApi implements InAppReview {
  _FakeApi({this.available = true, this.fails = false});
  final bool available;
  final bool fails;
  int requests = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<void> requestReview() async {
    if (fails) throw Exception('Play Store assente');
    requests++;
  }

  @override
  Future<void> openStoreListing({
    String? appStoreId,
    String? microsoftStoreId,
  }) => throw UnimplementedError('mai la pagina dello store');
}

void main() {
  late AppServices s;
  final install = DateTime(2027, 1, 1, 9);

  setUp(() async {
    s = AppServices(await AppDatabase.openInMemory());
    await s.settings.set(Nudges.firstOpenKey, install.toIso8601String());
  });
  tearDown(() => s.database.close());

  StoreReview review(
    _FakeApi api, {
    String platform = 'android',
    String store = 'play',
  }) => StoreReview(s, platform: platform, store: store, api: api);

  const planned = Exam(courseId: 1, status: ExamStatus.planned);
  const passed = Exam(courseId: 1, status: ExamStatus.passed, grade: 28);

  group('quali build', () {
    test('solo Google Play e App Store hanno la finestra ufficiale', () {
      expect(storeReviewSupported(platform: 'android', store: 'play'), isTrue);
      expect(storeReviewSupported(platform: 'ios', store: 'appstore'), isTrue);
      expect(
        storeReviewSupported(platform: 'macos', store: 'appstore'),
        isTrue,
      );
      // sito/GitHub (APK, DMG, setup) e Microsoft Store: nessuna richiesta
      expect(
        storeReviewSupported(platform: 'android', store: 'github'),
        isFalse,
      );
      expect(storeReviewSupported(platform: 'macos', store: 'github'), isFalse);
      expect(
        storeReviewSupported(platform: 'windows', store: 'microsoft'),
        isFalse,
      );
      expect(
        storeReviewSupported(platform: 'windows', store: 'github'),
        isFalse,
      );
      expect(storeReviewSupported(platform: 'linux', store: 'github'), isFalse);
    });

    test('build del sito: il pacchetto non viene mai chiamato', () async {
      final api = _FakeApi();
      await review(
        api,
        platform: 'windows',
        store: 'microsoft',
      ).afterExamPassed(now: DateTime(2027, 3, 1));
      await review(
        api,
        platform: 'android',
        store: 'github',
      ).afterExamPassed(now: DateTime(2027, 3, 1));
      expect(api.requests, 0);
    });
  });

  group('quando', () {
    test('da 7 giorni di calendario dopo il primo avvio', () {
      expect(storeReviewDue(now: install, firstOpen: install), isFalse);
      expect(
        storeReviewDue(now: DateTime(2027, 1, 7, 23, 59), firstOpen: install),
        isFalse,
      );
      expect(
        storeReviewDue(now: DateTime(2027, 1, 8, 0, 1), firstOpen: install),
        isTrue,
      );
      // primo avvio sconosciuto: mai
      expect(
        storeReviewDue(now: DateTime(2027, 6, 1), firstOpen: null),
        isFalse,
      );
    });

    test('esame superato dopo 7 giorni: una richiesta', () async {
      final api = _FakeApi();
      await review(api).afterExamSaved(
        planned,
        passed,
        now: DateTime(2027, 1, 10),
        delay: Duration.zero,
      );
      expect(api.requests, 1);
    });

    test('esame superato troppo presto: nessuna richiesta', () async {
      final api = _FakeApi();
      await review(api).afterExamSaved(
        planned,
        passed,
        now: DateTime(2027, 1, 3),
        delay: Duration.zero,
      );
      expect(api.requests, 0);
    });

    test('finestra non disponibile o errore: nessun errore visibile', () async {
      final none = _FakeApi(available: false);
      await review(none).afterExamPassed(now: DateTime(2027, 2, 1));
      expect(none.requests, 0);
      final broken = _FakeApi(fails: true);
      await expectLater(
        review(broken).afterExamPassed(now: DateTime(2027, 2, 1)),
        completes,
      );
    });
  });

  group('momento positivo', () {
    test('solo un esame finale che passa ora a «Superato»', () {
      expect(freshPass(planned, passed), isTrue);
      const taken = Exam(courseId: 1, status: ExamStatus.taken);
      expect(freshPass(taken, passed), isTrue);
      // voto cambiato di un esame già superato
      expect(freshPass(passed, passed.copyWith(grade: 30)), isFalse);
      // prova in itinere
      const midPlanned = Exam(
        courseId: 1,
        kind: ExamKind.midterm,
        status: ExamStatus.planned,
      );
      expect(
        freshPass(midPlanned, midPlanned.copyWith(status: ExamStatus.passed)),
        isFalse,
      );
      // arretrato degli anni precedenti segnato superato
      const backlog = Exam(courseId: 1, status: ExamStatus.toComplete);
      expect(freshPass(backlog, passed), isFalse);
      // esito non superato o ancora in attesa
      expect(freshPass(planned, taken), isFalse);
      expect(
        freshPass(planned, planned.copyWith(status: ExamStatus.failed)),
        isFalse,
      );
    });

    test('voto cambiato: nessuna richiesta', () async {
      final api = _FakeApi();
      await review(api).afterExamSaved(
        passed,
        passed.copyWith(grade: 30),
        now: DateTime(2027, 2, 1),
        delay: Duration.zero,
      );
      expect(api.requests, 0);
    });
  });

  group('pagina dello store per «Valuta UniNotes»', () {
    test('Play, App Store, Mac e Microsoft Store', () {
      final play = storeReviewPage(platform: 'android', store: 'play');
      expect(
        play?.url,
        'market://details?id=io.github.simomagnus.universitynotes',
      );
      expect(play?.fallback, startsWith('https://play.google.com/'));
      final ios = storeReviewPage(
        platform: 'ios',
        store: 'appstore',
        appStoreId: '123',
      );
      expect(
        ios?.url,
        'itms-apps://itunes.apple.com/app/id123?action=write-review',
      );
      expect(
        ios?.fallback,
        'https://apps.apple.com/app/id123?action=write-review',
      );
      final mac = storeReviewPage(
        platform: 'macos',
        store: 'appstore',
        appStoreId: '123',
      );
      expect(mac?.url, 'https://apps.apple.com/app/id123?action=write-review');
      final ms = storeReviewPage(
        platform: 'windows',
        store: 'microsoft',
        msStoreId: '9ABC',
      );
      expect(ms?.url, 'ms-windows-store://review/?ProductId=9ABC');
      for (final p in [play!, ios!, mac!, ms!]) {
        expect(
          ExternalLauncher.allowedSchemes,
          contains(Uri.parse(p.url).scheme),
          reason: p.url,
        );
      }
    });

    test('build del sito o senza ID dello store: nessuna voce', () {
      expect(storeReviewPage(platform: 'android', store: 'github'), isNull);
      expect(storeReviewPage(platform: 'windows', store: 'github'), isNull);
      expect(storeReviewPage(platform: 'linux', store: 'github'), isNull);
      expect(
        storeReviewPage(platform: 'ios', store: 'appstore', appStoreId: ''),
        isNull,
      );
      expect(
        storeReviewPage(platform: 'windows', store: 'microsoft', msStoreId: ''),
        isNull,
      );
      // un pacchetto Play su un PC non punta al Microsoft Store
      expect(storeReviewPage(platform: 'windows', store: 'play'), isNull);
    });
  });
}
