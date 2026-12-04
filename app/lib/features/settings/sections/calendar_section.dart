import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/reminders/system_calendar.dart';
import '../../../core/router/app_shell.dart';
import '../../../core/services/app_services.dart';
import '../../../core/services/calendar_export.dart';
import '../../../widgets/common.dart';
import '../../../widgets/section_active.dart';
import '../../cloud/microsoft_admin_consent.dart';
import '../../links/microsoft_consent_sheet.dart';
import '../logic/formatting.dart';
import '../widgets/async_action_button.dart';
import '../widgets/settings_card.dart';

/// Stato mostrato dalla sezione.
class _CalendarData {
  const _CalendarData({
    required this.status,
    required this.ics,
    required this.microsoftConnected,
    required this.adminBlocked,
    required this.choices,
    required this.chosen,
    required this.exact,
    this.accountNeeded = false,
  });
  final CalendarStatus status;

  /// Android: l'account del calendario usato va confermato perché le prove
  /// arrivino subito sul server.
  final bool accountNeeded;
  final bool ics;

  /// Windows: l'ateneo ha bloccato l'account universitario (consenso
  /// dell'amministratore), anche per OneDrive.
  final bool adminBlocked;

  /// Windows: account Microsoft collegato (Collegamenti → OneDrive).
  final bool microsoftConnected;

  /// Calendari tra cui scegliere (vuoto se il calendario è spento o manca il
  /// permesso).
  final List<CalendarChoice> choices;

  /// Calendario scelto (null = predefinito).
  final String? chosen;

  /// Android: avvisi all'ora esatta consentiti.
  final bool exact;
}

/// «Calendario»: esami, prove in itinere ed esoneri (aggiunti a mano in
/// Esami o dal database) come eventi nel calendario vero dello studente
/// (Android: un calendario sincronizzato, di solito Google; iPhone, iPad e
/// Mac: il predefinito; Windows: Outlook dell'account Microsoft), con i
/// promemoria nativi e aggiornati da soli a ogni modifica. Si può scegliere
/// il calendario; senza un calendario utilizzabile le notifiche le manda
/// l'app («calendario interno», nessun calendario visibile). Con i dati
/// sincronizzati fra dispositivi scrive un solo dispositivo per account. Il
/// file .ics resta solo dove non c'è un calendario di sistema collegabile.
class CalendarSection extends StatefulWidget {
  const CalendarSection({super.key});

  @override
  State<CalendarSection> createState() => _CalendarSectionState();
}

