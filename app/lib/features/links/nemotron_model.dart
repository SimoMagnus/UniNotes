/// NVIDIA Nemotron 3.5 ASR Streaming 0.6B: il motore del testo istantaneo su
/// PC e Mac (Windows, macOS, Linux), con sherpa-onnx (k2-fsa, Apache-2.0),
/// dal 07/11/2026 al posto del motore precedente ([kLegacyEngineId]).
///
/// Perché (misure in docs/registratore.md): su una lezione vera registrata
/// da lontano sbaglia il 33,7% delle parole contro il 48,5% del motore
/// precedente (38,2% con la sua versione «Ultra»), con un quarto della CPU (0,13 s di
/// calcolo per secondo di audio con 2 thread), la lingua fissata (niente
/// frasi in inglese o portoghese) e uno streaming vero: ogni pezzo di audio
/// si elabora una volta sola e le parole compaiono ~1 s dopo essere dette.
///
/// Fonti (consultate il 07/11/2026):
/// - modello: https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b
///   (NVIDIA, 600 M parametri, 40 lingue compreso l'italiano, punteggiatura
///   e maiuscole), licenza OpenMDW-1.1 (https://openmdw.ai/license/1-1/):
///   chi lo distribuisce tiene una copia della licenza e gli avvisi di
///   provenienza (assets/licenses/OpenMDW-1.1.txt e
///   assets/licenses/nemotron_NOTICE.txt);
/// - file ONNX int8 per sherpa-onnx (blocchi da 1,12 s, esportati da
///   k2-fsa/sherpa-onnx): un solo archivio delle release `asr-models` di
///   sherpa-onnx ([kNemotronArchiveUrl]); byte e SHA-256 dei file
///   controllati sull'archivio scaricato il 07/11/2026.
///
/// Il modello è incluso nelle build desktop (NemotronService.bundledModelDir,
/// windows/CMakeLists.txt, tool/prepara_modello_nemotron.py): l'archivio si
/// scarica dall'app solo se i file mancano (build fatte a mano).
library;

import '../../core/i18n/lang.dart';
import 'whisper_models.dart';

/// Un file del modello (dentro l'archivio).
class NemotronFile {
  const NemotronFile(this.name, this.bytes, this.sha256);
  final String name;
  final int bytes;
  final String sha256;
}

/// Id di Nemotron fra i motori di trascrizione (stesso spazio degli id dei
/// modelli Whisper: «Trascrivi con…», trascrizioni salvate, modello scelto
/// nelle impostazioni).
const kNemotronId = 'nemotron-3.5-asr-streaming-0.6b';

/// Id del motore delle installazioni fino al 07/11/2026 (Parakeet TDT 0.6B
/// v3). Può essere salvato nelle impostazioni (modello scelto in
/// Collegamenti → Whisper) e nelle trascrizioni fatte allora: si legge
/// ancora ([canonicalEngineId]) ma non si scrive più.
const kLegacyEngineId = 'parakeet-tdt-0.6b-v3';

/// Nome del motore delle trascrizioni salvate fino al 07/11/2026
/// («trascrizione dal vivo con …», «trascritta con …»).
const kLegacyEngineName = 'Parakeet';

/// [id] con quello vecchio ([kLegacyEngineId]) sostituito da [kNemotronId]:
/// una scelta salvata prima del cambio di modello resta valida.
String canonicalEngineId(String id) => id == kLegacyEngineId ? kNemotronId : id;

/// Nome dell'archivio (e della cartella che contiene) delle release di
/// sherpa-onnx.
const kNemotronDir =
    'sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-1120ms-int8-2026-06-11';

/// Archivio ufficiale con i file del modello (tar.bz2).
const kNemotronArchiveUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/'
    '$kNemotronDir.tar.bz2';
const kNemotronArchiveBytes = 475276334;
const kNemotronArchiveSha256 =
    'adbdd5e9fef87300c37cebfcfc4f1ebe56845c860c8a760af0a1dd65ce9beed3';

/// Cartelle dei modelli precedenti scaricati dall'app (Parakeet TDT 0.6B v3
/// fino al 07/11/2026, ~670 MB): si tolgono alla prima occasione
/// (NemotronService.deleteOldModels).
const kNemotronOldDirs = ['sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8'];

