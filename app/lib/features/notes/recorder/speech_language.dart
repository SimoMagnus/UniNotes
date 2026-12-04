/// Lingua della trascrizione: resta sempre quella della lezione scelta
/// (italiano o inglese, recorder/lecture_language.dart).
///
/// Whisper, il riconoscitore del sistema e Nemotron ricevono sempre la
/// lingua della lezione (`-l it`/`-l en`, «it-IT»/«en-US»,
/// `OnlineStream.setOption('language', 'it')`) e non la cambiano mai: non
/// servono più controlli sulle frasi in un'altra lingua (il motore dal vivo
/// fino al 07/11/2026 sceglieva la lingua da solo e le sue frasi in
/// portoghese o inglese si toglievano e ritrascrivevano con Whisper).
library;

/// Lingua di Whisper e di Nemotron per la lezione: «en» per gli
/// insegnamenti in inglese (lingua dell'esame o del riconoscitore, es.
/// «en», «en-US»), altrimenti «it». Mai il rilevamento automatico.
String lectureLanguage(String? language) {
  final l = (language ?? '').trim().toLowerCase();
  return l.startsWith('en') ? 'en' : 'it';
}
