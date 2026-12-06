import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../cloud/google_drive_service.dart';
import '../cloud/google_oauth.dart' show GoogleOAuth;
import '../cloud/incoming_files_host.dart' show importFromDrive;
import 'cloud_drive_card.dart';
import 'links_widgets.dart';
import 'onedrive_card.dart' show showOneDriveFolderPicker;

/// Nota della conferma di «Scollega»: si scollega solo questo dispositivo.
String get kGoogleRevokeNote => tr(
  'Si scollega solo questo dispositivo: gli altri restano collegati. Per '
      "togliere l'accesso di UniNotes al tuo account Google da tutti i "
      'dispositivi: ${GoogleOAuth.permissionsPage}',
  'Only this device is disconnected: the others stay connected. To remove '
      "UniNotes' access to your Google account from all devices: "
      '${GoogleOAuth.permissionsPage}',
);

/// Google Drive: le stesse funzioni di OneDrive, con l'accesso ai soli file
/// dell'app (`drive.file`) e «Importa da Drive» per quelli caricati a mano.
class GoogleDriveCard extends StatelessWidget {
  const GoogleDriveCard({super.key, this.onChanged});
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final gd = context.read<AppServices>().googleDrive;
    return CloudDriveCard(
      service: gd,
      icon: Icons.add_to_drive_outlined,
      subtitle: tr(
        'Collegando Google Drive tutto quello che crei o salvi nell\'app '
            'finisce nella cartella UniNotes del tuo Drive e arriva sugli altri '
            'dispositivi.',
        'When you connect Google Drive, everything you create or save in the '
            'app goes to the UniNotes folder in your Drive and reaches your '
            'other devices.',
      ),
      signInLabel: tr('Accedi con Google', 'Sign in with Google'),
      connectedFallback: tr(
        'Account Google collegato',
        'Google account connected',
      ),
      missingId: gd.available
          ? null
          : tr(
              'Google Drive non è ancora disponibile in questa versione '
                  'dell\'app.',
              'Google Drive is not available yet in this version of the app.',
            ),
      pickFolder: (context, current) =>
          showOneDriveFolderPicker(context, gd.folders(), initialPath: current),
      note: tr(
        'L\'app vede solo i file che salva lei e quelli che importi: un file '
            'caricato dal sito o dall\'app di Drive arriva con «Importa da '
            'Drive», con «Condividi → UniNotes» sul telefono o trascinandolo '
            'sulla finestra sul computer.',
        'The app only sees the files it saves itself and the ones you import: '
            'a file uploaded from the Drive website or app arrives with '
            '"Import from Drive", with "Share → UniNotes" on your phone or by '
            'dragging it onto the window on your computer.',
      ),
      extra: (context, connected) =>
          _DriveExtras(service: gd, connected: connected),
      // «Scollega» toglie l'accesso solo da questo dispositivo (la revoca
      // presso Google scollegava tutti): la conferma dice dove toglierlo
      // dall'account
      signOutNote: kGoogleRevokeNote,
      onChanged: onChanged,
    );
  }
}

/// Avviso una tantum (cartella nuova, accesso da rifare) e «Importa da
/// Drive».
class _DriveExtras extends StatefulWidget {
  const _DriveExtras({required this.service, required this.connected});
  final GoogleDriveService service;
  final bool connected;

  @override
  State<_DriveExtras> createState() => _DriveExtrasState();
}

class _DriveExtrasState extends State<_DriveExtras> {
  late Future<DriveNotice?> _notice = widget.service.notice();

  @override
  void didUpdateWidget(covariant _DriveExtras old) {
    super.didUpdateWidget(old);
    _notice = widget.service.notice();
  }

  static String _text(DriveNotice n) => switch (n) {
    DriveNotice.newFolder => tr(
      'Ho creato la cartella UniNotes nel tuo Drive. Se ne avevi una creata '
          'da una versione precedente dell\'app, i suoi file restano lì: '
          'recuperali con «Importa da Drive». Quelli che hai anche su questo '
          'dispositivo si ricaricano da soli.',
      'I created the UniNotes folder in your Drive. If you had one created '
          'by a previous version of the app, its files stay there: recover '
          'them with "Import from Drive". The ones you also have on this '
          'device are uploaded again automatically.',
    ),
    DriveNotice.reconnect => tr(
      'Questa versione accede a Google Drive in un modo nuovo, più limitato: '
          'ricollega l\'account una volta con «Accedi con Google». I tuoi file '
          'restano su Drive e sul dispositivo.',
      'This version accesses Google Drive in a new, more limited way: '
          'reconnect your account once with "Sign in with Google". Your files '
          'stay on Drive and on the device.',
    ),
  };

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DriveNotice?>(
      future: _notice,
      builder: (context, snap) {
        final n = snap.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (n != null) ...[
              const SizedBox(height: 8),
              NoteText(_text(n), icon: Icons.info_outline),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () async {
                    await widget.service.dismissNotice();
                    if (mounted) {
                      setState(() {
                        _notice = widget.service.notice();
                      });
                    }
                  },
                  child: Text(tr('Ho capito', 'Got it')),
                ),
              ),
            ],
            if (widget.connected) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: LinkButton(
                  label: tr('Importa da Drive', 'Import from Drive'),
                  icon: Icons.drive_folder_upload_outlined,
                  errorTitle: tr('Importazione non riuscita', 'Import failed'),
                  onPressed: () => importFromDrive(context, widget.service),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
