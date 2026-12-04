import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/feedback/feedback_service.dart';
import '../../../core/services/app_services.dart';
import '../../settings/widgets/settings_card.dart';
import 'focus_service.dart';
import 'focus_system.dart';
import '../../../core/i18n/lang.dart';

/// Impostazioni → «Focus e Non disturbare»: durante le sessioni Focus il
/// sistema blocca le notifiche di tutte le app tranne quelle vitali, come
/// il Non disturbare. Interruttore, spiegazione e (Android) permesso;
/// su iOS e macOS il comando da creare nell'app Comandi.
///
/// Sezione pronta da mettere nella pagina delle impostazioni:
/// `const FocusQuietSection()`. [kind] serve solo ai test.
class FocusQuietSection extends StatefulWidget {
  const FocusQuietSection({super.key, this.kind});

  final FocusSystemKind? kind;

  @override
  State<FocusQuietSection> createState() => _FocusQuietSectionState();
}

class _FocusQuietSectionState extends State<FocusQuietSection> {
  late final FocusService _focus = context.read<AppServices>().focus;
  late final FocusSystemKind _kind = widget.kind ?? _focus.system.kind;
  AppLifecycleListener? _lifecycle;

  /// Android: «Accesso a Non disturbare» concesso (null = non ancora letto).
  bool? _access;

