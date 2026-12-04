/// Con che cosa si apre un file: il programma scelto per quel file, la scelta
/// fatta per il suo tipo con «Non chiedermelo più», altrimenti la scheda
/// (open_choice_card.dart), sempre prima di aprire.
///
/// Si salva solo un identificativo e un nome ([AppHandler]), mai un percorso o
/// un comando: all'apertura si richiede al sistema l'elenco dei programmi per
/// quell'estensione e si avvia solo quello che corrisponde
/// ([ExternalLauncher.openWithHandler]). Le chiavi hanno l'hash del percorso,
/// non il percorso, e non si sincronizzano né vanno nei backup: i programmi
/// sono del dispositivo ([SettingKeys.openChoicePrefix], [SyncSchema],
/// [BackupService]). «Ripristina le domande» le cancella.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/services/external_launcher.dart';
import '../../repositories/settings_repository.dart';
import '../notes/notes_store.dart';
import 'reader_fidelity.dart' show partialChoiceKey;
import 'reader_formats.dart';

/// Scelta per un singolo file: `open_choice_file:<hash del percorso>`.
const String kOpenChoiceFilePrefix = '${SettingKeys.openChoicePrefix}file:';

/// Scelta per un tipo di file: `open_choice_type:<estensione>`.
const String kOpenChoiceTypePrefix = '${SettingKeys.openChoicePrefix}type:';

enum OpenChoiceKind {
  /// Un programma della lista del sistema.
  app,

  /// Il visualizzatore di UniNotes.
  viewer,

  /// La scelta dell'app del sistema («Altra app…», «Scegli un'app»: Windows
  /// non dice quale programma è stato scelto), che si ripropone ogni volta.
  system,

  /// L'app predefinita del sistema: solo la vecchia scelta "external" della
  /// finestra «Anteprima semplificata», che non ha il nome di un programma.
  systemDefault,
}

/// Una scelta salvata.
class OpenChoice {
  const OpenChoice._(this.kind, {this.id, this.name});

  const OpenChoice.app(String id, String name)
    : this._(OpenChoiceKind.app, id: id, name: name);

  static const viewer = OpenChoice._(OpenChoiceKind.viewer);
  static const system = OpenChoice._(OpenChoiceKind.system);
  static const systemDefault = OpenChoice._(OpenChoiceKind.systemDefault);

  final OpenChoiceKind kind;
  final String? id;
  final String? name;

  /// Lunghezze oltre le quali un valore non è una scelta salvata dall'app.
  static const _maxId = 512;
  static const _maxName = 256;

  String encode() => jsonEncode({
    'k': kind.name,
    if (id != null) 'id': id,
    if (name != null) 'name': name,
  });