/// Cartella dei modelli precedenti dentro la cartella di supporto dell'app.
const kNemotronOldParent = 'parakeet';

/// Peso esatto dei file del modello precedente (Parakeet TDT 0.6B v3 int8,
/// `kParakeetFiles` fino al 07/11/2026) che lo riconoscono nella cartella
/// `data/parakeet/` accanto all'eseguibile.
const kOldBundledSizes = {'encoder.int8.onnx': 652184281, 'tokens.txt': 93939};

/// Pagina ufficiale del modello (NVIDIA).
const kNemotronPage =
    'https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b';

/// Pagina della licenza OpenMDW-1.1.
const kOpenMdwPage = 'https://openmdw.ai/license/1-1/';

/// Avviso richiesto dalla licenza OpenMDW-1.1 (pagina delle licenze e card
/// dei collegamenti; il testo completo è nella pagina Licenze).
String get kNemotronAttribution => tr(
  '«NVIDIA Nemotron 3.5 ASR Streaming 0.6B» di NVIDIA '
      '(huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b), licenza '
      'OpenMDW-1.1 (openmdw.ai/license/1-1). Convertito in ONNX e quantizzato '
      'int8 da k2-fsa/sherpa-onnx. UniNotes non è affiliata a NVIDIA né '
      'approvata da NVIDIA; il modello è fornito «così com’è», senza garanzie.',
  '"NVIDIA Nemotron 3.5 ASR Streaming 0.6B" by NVIDIA '
      '(huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b), OpenMDW-1.1 '
      'license (openmdw.ai/license/1-1). Converted to ONNX and quantized to '
      'int8 by k2-fsa/sherpa-onnx. UniNotes is not affiliated with or '
      'endorsed by NVIDIA; the model is provided "as is", without warranties.',
);

/// I quattro file dentro l'archivio.
const kNemotronFiles = [
  NemotronFile(
    'tokens.txt',
    131440,
    '729cc103155bafa785f9cd45746cd41cabe97eab7182fc04d594129587958f8a',
  ),
  NemotronFile(
    'joiner.int8.onnx',
    9504438,
    '4101c7c679a0bc30483794b27a059e34e79232aa2068d78d51231a22c8b0d7ce',
  ),
  NemotronFile(
    'decoder.int8.onnx',
    14978075,
    '19f9c98fc6d0a2c33a65a43b36fdb2e914c26c0aa9764be3aebc502a1e982fb0',
  ),
  NemotronFile(
    'encoder.int8.onnx',
    657601521,
    '2fff2166acaa535bd969fb223c1f0783d71029f143cb298bc54c2afe85abf772',
  ),
];

/// Peso dei file estratti (682 MB, 650 MiB).
final int kNemotronBytes = kNemotronFiles.fold(0, (a, f) => a + f.bytes);

/// Silero VAD per whisper.cpp (formato ggml, asset di tutte le build):
/// https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
const kWhisperVadAsset = 'assets/vad/ggml-silero-v5.1.2.bin';
const kWhisperVadBytes = 885098;
const kWhisperVadSha256 =
    '29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf';

/// RAM minima del PC per Nemotron: il modello caricato occupa ~1 GB.
const kNemotronMinRam = 4 * 1000 * 1000 * 1000;

/// Nemotron come voce della tabella dei motori (stessi campi dei modelli
/// Whisper): «Trascrivi con…», modello predefinito, tempi stimati. Non è
/// nella tabella dei download di Whisper ([kWhisperModels]): si scarica
/// dalla sua sezione della card (NemotronService).
const kNemotronModel = WhisperModelInfo(
  id: kNemotronId,
  params: '600 M',
  disk: '650 MiB',
  approxBytes: 682215474,
  ram: '~1,2 GB',
  gpu: 'Non serve',
  speed: '~8× il tempo reale (CPU, 2 thread)',
  italian: 'Buona (WER ~34% su una lezione vera da lontano, misurato)',
  multilingual: true,
  italianOk: true,
  minHardware: 'PC o Mac con 4 GB di RAM',
  platforms: {WhisperPlatform.pc, WhisperPlatform.mac},
  note:
      'NVIDIA Nemotron 3.5 ASR Streaming 0.6B (OpenMDW-1.1): testo '
      'istantaneo mentre registri, con la lingua della lezione fissata, e '
      'ripiego di «Trascrivi con…».',
);