  @override
  void initState() {
    super.initState();
    if (_kind == FocusSystemKind.androidDnd) {
      _readAccess();
      // tornando dalla pagina del sistema il permesso si rilegge
      _lifecycle = AppLifecycleListener(onResume: _readAccess);
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _readAccess() async {
    final v = await _focus.system.hasDndAccess();
    if (mounted) setState(() => _access = v);
  }

  Future<void> _set(bool on) async {
    AppFeedback.of(context).toggle();
    await _focus.setDnd(on ? DndChoice.always : DndChoice.never);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final on = systemQuietOn(_kind, _focus.dnd);
    final children = switch (_kind) {
      FocusSystemKind.androidDnd => _android(on, small),
      FocusSystemKind.windowsFocus => _windows(on, small),
      FocusSystemKind.appleFocus => _apple(on, small),
      FocusSystemKind.none => [
        Text(
          tr(
            'Su questo sistema l\'app non può silenziare le altre app: durante '
                'una sessione Focus aspettano solo gli avvisi non urgenti di '
                'UniNotes.',
            "On this system the app can't silence other apps: during a Focus "
                'session only the non-urgent UniNotes alerts wait.',
          ),
          style: small,
        ),
      ],
    };
    return SettingsCard(
      title: tr('Focus e Non disturbare', 'Focus and Do Not Disturb'),
      icon: Icons.do_not_disturb_on_outlined,
      subtitle: tr(
        'Durante una sessione Focus (Studio → Sessioni Studio → Timer) si '
            'fermano le notifiche di tutte le app, tranne quelle vitali, come '
            'con il Non disturbare. Gli avvisi non urgenti di UniNotes '
            'arrivano a fine sessione.',
        'During a Focus session (Study → Study sessions → Timer) '
            'notifications from all apps stop, except vital ones, just like '
            'with Do Not Disturb. Non-urgent UniNotes alerts arrive when the '
            'session ends.',
      ),
      children: children,
    );
  }

  List<Widget> _android(bool on, TextStyle? small) {
    final access = _access;
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          tr(
            'Silenzia il telefono durante Focus',
            'Silence the phone during Focus',
          ),
        ),
        subtitle: Text(
          tr(
            'Si attiva da solo all\'inizio della sessione e torna come prima '
                'alla fine, anche se chiudi l\'app.',
            'It turns on by itself when the session starts and goes back to '
                'normal at the end, even if you close the app.',
          ),
        ),
        value: on,
        onChanged: _set,
      ),
      const SizedBox(height: 4),
      Text(tr('Passano solo:', 'Only these get through:'), style: small),
      for (final l in [
        tr('sveglie e timer;', 'alarms and timers;'),
        tr(
          'chiamate ripetute (la stessa persona entro 15 minuti);',
          'repeated calls (the same person within 15 minutes);',
        ),
        tr('chiamate dai contatti preferiti;', 'calls from starred contacts;'),
        tr(
          'l\'audio di video, musica e lezioni che fai partire tu.',
          'the audio of videos, music and lectures you start yourself.',
        ),
      ])
        Padding(
          padding: const EdgeInsets.only(left: 8, top: 2),
          child: Text('• $l', style: small),
        ),
      const SizedBox(height: 4),
      Text(
        tr(
          'Messaggi, social, email ed eventi restano nella tendina senza '
              'suonare né comparire sullo schermo.',
          'Messages, social media, email and events stay in the notification '
              'shade without sounding or showing on screen.',
        ),
        style: small,
      ),
      if (on && access != null) ...[
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            access ? Icons.verified_user_outlined : Icons.lock_outline,
            color: access
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.error,
          ),
          title: Text(
            access
                ? tr(
                    'Accesso a Non disturbare concesso',
                    'Do Not Disturb access granted',
                  )
                : tr(
                    'Serve l\'«Accesso a Non disturbare»',
                    'You need to grant "Do Not Disturb access"',
                  ),
          ),
          subtitle: Text(
            access
                ? tr(
                    'UniNotes può attivare e spegnere il Non disturbare solo '
                        'durante le tue sessioni Focus.',
                    'UniNotes can turn Do Not Disturb on and off only '
                        'during your Focus sessions.',
                  )
                : tr(
                    'È il permesso di Android che lascia a un\'app attivare il '
                        'Non disturbare. Si apre la pagina del sistema: scegli '
                        'UniNotes, attiva e torna qui.',
                    'This is the Android permission that lets an app turn on '
                        'Do Not Disturb. The system page opens: choose '
                        'UniNotes, turn it on and come back here.',
                  ),
          ),
          trailing: access
              ? null
              : FilledButton.tonal(
                  key: const Key('focus-dnd-access'),
                  onPressed: _focus.system.openDndAccessSettings,
                  child: Text(tr('Concedi', 'Grant')),
                ),
        ),
      ],
    ];
  }

  List<Widget> _windows(bool on, TextStyle? small) => [
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        tr(
          'Avvia la sessione di concentrazione di Windows',
          'Start the Windows focus session',
        ),
      ),
      subtitle: Text(
        tr(
          'Windows attiva «Non disturbare»: niente notifiche né badge delle '
              'altre app fino alla fine della sessione. Sveglie e notifiche che '
              'hai segnato come prioritarie passano.',
          'Windows turns on "Do Not Disturb": no notifications or badges '
              'from other apps until the session ends. Alarms and notifications '
              'you marked as priority get through.',
        ),
      ),
      value: on,
      onChanged: _set,
    ),
    Text(
      tr(
        'Windows 11 riserva questa funzione alle app autorizzate da '
            'Microsoft: se la rifiuta, la sessione lo dice e offre il pulsante per '
            'le impostazioni delle notifiche, dove attivare «Non disturbare» a '
            'mano.',
        'Windows 11 reserves this feature for apps authorized by Microsoft: '
            'if it refuses, the session says so and offers a button for the '
            'notification settings, where you can turn on "Do Not Disturb" by '
            'hand.',
      ),
      style: small,
    ),
  ];

  List<Widget> _apple(bool on, TextStyle? small) => [
    Text(
      tr(
        'Apple non permette alle app di attivare una Full immersion. Si può '
            'fare con un comando dell\'app Comandi, una volta sola:',
        "Apple doesn't let apps turn on a Focus mode. You can do it once "
            'with a shortcut in the Shortcuts app:',
      ),
      style: small,
    ),
    const SizedBox(height: 6),
    for (final (i, l) in [
      tr(
        'apri Comandi e crea un nuovo comando di nome «$kAppleFocusShortcut»;',
        'open Shortcuts and create a new shortcut named "$kAppleFocusShortcut";',
      ),
      tr(
        'aggiungi l\'azione «Ottieni date da input» (input: Input comando);',
        'add the action "Get Dates from Input" (input: Shortcut Input);',
      ),
      tr(
        'aggiungi «Imposta Full immersion»: Non disturbare, Attiva, «Fino a: '
            'Ora», e come ora scegli le Date del passo 2.',
        'add "Set Focus": Do Not Disturb, Turn On, "Until: Time", and as '
            'the time choose the Dates from step 2.',
      ),
    ].indexed)
      Padding(
        padding: const EdgeInsets.only(left: 8, top: 2),
        child: Text('${i + 1}. $l', style: small),
      ),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        tr(
          'Avvia «$kAppleFocusShortcut» con la sessione',
          'Run "$kAppleFocusShortcut" with the session',
        ),
      ),
      subtitle: Text(
        tr(
          'All\'avvio l\'app apre Comandi con l\'ora di fine: il Non disturbare '
              'resta fino ad allora (chiamate ripetute e sveglie passano) e '
              'Comandi torna da solo su UniNotes con l\'esito.',
          'At the start the app opens Shortcuts with the end time: Do Not '
              'Disturb stays on until then (repeated calls and alarms get '
              'through) and Shortcuts returns to UniNotes by itself with the '
              'result.',
        ),
      ),
      value: on,
      onChanged: _set,
    ),
  ];
}