  /// null per un valore che non è una scelta (impostazione rovinata): si
  /// torna a chiedere.
  static OpenChoice? decode(String? raw) {
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      switch (j['k']) {
        case 'viewer':
          return viewer;
        case 'system':
          return system;
        case 'systemDefault':
          return systemDefault;
        case 'app':
          final id = j['id'];
          final name = j['name'];
          if (id is! String || id.isEmpty || id.length > _maxId) return null;
          if (name is! String || name.isEmpty || name.length > _maxName) {
            return null;
          }
          return OpenChoice.app(id, name);
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}

/// Il file passa dalla scelta del programma. Restano fuori l'audio, che ha il
/// suo lettore, e ciò che nessun programma può aprire dall'app
/// ([ExternalLauncher.unsafePathReason]: programmi, percorsi di rete), per cui
/// «Apri con…» non è disponibile: il lettore ne mostra le informazioni.
bool openChoiceApplies(String path) =>
    !NotesStore.audioExtensions.contains(readerExtension(path)) &&
    ExternalLauncher.unsafePathReason(path, explicitChoice: true) == null;

/// Come [openChoiceApplies] per chi ha solo il nome del file (nel database si
/// salva il nome relativo all'archivio), per decidere se mostrare «Cambia
/// programma»: un nome da solo non è un percorso completo e sarebbe rifiutato.
bool openChoiceAppliesToName(String name) =>
    openChoiceApplies(p.isAbsolute(name) ? name : p.absolute(name));

/// Scelte salvate nelle impostazioni dell'app. Senza impostazioni (o se non
/// si leggono) nessuna scelta: si chiede.
class OpenChoiceStore {
  OpenChoiceStore(this._settings);
  final SettingsRepository? _settings;

  static String fileKey(String path) {
    final hash = sha1.convert(utf8.encode(p.canonicalize(path))).toString();
    return '$kOpenChoiceFilePrefix${hash.substring(0, 20)}';
  }

  static String typeKey(String path) {
    final ext = readerExtension(path);
    return '$kOpenChoiceTypePrefix'
        '${ext.isEmpty ? 'senza_estensione' : ext.substring(1)}';
  }

  Future<String?> _get(String key) async {
    try {
      return await _settings?.get(key);
    } catch (_) {
      return null;
    }
  }

  Future<OpenChoice?> ofFile(String path) async =>
      OpenChoice.decode(await _get(fileKey(path)));

  /// Scelta per il tipo del file: quella della scheda o, se non c'è, quella
  /// data prima nella finestra «Anteprima semplificata». La vecchia chiave si
  /// legge senza convertirla: si sincronizza (e la conversione tornerebbe a
  /// ogni sincronizzazione) e la finestra la usa ancora.
  Future<OpenChoice?> ofType(String path) async {
    final saved = OpenChoice.decode(await _get(typeKey(path)));
    if (saved != null) return saved;
    return switch (await _get(partialChoiceKey(readerExtension(path)))) {
      'preview' => OpenChoice.viewer,
      'external' => OpenChoice.systemDefault,
      _ => null,
    };
  }

  /// Che cosa fare toccando il file: prima la scelta per il file, poi quella
  /// per il tipo; null = si mostra la scheda.
  Future<OpenChoice?> resolve(String path) async =>
      await ofFile(path) ?? await ofType(path);

  /// Salva ciò che si è scelto nella scheda. Un programma vale per il file,
  /// il visualizzatore no (toglie la scelta del file: «Cambia programma» può
  /// riportare il file al visualizzatore). Con [forType] («Non chiedermelo
  /// più») la scelta vale anche per il tipo; senza, quella che c'era per il
  /// tipo non vale più (la casella si apre spuntata se c'è, e l'utente l'ha
  /// tolta), altrimenti il file continuerebbe ad aprirsi con il vecchio
  /// programma invece di chiedere.
  Future<void> remember(
    String path,
    OpenChoice choice, {
    required bool forType,
  }) async {
    final s = _settings;
    if (s == null) return;
    try {
      if (choice.kind == OpenChoiceKind.viewer) {
        await s.removeKeys([fileKey(path)]);
      } else {
        await s.set(fileKey(path), choice.encode());
      }
      if (forType) await s.set(typeKey(path), choice.encode());
      await s.removeKeys([
        if (!forType) typeKey(path),
        partialChoiceKey(readerExtension(path)),
      ]);
    } catch (_) {
      // impostazioni non scrivibili: il file si è aperto lo stesso, la
      // prossima volta si richiede
    }
  }

  /// Il file è stato tolto: la sua scelta non serve più.
  Future<void> forgetFile(String path) async {
    try {
      await _settings?.removeKeys([fileKey(path)]);
    } catch (_) {}
  }

  /// Il file ha cambiato nome: la scelta lo segue.
  Future<void> moveFile(String from, String to) async {
    final s = _settings;
    if (s == null) return;
    final raw = await _get(fileKey(from));
    if (raw == null) return;
    try {
      await s.set(fileKey(to), raw);
      await s.removeKeys([fileKey(from)]);
    } catch (_) {}
  }
}
