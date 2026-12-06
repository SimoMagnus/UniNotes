import 'package:flutter/material.dart';

import '../../core/i18n/lang.dart';
import '../study/focus/focus_quiet_section.dart';
import 'sections/appearance_section.dart';
import 'sections/backup_section.dart';
import 'sections/calendar_section.dart';
import 'sections/exclusions_section.dart';
import 'sections/feedback_section.dart';
import 'sections/notifications_section.dart';
import 'sections/privacy_section.dart';
import 'sections/profile_section.dart';

/// Impostazioni: il mio percorso (con «Cambia corso») e database, calendario,
/// esclusioni, Focus e Non disturbare, aspetto, suoni e vibrazioni,
/// notifiche, esporta/importa dati, privacy e informazioni (con le licenze).
/// Intelligenza artificiale, OneDrive e Google Drive sono in Collegamenti.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  /// Larghezza oltre la quale le sezioni si dispongono su due colonne.
  static const double twoColumnBreakpoint = 1100;

  /// Colonna di sinistra su desktop; su telefono (una colonna) viene prima
  /// della destra: percorso, poi calendario e notifiche (promemoria) vicini,
  /// poi esclusioni e Focus, quindi aspetto, suoni, dati e privacy.
  static const List<Widget> _left = [
    ProfileSection(),
    CalendarSection(),
    NotificationsSection(),
    ExclusionsSection(),
    FocusQuietSection(),
  ];

  static const List<Widget> _right = [
    AppearanceSection(),
    FeedbackSection(),
    BackupSection(),
    PrivacySection(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Impostazioni', 'Settings'))),
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= twoColumnBreakpoint) {
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1400),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: Column(children: _left)),
                      Expanded(child: Column(children: _right)),
                    ],
                  ),
                ),
              ),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              // non un ListView: butterebbe le sezioni uscite dallo schermo, e
              // Calendario e Notifiche rileggono il loro stato a ogni nuova
              // costruzione (scatti e salti scorrendo, come in Collegamenti).
              // Sono poche: costruite una volta e tenute.
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in [..._left, ..._right])
                      RepaintBoundary(child: c),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