class _CalendarSectionState extends State<CalendarSection>
    with SectionReturn<CalendarSection> {
  late final AppServices _s = context.read<AppServices>();
  late Future<_CalendarData> _future = _load();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _s.reminders.addListener(_reload);
    _s.revision.addListener(_reload);
  }

  /// Ritorno in Impostazioni (la sezione resta viva nascosta): permesso e
  /// calendari riletti, come a ogni apertura.
  @override
  void onSectionReturn() {
    _future = _load();
  }

  @override
  void dispose() {
    _s.reminders.removeListener(_reload);
    _s.revision.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    // corpo a blocchi: una freccia restituirebbe il Future a setState
    // (errore «setState() callback argument returned a Future»)
    if (mounted) {
      setState(() {
        _future = _load();
      });
    }
  }

  Future<_CalendarData> _load() async {
    final outlook = _s.reminders.outlook;
    final status = await _s.reminders.calendar.status();
    var choices = const <CalendarChoice>[];
    var accountNeeded = false;
    if (status.enabled) {
      try {
        choices = await _s.reminders.calendarChoices();
      } catch (_) {}
      if (status.working && status.writtenBy == null) {
        accountNeeded = await _s.reminders.calendarAccountNeeded();
      }
    }
    return _CalendarData(
      status: status,
      ics: await CalendarExport(_s).enabled(),
      microsoftConnected: outlook == null
          ? true
          : await outlook.microsoftConnected(),
      adminBlocked: outlook != null && await _s.onedrive.adminConsentNeeded(),
      choices: choices,
      chosen: await _s.reminders.calendar.chosen(),
      exact: await _s.reminders.exactAlarmsAllowed(),
      accountNeeded: accountNeeded,
    );
  }

  /// «Conferma account per il caricamento immediato»: finestra del sistema
  /// anche se la conferma era stata annullata.
  Future<void> _confirmAccount() async {
    final ok = await _s.reminders.confirmCalendarAccount(force: true);
    if (!mounted) return;
    if (ok == true) {
      showSnack(
        context,
        tr(
          'Account confermato: le prove arrivano subito sul calendario online.',
          'Account confirmed: tests now reach the online calendar right away.',
        ),
      );
    } else if (ok == null) {
      showSnack(
        context,
        tr(
          'Finestra di conferma non disponibile: riprova.',
          'Confirmation window not available: try again.',
        ),
      );
    }
    _reload();
  }

  Future<void> _toggle(bool on) async {
    // doppio tocco prima che l'interruttore si spenga: un solo collegamento
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (on) {
        await _enable();
      } else {
        await _s.reminders.disableCalendar();
      }
    } catch (e) {
      if (mounted) {
        await showErrorDialog(
          context,
          tr('Calendario non collegato', 'Calendar not connected'),
          e,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      _reload();
    }
  }

  /// Attiva il calendario. Su Windows, se l'ateneo blocca l'account
  /// universitario, mostra la scheda «Il tuo ateneo deve approvare
  /// UniNotes» al posto dell'errore; con [chooseAccount] l'accesso parte
  /// dalla scelta dell'account (account Microsoft personale).
  Future<void> _enable({bool chooseAccount = false}) async {
    final outlook = _s.reminders.outlook;
    try {
      if (chooseAccount) await outlook?.connect(chooseAccount: true);
      final st = await _s.reminders.enableCalendar();
      if (!mounted) return;
      if (!st.working && st.error != null) {
        await showErrorDialog(
          context,
          tr('Calendario non aggiornato', 'Calendar not updated'),
          st.error!,
        );
      } else if (st.working) {
        showSnack(context, calendarConnectedMessage(st));
      }
    } catch (e) {
      if (outlook == null || !MicrosoftAdminConsent.isAdminConsentError(e)) {
        rethrow;
      }
      await _s.onedrive.setAdminConsentNeeded(true);
      if (await _blockedSheet(error: e)) await _enable(chooseAccount: true);
    }
  }

  /// Link «Perché non riesco a collegare l'account universitario?».
  Future<void> _openBlockedHelp() async {
    if (!await _blockedSheet() || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await _enable(chooseAccount: true);
    } catch (e) {
      if (mounted) {
        await showErrorDialog(
          context,
          tr('Calendario non collegato', 'Calendar not connected'),
          e,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      _reload();
    }
  }

  Future<bool> _blockedSheet({Object? error}) async {
    final id = await _s.onedrive.clientId();
    if (!mounted) return false;
    return showUniversityBlockedSheet(
      context,
      clientId: id,
      declined: MicrosoftAdminConsent.isDeclined(error),
      personalHint: tr(
        'Gratuito. Le prove saranno nel calendario Outlook dell\'account '
            'personale; OneDrive resta collegato come ora.',
        'Free. Tests will be in the Outlook calendar of the personal '
            'account; OneDrive stays connected as it is now.',
      ),
    );
  }

  Future<void> _choose(String? id) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final st = await _s.reminders.chooseCalendar(id);
      if (mounted && st.working) {
        showSnack(context, calendarConnectedMessage(st));
      }
    } catch (e) {
      // prima l'errore non arrivava a nessuno: la scelta sembrava fatta
      if (mounted) {
        await showErrorDialog(
          context,
          tr('Calendario non cambiato', 'Calendar not changed'),
          e,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final sync = _s.reminders.calendar;
    final windows = _s.reminders.outlook != null;
    return SettingsCard(
      title: tr('Calendario', 'Calendar'),
      icon: Icons.event_outlined,
      children: [
        FutureBuilder<_CalendarData>(
          future: _future,
          builder: (context, snap) {
            final d = snap.data;
            if (d == null) return const SizedBox(height: 48);
            final st = d.status;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!sync.supported)
                  Text(
                    tr(
                      'Su questo sistema le prove si aggiungono al calendario '
                          'con un file .ics, che l\'app di calendario importa e '
                          'aggiorna senza doppioni.',
                      'On this system, tests are added to the calendar with an '
                          '.ics file, which the calendar app imports and '
                          'updates without duplicates.',
                    ),
                    style: muted,
                  )
                else ...[
                  if (windows && !d.microsoftConnected) ...[
                    Text(
                      tr(
                        'Per scrivere le prove nel calendario Outlook serve '
                            'l\'account Microsoft collegato in Collegamenti → '
                            'OneDrive.',
                        'To write tests to the Outlook calendar you need the '
                            'Microsoft account connected in Connections → '
                            'OneDrive.',
                      ),
                      style: muted,
                    ),
                    ActionWrap(
                      children: [
                        OutlinedButton.icon(
                          onPressed: () =>
                              AppShell.goTo(context, 'Collegamenti'),
                          icon: const Icon(Icons.link),
                          label: Text(
                            tr(
                              'Collega l\'account Microsoft',
                              'Connect the Microsoft account',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else
                    SwitchListTile(
                      key: const Key('system-calendar-switch'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        windows
                            ? tr(
                                'Scrivi le prove nel calendario Outlook',
                                'Write tests to the Outlook calendar',
                              )
                            : tr(
                                'Scrivi le prove nel tuo calendario',
                                'Write tests to your calendar',
                              ),
                      ),
                      subtitle: Text(
                        windows
                            ? tr(
                                'Esami, prove in itinere, esoneri e inizio delle '
                                    'sessioni come eventi nel calendario del tuo '
                                    'account Microsoft, con i promemoria. Si '
                                    'aggiornano da soli quando li modifichi.',
                                'Exams, midterms, partial exams and the start of '
                                    'sessions as events in your Microsoft account '
                                    'calendar, with reminders. They update '
                                    'themselves when you change them.',
                              )
                            : tr(
                                'Esami, prove in itinere, esoneri e inizio delle '
                                    'sessioni come eventi nel calendario che usi '
                                    '(Google, Samsung, iCloud…), con i '
                                    'promemoria. Si aggiornano da soli quando li '
                                    'modifichi.',
                                'Exams, midterms, partial exams and the start of '
                                    'sessions as events in the calendar you use '
                                    '(Google, Samsung, iCloud…), with reminders. '
                                    'They update themselves when you change '
                                    'them.',
                              ),
                      ),
                      value: st.enabled,
                      onChanged: _busy ? null : _toggle,
                    ),
                  if (windows &&
                      d.microsoftConnected &&
                      d.adminBlocked &&
                      !(st.enabled && st.working))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: _busy ? null : _openBlockedHelp,
                        icon: const Icon(Icons.help_outline, size: 18),
                        label: Text(kUniversityAccountHelp),
                      ),
                    ),
                  if (st.enabled) ...[
                    const SizedBox(height: 4),
                    CalendarStatusLine(
                      status: st,
                      thisDevice: _s.onedrive.deviceName,
                    ),
                    if (d.accountNeeded) ...[
                      const SizedBox(height: 8),
                      Text(
                        tr(
                          'Le prove nuove arrivano sul calendario online dopo '
                              'qualche minuto (intanto Google Calendar può mostrare '
                              '«Sync error»). Conferma una volta l\'account del '
                              'calendario e arrivano subito.',
                          'New tests reach the online calendar after a few '
                              'minutes (meanwhile Google Calendar may show '
                              '"Sync error"). Confirm the calendar account once '
                              'and they arrive right away.',
                        ),
                        style: muted,
                      ),
                      ActionWrap(
                        children: [
                          AsyncActionButton(
                            key: const Key('calendar-confirm-account'),
                            label: tr(
                              'Conferma account per il caricamento immediato',
                              'Confirm account for instant upload',
                            ),
                            icon: Icons.verified_user_outlined,
                            errorTitle: tr(
                              'Account non confermato',
                              'Account not confirmed',
                            ),
                            onPressed: _confirmAccount,
                          ),
                        ],
                      ),
                    ],
                    if (d.choices.isNotEmpty && st.writtenBy == null) ...[
                      const SizedBox(height: 8),
                      _CalendarPicker(
                        choices: d.choices,
                        chosen: d.chosen,
                        current: st.calendarName,
                        enabled: !_busy,
                        onChanged: _choose,
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      tr(
                        'Promemoria agli anticipi scelti in Notifiche → Prove '
                            'in arrivo (predefiniti: il giorno prima e un\'ora '
                            'prima). Con il calendario funzionante gli avvisi delle '
                            'prove arrivano da lì, non due volte.',
                        'Reminders at the lead times chosen in Notifications → '
                            'Upcoming tests (default: the day before and one '
                            'hour before). With a working calendar, test alerts '
                            'come from there, not twice.',
                      ),
                      style: muted,
                    ),
                    ActionWrap(
                      children: [
                        if (st.writtenBy != null)
                          AsyncActionButton(
                            label: tr(
                              'Aggiorna da questo dispositivo',
                              'Update from this device',
                            ),
                            icon: Icons.devices_outlined,
                            errorTitle: tr(
                              'Calendario non aggiornato',
                              'Calendar not updated',
                            ),
                            onPressed: () async {
                              await _s.reminders.takeOverCalendar();
                              _reload();
                            },
                          ),
                        if (!st.working)
                          AsyncActionButton(
                            label: windows
                                ? tr('Ricollega', 'Reconnect')
                                : tr('Riprova', 'Retry'),
                            icon: Icons.refresh,
                            errorTitle: tr(
                              'Calendario non collegato',
                              'Calendar not connected',
                            ),
                            onPressed: () async {
                              await _enable();
                              _reload();
                            },
                          ),
                        if (st.internal && Platform.isAndroid && !d.exact)
                          AsyncActionButton(
                            label: tr('Avvisi puntuali', 'Exact alerts'),
                            icon: Icons.alarm_on_outlined,
                            onPressed: () async {
                              await _s.reminders.requestExactAlarms();
                              _reload();
                            },
                          ),
                      ],
                    ),
                  ],
                ],
                // file .ics solo senza calendario di sistema collegabile
                if (!sync.supported) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    key: const Key('calendar-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      tr(
                        'Aggiungi esami, prove in itinere ed esoneri al calendario',
                        'Add exams, midterms and partial exams to the calendar',
                      ),
                    ),
                    subtitle: Text(
                      tr(
                        'Con un file .ics quando aggiungi una prova.',
                        'With an .ics file when you add a test.',
                      ),
                    ),
                    value: d.ics,
                    onChanged: (v) async {
                      await CalendarExport(_s).setEnabled(v);
                      _s.revision.bump();
                    },
                  ),
                  ActionWrap(
                    children: [
                      AsyncActionButton(
                        label: tr(
                          'Aggiungi ora tutte le prove con una data',
                          'Add all tests with a date now',
                        ),
                        icon: Icons.event_available_outlined,
                        errorTitle: tr(
                          'Calendario non aggiornato',
                          'Calendar not updated',
                        ),
                        onPressed: () async {
                          final cal = CalendarExport(_s);
                          final r = await cal.open(await cal.pendingWithDate());
                          if (context.mounted) showLaunchResult(context, r);
                        },
                      ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

/// «Prove nel calendario «Calendario» · nome@gmail.com».
String calendarConnectedMessage(CalendarStatus st) {
  final where = [
    if (st.calendarName != null) '«${st.calendarName}»',
    if (st.account != null && st.account!.isNotEmpty) st.account!,
  ].join(' · ');
  return where.isEmpty
      ? tr(
          'Calendario collegato: le prove sono nel tuo calendario.',
          'Calendar connected: your tests are in your calendar.',
        )
      : tr(
          'Calendario collegato: le prove sono nel calendario $where.',
          'Calendar connected: your tests are in the calendar $where.',
        );
}

/// Scelta del calendario (nome, account e colore).
class _CalendarPicker extends StatelessWidget {
  const _CalendarPicker({
    required this.choices,
    required this.chosen,
    required this.current,
    required this.enabled,
    required this.onChanged,
  });
  final List<CalendarChoice> choices;
  final String? chosen;
  final String? current;
  final bool enabled;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // il calendario usato ora: quello scelto o, senza scelta, quello con il
    // nome mostrato nello stato (il predefinito)
    final value = choices.any((c) => c.id == chosen)
        ? chosen
        : choices.where((c) => c.name == current).firstOrNull?.id ??
              choices.first.id;
    return DropdownButtonFormField<String>(
      key: const Key('calendar-choice'),
      isExpanded: true,
      initialValue: value,
      style: Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(
        labelText: tr('Calendario usato', 'Calendar used'),
      ),
      items: [
        for (final c in choices)
          DropdownMenuItem(
            value: c.id,
            child: Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 12,
                  color: c.color == null ? scheme.primary : Color(c.color!),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    c.primary
                        ? tr('${c.label} (principale)', '${c.label} (primary)')
                        : c.label,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
      onChanged: enabled
          ? (id) {
              if (id != null && id != value) onChanged(id);
            }
          : null,
    );
  }
}

/// Stato del calendario: dove sono gli eventi e quando sono stati
/// aggiornati, chi li aggiorna (un altro dispositivo) o, se non funziona,
/// che le notifiche le manda l'app e perché.
class CalendarStatusLine extends StatelessWidget {
  const CalendarStatusLine({super.key, required this.status, this.thisDevice});
  final CalendarStatus status;
  final String? thisDevice;

  /// Testo dello stato (anche per i test).
  static String text(CalendarStatus status, {String? thisDevice}) {
    final last = status.lastOk == null
        ? tr('mai', 'never')
        : formatIsoDateTime(status.lastOk!.toIso8601String());
    final where = [
      if (status.calendarName != null) '«${status.calendarName}»',
      if (status.account != null && status.account!.isNotEmpty) status.account!,
    ].join(' · ');
    if (!status.working) {
      return tr(
        'Calendario interno: le notifiche di tutte le prove le manda '
            'l\'app (nessun calendario visibile). ${status.error ?? ''}'
            '\nUltimo aggiornamento riuscito del calendario: $last',
        'Internal calendar: the app sends the notifications for all tests '
            '(no visible calendar). ${status.error ?? ''}'
            '\nLast successful calendar update: $last',
      );
    }
    final by = status.writtenBy;
    if (by != null) {
      return tr(
        'Calendario aggiornato '
            '${calendarWriterLabel(by, thisDevice: thisDevice)}'
            '${where.isEmpty ? '' : ' ($where)'}: questo dispositivo non lo '
            'modifica, così non ci sono doppioni. Ultimo controllo: $last',
        'Calendar updated '
            '${calendarWriterLabel(by, thisDevice: thisDevice)}'
            '${where.isEmpty ? '' : ' ($where)'}: this device does not '
            'change it, so there are no duplicates. Last check: $last',
      );
    }
    final n = status.written.length;
    final count = n == 1
        ? tr('1 evento', '1 event')
        : tr('$n eventi', '$n events');
    return tr(
      'Collegamento funzionante · $count nel calendario '
          '${where.isEmpty ? 'scelto' : where} · aggiornato $last',
      'Connection working · $count in the calendar '
          '${where.isEmpty ? 'chosen' : where} · updated $last',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ok = status.working;
    final warning = status.warning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              ok ? Icons.check_circle_outline : Icons.error_outline,
              size: 18,
              color: ok ? theme.colorScheme.primary : theme.colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text(status, thisDevice: thisDevice),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        if (ok && warning != null) ...[
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.sync_problem_outlined,
                size: 18,
                color: theme.colorScheme.tertiary,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(warning, style: theme.textTheme.bodySmall)),
            ],
          ),
        ],
      ],
    );
  }
}
